# frozen_string_literal: true

require "spec_helper"
require "securerandom"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/second_opinion"
require_relative "../../../lib/monadic/shared_tools/second_opinion"
require_relative "../../support/tool_offer_connection"

# A second opinion in a chat: the AI offers it, the user agrees by pressing
# Ask on the reply (the next message comes with the offer's id), and the AI
# asks for it in that message's turn. What is sent is built by the server
# from the chat.
RSpec.describe "A second opinion in a chat" do
  let(:so) { Monadic::SecondOpinion }
  let(:offers) { Monadic::SecondOpinion::Offers }
  let(:payload) { Monadic::SecondOpinion::Payload }
  let(:evaluator) { Monadic::SecondOpinion::Evaluator }
  let(:guard) { Monadic::Utils::ToolDispatchGuard }
  let(:manager) { Monadic::Utils::ProgressiveToolManager }
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:ids) { Monadic::Workspace::Ids }
  let(:context_class) { Monadic::Workspace::RequestContext }
  let(:app) { "SoChatOpenAI" }
  let(:config) do
    { "OPENAI_API_KEY" => "k", "ANTHROPIC_API_KEY" => "k", "GEMINI_API_KEY" => "k",
      "ANTHROPIC_DEFAULT_MODEL" => "spec-claude", "GEMINI_DEFAULT_MODEL" => "spec-gemini" }
  end
  let(:sent) { [] }
  let(:answer) { "### COMMENTS\nThe answer misses a caveat.\n\n### VALIDITY\n7/10" }
  let(:helper) do
    calls = sent
    text = answer
    Object.new.tap do |h|
      h.define_singleton_method(:send_query) do |parameters, model:|
        calls << { parameters: parameters, model: model }
        text
      end
    end
  end
  let(:tools) { Class.new { include MonadicSharedTools::SecondOpinion::Tools }.new }

  def app_struct(provider, desk = nil)
    settings = { provider: provider }
    settings[:desk] = desk if desk
    Struct.new(:settings).new(settings)
  end

  before do
    stub_const("CONFIG", config)
    stub_const("APPS", { app => app_struct("openai"), "SoChatClaude" => app_struct("claude"),
                         "SoTranslate" => app_struct("openai", { second_opinion: false }) })
    allow(evaluator).to receive(:helper_for).and_return(helper)
    offers.clear!
  end

  after do
    offers.clear!
    words::LOCK.synchronize { words::TABLES.clear }
    taint::LOCK.synchronize { taint::CHATS.clear }
  end

  def new_session(app_name = app)
    { chat_id: ids.generate(:chat), messages: [], parameters: { "app_name" => app_name } }
  end

  def message(role, text, app_name = app, **extra)
    { "mid" => SecureRandom.hex(4), "role" => role, "text" => text, "app_name" => app_name, "active" => true }
      .merge(extra.transform_keys(&:to_s))
  end

  include ToolOfferConnection

  # A tool call of the turn of request_id, made through the tab's
  # connection as it is now, while the turn's reply is being written.
  def in_turn(session, request_id, &block)
    @offer_replies[request_id] ||= ToolOfferConnection::Reply.new(request_id, session[:chat_id], ToolOfferConnection::TAB,
                                                                  @offer_generation, true)
    context_class.with(context_class.new(chat_id: session[:chat_id], request_id: request_id, tab: ToolOfferConnection::TAB,
                                         generation: @offer_generation), &block)
  end

  # A user message the server accepts, as handle_ws_streaming takes it.
  def user_turn(session, text, offer_id: nil)
    request_id = ids.generate(:request)
    user = message("user", text, session.dig(:parameters, "app_name"), request_id: request_id)
    accepted = so.receive(session, chat_id: session[:chat_id], offer_id: offer_id, request_id: request_id, message: user,
                                   tab: ToolOfferConnection::TAB, generation: @offer_generation)
    session[:messages] << user
    [request_id, accepted]
  end

  # The reply of request_id kept, as handle_ws_html keeps it.
  def reply(session, request_id, text = "The answer is 42.")
    data = message("assistant", text, session.dig(:parameters, "app_name"))
    view = so.reply_kept(session, chat_id: session[:chat_id], request_id: request_id, reply: data, messages: session[:messages])
    session[:messages] << data
    [data, view]
  end

  # A chat where the AI offered a second opinion on its reply: [request id,
  # reply, what the page was sent].
  def offered(session, provider: nil, focus: nil, question: "What is the answer?")
    request_id, = user_turn(session, question)
    result = in_turn(session, request_id) { tools.offer_second_opinion(provider: provider, focus: focus, session: session) }
    expect(result).to include(offered: true)
    data, view = reply(session, request_id)
    [request_id, data, view]
  end

  def ask(session, request_id)
    in_turn(session, request_id) { tools.ask_second_opinion(session: session) }
  end

  def closed(session, request_id = nil)
    return manager.closed_tool_names(session) unless request_id

    in_turn(session, request_id) { manager.closed_tool_names(session) }
  end

  def function(name) = { "type" => "function", "function" => { "name" => name } }

  it "is not sent again once the chat hides its first word while it is asked" do
    session = new_session
    current = []
    allow(helper).to receive(:send_query) do
      current << words.sending_current?
      words.start!(session).confirm!("answer", "OTHER")
      current << words.sending_current?
      answer
    end
    evaluator.opinion(provider: "anthropic", model: "m", query: "q", response: "the answer", session: session)
    expect(current).to eq([true, false])
  end

  describe "the connection the offer was made on, and the reply that runs it" do
    it "sends nothing once the reply of the accepting turn was cancelled, and leaves the agreement unused" do
      session = new_session
      _, _, view = offered(session)
      turn, accepted = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      expect(accepted).not_to be_nil
      in_turn(session, turn) {}
      cancel_reply!(turn)

      expect(ask(session, turn)[:error]).to include("was stopped")
      expect(sent).to be_empty
      expect(offers.accepted(session[:chat_id], turn)).not_to be_nil
    end

    it "sends nothing once the tab connected again after the agreement" do
      session = new_session
      _, _, view = offered(session)
      turn, = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      in_turn(session, turn) {}
      reconnect!

      expect(ask(session, turn)).to have_key(:error)
      expect(sent).to be_empty
    end

    it "is not agreed to through a connection that replaced its own, and is left alone by one that was replaced" do
      session = new_session
      _, data, view = offered(session)
      old = Monadic::Consent::Connections.of(ToolOfferConnection::TAB, 1)
      reconnect!

      stale = offers.receive(chat_id: session[:chat_id], offer_id: view["offer_id"], request_id: "q_late", user_mid: "u9",
                             messages: session[:messages], connection: old)
      expect([stale.accepted, stale.closed]).to eq([nil, nil])
      expect(so.decline(session, by: old.to_a)).to be_nil
      expect(offers.decline(session[:chat_id], of: Monadic::Consent::Connections.of(ToolOfferConnection::TAB, 2))).to be_nil
      expect(offers.find(session[:chat_id])).not_to be_nil

      _, accepted = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      expect(accepted).to be_nil
      expect(data["second_opinion"]["state"]).to eq("declined")
    end

    it "is set aside by its own id through its own connection only, and not once the user agreed to it" do
      session = new_session
      _, data, view = offered(session)
      now = [ToolOfferConnection::TAB, @offer_generation]

      other = "so_#{'0' * 32}"
      expect(other).to match(offers::ID)
      expect(so.decline(session, by: now, id: other)).to be_nil
      expect(so.decline(session, by: now, id: nil)).to be_nil
      expect(so.decline(session, by: [ToolOfferConnection::TAB, 9], id: view["offer_id"])).to be_nil
      expect(data["second_opinion"]["state"]).to eq("offered")

      expect(so.decline(session, by: now, id: view["offer_id"])).not_to be_nil
      expect(offers.find(session[:chat_id])).to be_nil
      expect(data["second_opinion"]["state"]).to eq("declined")

      session = new_session
      _, _, view = offered(session)
      _, accepted = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      expect(accepted).not_to be_nil
      expect(so.decline(session, by: now, id: view["offer_id"])).to be_nil
      expect(offers.find(session[:chat_id])).not_to be_nil
    end

    it "is not set aside by its id through the connection that took the tab's place" do
      session = new_session
      _, data, view = offered(session)
      reconnect!

      expect(so.decline(session, by: [ToolOfferConnection::TAB, @offer_generation], id: view["offer_id"])).to be_nil
      expect(offers.find(session[:chat_id])).not_to be_nil
      expect(data["second_opinion"]["state"]).to eq("offered")
    end

    it "ends the agreement, sending nothing, when the conversation is no longer what the user was shown" do
      session = new_session
      _, data, view = offered(session)
      turn, = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      data["text"] = "The answer is 43."

      expect(ask(session, turn)[:error]).to include("changed after it was offered")
      data["text"] = "The answer is 42."
      expect(ask(session, turn)[:error]).to include("No second opinion was accepted")
      expect(sent).to be_empty
      expect(offers.answered_state(session[:chat_id], turn)).to eq(:used)
      expect(data["second_opinion"]["state"]).to eq("accepted")
    end

    it "keeps a reply's agreement as accepted when a Load takes the offer away after it" do
      session = new_session
      _, data, view = offered(session)
      user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      so.decline(session)
      expect(data["second_opinion"]["state"]).to eq("accepted")
    end

    it "asks whether the connection is the tab's under the store's lock, in the step that changes the store" do
      session = new_session
      held = []
      inner = Monadic::Consent::Connections.live
      lock = offers::STORE.instance_variable_get(:@lock)
      Monadic::Consent::Connections.live = lambda do |*given, &run|
        held << lock.owned?
        inner.call(*given, &run)
      end
      _, _, view = offered(session)
      user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      so.decline(session, by: [ToolOfferConnection::TAB, 1])

      expect(held.size).to be >= 3
      expect(held).to all(be true)
    end

    it "offers nothing while the page of the chat is not connected" do
      session = new_session
      request_id, = user_turn(session, "What is the answer?")
      result = context_class.with(context_class.new(chat_id: session[:chat_id], request_id: request_id,
                                                    tab: ToolOfferConnection::TAB, generation: 7)) do
        tools.offer_second_opinion(session: session)
      end

      expect(result).to include(offered: false, error: MonadicSharedTools::SecondOpinion::NO_PAGE)
      expect(offers.find(session[:chat_id])).to be_nil
    end

    it "is taken away when its chip could not be written to its connection" do
      session = new_session
      _, data, view = offered(session)
      seen = []
      expect(so.deliver(session[:chat_id], view, session[:messages]) { |tab, generation| seen << [tab, generation] }).to be true
      expect(seen).to eq([[ToolOfferConnection::TAB, 1]])
      expect(so.deliver(session[:chat_id], view, session[:messages]) { false }).to be false
      expect(offers.find(session[:chat_id])).to be_nil
      expect(data["second_opinion"]["state"]).to eq("declined")
    end
  end

  describe "the offer" do
    it "has an unguessable id, tied to the chat and to the reply's mid" do
      session = new_session
      _, data, view = offered(session)
      expect(view).to include("type" => "second_opinion_offer", "mid" => data["mid"], "provider" => "Claude",
                              "model" => "spec-claude")
      expect(view["offer_id"]).to match(/\Aso_\h{32}\z/)
      expect(data["second_opinion"]).to eq("provider" => "Claude", "model" => "spec-claude", "state" => "offered")
      expect(data["second_opinion"]).not_to have_key("offer_id")

      other = new_session
      _, _, other_view = offered(other)
      expect(other_view["offer_id"]).not_to eq(view["offer_id"])
    end

    it "is refused for an id it was not given, of the same form" do
      session = new_session
      offered(session)
      _, accepted = user_turn(session, "Ask Claude.", offer_id: "so_#{SecureRandom.hex(16)}")
      expect(accepted).to be_nil
    end

    it "is refused for the id of another chat's offer" do
      session = new_session
      other = new_session
      _, _, other_view = offered(other)
      offered(session)
      _, accepted = user_turn(session, "Ask Claude.", offer_id: other_view["offer_id"])
      expect(accepted).to be_nil
    end

    it "shows the summary the builder of the request gives" do
      session = new_session
      _, data, view = offered(session, focus: "the units")
      built = payload.build(session[:messages], mid: data["mid"], focus: "the units")
      expect(view["sends"]).to eq(built.summary)
      expect(view["focus"]).to eq("the units")
    end
  end

  describe "the acceptance" do
    it "is the first user message after the reply, with the offer's id, in a later turn" do
      session = new_session
      _, data, view = offered(session)
      request_id, accepted = user_turn(session, "Ask Claude for a second opinion.", offer_id: view["offer_id"])
      expect(accepted).not_to be_nil
      expect(accepted.accepted_request_id).to eq(request_id)
      expect(data["second_opinion"]["state"]).to eq("accepted")
    end

    it "is refused once another message came after the reply" do
      session = new_session
      _, _, view = offered(session)
      session[:messages] << message("user", "A sample message.")
      _, accepted = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      expect(accepted).to be_nil
    end

    it "is refused for a second user message: the first declines the offer" do
      session = new_session
      _, data, view = offered(session)
      user_turn(session, "Thanks, never mind.")
      expect(data["second_opinion"]["state"]).to eq("declined")
      _, accepted = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      expect(accepted).to be_nil
    end

    it "is refused in the turn the offer was made in" do
      session = new_session
      request_id, = user_turn(session, "What is the answer?")
      in_turn(session, request_id) { tools.offer_second_opinion(session: session) }
      data = message("assistant", "42")
      offer = offers.bind(chat_id: session[:chat_id], request_id: request_id, mid: data["mid"],
                          messages: session[:messages] + [data])
      session[:messages] << data
      decision = offers.receive(chat_id: session[:chat_id], offer_id: offer.id, request_id: request_id,
                                user_mid: "u1", messages: session[:messages],
                                connection: Monadic::Consent::Connections.of(ToolOfferConnection::TAB, 1))
      expect(decision.accepted).to be_nil
    end

    it "is refused for an offer whose reply was not kept" do
      session = new_session
      request_id, = user_turn(session, "What is the answer?")
      offer = in_turn(session, request_id) do
        tools.offer_second_opinion(session: session)
        offers.find(session[:chat_id])
      end
      session[:messages] << message("assistant", "42")
      _, accepted = user_turn(session, "Ask Claude.", offer_id: offer.id)
      expect(accepted).to be_nil
    end

    it "is refused once the offer was used, or replaced by a newer one" do
      session = new_session
      _, _, view = offered(session)
      request_id, = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      expect(ask(session, request_id)).to include(provider: "Claude")
      reply(session, request_id, "Claude agrees.")
      _, accepted = user_turn(session, "Ask again.", offer_id: view["offer_id"])
      expect(accepted).to be_nil

      _, _, first = offered(session)
      user_turn(session, "Something else.")
      _, _, second = offered(session)
      _, accepted = user_turn(session, "Ask Claude.", offer_id: first["offer_id"])
      expect(accepted).to be_nil
      expect(second["offer_id"]).not_to eq(first["offer_id"])
    end

    it "is refused after a Reset or a Load, which decline the offer" do
      session = new_session
      _, data, view = offered(session)
      so.decline(session)
      expect(data["second_opinion"]["state"]).to eq("declined")
      _, accepted = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      expect(accepted).to be_nil
    end

    it "is refused when what it sends changed after the user was shown it" do
      session = new_session
      _, data, view = offered(session)
      data["text"] = "The answer is 43."
      _, accepted = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      expect(accepted).to be_nil
    end

    it "is refused, with the offer dropped, when the chat hid a word after the offer" do
      session = new_session
      _, _, view = offered(session)
      taint.taint!(session)
      _, accepted = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      expect(accepted).to be_nil
      expect(offers.find(session[:chat_id])).to be_nil
    end

    it "is read only where the user's message is taken" do
      lib = File.expand_path("../../../lib", __dir__)
      sources = Dir.glob("#{lib}/**/*.rb").to_h { |file| [file.delete_prefix("#{lib}/"), File.read(file)] }
      expect(sources.select { |_, text| text.match?(/["']second_opinion_accept["']/) }.keys)
        .to contain_exactly("monadic/utils/websocket/streaming_handler.rb")
      expect(sources.select { |_, text| text.match?(/SecondOpinion\.receive\(/) }.keys)
        .to contain_exactly("monadic/utils/websocket/streaming_handler.rb")
      expect(sources.select { |_, text| text.match?(/(?<!Tool)Offers\.receive\(/) }.keys).to contain_exactly("monadic/second_opinion.rb")
      expect(sources.fetch("monadic/mcp/conduit.rb")).not_to include("Offers")
    end

    it "keeps the field as the page sent it through the reading of the message" do
      parsed = BooleanParser.parse_hash({ "second_opinion_accept" => "so_#{'a' * 32}", "message" => "Ask." })
      expect(parsed["second_opinion_accept"]).to eq("so_#{'a' * 32}")
    end

    it "is not taken from a file: a kept state has no id" do
      cleaned = so.clean_state({ "provider" => "Claude", "model" => "m", "state" => "offered", "offer_id" => "so_x" })
      expect(cleaned).to eq("provider" => "Claude", "model" => "m", "state" => "offered")
    end

    it "goes into the history with its answer, cleaned, and comes back with the chat" do
      opinion = { "provider" => "Claude", "model" => "m", "validity" => "sound", "text" => "It holds.", "raw" => { "x" => 1 } }
      kept = { "mid" => "r1", "role" => "assistant", "text" => "42.",
               "second_opinion" => { "provider" => "Claude", "model" => "m", "focus" => "the sum", "state" => "accepted",
                                     "offer_id" => "so_x" },
               "second_opinion_result" => opinion }
      asked = { "role" => "user", "text" => "Hi", "second_opinion" => kept["second_opinion"], "second_opinion_result" => opinion }
      history = Monadic::History::Serializer.payload({ messages: [asked, kept], parameters: { "app_name" => "X" } })

      expect(history["messages"].last["second_opinion"])
        .to eq("provider" => "Claude", "model" => "m", "focus" => "the sum", "state" => "accepted")
      expect(history["messages"].last["second_opinion_result"])
        .to eq("provider" => "Claude", "model" => "m", "validity" => "sound", "text" => "It holds.")
      expect(history["messages"].first.keys).not_to include("second_opinion", "second_opinion_result")

      session = { parameters: {}, messages: [] }
      host = Class.new { include WebSocketHelper }.new
      host.send(:put_history_chat, session, Monadic::Workspace::Ids.generate(:chat), JSON.parse(JSON.generate(history)))
      expect(session[:messages].last).to include("second_opinion" => history["messages"].last["second_opinion"],
                                                 "second_opinion_result" => history["messages"].last["second_opinion_result"])
    end

    it "keeps nothing in the history of a state or an answer that is not one" do
      kept = { "mid" => "r1", "role" => "assistant", "text" => "42.", "second_opinion" => { "state" => "sent" },
               "second_opinion_result" => { "text" => 42 } }
      history = Monadic::History::Serializer.payload({ messages: [{ "role" => "user", "text" => "Hi" }, kept],
                                                       parameters: { "app_name" => "X" } })

      expect(history["messages"].last.keys).not_to include("second_opinion", "second_opinion_result")
    end
  end

  describe "the tools offered" do
    it "offer_second_opinion without an acceptance, ask_second_opinion only in the accepted turn, once" do
      session = new_session
      request_id, = user_turn(session, "What is the answer?")
      expect(closed(session, request_id)).to include("ask_second_opinion")
      expect(closed(session, request_id)).not_to include("offer_second_opinion")
      in_turn(session, request_id) { tools.offer_second_opinion(session: session) }
      _, view = reply(session, request_id)

      accepted_turn, = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      expect(closed(session, accepted_turn)).to include("offer_second_opinion")
      expect(closed(session, accepted_turn)).not_to include("ask_second_opinion")
      expect(closed(session)).to include("ask_second_opinion")

      ask(session, accepted_turn)
      expect(closed(session, accepted_turn)).to include("offer_second_opinion", "ask_second_opinion")
      expect(ask(session, accepted_turn)).to include(:error)
      expect(sent.size).to eq(1)
    end

    it "refuses ask_second_opinion at dispatch without an acceptance, even when a request listed it" do
      session = new_session
      request_id, = user_turn(session, "What is the answer?")
      in_turn(session, request_id) do
        guard.record!(session, app, [function("ask_second_opinion"), function("offer_second_opinion")])
        expect(guard.refusal(session, app, "ask_second_opinion")).to start_with("❌ Unknown tool: ask_second_opinion.")
        expect(guard.refusal(session, app, "offer_second_opinion")).to be_nil
      end
      expect(ask(session, request_id)).to include(:error)
      expect(sent).to be_empty
    end

    it "closes both where the desk leaves them out, the setting is off, or no other provider has a key" do
      session = new_session("SoTranslate")
      expect(closed(session)).to include("offer_second_opinion", "ask_second_opinion")
      stub_const("CONFIG", config.merge(Monadic::SecondOpinion::Setting::KEY => "false"))
      expect(closed(new_session)).to include("offer_second_opinion", "ask_second_opinion")
      stub_const("CONFIG", { "OPENAI_API_KEY" => "k" })
      expect(closed(new_session)).to include("offer_second_opinion", "ask_second_opinion")
    end

    it "closes both in a chat that hides words, and in one with a word table" do
      tainted = new_session
      taint.taint!(tainted)
      expect(closed(tainted)).to include("offer_second_opinion", "ask_second_opinion")
      marked = new_session
      words.start!(marked)
      expect(closed(marked)).to include("offer_second_opinion", "ask_second_opinion")
    end

    it "reads the setting as off only for false" do
      { "false" => false, " FALSE " => false, "true" => true, "" => true, nil => true }.each do |value, on|
        stub_const("CONFIG", { Monadic::SecondOpinion::Setting::KEY => value })
        expect(Monadic::SecondOpinion::Setting.on?).to be(on)
      end
    end

    it "has the desk setting on by default" do
      expect(Monadic::Workbench::Desk::DEFAULTS).to include(second_opinion: true)
      expect(Monadic::Workbench::Desk.closed_tool_names(Monadic::Workbench::Desk::DEFAULTS.merge(second_opinion: false)))
        .to contain_exactly("offer_second_opinion", "ask_second_opinion")
    end

    it "is never among a live conversation's tools" do
      expect(WebSocketHelper::STS_TOOLS.keys).not_to include("offer_second_opinion", "ask_second_opinion")
    end
  end

  describe "the providers" do
    let(:targets) { Monadic::SecondOpinion::Targets }

    it "never include the chat's own provider, by any of its names" do
      expect(targets.for_app(app)).to eq(%w[anthropic gemini])
      expect(targets.for_app("SoChatClaude")).to eq(%w[openai gemini])
      session = new_session("SoChatClaude")
      request_id, = user_turn(session, "What is the answer?")
      %w[claude Claude anthropic ANTHROPIC].each do |name|
        result = in_turn(session, request_id) { tools.offer_second_opinion(provider: name, session: session) }
        expect(result).to include(offered: false, providers: %w[OpenAI Gemini])
      end
    end

    it "are those offered and with a key, never Ollama, in a fixed order; the first is the default" do
      stub_const("CONFIG", config.merge("XAI_API_KEY" => "k", "DEEPSEEK_API_KEY" => "k", "MISTRAL_API_KEY" => "k",
                                        "COHERE_API_KEY" => "k", "META_API_KEY" => "k", "OLLAMA_DEFAULT_MODEL" => "llama"))
      allow(Monadic::Utils::ModelSpec).to receive(:provider_offered?).and_call_original
      allow(Monadic::Utils::ModelSpec).to receive(:provider_offered?).with("mistral").and_return(false)
      allow(Monadic::Utils::ModelSpec).to receive(:provider_offered?).with("cohere").and_return(false)
      expect(targets.for_app("SoChatClaude")).to eq(%w[openai gemini xai deepseek meta])
      expect(targets.key_of("ollama")).to be_nil
      session = new_session
      _, _, view = offered(session)
      expect(view["provider"]).to eq("Claude")
    end

    it "use the provider's default model, fixed when the offer is made" do
      session = new_session
      _, _, view = offered(session, provider: "gemini")
      expect(view).to include("provider" => "Gemini", "model" => "spec-gemini")
    end

    it "are none for an app whose provider is not known" do
      expect(targets.for_app("NoSuchApp")).to eq([])
    end
  end

  describe "what is sent" do
    # A chat with one of each kind of thing that is not sent, each with its
    # own marker.
    def marked_chat(session)
      list = session[:messages]
      list << message("system", "MARK_SYSTEM_PROMPT")
      list << message("user", "MARK_SEVENTH_EARLIER")
      list << message("user", "MARK_INACTIVE", active: false)
      list << message("user", "MARK_OTHER_APP", "OtherApp")
      list << message("tool", "MARK_TOOL_RESULT")
      list << message("assistant", "MARK_SEARCH", type: "search")
      list << message("user", "earlier 1")
      list << message("assistant", "earlier 2", thinking: "MARK_THINKING",
                                                library_readings: [{ "text" => "MARK_LIBRARY" }],
                                                workbench_looks: [{ "note" => "MARK_LOOK" }])
      list << message("user", "earlier 3", workbench_selection: { "text" => "MARK_SELECTION" })
      list << message("assistant", "earlier 4")
      list << message("user", "earlier 5")
      list << message("assistant", "earlier 6")
    end

    it "is the reply, its question, six earlier text messages and the focus, built from the chat" do
      session = new_session
      marked_chat(session)
      _, _, view = offered(session, focus: "the arithmetic", question: "What is 6 times 7?")
      request_id, = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      ask(session, request_id)

      expect(sent.size).to eq(1)
      parameters = sent.first[:parameters]
      expect(parameters.keys).to contain_exactly("messages", "model", "max_tokens", "reasoning_effort")
      expect(parameters["messages"].size).to eq(1)
      expect(parameters["messages"].first["role"]).to eq("user")
      text = parameters["messages"].first["content"]
      expect(text).to include("What is 6 times 7?", "The answer is 42.", "the arithmetic")
      (1..6).each { |n| expect(text).to include("earlier #{n}") }
      %w[MARK_SYSTEM_PROMPT MARK_SEVENTH_EARLIER MARK_INACTIVE MARK_OTHER_APP MARK_TOOL_RESULT MARK_SEARCH
         MARK_THINKING MARK_LIBRARY MARK_LOOK MARK_SELECTION Ask].each do |marker|
        expect(text).not_to include(marker), marker
      end
    end

    it "takes no message of another kind into the earlier messages, however close to the question" do
      reply_message = message("assistant", "42")
      list = [message("system", "MARK_SYSTEM_PROMPT"), message("user", "e1"), message("tool", "MARK_TOOL_RESULT"),
              message("assistant", "MARK_SEARCH", type: "search"), message("user", "MARK_INACTIVE", active: false),
              message("user", "MARK_OTHER_APP", "OtherApp"), message("assistant", "e2"), message("user", "q"), reply_message]
      built = payload.build(list, mid: reply_message["mid"])
      expect(built.earlier).to eq([{ "role" => "user", "text" => "e1" }, { "role" => "assistant", "text" => "e2" }])
      expect([built.query, built.response]).to eq(%w[q 42])
    end

    it "keeps within the limit, dropping the earliest messages first, then cutting the texts" do
      list = [message("user", "a" * 7_000), message("assistant", "b" * 5_000), message("user", "c" * 5_000),
              message("assistant", "d" * 2_000), message("user", "q" * 1_000)]
      reply_message = message("assistant", "r" * 1_000)
      built = payload.build(list + [reply_message], mid: reply_message["mid"])
      expect(built.earlier.map { |m| m["text"][0] }).to eq(%w[b c d])
      expect(built.summary).to eq("earlier" => 3, "characters" => 14_000, "cut" => false)

      long = message("assistant", "r" * 30_000)
      built = payload.build([message("user", "q" * 30_000), long], mid: long["mid"], focus: "f" * 400)
      expect(built.earlier).to be_empty
      expect(built.focus.length).to eq(payload::FOCUS_CHARS)
      expect(built.query.length + built.response.length + built.focus.length).to be <= payload::CHARS
      expect(built.query).to end_with(payload::CUT)
      expect(built.response).to end_with(payload::CUT)
      expect(built.summary["cut"]).to be(true)
    end

    it "is not offered for an exchange with images or attached files" do
      session = new_session
      request_id = ids.generate(:request)
      session[:messages] << message("user", "Look at this.", request_id: request_id, images: [{ "title" => "a.png" }])
      result = in_turn(session, request_id) { tools.offer_second_opinion(session: session) }
      expect(result).to include(offered: false)
      expect(offers.find(session[:chat_id])).to be_nil

      session = new_session
      request_id, = user_turn(session, "Draw a cat.")
      in_turn(session, request_id) { tools.offer_second_opinion(session: session) }
      data = message("assistant", "Here it is.", artifacts: [{ "path" => "cat.png" }])
      view = so.reply_kept(session, chat_id: session[:chat_id], request_id: request_id, reply: data, messages: session[:messages])
      expect(view).to be_nil
      expect(data).not_to have_key("second_opinion")
    end

    it "is nothing when the chat's session cannot be read" do
      result = evaluator.opinion(provider: "anthropic", model: "m", query: "q", response: "r", session: nil)
      expect(result[:validity]).to eq("error")
      expect(sent).to be_empty
    end

    it "is not the host app's settings: the request is the target's alone" do
      session = new_session
      _, _, view = offered(session)
      request_id, = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      ask(session, request_id)
      expect(sent.first[:parameters]).not_to have_key("temperature")
      expect(sent.first[:model]).to eq("spec-claude")
    end
  end

  describe "the answer" do
    it "comes back with the provider and model, and the reply of the turn keeps it unedited" do
      session = new_session
      _, _, view = offered(session)
      request_id, = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      result = ask(session, request_id)
      expect(result).to include(provider: "Claude", model: "spec-claude", validity: "7/10")
      expect(result[:comments]).to include("The answer misses a caveat.", "Evaluator model: spec-claude (provider: anthropic)")

      data, = reply(session, request_id, "Claude found a caveat.")
      expect(data["second_opinion_result"]).to eq("provider" => "Claude", "model" => "spec-claude", "validity" => "7/10",
                                                  "text" => result[:comments])
    end

    it "is an error when the evaluator does not answer in time" do
      stub_const("MonadicSharedTools::SecondOpinion::TIMEOUT", 0.1)
      allow(helper).to receive(:send_query) { sleep 2 }
      session = new_session
      _, _, view = offered(session)
      request_id, = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      expect(ask(session, request_id)[:error]).to include("did not answer")
    end

    it "is refused when the chat hid a word after the acceptance" do
      session = new_session
      _, _, view = offered(session)
      request_id, = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      taint.taint!(session)
      expect(ask(session, request_id)).to include(:error)
      expect(sent).to be_empty
    end

    it "is logged with the provider, the model and the outcome only" do
      lines = []
      allow(Monadic::Utils::ExtraLogger).to receive(:log) { |message = nil, &block| lines << (block ? block.call : message).to_s }
      session = new_session
      _, _, view = offered(session, focus: "SECRET_FOCUS", question: "SECRET_QUESTION")
      request_id, = user_turn(session, "Ask Claude.", offer_id: view["offer_id"])
      ask(session, request_id)

      # Threads other examples left may log too: every line of the second
      # opinion has the one form, and this run gave one.
      mine = lines.grep(/\[SecondOpinion\] provider=/)
      expect(mine).to all(match(/\A\[SecondOpinion\] provider=\S+ model=\S+ outcome=\w+\z/))
      expect(mine.grep(/model=spec-claude /)).to eq(["[SecondOpinion] provider=anthropic model=spec-claude outcome=done"])
      expect(lines.join("\n")).not_to include("SECRET_FOCUS", "SECRET_QUESTION", "The answer is 42", "caveat")
    end
  end

  describe 'the provider the tool can be given' do
    it 'names every provider that can be asked' do
      group = MonadicSharedTools::Registry::TOOL_GROUPS[:second_opinion]
      offer = group[:tools].find { |tool| tool[:name] == 'offer_second_opinion' }
      text = offer[:parameters].find { |parameter| parameter[:name] == :provider }[:description]

      expect(described_targets.keys).to eq(Monadic::SecondOpinion::Targets::ORDER)
      expect(described_targets.values).to all(satisfy { |label| text.include?(label) })
    end

    def described_targets
      Monadic::SecondOpinion::Targets::LABELS
    end
  end
end

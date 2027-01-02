# frozen_string_literal: true

require "spec_helper"
require "monadic/utils/websocket"

# A chat put back in a session: the app it goes on in, what of it is kept,
# and what one that is only shown takes.
RSpec.describe Monadic::ChatOrigin do
  let(:range) { Monadic::Workspace::TurnRange }

  def app(provider, prompt)
    double(settings: { provider: provider, "provider" => provider, "group" => provider, "initial_prompt" => prompt,
                       "models" => ["m-#{provider}"], "model" => "m-#{provider}", "allow_own_instructions" => true })
  end

  def offer(names)
    stub_const("APPS", names.to_h { |name, provider| [name, app(provider, "prompt of #{name}")] })
  end

  def said(name, role = "user", text = "by #{name}", **more)
    { "mid" => SecureRandom.hex(4), "role" => role, "text" => text, "app_name" => name }.compact.merge(more.transform_keys(&:to_s))
  end

  def session_of(messages, origin: nil, **params)
    { parameters: params.transform_keys(&:to_s), messages: messages, chat_id: Monadic::Workspace::Ids.generate(:chat) }
      .merge(origin ? { origin: origin } : {})
  end

  # Saved as the history saves it, and opened from there.
  def reopened(session, from: :history)
    kept = JSON.parse(JSON.generate(Monadic::History::Serializer.payload(session)))
    session_of(kept["messages"], origin: kept["origin"]).merge(parameters: kept["parameters"]).tap { |s| opened(s, from: from) }
  end

  def opened(session, from: :history)
    settled = described_class.settle!(session, from: from)
    described_class.opened!(session) if from == :history && settled != :own
  end

  before do
    allow(MonadicDSL::BuiltInApps).to receive(:include?) { |name| name.start_with?("Chat") }
    offer("ChatOpenAI" => "openai", "ChatClaude" => "anthropic", "ChatOllama" => "ollama")
  end

  describe "the chat of an app that is gone" do
    let(:messages) do
      [said("GoneOpenAI", "system", "the former prompt", tokens: 3, original_text: "longer"), said("GoneOpenAI"),
       said(nil, "assistant", "no name"), said("GoneOpenAI", "system", "a later one")]
    end
    let(:session) { session_of(messages, app_name: "GoneOpenAI", model: "gone-model", initial_prompt: "the former prompt") }

    before { opened(session) }

    it "goes on in the Chat of the provider, with its settings and prompt, and shows all that was said" do
      expect(described_class.goes_on?(session)).to be(true)
      expect(session[:parameters]).to include("app_name" => "ChatOpenAI", "model" => "m-openai", "initial_prompt" => "prompt of ChatOpenAI")
      expect(range.of(session).map { |m| m["text"] }).to eq(["prompt of ChatOpenAI", "by GoneOpenAI", "no name", "a later one"])
      expect(session[:messages].first.keys).not_to include("tokens", "original_text")
      expect(session[:messages][1]["app_name"]).to eq("GoneOpenAI")
    end

    it "keeps the app it was with, through every opening and every app it went on in" do
      session[:messages] << said("ChatOpenAI")
      again = reopened(session)
      expect(again[:origin]).to include("app" => "GoneOpenAI", "provider" => "openai", "continued" => ["ChatOpenAI"])
      expect(range.of(again).size).to eq(5)
      expect(again[:parameters]["app_name"]).to eq("ChatOpenAI")

      offer("ChatOpenAI" => "ollama", "ChatClaude" => "anthropic")
      shown = reopened(again)
      expect(described_class.goes_on?(shown)).to be(false)
      expect(range.of(shown).size).to eq(5)

      offer("ChatOpenAI" => "openai")
      expect(described_class.goes_on?(reopened(shown))).to be(true)
    end

    it "is taken the same way from a file and by a connection made again" do
      session[:messages] << said("ChatOpenAI")
      %i[file tab].each do |from|
        again = reopened(session, from: from)
        expect([described_class.goes_on?(again), range.of(again).size, again[:messages].count { |m| m["role"] == "system" }]).to eq([true, 5, 2])
      end
    end

    it "gives a second opinion what was said before" do
      session[:messages].push(said("ChatOpenAI"), said("ChatOpenAI", "assistant", "the reply", mid: "last"))
      built = Monadic::SecondOpinion::Payload.build(session[:messages], mid: "last")
      expect(built.earlier.map { |m| m["text"] }).to eq(["by GoneOpenAI", "no name"])
    end

    it "is saved once something of it changes, not by being opened" do
      store = instance_double(Monadic::History::Store, save: 1, clear: nil)
      record = -> { Monadic::History.record(session, store: store) }
      record.call
      expect(store).not_to have_received(:save)
      session[:messages] << said("ChatOpenAI")
      record.call
      expect(store).to have_received(:save).once
    end

    it "is saved with what the user changed, also when it is as before again, and leaves the history with the last of its words" do
      store = instance_double(Monadic::History::Store, save: 1, clear: nil)
      session[:parameters]["model"] = "another"
      Monadic::History.record(session, store: store)
      expect(store).not_to have_received(:save)
      session[:monadic_state] = { "ChatOpenAI" => { "topic" => { data: "new", version: 1, updated_at: "2026-01-01T00:00:00Z" } } }
      expect(described_class.as_opened?(session.dup, Monadic::History::Serializer.payload(session))).to be(false)
      before = session[:messages][1]["text"]
      ["changed", before].each do |text|
        session[:messages][1]["text"] = text
        Monadic::History.record(session, store: store)
      end
      expect(store).to have_received(:save).twice
      session[:messages].reject! { |m| m["role"] != "system" }
      Monadic::History.record(session, store: store)
      expect(store).to have_received(:clear).once
    end
  end

  it "is not saved by being opened when it had no prompt of its own" do
    store = instance_double(Monadic::History::Store, save: 1, clear: nil)
    session = session_of([said("GoneOpenAI")], app_name: "GoneOpenAI")
    opened(session)
    Monadic::History.record(session, store: store)
    expect(session[:messages].map { |m| m["role"] }).to eq(%w[system user])
    expect(store).not_to have_received(:save)
  end

  it "shows the same messages in the same order however often it is opened, whichever apps they name" do
    session = session_of([said("GoneOpenAI", mid: "1"), said("OtherOpenAI", "assistant", mid: "2"), said(nil, mid: "3")], app_name: "GoneOpenAI")
    opened(session)
    seen = [session, reopened(session, from: :tab), reopened(session), reopened(reopened(session), from: :file)]
    expect(seen.map { |s| range.of(s).filter_map { |m| m["mid"] if m["role"] != "system" } }.uniq).to eq([%w[1 2 3]])
  end

  it "is left whole when settling fails, is not saved, and is settled by the next try" do
    store = instance_double(Monadic::History::Store, save: 1, clear: nil)
    session = session_of([said("GoneOpenAI", "system", "the former prompt"), said("GoneOpenAI")], app_name: "GoneOpenAI", model: "gone-model")
    before = Marshal.load(Marshal.dump(session))
    allow(Monadic::Utils::AppNames).to receive(:prompt_of).and_raise("a fault")
    expect { opened(session) }.to raise_error("a fault")
    expect(session.slice(:parameters, :messages)).to eq(before.slice(:parameters, :messages))
    Monadic::History.record(session, store: store)
    expect([described_class.goes_on?(session), session.key?(:origin)]).to eq([false, false])
    expect(store).not_to have_received(:save)

    allow(Monadic::Utils::AppNames).to receive(:prompt_of).and_call_original
    expect(described_class.settle!(session, from: :tab)).to eq(:moved)
    expect(range.of(session).map { |m| m["text"] }).to eq(["prompt of ChatOpenAI", "by GoneOpenAI"])
  end

  it "settles the chat of a file taken in, by the provider the file names" do
    host = Class.new { include WebSocketHelper }.new
    %i[stop_speech_for_new_chat keep_imported_sent_images sync_session_state! send_chat_to_page send_word_table send_to_client]
      .each { |name| allow(host).to receive(name) }
    taken = lambda do |provider|
      session = session_of([said("ChatOpenAI")], app_name: "ChatOpenAI")
      file = { messages: [said("ChatOpenAI")], parameters: { "app_name" => "ChatOpenAI" }, origin: { "app" => "ChatOpenAI", "provider" => provider } }
      host.send(:handle_ws_import_apply, nil, { "token" => "t" }, session, file)
      [described_class.goes_on?(session), session[:parameters]["app_name"]]
    end
    expect(taken.call("openai")).to eq([true, "ChatOpenAI"])
    expect(taken.call("ollama")).to eq([true, "ChatOllama"])
    expect(taken.call("xai").first).to be(false)
  end

  it "takes what the settings of a file say where its record does not, and only shows one whose settings are of another app" do
    file = lambda do |origin, **params|
      session = session_of([said("ChatOpenAI")], origin: nil, app_name: "ChatOpenAI", **params)
      session[:origin] = described_class.of_file(origin, session[:parameters], session[:messages])
      [described_class.settle!(session, from: :file), session[:parameters]["app_name"]]
    end
    expect(file.call({ "app" => "ChatOpenAI" }, provider: "ollama")).to eq([:moved, "ChatOllama"])
    expect(file.call({ "app" => "ChatOpenAI" }, group: "Ollama").first).to eq(:shown)
    expect(file.call({ "app" => "ChatOpenAI", "provider" => "" }, provider: "ollama")).to eq([:moved, "ChatOllama"])
    expect(file.call({ "app" => "ChatOpenAI", "group" => "study" }, group: "Ollama").first).to eq(:shown)
    expect(file.call({ "app" => "ChatOpenAI" })).to eq([:own, "ChatOpenAI"])
    offer("ChatOpenAI" => "openai", "MathTutorOpenAI" => "openai")
    expect(file.call({ "app" => "GoneOpenAI", "provider" => "openai", "continued" => ["MathTutorOpenAI"] }).first).to eq(:shown)
  end

  it "keeps a chat with its own app as it is, whatever its group is called" do
    offer("MyLocal" => "ollama", "ChatOpenAI" => "openai")
    session = session_of([said("MyLocal")], app_name: "MyLocal", model: "mine", group: "For study")
    expect(described_class.settle!(session, from: :history)).to eq(:own)
    expect(described_class.goes_on?(session)).to be(true)
    expect(session[:parameters]).to include("app_name" => "MyLocal", "model" => "mine")
    expect(session[:origin]).to include("inferred" => true)
  end

  it "keeps the provider of the app with a chat that began here, and not as inferred when the tab is back" do
    session = session_of([said("ChatOllama")], app_name: "ChatOllama")
    expect(described_class.kept(session)).to eq("app" => "ChatOllama", "group" => "ollama", "provider" => "ollama")
    described_class.settle!(session, from: :tab)
    expect(session[:origin]).to eq("app" => "ChatOllama", "group" => "ollama", "provider" => "ollama")
  end

  it "gives no chat kept as a local one to a search from outside, also when its app's name is of another provider now" do
    payload = { "parameters" => { "app_name" => "ChatOpenAI" }, "messages" => [said("ChatOpenAI")] }
    expect(Monadic::History::Recall.local_chat?(payload)).to be(false)
    expect(Monadic::History::Recall.local_chat?(payload.merge("origin" => { "app" => "ChatOpenAI", "provider" => "ollama" }))).to be(true)
  end

  it "gives a search from outside no chat that was with an app of the user's, or that names one not there" do
    chat = ->(name, **more) { { "parameters" => { "app_name" => name }, "messages" => [said(name)] }.merge(more.transform_keys(&:to_s)) }
    local = ->(payload) { Monadic::History::Recall.local_chat?(payload) }
    expect(local.(chat.("ChatOpenAI", origin: { "app" => "Mine", "provider" => "openai", "continued" => ["ChatOpenAI"] }))).to be(true)
    expect(%w[ChatOpenAI ChatClaude].map { |name| local.(chat.(name)) }).to all(be(false))
    expect(%w[Wikipedia SecondOpinionClaude SecondOpinionOllama].map { |name| local.(chat.(name)) }).to all(be(true))
    words = ->(name) { { "role" => "user", "text" => "words", "app_name" => name }.compact }
    expect(local.({ "messages" => [words.(nil)] })).to be(true)
    expect(local.({ "messages" => [words.("ChatOpenAI"), words.("")] })).to be(true)
    expect(local.({ "parameters" => { "app_name" => "ChatOpenAI" }, "messages" => [words.("ChatOpenAI"), words.(nil)] })).to be(false)
  end

  describe "a chat that is only shown" do
    let(:host) { Class.new { include WebSocketHelper }.new }
    let(:sent) { [] }
    let(:session) { session_of([said("Gone"), said("ChatClaude", "assistant")], app_name: "Gone") }
    let(:known) do
      source = File.read(File.expand_path("../../lib/monadic/utils/websocket.rb", __dir__))
      source.scan(/^\s+when ((?:"[A-Z_]+"(?:, )?)+)/).flatten.flat_map { |names| names.scan(/[A-Z_]+/) }.uniq
    end

    before { allow(host).to receive(:send_to_client) { |_, message| sent << message } }

    def refused?(message, **more)
      host.send(:refused_while_shown?, nil, session, { "message" => message }.merge(more.transform_keys(&:to_s)))
    end

    it "shows everything, under the names it was said in" do
      described_class.settle!(session, from: :history)
      expect(range.of(session).map { |m| m["app_name"] }).to eq(%w[Gone ChatClaude])
      expect(host.chat_settings(session)).to include("shown_only" => true)
    end

    it "takes only what reads the chat or leaves it" do
      described_class.settle!(session, from: :file)
      taken, refused = known.partition { |message| !refused?(message) }
      expect(refused).to match_array(%w[TTS PLAY_TTS EDIT DELETE DELETE_PLAN DELETE_APPLY COMMON_GROUND AI_USER_QUERY UPDATE_PARAMS
                                        SYSTEM_PROMPT SAMPLE AUDIO AUDIO_CHUNK AUDIO_COMMIT STS_START STS_INITIATE BROWSER_PRESS_LIVE
                                        CODE_RUN_LIVE UPDATE_LANGUAGE WORDS_FIND WORDS_CHANGE])
      expect(taken).to include("LOAD", "RESET", "HISTORY_RESUME", "IMPORT_APPLY", "PRIVACY_EXPORT")
      expect([refused?("Hello"), refused?(nil), refused?("A_LATER_ONE"), refused?("WORKBENCH_LATER")]).to all(be(true))
      expect(sent.last).to eq("type" => "error", "content" => "chat_only_shown", "not_accepted" => true)
    end

    it "is what a chat nobody settled is, and one whose settling failed" do
      expect(refused?("Hello")).to be(true)
      described_class.settle!(session_of([said("ChatOpenAI")], app_name: "ChatOpenAI"), from: :tab)
      session[Monadic::ChatOrigin::VERDICT] = true
      allow(described_class).to receive(:goes_on_in).and_raise("a fault")
      host.send(:settle_tab_chat, session)
      expect(refused?("Hello")).to be(true)
    end

    it "ends with a new chat" do
      described_class.settle!(session, from: :history)
      session[:messages].clear
      Monadic::Workspace::Chats.begin_new!(session)
      session[:messages] << said("ChatOpenAI")
      expect([refused?("Hello"), session.key?(:origin)]).to eq([false, false])
    end
  end
end

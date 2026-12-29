# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require_relative "../../lib/monadic/utils/websocket"
require_relative "../../lib/monadic/workspace"
require_relative "../../lib/monadic/own_instructions"
require_relative "../../lib/monadic/utils/system_prompt_injector"
require_relative "../../lib/monadic/utils/privacy/language_detector"
require_relative "../support/tool_offer_connection"

# The user's own instructions of a chat, from the message that brings them
# to the prompt its answer is asked with.
RSpec.describe "A message sent with own instructions" do
  around do |example|
    Dir.mktmpdir("own-instructions-send") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      example.run
    end
  end

  let(:own) { Monadic::OwnInstructions }
  let(:key) { own::KEY }
  let(:injector) { Monadic::Utils::SystemPromptInjector }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:queue) { Queue.new }
  let(:taking) { true }
  let(:session) { { parameters: { "app_name" => "FakeApp" }, messages: [], chat_id: chat } }
  let(:text) { "Answer in two sentences." }
  let(:errors) { [] }

  include ToolOfferConnection

  before do
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    Thread.current[:websocket_session_id] = ToolOfferConnection::TAB
    session[:_ws_generation] = @offer_generation
  end

  after do
    Thread.current[:websocket_session_id] = nil
    Monadic::Utils::Privacy::Taint::LOCK.synchronize { Monadic::Utils::Privacy::Taint::CHATS.delete(chat) }
  end

  # An app whose request records the instructions its message was settled
  # with and the prompt made of "BASE" for it.
  def fake_app(seen)
    allowed = taking
    Object.new.tap do |app|
      app.define_singleton_method(:api_request) do |_role, sess, &block|
        seen << [Monadic::TurnSettings.current(sess[:parameters]).own_instructions,
                 Monadic::Utils::SystemPromptInjector.augment(base_prompt: "BASE", session: sess)]
        block.call({ "type" => "fragment", "content" => "ok" })
        [{ "choices" => [{ "message" => { "content" => "ok" }, "finish_reason" => "stop" }] }]
      end
      app.define_singleton_method(:settings) do
        { "provider" => "openai", "initial_prompt" => "The app's prompt.", "allow_own_instructions" => allowed }
      end
    end
  end

  def send_message(obj, seen = [])
    stub_const("APPS", { "FakeApp" => fake_app(seen) })
    allow(host).to receive(:send_or_broadcast)
    allow(host).to receive(:initialize_token_counting).and_return(nil)
    allow(host).to receive(:sts_session_capable?).and_return(false)
    allow(host).to receive(:send_error) { |content, _tab, extra| errors << [content, extra] }
    thread = host.send(:handle_ws_streaming, nil, obj.merge("app_name" => "FakeApp"), session, queue)
    raise "the answer did not finish" if thread && wait_for_answer_made(thread).nil?

    seen
  end

  def sent(message)
    session[:messages].find { |m| m["role"] == "user" && m["text"] == message }
  end

  # The language is named in the prompt of every message, whatever the
  # connection has of the chat: a chat opened from the history or a file, or
  # gone on with after a lost connection, begins without a word of it.
  it "names the language the message is sent with, else the chat's, and never one left by another chat" do
    auto = /respond in the same language/i
    [[{ "conversation_language" => "ja" }, nil, nil, /MUST respond in Japanese/],
     [{ "conversation_language" => "ja" }, "fr", "en", /MUST respond in Japanese/],
     [{ "conversation_language" => "auto" }, "ja", "en", auto],
     [{}, "ja", "en", /MUST respond in Japanese/],
     [{}, nil, "en", auto],
     [{ "conversation_language" => "none such" }, nil, nil, auto]].each do |message, kept, left, expected|
      session[:parameters]["conversation_language"] = kept
      session[:runtime_settings] = left && { language: left }
      seen = []
      send_message({ "message" => "Hello." }.merge(message), seen)
      expect(seen[0][1]).to match(expected), [message, kept, left].inspect
      expect(seen[0][1].scan(/MUST respond in|LANGUAGE MATCHING/).size).to eq(1)
    end
  end

  it "keeps the chat's language when one that is not known is named" do
    session[:parameters]["conversation_language"] = "ja"
    allow(host).to receive(:send_or_broadcast)
    send_message({ "message" => "One.", "conversation_language" => "xx" })
    host.send(:handle_ws_update_language, nil, { "new_language" => "xx" }, session)
    host.send(:handle_ws_update_params, nil, { "params" => { "conversation_language" => "xx" } }, session)
    seen = []
    send_message({ "message" => "Two." }, seen)
    expect(seen[0][1]).to include("MUST respond in Japanese")
  end

  it "goes on with a language changed between two messages" do
    allow(host).to receive(:send_or_broadcast)
    host.send(:handle_ws_update_language, nil, { "new_language" => "ja" }, session)
    seen = []
    send_message({ "message" => "Hello." }, seen)
    expect(seen[0][1]).to include("MUST respond in Japanese")
  end

  it "answers the message with them, after the app's prompt and before what the server adds" do
    seen = send_message({ "message" => "One", key => text })
    settled, prompt = seen.first
    expect(settled).to eq(text).and be_frozen
    expect(prompt).to start_with("BASE#{injector::DEFAULT_SEPARATOR}#{own::HEADING}\n\n#{text}")
    expect(prompt.scan(text).size).to eq(1)
    expect(sent("One")[key]).to eq(text)
    expect(session[:parameters][key]).to eq(text)
  end

  it "keeps them for a message that names none, and takes them away for one that names an empty text" do
    send_message({ "message" => "One", key => text })
    seen = send_message({ "message" => "Two" })
    expect(seen.first.first).to eq(text)
    expect(sent("Two")[key]).to eq(text)

    seen = send_message({ "message" => "Three", key => "  " })
    expect(seen.first.first).to be_nil
    expect(seen.first.last).to start_with("BASE")
    expect(seen.first.last).not_to include(own::HEADING)
    expect(seen.first.last).not_to include(text)
    expect(sent("Three")).not_to have_key(key)
    expect(session[:parameters]).not_to have_key(key)

    seen = send_message({ "message" => "Four" })
    expect(seen.first.first).to be_nil
  end

  it "takes the ones a message names in place of the chat's" do
    send_message({ "message" => "One", key => text })
    seen = send_message({ "message" => "Two", key => "Use plain words." })
    expect(seen.first.first).to eq("Use plain words.")
    expect(seen.first.last).not_to include(text)
    expect(sent("One")[key]).to eq(text)
    expect(sent("Two")[key]).to eq("Use plain words.")
  end

  context "in an app that does not take them" do
    let(:taking) { false }

    it "answers without them, and keeps none of what the page sent" do
      session[:parameters][key] = "Left from before."
      seen = send_message({ "message" => "One", key => text })
      expect(seen.first.first).to be_nil
      expect(seen.first.last).not_to include(own::HEADING)
      expect(sent("One")).not_to have_key(key)
      expect(session[:parameters]).not_to have_key(key)
    end

    it "takes the prompt the page sends with a message, as before" do
      send_message({ "message" => "One", "initial_prompt" => "The page's prompt." })
      expect(session[:parameters]["initial_prompt"]).to eq("The page's prompt.")
    end
  end

  it "does not take the app's prompt from a message of the page" do
    session[:parameters]["initial_prompt"] = "The app's prompt."
    send_message({ "message" => "One", "initial_prompt" => "The page's prompt." })
    expect(session[:parameters]["initial_prompt"]).to eq("The app's prompt.")
  end

  it "does not accept a message whose instructions are over the limit or not a text" do
    ["x" * (own::LIMIT + 1), ["a list"], 5, nil].each do |value|
      seen = send_message({ "message" => "One", key => value })
      expect(seen).to be_empty
    end
    expect(errors).to eq([[own::REFUSED, { "not_accepted" => true }]] * 4)
    expect(session[:messages]).to be_empty
    expect(session[:parameters]).to eq("app_name" => "FakeApp")
  end

  it "keeps what the chat had when the message is refused for another reason" do
    send_message({ "message" => "One", key => text })
    allow(host).to receive(:sts_session_capable?).and_return(true)
    seen = []
    stub_const("APPS", { "FakeApp" => fake_app(seen) })
    host.send(:handle_ws_streaming, nil, { "message" => "Two", key => "", "app_name" => "FakeApp" }, session, queue)
    expect(seen).to be_empty
    expect(session[:parameters][key]).to eq(text)
  end

  describe "a message for another app than the chat's" do
    def other_app(allowed)
      Object.new.tap do |app|
        app.define_singleton_method(:api_request) do |_role, sess, &block|
          SEEN_ELSEWHERE << Monadic::TurnSettings.current(sess[:parameters]).own_instructions
          block.call({ "type" => "fragment", "content" => "ok" })
          [{ "choices" => [{ "message" => { "content" => "ok" }, "finish_reason" => "stop" }] }]
        end
        app.define_singleton_method(:settings) do
          { "provider" => "openai", "initial_prompt" => "Another prompt.", "allow_own_instructions" => allowed }
        end
      end
    end

    def send_to_other(obj, allowed:)
      stub_const("SEEN_ELSEWHERE", [])
      stub_const("APPS", { "FakeApp" => fake_app([]), "OtherApp" => other_app(allowed) })
      thread = host.send(:handle_ws_streaming, nil, obj.merge("app_name" => "OtherApp"), session, queue)
      raise "the answer did not finish" if thread && wait_for_answer_made(thread).nil?

      SEEN_ELSEWHERE.dup
    end

    before { send_message({ "message" => "One", key => text }) }

    it "is not answered with the chat's instructions, in an app that takes them" do
      expect(send_to_other({ "message" => "Two" }, allowed: true)).to eq([nil])
      expect(session[:parameters]).not_to have_key(key)
    end

    it "is answered with none in an app that does not take them, whatever it names" do
      expect(send_to_other({ "message" => "Two", key => ["a list"] }, allowed: false)).to eq([nil])
      expect(errors).to be_empty
      expect(sent("Two")).not_to have_key(key)
    end
  end

  describe "the first message of a chat" do
    it "begins the chat with the app's prompt when nothing did" do
      send_message({ "message" => "One", key => text })
      expect(session[:messages].first).to include("role" => "system", "text" => "The app's prompt.")
      expect(session[:messages].first).not_to have_key(key)
      expect(session[:messages].count { |m| m["role"] == "system" }).to eq(1)
      expect(session[:parameters]["initial_prompt"]).to eq("The app's prompt.")
    end

    it "gives a first system message without a text the app's prompt" do
      session[:messages] << { "role" => "system", "text" => " ", "active" => true }
      send_message({ "message" => "One" })
      expect(session[:messages].map { |m| [m["role"], m["text"]] }.first(2))
        .to eq([["system", "The app's prompt."], %w[user One]])
    end

    it "leaves a first system message with a text, and what the user wrote, as they are" do
      session[:messages] << { "role" => "system", "text" => "Kept with the chat.", "active" => true }
      send_message({ "message" => "One" })
      expect(session[:messages].first["text"]).to eq("Kept with the chat.")

      session[:messages].replace([{ "role" => "user", "text" => "Earlier.", "active" => true }])
      send_message({ "message" => "Two" })
      expect(session[:messages].map { |m| [m["role"], m["text"]] }.first(2))
        .to eq([["system", "The app's prompt."], %w[user Earlier.]])
    end

    context "in an app that does not take them" do
      let(:taking) { false }

      it "adds no prompt" do
        send_message({ "message" => "One" })
        expect(session[:messages].map { |m| m["role"] }).not_to include("system")
      end
    end
  end

  it "takes a text of exactly the limit" do
    seen = send_message({ "message" => "One", key => "é" * own::LIMIT })
    expect(seen.first.first.length).to eq(own::LIMIT)
  end

  it "is not in the prompt of a request that is not the message's answer" do
    send_message({ "message" => "One", key => text })
    other = { parameters: session[:parameters].dup }
    expect(injector.augment(base_prompt: "BASE", session: other)).not_to include(text)
    expect(injector.augment(base_prompt: "BASE", session: other)).not_to include(own::HEADING)
    expect(Monadic::TurnSettings.of(session[:parameters]).own_instructions).to be_nil
  end

  it "is not put into the text added to a user message" do
    seen = []
    stub_const("APPS", { "FakeApp" => fake_app(seen) })
    allow(Monadic::TurnSettings).to receive(:current).and_return(Monadic::TurnSettings.of({}).with(own_instructions: text))
    expect(injector.augment(base_prompt: "Hello", session: session, context: :user)).not_to include(text)
    expect(injector.augment(base_prompt: "BASE", session: session)).to include(text)
  end

  it "is sent with each word the chat hides as its placeholder, and kept as written" do
    word = "Zorvath#{SecureRandom.hex(4)}"
    Monadic::Utils::Privacy::Words.start!(session).confirm_all!([[word, "PERSON"]])
    seen = send_message({ "message" => "One", key => "Call me #{word}." })
    settled, prompt = seen.first
    expect(settled).to eq("Call me #{word}.")
    expect(prompt).not_to include(word)
    expect(prompt).to include("#{own::HEADING}\n\nCall me ")
    expect(sent("One")[key]).to eq("Call me #{word}.")
  end

  it "stops the request when a hidden word cannot be replaced" do
    allow(Monadic::TurnSettings).to receive(:current).and_return(Monadic::TurnSettings.of({}).with(own_instructions: text))
    allow(injector).to receive(:text_as_sent).and_raise(Monadic::Utils::Privacy::Outbound::Refused, "refused")
    expect { injector.augment(base_prompt: "BASE", session: session) }
      .to raise_error(Monadic::Utils::Privacy::Outbound::Refused)
  end

  describe "the settings the page sends between messages" do
    before do
      stub_const("APPS", { "FakeApp" => fake_app([]),
                           "PlainApp" => Struct.new(:settings).new({ "initial_prompt" => "Plain." }) })
      %i[send_or_broadcast sync_session_state! teardown_sts_session].each { |m| allow(host).to receive(m) }
      allow(Monadic::Utils::ContainerDependencies).to receive(:ensure_services_async)
    end

    def update(params)
      host.send(:handle_ws_update_params, nil, { "params" => params }, session)
    end

    it "do not change the app's prompt or the instructions" do
      session[:parameters].merge!("initial_prompt" => "The app's prompt.", key => text)
      update("app_name" => "FakeApp", "initial_prompt" => "The page's prompt.", key => "Others.", "model" => "m")
      expect(session[:parameters]).to include("initial_prompt" => "The app's prompt.", key => text, "model" => "m")
    end

    it "give a chat of another app that takes instructions the app's prompt, and none of the instructions" do
      session[:parameters].replace("app_name" => "PlainApp", "initial_prompt" => "Plain.")
      update("app_name" => "FakeApp", "initial_prompt" => "The page's prompt.", key => text)
      expect(session[:parameters]).to include("app_name" => "FakeApp", "initial_prompt" => "The app's prompt.")
      expect(session[:parameters]).not_to have_key(key)
    end

    it "set the prompt of an app that takes no instructions, as before" do
      session[:parameters].replace("app_name" => "PlainApp", "initial_prompt" => "Plain.")
      update("app_name" => "PlainApp", "initial_prompt" => "The page's prompt.")
      expect(session[:parameters]["initial_prompt"]).to eq("The page's prompt.")
    end
  end

  describe "the prompt a chat begins with" do
    before do
      stub_const("APPS", { "FakeApp" => fake_app([]) })
      allow(host).to receive(:send_error) { |content, _tab, extra| errors << [content, extra] }
      allow(host).to receive(:sync_session_state!)
    end

    def begin_chat(obj)
      host.send(:handle_ws_system_prompt, nil, obj, session)
    end

    it "is the app's, whatever the page sent, with the instructions the page sent" do
      begin_chat("content" => "The page's prompt.", key => text)
      expect(session[:messages]).to match([a_hash_including("role" => "system", "text" => "The app's prompt.", key => text)])
      expect(session[:parameters]).to include("initial_prompt" => "The app's prompt.", key => text)
    end

    it "is the app's when only the page's message names the app" do
      session[:parameters].clear
      begin_chat("content" => "The page's prompt.", "app_name" => "FakeApp", key => text)
      expect(session[:messages]).to match([a_hash_including("role" => "system", "text" => "The app's prompt.", key => text)])
      expect(session[:parameters]).to include("app_name" => "FakeApp", key => text)
    end

    it "is put before the messages of a chat that lacks it, without instructions of its own" do
      session[:messages] << { "role" => "user", "text" => "Earlier.", "active" => true }
      begin_chat("content" => "The page's prompt.", key => text)
      expect(session[:messages].map { |m| [m["role"], m["text"]] })
        .to eq([["system", "The app's prompt."], %w[user Earlier.]])
      expect(session[:messages].first).not_to have_key(key)
      expect(session[:parameters]).not_to have_key(key)
    end

    it "is put once" do
      begin_chat("content" => "x")
      begin_chat("content" => "y", key => text)
      expect(session[:messages].size).to eq(1)
      expect(session[:parameters]).not_to have_key(key)
    end

    it "is not put with instructions that cannot be taken" do
      begin_chat("content" => "x", key => "x" * (own::LIMIT + 1))
      expect(session[:messages]).to be_empty
      expect(errors).to eq([[own::REFUSED, { "not_accepted" => true }]])
    end

    context "in an app that does not take them" do
      let(:taking) { false }

      it "is the page's, as before, without instructions" do
        begin_chat("content" => "The page's prompt.", key => text)
        begin_chat("content" => "Again.")
        expect(session[:messages].map { |m| m["text"] }).to eq(["The page's prompt.", "Again."])
        expect([session[:parameters], *session[:messages]]).to all(satisfy { |holder| !holder.key?(key) })
      end
    end
  end
end

# frozen_string_literal: true

require "spec_helper"
require "monadic/chat_app"
require "monadic/utils/websocket"

RSpec.describe Monadic::ChatApp do
  let(:app) { "ChatOpenAI" }
  let(:other) { "ChatClaude" }
  let(:said) { [{ "role" => "user", "text" => "hello", "app_name" => app }] }
  let(:session) { { parameters: { "app_name" => app, "model" => "m" }, messages: said } }

  before { stub_const("APPS", { app => double(settings: {}), other => double(settings: {}) }) }

  def change(incoming) = described_class.change(session, incoming)

  it "takes settings that name the chat's app, or none, as the chat's" do
    [{ "app_name" => app }, { "app_name" => "" }, { "app_name" => nil }, { "model" => "n" }, nil].each do |incoming|
      expect(change(incoming)).to eq(:same)
    end
  end

  it "refuses another app once something was said, by either side" do
    expect(change("app_name" => other)).to eq(:refused)
    said.first["role"] = "assistant"
    expect(change("app_name" => other)).to eq(:refused)
  end

  it "begins a new chat with another app while nothing was said" do
    session[:messages] = [{ "role" => "system", "text" => "a prompt" }]
    expect(change("app_name" => other)).to eq(:new_chat)
    session[:parameters] = {}
    expect(change("app_name" => other)).to eq(:same)
  end

  it "counts a reply being written, as the one a chat begins with" do
    session[:messages] = []
    session[Monadic::Workspace::Chats::SESSION_KEY] = "c_greeting"
    handle, = WebSocketHelper::Replies.open(request_id: "r_greeting", chat_id: "c_greeting", tab: "t", generation: 1)
    expect(change("app_name" => other)).to eq(:refused)
    WebSocketHelper::Replies.forget(handle)
    expect(change("app_name" => other)).to eq(:new_chat)
  end

  it "takes a live model of the app's provider alone" do
    allow(Monadic::SecondOpinion::Targets).to receive(:own).with(app).and_return("openai")
    expect(%w[openai openai_live gemini meta_live xai].map { |live| described_class.live_provider?(session, live) }).to eq([true, true, false, false, false])
  end

  it "asks the messages when the settings do not name the app" do
    session[:parameters] = {}
    expect(change("app_name" => other)).to eq(:refused)
    expect(change("app_name" => app)).to eq(:same)
  end

  it "lets the chat of an app that is gone go on in the one the page opened it in" do
    stub_const("APPS", { other => double })
    expect(change("app_name" => other)).to eq(:same)
  end

  describe "in the connection" do
    let(:sent) { [] }
    let(:host) { Class.new { include WebSocketHelper }.new }
    let(:connection) { double("connection") }

    before do
      allow(host).to receive(:send_to_client) { |to, message| sent << [to, message] }
      allow(host).to receive(:send_or_broadcast) { |message, _id| sent << [:tab, JSON.parse(message)] }
      allow(host).to receive(:prepare_apps_data).and_return({ app => {} })
      allow(host).to receive(:sleep)
      allow(host).to receive(:sync_session_state!)
      allow(host).to receive(:send_common_ground)
      allow(Monadic::TurnState::Notes).to receive(:refresh)
      allow(Monadic::Utils::ContainerDependencies).to receive(:ensure_services_async)
    end

    it "keeps the chat, takes nothing of the settings, and shows the page what the session holds" do
      before = Marshal.load(Marshal.dump(session))
      host.send(:handle_ws_update_params, connection, { "params" => { "app_name" => other, "model" => "n" } }, session)

      expect(session).to eq(before)
      expect(sent.map(&:first)).to all(be(connection))
      expect(sent.map { |_to, message| message["type"] }).to eq(%w[apps parameters past_messages])
      expect(sent[1].last).to include("content" => include("app_name" => app, "model" => "m"), "from_import" => true)
      expect(sent[2].last["content"].map { |message| message["text"] }).to eq(["hello"])
      expect(Monadic::Utils::ContainerDependencies).not_to have_received(:ensure_services_async)
    end

    it "takes no system prompt and no language from a page that shows another app" do
      allow(host).to receive(:send_chat_to_page)
      before = Marshal.load(Marshal.dump(session))
      host.send(:handle_ws_system_prompt, connection, { "content" => "other", "app_name" => other, "conversation_language" => "ja" }, session)
      expect(session).to eq(before)
      expect(host).to have_received(:send_chat_to_page).with(connection, session, again: true).once
    end

    it "suggests nothing for another app than the chat's" do
      said << { "role" => "assistant", "text" => "hi", "app_name" => app }
      expect(host).not_to receive(:process_ai_user)
      result = host.send(:handle_ws_ai_user_query, connection,
                         { "contents" => { "request_id" => "q1", "params" => { "app_name" => other, "ai_user_provider" => "openai" } } }, session, nil)
      expect(result).to be_nil
      expect(sent.first).to eq([connection, { "type" => "ai_user_error", "content" => "chat_of_another_app", "request_id" => "q1" }])
      expect(sent.last.last).to include("type" => "past_messages", "from_import" => true, "again" => true)
    end

    it "suggests nothing without a provider to ask" do
      said << { "role" => "assistant", "text" => "hi", "app_name" => app }
      expect(host).not_to receive(:process_ai_user)
      host.send(:handle_ws_ai_user_query, connection, { "contents" => { "request_id" => "q1", "params" => { "app_name" => app, "ai_user_provider" => "" } } }, session, nil)
      expect(sent.first.last).to eq("type" => "ai_user_error", "content" => "ai_user_requires_provider", "request_id" => "q1")
    end

    it "gives a message without an app the chat's" do
      session[:parameters] = {}
      [{}, { "app_name" => nil }, { "app_name" => "" }, { "app_name" => app }].each do |given|
        expect(described_class.message(session, given.merge("message" => "hi"))).to eq("message" => "hi", "app_name" => app)
      end
    end

    it "names the app of a chat shown again without settings, as after a reconnection" do
      session[:parameters] = {}
      described_class.name!(session)
      expect(session[:parameters]).to eq("app_name" => app)
      described_class.name!(empty = { messages: [], parameters: {} })
      expect(empty[:parameters]).to eq({})
    end

    it "shows the chat of settings without an app as that of its messages, and takes the next update" do
      session[:parameters] = {}
      host.send(:handle_ws_update_params, connection, { "params" => { "app_name" => other } }, session)
      expect(sent.map(&:first)).to all(be(connection))
      expect(sent[2].last["again"]).to eq("chat_of_another_app")
      expect(sent[1].last["content"]).to include("app_name" => app)
      expect(sent[2].last["content"].size).to eq(1)
      host.send(:handle_ws_update_params, connection, { "params" => { "app_name" => app, "model" => "n" } }, session)
      expect(session[:parameters]).to include("app_name" => app, "model" => "n")
    end

    it "takes neither an app without a name nor a provider from the page" do
      stub_const("APPS", { app => double(settings: { "group" => "OpenAI" }) })
      host.send(:handle_ws_update_params, connection, { "params" => { "app_name" => "" } }, session)
      expect(session[:parameters]["app_name"]).to eq(app)
      [{ "app_name" => nil }, { "app_name" => app, "group" => "Anthropic", "provider" => "x", "provider_gone" => false }].each do |given|
        host.send(:handle_ws_update_params, connection, { "params" => given }, session)
      end
      expect(session[:parameters]).to eq("app_name" => app, "model" => "m", "group" => "OpenAI")
    end

    it "keeps the messages of an app that is gone when the chat goes on in another" do
      stub_const("APPS", { other => double(settings: {}) })
      said.unshift({ "role" => "user", "text" => "elsewhere", "app_name" => "GoneToo" })
      host.send(:handle_ws_update_params, connection, { "params" => { "app_name" => other } }, session)
      said << { "role" => "user", "text" => "more", "app_name" => other }
      kept = Monadic::History::Serializer.payload(session.merge(chat_id: "c_1"))["messages"]
      [session[:messages], kept].each do |messages|
        expect(Monadic::Workspace::TurnRange.visible(messages, other).map { |m| m["text"] }).to eq(%w[hello more])
      end
      erased = Monadic::Workspace::ErasedText.of(said[1])
      expect(Monadic::Workspace::TurnRange.visible([Monadic::Workspace::ErasedText.clean(erased)], other).size).to eq(1)
      expect(said[1]["app_name"]).to eq(app)
    end
  end

  describe "the chat of an app that is gone, by provider" do
    it "goes on only in an app of the provider its name tells" do
      apps = { "ChatOllama" => "ollama", "ChatOpenAI" => "openai", "ChatClaude" => "anthropic", "ChatGemini" => "gemini", "ChatGrok" => "xai",
               "ChatMistral" => "mistral", "ChatMeta" => "meta", "ChatCohere" => "cohere", "ChatDeepSeek" => "deepseek" }
      stub_const("APPS", apps.transform_values { |provider| double(settings: { "provider" => provider }) })
      { "TutorOllama" => "ChatOllama", "TutorOpenAI" => "ChatOpenAI", "TutorClaude" => "ChatClaude", "TutorGemini" => "ChatGemini", "TutorGoogle" => "ChatGemini",
        "TutorGrok" => "ChatGrok", "TutorMistral" => "ChatMistral", "TutorMistralAI" => "ChatMistral", "TutorMeta" => "ChatMeta", "TutorCohere" => "ChatCohere",
        "TutorDeepSeek" => "ChatDeepSeek" }.each do |gone, own|
        held = { parameters: { "app_name" => gone }, messages: [{ "role" => "user", "text" => "hello", "app_name" => gone }] }
        allowed = apps.keys.select { |name| described_class.change(held, "app_name" => name) == :same }
        expect([gone, allowed]).to eq([gone, [own]])
      end
      held = { parameters: { "app_name" => "MyTutor" }, messages: [{ "role" => "user", "text" => "hello", "app_name" => "MyTutor" }] }
      expect(described_class.change(held, "app_name" => "ChatOpenAI")).to eq(:same)
    end
  end
end

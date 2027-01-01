# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../../lib/monadic/utils/websocket"
require_relative "../../../../lib/monadic/workspace"

# A turn that is still running when the user Resets (or switches apps)
# belongs to the chat it started in. What it produces afterwards must not be
# delivered into the new chat or recorded in it. The real streaming handler;
# only the provider call is played by a fake app.
RSpec.describe "Streaming across a chat change" do
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:broadcasts) { [] }
  let(:queue) { Queue.new }
  let(:old_chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { parameters: {}, messages: [], chat_id: old_chat } }

  def fake_app(&during)
    Object.new.tap do |app|
      app.define_singleton_method(:api_request) do |_role, _session, &block|
        block.call({ "type" => "fragment", "content" => "BEFORE" })
        during&.call
        block.call({ "type" => "fragment", "content" => "AFTER" })
        [{ "choices" => [{ "message" => { "content" => "FINAL" }, "finish_reason" => "stop" }] }]
      end
      app.define_singleton_method(:settings) { {} }
    end
  end

  def run_turn(app)
    stub_const("APPS", { "FakeApp" => app })
    allow(host).to receive(:send_or_broadcast) { |msg, *_| broadcasts << msg }
    allow(host).to receive(:initialize_token_counting).and_return(nil)
    allow(host).to receive(:sts_session_capable?).and_return(false)
    thread = host.send(:handle_ws_streaming, nil, { "message" => "describe the video", "app_name" => "FakeApp" }, session, queue)
    wait_for_answer_made(thread)
  end

  it "drops what arrives after a Reset, records nothing, and still ends the turn on the page" do
    run_turn(fake_app { session[:chat_id] = Monadic::Workspace::Ids.generate(:chat) })

    sent = broadcasts.join("\n")
    expect(sent).to include("BEFORE")
    expect(sent).not_to include("AFTER")
    expect(queue).to be_empty
    last_two = broadcasts.last(2).map { |m| JSON.parse(m).values_at("type", "outcome") }
    expect(last_two).to eq([["streaming_complete", nil], ["reply_state", "no_reply"]])
  end

  it "delivers a turn whose chat did not change" do
    run_turn(fake_app)
    sent = broadcasts.join("\n")
    expect(sent).to include("BEFORE", "AFTER")
    expect(queue.size).to eq(1)
  end

  def finish_turn
    allow(host).to receive(:detect_language).and_return("en")
    host.send(:handle_ws_html, nil, { "type" => "HTML" }, session, nil, queue)
  end

  it "takes the messages of an app that is gone into the chat that goes on" do
    session[:parameters]["app_name"] = "Gone"
    session[:messages] << { "role" => "user", "text" => "before", "app_name" => "Gone" }
    run_turn(fake_app)
    expect(Monadic::Workspace::TurnRange.visible(session[:messages], "FakeApp").map { |m| m["text"] }).to include("before")
  end

  it "leaves the chat of an app that is gone as it was when the message is not accepted" do
    session[:parameters]["app_name"] = "Gone"
    session[:messages] << { "role" => "user", "text" => "before", "app_name" => "Gone" }
    session[:runtime_settings] = { language: "ja" }
    before = Marshal.load(Marshal.dump(session))
    stub_const("APPS", { "FakeApp" => fake_app })
    allow(host).to receive(:send_or_broadcast)
    allow(Monadic::Utils::ModelSpec).to receive(:supports_speech_to_speech?) { |model| model == "voice-only" }
    message = { "message" => "hi", "app_name" => "FakeApp", "model" => "voice-only", "conversation_language" => "en" }
    expect(host.send(:handle_ws_streaming, nil, message, session, queue)).to be_nil
    expect(session).to eq(before)
  end

  it "drops a reply that was queued before a Reset instead of saving it in the new chat" do
    run_turn(fake_app)
    expect(queue.size).to eq(1)
    # What Reset does to the session: a new chat and no messages.
    session[:chat_id] = Monadic::Workspace::Ids.generate(:chat)
    session[:messages] = []
    broadcasts.clear
    finish_turn

    expect(session[:messages]).to be_empty
    expect(broadcasts.join("\n")).not_to include("FINAL")
  end

  it "saves and shows a queued reply when the chat did not change" do
    run_turn(fake_app)
    broadcasts.clear
    finish_turn

    expect(session[:messages].select { |m| m["role"] == "assistant" }.map { |m| m["text"] }).to eq(["FINAL"])
    expect(broadcasts.join("\n")).to include("FINAL")
    expect(session[:messages].last).not_to have_key("_chat_id")
  end
end

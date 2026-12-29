# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../../lib/monadic/utils/websocket"
require_relative "../../../../lib/monadic/shared_tools/common_ground"

# What a chat agreed on, through whole turns and the buttons of its page.
# The provider is played by a fake app that calls the tool.
RSpec.describe "What a chat agreed on, on its page" do
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:sent) { [] }
  let(:queue) { Queue.new }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { parameters: { "app_name" => "FakeApp" }, messages: [], chat_id: chat, _ws_generation: 1 } }
  let(:prompts) { [] }

  before do
    allow(host).to receive(:send_or_broadcast) { |json, *_| sent << JSON.parse(json) }
    allow(host).to receive(:send_to_client) { |_, data| sent << data }
    allow(host).to receive(:initialize_token_counting).and_return(nil)
    allow(host).to receive(:sts_session_capable?).and_return(false)
    allow(host).to receive(:detect_language).and_return("en")
    allow(host).to receive(:sync_session_state!)
    allow(Monadic::History).to receive(:enabled?).and_return(false)
    WebSocketHelper::Replies.reset!
    Thread.current[:rack_session] = session
    Thread.current[:websocket_session_id] = "tab"
    WebSocketHelper.register_live_session("tab", session, 1)
  end

  after do
    WebSocketHelper.unregister_live_session("tab", 1)
    Thread.current[:rack_session] = Thread.current[:websocket_session_id] = nil
    Monadic::CommonGround::Reply.clear!
  end

  # A turn whose reply calls the tool with changes, then runs others.
  def turn(text, changes: [], others: [], kept: true, stopped: false, language: nil)
    seen = prompts
    written = Queue.new
    app = Object.new
    app.define_singleton_method(:settings) { { "common_ground" => kept } }
    app.define_singleton_method(:api_request) do |_role, rack, &block|
      request = Monadic::Workspace::RequestContext.current
      # As each provider's helper records the message it sends.
      rack[:messages].last["mid"] = SecureRandom.hex(4)
      seen << Monadic::Utils::SystemPromptInjector.with_own_instructions("Base.", rack, "\n")
      caller = Struct.new(:request_id, :voice, :session).new(request.request_id, nil, rack)
      Class.new { include MonadicSharedTools::CommonGround::Tools }.new.update_common_ground(changes: changes, workbench: caller) unless changes.empty?
      others.each { |name| Monadic::CommonGround::Reply.after_tool(name, request.request_id) }
      if stopped
        block.call({ "type" => "fragment", "content" => "Ye" })
        written << true
        sleep
      end
      [{ "choices" => [{ "message" => { "content" => "Yes." }, "finish_reason" => "stop" }] }]
    end
    stub_const("APPS", { "FakeApp" => app })
    thread = host.send(:handle_ws_streaming, nil, { "message" => text, "app_name" => "FakeApp", "conversation_language" => language }.compact, session, queue)
    return host.send(:handle_ws_html, nil, { "type" => "HTML" }, session, thread, queue) unless stopped

    written.pop(timeout: 5)
    host.send(:stop_reply_work, thread, keep: true)
  end

  def add(quote) = { "action" => "add", "quote" => quote }
  def view = sent.reverse.find { |frame| frame["type"] == "common_ground" }&.fetch("content")
  def words(list = "entries") = view[list].map { |row| row.values_at("text", "was").compact }

  def press(operation, target, version: view["version"], **state)
    host.handle_common_ground_press(nil, { "op" => operation, "target" => target, "version" => version, "request" => "q" }, **state)
    sent.reverse.find { |frame| frame["type"] == "common_ground_result" }.slice("ok", "reason")
  end

  it "keeps a wish at once, tells the next reply of it, and takes it back" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")])
    expect([words, words("made"), words("proposals")]).to eq [[["From now on, be brief."]], [["From now on, be brief."]], []]
    turn("Explain rain.")
    expect(prompts.map { |prompt| prompt.include?("From now on, be brief.") }).to eq [false, true]
    expect(press("undo", view["made"][0]["cid"])).to eq("ok" => true)
    expect(words).to eq []
    turn("And snow.")
    expect(prompts.last).to eq "Base."
  end

  it "asks when the reply read something, and keeps the wish only when the user says so" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")], others: ["fetch_text_from_file"])
    expect([words, words("made"), words("proposals")]).to eq [[], [], [["From now on, be brief."]]]
    old = view["proposals"][0]["cid"]
    expect(press("accept", old)).to eq("ok" => true)
    expect([words, words("proposals")]).to eq [[["From now on, be brief."]], []]
    expect(press("decline", old)).to eq("ok" => false, "reason" => "refused")
  end

  it "takes away what the user did not answer, when they go on" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")], others: ["fetch_text_from_file"])
    version = view["version"]
    cid = view["proposals"][0]["cid"]
    turn("Explain rain.")
    expect(view["proposals"]).to eq []
    expect(press("accept", cid, version: version)).to eq("ok" => false, "reason" => "changed")
  end

  it "takes a button only for the list it is on, in this chat, and while no reply runs" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")])
    cid = view["made"][0]["cid"]
    expect(press("undo", cid, version: "0" * 32)).to eq("ok" => false, "reason" => "changed")
    expect(press("undo", "another")).to eq("ok" => false, "reason" => "refused")
    expect(press("put", cid)).to eq("ok" => false, "reason" => "form")
    expect(press("undo", cid, thread: Thread.new { sleep })).to eq("ok" => false, "reason" => "busy")
    WebSocketHelper.register_live_session("tab", session.merge(_ws_generation: 2), 2)
    expect(press("undo", cid)).to eq("ok" => false, "reason" => "refused")
    WebSocketHelper.unregister_live_session("tab", 2)
    expect(words).to eq [["From now on, be brief."]]
  end

  it "says that a wish waits after its message was edited, and what can be done with it" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")])
    said = session[:messages].find { |m| m["role"] == "user" }
    host.handle_edit_message(nil, { "mid" => said["mid"], "content" => "From now on, be polite." })
    expect(view["entries"][0]).to include("text" => "From now on, be polite.", "status" => "edited", "usable" => true)
    expect(press("confirm", view["entries"][0]["id"])).to eq("ok" => true)
    expect(view["entries"][0]).to include("status" => "active")
    expect(press("drop", view["entries"][0]["id"])).to eq("ok" => true)
    expect(words).to eq []
  end

  it "does not show a wish that waits as one that holds, nor take an old list after a second edit" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")])
    said = session[:messages].find { |m| m["role"] == "user" }
    host.handle_edit_message(nil, { "mid" => said["mid"], "content" => "From now on, be polite." })
    expect(words("made")).to eq []
    old = view
    host.handle_edit_message(nil, { "mid" => said["mid"], "content" => "From now on, be polite. " })
    expect(press("confirm", old["entries"][0]["id"], version: old["version"])).to eq("ok" => false, "reason" => "changed")
  end

  it "tells the page of a wish that is not given to the AI when the hidden words cannot be read" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")])
    snapshot = double(revision: 1)
    allow(snapshot).to receive(:raw).and_raise(Monadic::Utils::Privacy::Outbound::Refused, "overlap")
    allow(Monadic::Utils::Privacy::Words).to receive(:table).and_return(double(snapshot: snapshot, revision: 1))
    host.send_common_ground(session, "tab")
    expect(view["entries"][0]).to include("left_out" => true)
    expect(press("undo", view["made"][0]["cid"])).to eq("ok" => true)
    turn("From now on, be brief.", changes: [add("From now on, be brief.")])
    allow(Monadic::Utils::Privacy::Words).to receive(:table).and_raise(Monadic::Utils::Privacy::Outbound::Refused, "unreadable")
    host.send_common_ground(session, "tab")
    expect(view["entries"][0]).to include("left_out" => true)
  end

  it "gives no number to a wish the AI is not given for a word the chat hides" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")])
    allow(host).to receive(:words_hidden_in).and_return(->(_) { raise Monadic::Utils::Privacy::Outbound::Refused, "overlap" })
    turn("Stop that.", changes: [{ "action" => "remove", "quote" => "Stop that.", "target" => 1 }])
    expect(words).to eq [["From now on, be brief."]]
  end

  it "knows a history that could not be written" do
    allow(Monadic::History).to receive(:record).and_raise(IOError)
    expect(host.record_history).to eq :unsaved
  end

  it "does not say that a change holds when another window has taken the chat meanwhile" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")])
    allow(host).to receive(:sync_session_state!).and_return(:taken)
    lists = sent.count { |frame| frame["type"] == "common_ground" }
    expect(press("undo", view["made"][0]["cid"])).to eq("ok" => false, "reason" => "elsewhere")
    expect(sent.count { |frame| frame["type"] == "common_ground" }).to eq lists
  end

  it "says when the change could not be written to the history" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")])
    allow(host).to receive(:sync_session_state!).and_return(:unsaved)
    cid = view["made"][0]["cid"]
    expect(press("undo", cid)).to eq("ok" => true, "reason" => "unsaved")
    expect(words).to eq []
    expect(press("undo", cid)).to eq("ok" => false, "reason" => "refused")
  end

  it "changes nothing for a reply that was stopped with a part of it written" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")], stopped: true)
    expect(session[:messages].last).to include("role" => "assistant", "interrupted" => true)
    expect(session.to_json).not_to include("ground_changes")
  end

  it "does nothing in an app that does not keep it" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")], kept: false)
    expect(session.to_json).not_to include("ground_changes")
    expect(view).to be_nil
    expect(press("undo", "x", version: "v")).to eq("ok" => false, "reason" => "refused")
  end

  it "changes nothing by a button when another tab has the chat" do
    turn("From now on, be brief.", changes: [add("From now on, be brief.")])
    allow(host).to receive(:history_taken_elsewhere?).and_return(true)
    expect(press("undo", view["made"][0]["cid"])).to eq("ok" => false, "reason" => "refused")
    expect(words).to eq([["From now on, be brief."]])
  end
end

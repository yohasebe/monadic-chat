# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "base64"
require_relative "../../../../lib/monadic/utils/websocket"
require_relative "../../../../lib/monadic/workspace"

# Marks on the browser's frozen frame, sent with a message: the picture given
# to the request is the server's frame with the marks drawn on it, and the
# frame held goes with the message or not at all. The real streaming
# handler; the provider call is played by a fake app.
RSpec.describe "Marks on the browser sent with a message" do
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:queue) { Queue.new }
  let(:root) { Dir.mktmpdir }
  let(:chat_id) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) do
    { parameters: { "app_name" => "FakeApp", "model" => "gpt-6.1-terra" }, messages: [], chat_id: chat_id,
      _ws_generation: 1 }
  end
  let(:freeze) { Monadic::WorkScreen::Freeze }
  let(:render) { Monadic::Workbench::BrowserMarks::Render }
  let(:png) { "\x89PNG\r\n\x1A\n".b + [13].pack("N") + "IHDR".b + [8, 8].pack("NN") + "\x08\x02\x00\x00\x00".b }
  let(:jpeg) { "\xFF\xD8".b + "\xFF\xC0".b + [17].pack("n") + "\x08".b + [48, 64].pack("nn") + ("\x00".b * 10) }
  let(:item) { { id: "i_b", kind: "browser", instance: 1, version: "browser:1", status: "open", place: "current" } }
  let(:seen) { [] }

  before do
    freeze.reset!
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(root)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(root)
    allow(Monadic::History).to receive(:enabled?).and_return(false)
    allow(Monadic::Workbench::Board).to receive(:existing).and_call_original
    allow(Monadic::Workbench::Board).to receive(:existing).with(chat_id)
                                                         .and_return(double("board", board_texts_clear?: true, drawing_on: nil,
                                                                                     observe: { items: [item], selected: "i_b" },
                                                                                     begin_reply: nil, mark_counts: nil, undo_marks: 0))
    allow(render).to receive(:call).and_return(png)
    allow(host).to receive(:send_or_broadcast)
    allow(host).to receive(:send_to_client)
    allow(host).to receive(:initialize_token_counting).and_return(nil)
    allow(host).to receive(:sts_session_capable?).and_return(false)
    allow(host).to receive(:detect_language).and_return("en")
    Thread.current[:rack_session] = session
    Thread.current[:websocket_session_id] = "tab-1"
    WebSocketHelper.register_live_session("tab-1", session, 1)
    seen_now = seen
    app = Object.new
    app.define_singleton_method(:api_request) do |_role, _session, &_block|
      seen_now << Monadic::Workspace::RequestContext.current&.pictures
      [{ "choices" => [{ "message" => { "content" => "ANSWER" }, "finish_reason" => "stop" }] }]
    end
    app.define_singleton_method(:settings) { {} }
    stub_const("APPS", { "FakeApp" => app })
  end

  after do
    freeze.reset!
    WebSocketHelper.unregister_live_session("tab-1", 1)
    Thread.current[:rack_session] = nil
    Thread.current[:websocket_session_id] = nil
    Monadic::Workspace::Ledger.clear_unsettled!
    FileUtils.rm_rf(root)
  end

  def hold(tab: "tab-1")
    freeze.hold(freeze::Held.new(tab: tab, generation: 1, chat: chat_id, epoch: Monadic::Workspace::Chats.epoch(chat_id),
                                 instance: 1, stream: 3, n: 12, ask: 7, jpeg: Base64.strict_encode64(jpeg),
                                 url: "https://example.com/a", title: "Example"))
  end

  def marks(extra = {})
    { "browser" => 1, "stream" => 3, "n" => 12, "ask" => 7,
      "marks" => [{ "shape" => "rect", "x" => 0.1, "y" => 0.2, "w" => 0.3, "h" => 0.4, "color" => "orange" }] }.merge(extra)
  end

  def send_message(extra = {})
    thread = host.send(:handle_ws_streaming, nil, { "message" => "What is this?", "app_name" => "FakeApp" }.merge(extra),
                       session, queue)
    wait_for_answer_made(thread)
    host.send(:handle_ws_html, nil, { "type" => "HTML" }, session, thread, queue)
    thread.join(5)
    session[:messages].reverse.find { |m| m["role"] == "user" }
  end

  it "gives the request the server's frame with the marks drawn on it, recorded on the message by reference" do
    hold
    message = send_message("workbench_browser_marks" => marks)
    picture = seen.last.first
    expect(render).to have_received(:call).with(jpeg, [hash_including("shape" => "rect", "x" => 0.1)], width: 64, height: 48)
    expect(picture.bytes).to eq(png)
    expect(picture.kind).to eq("browser")
    expect(message["workbench_pictures"]).to eq([picture.reference])
    expect(session[:parameters]).not_to have_key("workbench_browser_marks")
  end

  it "sends the user's card the marked picture as it went to the provider, never the frame held" do
    hold
    id = send_message("workbench_browser_marks" => marks)["workbench_pictures"].first["id"]
    replies = []
    allow(host).to receive(:send_to_client) { |_c, msg| replies << msg }
    host.send(:handle_ws_workbench_picture, nil, { "picture_id" => id }, session)
    expect(replies.last).to include("type" => "workbench_picture", "picture_id" => id, "found" => true,
                                    "data" => "data:image/png;base64,#{Base64.strict_encode64(png)}")
    expect(seen.last.first.image["data"]).to eq(replies.last["data"])
    expect(replies.last["data"]).not_to include(Base64.strict_encode64(jpeg))
  end

  it "takes no picture the page sends in its place, and the message is sent all the same" do
    hold
    message = send_message("workbench_browser_marks" => marks("image" => Base64.strict_encode64(png)))
    expect(render).not_to have_received(:call)
    expect(seen.last).to be_empty
    expect(message).not_to have_key("workbench_pictures")
    expect(freeze.take("tab-1")).to be_nil
  end

  it "counts the page the browser shows as outside text, for the reply that is under way" do
    outside = Monadic::History::OutsideText
    outside.clear!
    order = []
    allow(host).to(receive(:common_ground_begins).and_wrap_original { |original, *args, **options| order << :begins; original.call(*args, **options) })
    allow(outside).to(receive(:note).and_wrap_original { |original, *args| order << :outside; original.call(*args) })
    hold
    expect(outside.read?(send_message("workbench_browser_marks" => marks)["request_id"])).to be(true)
    expect(order).to eq(%i[begins outside])
    expect(outside.read?(send_message["request_id"])).to be(false)
  end

  it "notes the application the reply may change as it begins" do
    noted = []
    allow(Monadic::WorkScreen::AppVersions).to receive(:begins) { |_, *args| noted << args }
    request_id = send_message["request_id"]
    expect(noted).to eq([[chat_id, request_id]])
  end

  it "lets go of the frame with a message that sends no marks" do
    hold
    send_message
    expect(freeze.take("tab-1")).to be_nil
  end

  it "lets go of the frame for a model known to take no images, with no picture" do
    hold
    send_message("workbench_browser_marks" => marks, "model" => "command-a-03-2025")
    expect(render).not_to have_received(:call)
    expect(freeze.take("tab-1")).to be_nil
  end

  it "takes no picture in an app whose desk leaves the browser out, and lets go of the frame" do
    APPS["FakeApp"].define_singleton_method(:settings) { { "desk" => { "browser" => :off } } }
    hold
    message = send_message("workbench_browser_marks" => marks)
    expect(render).not_to have_received(:call)
    expect(message).not_to have_key("workbench_pictures")
    expect(freeze.take("tab-1")).to be_nil
  end

  it "takes no picture while the browser shows a page on a local or private network" do
    allow(MonadicSharedTools::BrowserGuard).to receive(:local_page?).and_return(true)
    hold
    message = send_message("workbench_browser_marks" => marks)
    expect(render).not_to have_received(:call)
    expect(message).not_to have_key("workbench_pictures")
  end

  it "lets go of every frame of the chat as the reply begins (another tab's too)" do
    other = hold(tab: "tab-2")
    send_message
    expect(freeze.held?(other)).to be(false)
  end
end

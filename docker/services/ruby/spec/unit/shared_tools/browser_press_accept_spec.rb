# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/browser_press"
require_relative "../../../lib/monadic/utils/privacy/language_detector"
require_relative "../../support/tool_offer_connection"

# The user's message sent by the chip on a reply comes over the connection
# with the offer's id (browser_press_accept): the offer is accepted before
# the message's request is built, and the field is never kept with the
# chat's parameters.
RSpec.describe "The message that lets the AI press a button" do
  around do |example|
    Dir.mktmpdir("browser-press-accept") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      example.run
    end
  end

  let(:press) { Monadic::BrowserPress }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:queue) { Queue.new }
  let(:session) { { parameters: { "app_name" => "FakeApp" }, messages: [], chat_id: chat } }
  let(:target) { press::Target.new(text: "Subscribe", kind: "button", occurrence: 1, address: "https://e.com/") }

  include ToolOfferConnection

  before do
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
    press.clear!
    session[:messages] << { "mid" => "u1", "role" => "user", "text" => "Subscribe me.", "app_name" => "FakeApp",
                            "active" => true, "request_id" => "q_first" }
    Thread.current[:websocket_session_id] = ToolOfferConnection::TAB
    session[:_ws_generation] = @offer_generation
    @offer = press.offer(chat_id: chat, request_id: "q_first", target: target, tab: ToolOfferConnection::TAB, generation: @offer_generation)
    reply = { "mid" => "r1", "role" => "assistant", "text" => "Shall I?", "app_name" => "FakeApp", "active" => true }
    press.reply_kept(chat_id: chat, request_id: "q_first", reply: reply)
    session[:messages] << reply
  end

  after do
    press.clear!
    Thread.current[:websocket_session_id] = nil
  end

  def fake_app(seen)
    Object.new.tap do |app|
      app.define_singleton_method(:api_request) do |_role, sess, &block|
        context = Monadic::Workspace::RequestContext.current
        seen << Monadic::BrowserPress.accepted(sess[:chat_id], context.request_id)
        block.call({ "type" => "fragment", "content" => "ok" })
        [{ "choices" => [{ "message" => { "content" => "ok" }, "finish_reason" => "stop" }] }]
      end
      app.define_singleton_method(:settings) { { provider: "openai" } }
    end
  end

  def send_message(obj, seen)
    stub_const("APPS", { "FakeApp" => fake_app(seen) })
    allow(host).to receive(:send_or_broadcast)
    allow(host).to receive(:initialize_token_counting).and_return(nil)
    allow(host).to receive(:sts_session_capable?).and_return(false)
    allow(host).to receive(:send_error)
    thread = host.send(:handle_ws_streaming, nil, obj.merge("app_name" => "FakeApp"), session, queue)
    raise "the answer did not finish" if thread && wait_for_answer_made(thread).nil?

    thread
  end

  it "is accepted before the request is built, and the field is not kept" do
    seen = []
    send_message({ "message" => "Press \"Subscribe\".", "browser_press_accept" => @offer.id }, seen)
    expect(seen.first&.id).to eq(@offer.id)
    expect(session[:parameters]).not_to have_key("browser_press_accept")
    expect(session[:messages].find { |m| m["mid"] == "r1" }["browser_press"]).to eq("text" => "Subscribe", "state" => "accepted")
  end

  it "is not accepted from a message without the field, which takes the offer away" do
    seen = []
    send_message({ "message" => "Press \"Subscribe\"." }, seen)
    expect(seen).to eq([nil])
    expect(press::STORE.find(chat)).to be_nil
    expect(session[:messages].find { |m| m["mid"] == "r1" }["browser_press"]["state"]).to eq("declined")
  end

  it "is not accepted while the chat may not press it" do
    allow(Monadic::WorkScreen).to receive(:available?).and_return(false)
    seen = []
    send_message({ "message" => "Press it.", "browser_press_accept" => @offer.id }, seen)
    expect(seen).to eq([nil])
  end

  it "takes only a string as the field" do
    seen = []
    send_message({ "message" => "Press.", "browser_press_accept" => { "id" => @offer.id } }, seen)
    expect(seen).to eq([nil])
  end
end

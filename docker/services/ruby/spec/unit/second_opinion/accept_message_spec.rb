# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/second_opinion"
require_relative "../../../lib/monadic/utils/privacy/language_detector"
require_relative "../../support/tool_offer_connection"

# The user's message that presses Ask on a reply comes over the connection
# with the offer's id (second_opinion_accept): the offer is accepted before
# the message's request is built, and the field is never kept with the
# chat's parameters.
RSpec.describe "The message that accepts a second opinion" do
  around do |example|
    Dir.mktmpdir("second-opinion-accept") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      example.run
    end
  end

  let(:offers) { Monadic::SecondOpinion::Offers }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:queue) { Queue.new }
  let(:session) { { parameters: { "app_name" => "FakeApp" }, messages: [], chat_id: chat } }
  let(:reply_message) do
    { "mid" => "r1", "role" => "assistant", "text" => "42", "app_name" => "FakeApp", "active" => true }
  end

  include ToolOfferConnection

  before do
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    stub_const("CONFIG", { "ANTHROPIC_API_KEY" => "k", "ANTHROPIC_DEFAULT_MODEL" => "spec-claude" })
    offers.clear!
    session[:messages] << { "mid" => "u1", "role" => "user", "text" => "What is it?", "app_name" => "FakeApp",
                            "active" => true, "request_id" => "q_first" }
    Thread.current[:websocket_session_id] = ToolOfferConnection::TAB
    session[:_ws_generation] = @offer_generation
    @offer = offers.create(chat_id: chat, request_id: "q_first", provider: "anthropic", model: "spec-claude", focus: nil,
                           connection: Monadic::Consent::Connections.of(ToolOfferConnection::TAB, @offer_generation))
    offers.bind(chat_id: chat, request_id: "q_first", mid: "r1", messages: session[:messages] + [reply_message])
    session[:messages] << reply_message.merge("second_opinion" => { "provider" => "Claude", "model" => "spec-claude",
                                                                     "state" => "offered" })
  end

  after do
    offers.clear!
    Thread.current[:websocket_session_id] = nil
  end

  def fake_app(seen)
    Object.new.tap do |app|
      app.define_singleton_method(:api_request) do |_role, sess, &block|
        context = Monadic::Workspace::RequestContext.current
        seen << Monadic::SecondOpinion::Offers.accepted(sess[:chat_id], context.request_id)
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
    send_message({ "message" => "Ask Claude.", "second_opinion_accept" => @offer.id }, seen)
    expect(seen.first&.id).to eq(@offer.id)
    expect(session[:parameters]).not_to have_key("second_opinion_accept")
    expect(session[:messages].find { |m| m["mid"] == "r1" }["second_opinion"]["state"]).to eq("accepted")
  end

  it "is not accepted from a message without the field, which declines the offer" do
    seen = []
    send_message({ "message" => "Ask Claude for a second opinion." }, seen)
    expect(seen).to eq([nil])
    expect(offers.find(chat)).to be_nil
    expect(session[:messages].find { |m| m["mid"] == "r1" }["second_opinion"]["state"]).to eq("declined")
  end

  it "takes only a string as the field" do
    seen = []
    send_message({ "message" => "Ask.", "second_opinion_accept" => { "id" => @offer.id } }, seen)
    expect(seen).to eq([nil])
  end
end

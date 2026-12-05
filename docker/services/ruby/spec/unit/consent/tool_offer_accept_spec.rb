# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require "set"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/consent/tool_offers"
require_relative "../../../lib/monadic/utils/privacy/language_detector"
require_relative "../../support/tool_offer_connection"

# The user's message sent by the button on a reply comes over the connection
# with the offer's id (tool_offer_accept): the offer of a tool that costs is
# accepted before the message's request is built, and the field is never
# kept with the chat's parameters.
RSpec.describe "The message that agrees to a tool's offer" do
  around do |example|
    Dir.mktmpdir("tool-offer-accept") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      example.run
    end
  end

  let(:offers) { Monadic::Consent::ToolOffers }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:queue) { Queue.new }
  let(:session) { { parameters: { "app_name" => "FakeApp" }, messages: [], chat_id: chat } }
  let(:target) { offers::Target.new(kind: "music_critique", subject: "take.mp3", to: "Gemini", match: { "sha256" => "a" * 64 }) }

  include ToolOfferConnection

  before do
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
    offers.clear!
    session[:messages] << { "mid" => "u1", "role" => "user", "text" => "What do you think of my playing?", "app_name" => "FakeApp",
                            "active" => true, "request_id" => "q_first" }
    Thread.current[:websocket_session_id] = ToolOfferConnection::TAB
    session[:_ws_generation] = @offer_generation
    @offer = offers.offer(chat_id: chat, request_id: "q_first", target: target, tab: ToolOfferConnection::TAB,
                          generation: @offer_generation)
    reply = { "mid" => "r1", "role" => "assistant", "text" => "Shall I?", "app_name" => "FakeApp", "active" => true }
    offers.reply_kept(chat_id: chat, request_id: "q_first", reply: reply)
    session[:messages] << reply
  end

  after do
    offers.clear!
    Thread.current[:websocket_session_id] = nil
  end

  def fake_app(seen)
    Object.new.tap do |app|
      app.define_singleton_method(:api_request) do |_role, sess, &block|
        context = Monadic::Workspace::RequestContext.current
        seen << Monadic::Consent::ToolOffers.accepted(sess[:chat_id], context.request_id)
        block.call({ "type" => "fragment", "content" => "ok" })
        [{ "choices" => [{ "message" => { "content" => "ok" }, "finish_reason" => "stop" }] }]
      end
      app.define_singleton_method(:settings) do
        { provider: "openai", tools: [{ "type" => "function", "function" => { "name" => "critique_music" } }] }
      end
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
    send_message({ "message" => "Ask Gemini for a critique of take.mp3.", "tool_offer_accept" => @offer.id }, seen)
    expect(seen.first&.id).to eq(@offer.id)
    expect(session[:parameters]).not_to have_key("tool_offer_accept")
    expect(session[:messages].find { |m| m["mid"] == "r1" }["tool_offer"]).to eq("kind" => "music_critique", "subject" => "take.mp3", "to" => "Gemini", "state" => "accepted")
  end

  it "tells the page of the message's connection what became of the offer, and no other" do
    told = []
    allow(WebSocketHelper).to receive(:send_to_connection) { |tab, generation, json, chat_id:| told << [tab, generation, JSON.parse(json), chat_id] }
    send_message({ "message" => "Ask Gemini for a critique of take.mp3.", "tool_offer_accept" => @offer.id }, [])
    states = told.select { |_tab, _generation, sent, _chat| sent["type"] == "tool_offer_state" }

    expect(states.size).to eq(1)
    tab, generation, sent, in_chat = states.first
    expect([tab, generation, in_chat]).to eq([ToolOfferConnection::TAB, 1, chat])
    expect(sent).to include("mid" => "r1", "state" => "accepted", "kind" => "music_critique", "subject" => "take.mp3")
    expect(sent.to_s).not_to include(@offer.id)
  end

  it "changes nothing for a message of a connection that was replaced" do
    reconnect!
    seen = []
    send_message({ "message" => "Ask Gemini for a critique of take.mp3.", "tool_offer_accept" => @offer.id }, seen)

    expect(seen).to eq([nil])
    expect(offers::STORE.find(chat)).to equal(@offer)
    expect(session[:messages].find { |m| m["mid"] == "r1" }["tool_offer"]["state"]).to eq("offered")
  end

  it "is not accepted in an app that does not have the offer's tool" do
    seen = []
    stub = fake_app(seen)
    stub.define_singleton_method(:settings) { { provider: "openai", tools: [] } }
    allow(self).to receive(:fake_app).and_return(stub)
    send_message({ "message" => "Ask Gemini.", "tool_offer_accept" => @offer.id }, seen)
    expect(seen).to eq([nil])
    expect(session[:messages].find { |m| m["mid"] == "r1" }["tool_offer"]["state"]).to eq("declined")
  end

  it "is not accepted from a message without the field, which takes the offer away" do
    seen = []
    send_message({ "message" => "Ask Gemini for a critique of take.mp3." }, seen)
    expect(seen).to eq([nil])
    expect(offers::STORE.find(chat)).to be_nil
    expect(session[:messages].find { |m| m["mid"] == "r1" }["tool_offer"]["state"]).to eq("declined")
  end

  it "is not accepted while the offer's tool is closed for the chat" do
    allow(Monadic::Utils::ProgressiveToolManager).to receive(:closed_tool_names).and_return(Set["critique_music"])
    seen = []
    send_message({ "message" => "Ask Gemini.", "tool_offer_accept" => @offer.id }, seen)
    expect(seen).to eq([nil])
    expect(session[:messages].find { |m| m["mid"] == "r1" }["tool_offer"]["state"]).to eq("declined")
  end

  it "is taken away by a turn the user did not send" do
    seen = []
    send_message({ "message" => "" }, seen)
    expect(offers::STORE.find(chat)).to be_nil
  end

  it "is read only where the user's message is taken, and used only by the tool it is of" do
    lib = File.expand_path("../../../lib", __dir__)
    sources = Dir.glob("#{lib}/**/*.rb").to_h { |file| [file.delete_prefix("#{lib}/"), File.read(file)] }
    expect(sources.select { |_, text| text.match?(/tool_offer_accept|ToolOffers::FIELD/) }.keys)
      .to contain_exactly("monadic/consent/tool_offers.rb", "monadic/utils/websocket/streaming_handler.rb")
    expect(sources.select { |_, text| text.match?(/ToolOffers\.receive\(/) }.keys)
      .to contain_exactly("monadic/utils/websocket/streaming_handler.rb")
    expect(sources.select { |_, text| text.match?(/ToolOffers\.take\(|critique_offers\.take\(/) }.keys)
      .to contain_exactly("monadic/shared_tools/image_creation.rb", "monadic/shared_tools/music_critique.rb")
    expect(sources.fetch("monadic/mcp/conduit.rb")).not_to include("ToolOffers")
    expect(sources.fetch("monadic/utils/websocket/sts_stream_handler.rb")).not_to include("ToolOffers")
  end

  it "is not accepted from a message that names another kind of offer too" do
    seen = []
    send_message({ "message" => "Ask Gemini.", "tool_offer_accept" => @offer.id,
                   "browser_press_accept" => "bp_#{'a' * 32}" }, seen)
    expect(seen).to eq([nil])
    expect(session[:messages].find { |m| m["mid"] == "r1" }["tool_offer"]["state"]).to eq("declined")
  end

  it "takes only a string as the field" do
    seen = []
    send_message({ "message" => "Ask Gemini.", "tool_offer_accept" => { "id" => @offer.id } }, seen)
    expect(seen).to eq([nil])
  end
end

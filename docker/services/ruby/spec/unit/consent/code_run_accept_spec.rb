# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/code_run_consent"
require_relative "../../../lib/monadic/utils/privacy/language_detector"
require_relative "../../support/tool_offer_connection"

# The user's message sent by the chip on a reply comes over the connection
# with the offer's id (code_run_accept): the chat is allowed to run code
# before the message's request is built, and the field is never kept with
# the chat's parameters.
RSpec.describe "The message that allows running code in a chat" do
  around do |example|
    Dir.mktmpdir("code-run-accept") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      example.run
    end
  end

  let(:consent) { Monadic::CodeRunConsent }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:queue) { Queue.new }
  let(:session) { { parameters: { "app_name" => "FakeApp" }, messages: [], chat_id: chat } }

  include ToolOfferConnection

  before do
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    consent.clear!
    session[:messages] << { "mid" => "u1", "role" => "user", "text" => "Count the lines.", "app_name" => "FakeApp",
                            "active" => true, "request_id" => "q_first" }
    Thread.current[:websocket_session_id] = ToolOfferConnection::TAB
    session[:_ws_generation] = @offer_generation
    caller = Monadic::Workbench::Caller.new(chat_id: chat, request_id: "q_first", tab: ToolOfferConnection::TAB,
                                            generation: @offer_generation)
    @offer = consent.offer(caller)
    reply = { "mid" => "r1", "role" => "assistant", "text" => "May I run wc?", "app_name" => "FakeApp", "active" => true }
    @chip = consent.reply_kept(chat_id: chat, request_id: "q_first", reply: reply)
    session[:messages] << reply
  end

  after do
    consent.clear!
    Thread.current[:websocket_session_id] = nil
  end

  def fake_app(seen)
    Object.new.tap do |app|
      app.define_singleton_method(:api_request) do |_role, sess, &block|
        seen << Monadic::CodeRunConsent.allowed?(sess[:chat_id])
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

  it "gives the page the chip on the reply, with the offer's id" do
    expect(@chip).to eq("type" => "code_run_offer", "mid" => "r1", "offer_id" => @offer.id)
  end

  it "allows the chat before the request is built, and the field is not kept" do
    seen = []
    send_message({ "message" => "Confirmed.", "code_run_accept" => @offer.id }, seen)
    expect(seen).to eq([true])
    expect(session[:parameters]).not_to have_key("code_run_accept")
  end

  it "tells the chat's live sessions when it allows the chat, with the live question it closes" do
    told = []
    allow(consent).to receive(:on_allowed).and_return(->(chat_id, ask) { told << [chat_id, ask] })
    send_message({ "message" => "Confirmed.", "code_run_accept" => @offer.id }, [])
    expect(told).to eq([[chat, nil]])
  end

  it "takes the chat's live question away as it allows the chat, so it is settled nowhere else" do
    allow(Monadic::Consent::Connections).to receive(:live?).and_return(true)
    question, = consent.ask_live(chat_id: chat, tab: "tab-1", generation: 1, bridge: {}, turn: 1)
    told = []
    allow(consent).to receive(:on_allowed).and_return(->(chat_id, ask) { told << [chat_id, ask&.id] })
    send_message({ "message" => "Confirmed.", "code_run_accept" => @offer.id }, [])
    expect(told).to eq([[chat, question.id]])
    expect(consent.answer_live(chat, question.id, allow: false, tab: "tab-1", generation: 1)).to be_nil
    expect(consent.close_live(chat, id: question.id, aside: true)).to be_nil
  end

  it "does not allow it from a message without the field, which takes the offer away" do
    seen = []
    send_message({ "message" => "Run it." }, seen)
    expect(seen).to eq([false])
    expect(consent::STORE.find(chat)).to be_nil
  end

  it "does not allow it from another id, nor from a newer connection" do
    seen = []
    send_message({ "message" => "Confirmed.", "code_run_accept" => "cr_#{'0' * 32}" }, seen)
    expect(seen).to eq([false])
  end

  it "does not allow it from a message of a connection that replaced the one it was made on" do
    reconnect!
    session[:_ws_generation] = @offer_generation
    seen = []
    send_message({ "message" => "Confirmed.", "code_run_accept" => @offer.id }, seen)
    expect(seen).to eq([false])
  end

  it "is read only where the user's message is taken" do
    lib = File.expand_path("../../../lib", __dir__)
    sources = Dir.glob("#{lib}/**/*.rb").to_h { |file| [file.delete_prefix("#{lib}/"), File.read(file)] }
    expect(sources.select { |_, text| text.match?(/code_run_accept|CodeRunConsent::FIELD/) }.keys)
      .to contain_exactly("monadic/code_run_consent.rb", "monadic/utils/websocket/streaming_handler.rb")
    expect(sources.select { |_, text| text.match?(/CodeRunConsent\.(receive|allow!)\(/) }.keys)
      .to contain_exactly("monadic/utils/websocket/streaming_handler.rb")
  end

  it "is kept on the page that sends it as the page sent it" do
    parsed = BooleanParser.parse_hash({ "code_run_accept" => "cr_#{'a' * 32}", "message" => "Confirmed." })
    expect(parsed["code_run_accept"]).to eq("cr_#{'a' * 32}")
  end

  it "agrees to nothing when the message names two offers" do
    seen = []
    send_message({ "message" => "Confirmed.", "code_run_accept" => @offer.id, "browser_press_accept" => "bp_#{'1' * 32}" }, seen)
    expect(seen).to eq([false])
  end
end

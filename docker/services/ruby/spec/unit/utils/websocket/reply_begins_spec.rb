# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../../lib/monadic/utils/websocket"
require_relative "../../../../lib/monadic/workspace"
require_relative "../../../../lib/monadic/adapters/base_vendor_helper"
require_relative "../../../../lib/monadic/utils/function_call_error_handler"
require_relative "../../../../lib/monadic/utils/interaction_utils"

# What a reply stopped before its end (a Cancel, an error) left in the
# session, after the tool that ends a reply had run: the next message is
# answered as if it were not there. The real streaming handler; the
# provider call is played by a fake app that runs a tool.
RSpec.describe "A message after a reply that stopped before its end" do
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:queue) { Queue.new }
  let(:session) do
    { parameters: {}, messages: [], chat_id: Monadic::Workspace::Ids.generate(:chat),
      tts_reply_ended: true, tts_text: "the reply that stopped", calls_said: ["c1"] }
  end
  let(:runner) do
    Class.new do
      include BaseVendorHelper
      include InteractionUtils
      include FunctionCallErrorHandler
    end.new
  end
  let(:seen) { {} }

  def fake_app
    seen_by_app = seen
    tool_runner = runner
    Object.new.tap do |app|
      app.define_singleton_method(:settings) { { tts_target: [:tool_param, "save_translation", "message"] } }
      app.define_singleton_method(:save_translation) do |message:|
        seen_by_app[:saved] = message
        { success: true }
      end
      app.define_singleton_method(:api_request) do |_role, sess, &block|
        seen_by_app[:mark] = sess[:tts_reply_ended]
        seen_by_app[:text] = sess[:tts_text]
        seen_by_app[:said] = sess[:calls_said]
        seen_by_app[:result] = tool_runner.run_tool_call("FakeApp", sess, "save_translation", { message: "Bonjour" },
                                                         call_id: "c1", error_text: ->(e) { e.message }).value
        block.call({ "type" => "fragment", "content" => "Bonjour" })
        [{ "choices" => [{ "message" => { "content" => "Bonjour" }, "finish_reason" => "stop" }] }]
      end
    end
  end

  before do
    allow(host).to receive(:send_or_broadcast)
    allow(host).to receive(:initialize_token_counting).and_return(nil)
    allow(host).to receive(:sts_session_capable?).and_return(false)
    allow(host).to receive(:detect_language).and_return("en")
    allow(Monadic::Utils::ToolDispatchGuard).to receive(:refusal).and_return(nil)
    Thread.current[:rack_session] = session
  end

  after { Thread.current[:rack_session] = nil }

  it "runs the first tool of the next message, and speaks none of what the stopped reply left" do
    stub_const("APPS", { "FakeApp" => fake_app })
    thread = host.send(:handle_ws_streaming, nil, { "message" => "Hello", "app_name" => "FakeApp" }, session, queue)
    thread.join(10)

    expect(seen[:mark]).to be_nil
    expect(seen[:text]).to be_nil
    expect(seen[:said]).to be_nil
    expect(seen[:result]).to eq({ success: true })
    expect(seen[:saved]).to eq("Bonjour")
  end
end

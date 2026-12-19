# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../../lib/monadic/utils/websocket"
require_relative "../../../../lib/monadic/workspace"

# What the detail log says of a reply as it streams and when it is whole.
# The real streaming handler; only the provider call is played by a fake app.
RSpec.describe "The log of a streamed reply" do
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:queue) { Queue.new }
  let(:session) { { parameters: {}, messages: [], chat_id: Monadic::Workspace::Ids.generate(:chat) } }
  let(:parts) { ["#{'a' * 250}. ", "Larkspurren is late. ", "So is Pennyroyal."] }

  def logged
    lines = []
    logger = Monadic::Utils::ExtraLogger
    allow(logger).to receive(:enabled?).and_return(true)
    allow(logger).to receive(:log) { |message = nil, &block| lines << (block ? block.call : message).to_s }
    reply = parts.join
    fragments = parts
    app = Object.new
    app.define_singleton_method(:api_request) do |_role, _session, &block|
      fragments.each { |part| block.call({ "type" => "fragment", "content" => part }) }
      [{ "choices" => [{ "message" => { "content" => reply }, "finish_reason" => "stop" }] }]
    end
    app.define_singleton_method(:settings) { {} }
    stub_const("APPS", { "FakeApp" => app })
    allow(host).to receive(:send_or_broadcast)
    allow(host).to receive(:initialize_token_counting).and_return(nil)
    allow(host).to receive(:sts_session_capable?).and_return(false)
    wait_for_answer_made(host.send(:handle_ws_streaming, nil, { "message" => "hello", "app_name" => "FakeApp" },
                                   session, queue))
    lines.join("\n")
  end

  it "has the start of the whole reply with its length, and no later part of it" do
    log = logged
    expect(log).to match(/Response: .*a{100}.*\(\d+ characters\)/)
    expect(log).not_to include("Larkspurren")
    expect(log).not_to include("Pennyroyal")
  end
end

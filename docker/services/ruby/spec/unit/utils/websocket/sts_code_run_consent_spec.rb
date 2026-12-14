# frozen_string_literal: true

require "spec_helper"
require "set"
require_relative "../../../../lib/monadic/utils/websocket"
require "monadic/utils/websocket/sts_stream_handler"
require_relative "../../../../lib/monadic/code_run_consent"
require_relative "../../../../lib/monadic/workspace"

# A live conversation of an app that offers the tools that run code on
# request (Chat): Live's own run_code is not offered, and not run, in a
# chat the user has not allowed to run code; it is once the user has.
RSpec.describe "Live Conversation in a chat not allowed to run code" do
  let(:consent) { Monadic::CodeRunConsent }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:run_tools) { %w[run_code run_bash_command check_environment lib_installer] }
  let(:settings) do
    { progressive_tools: { always_visible: ["request_tool"],
                           conditional: run_tools.map { |n| { name: n, unlock_conditions: [{ tool_request: "python_execution" }] } },
                           all_tool_names: run_tools + ["request_tool"] } }
  end
  let(:session) { { parameters: { "app_name" => "ChatApp" }, messages: [], chat_id: chat } }
  let(:host) do
    Class.new do
      include WebSocketHelper
      attr_accessor :session
    end.new.tap { |h| h.session = session }
  end
  let(:runner) do
    Class.new do
      class << self
        attr_accessor :ran
      end

      def run_code(code:, command:, extension:, session:, workbench: nil)
        self.class.ran = code
        "ran"
      end
    end
  end
  let(:state) { { tools_enabled: true, provider: "openai", offered_tool_names: ["run_code"] } }
  let(:call) { { name: "run_code", parsed_arguments: { "code" => "print(1)" }, request_id: "r_turn" } }

  before do
    consent.clear!
    stub_const("APPS", { "ChatApp" => Struct.new(:settings).new(settings) })
    allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).and_return(true)
    allow(WebSocketHelper).to receive(:sts_tool_host).and_return(runner)
  end

  after { consent.clear! }

  def offered
    host.send(:sts_available_tools, state).map(&:first)
  end

  it "does not offer run_code until the user allows the chat, and offers it after" do
    expect(offered).not_to include("run_code")
    consent.allow!(chat)
    expect(offered).to include("run_code")
  end

  it "does not run it, even when a list offered it, until the user allows the chat" do
    expect(host.send(:sts_execute_tool_safely, call, state, "tab-1", session)).to include("Unknown tool")
    expect(runner.ran).to be_nil

    consent.allow!(chat)
    expect(host.send(:sts_execute_tool_safely, call, state, "tab-1", session)).to eq("ran")
    expect(runner.ran).to eq("print(1)")
  end
end

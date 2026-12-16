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
  let(:session) { { parameters: { "app_name" => "ChatApp" }, messages: [], chat_id: chat, _sts: state } }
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
  let(:call) { { name: "run_code", parsed_arguments: { "code" => "print(1)" }, request_id: "r_turn", chat_id: chat } }

  before do
    consent.clear!
    stub_const("APPS", { "ChatApp" => Struct.new(:settings).new(settings) })
    allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).and_return(true)
    allow(WebSocketHelper).to receive(:sts_tool_host).and_return(runner)
    allow(Monadic::Consent::Connections).to receive(:live?).and_return(true)
  end

  after { consent.clear! }

  def offered
    host.send(:sts_available_tools, state).map(&:first)
  end

  it "offers ask_to_run_code while the Python container is not running, and run_code only once it runs" do
    running = false
    allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?) { running }
    expect(offered).to include("ask_to_run_code")
    consent.allow!(chat)
    expect(offered).not_to include("run_code", "ask_to_run_code")
    running = true
    expect(offered).to include("run_code")
    expect(offered).not_to include("ask_to_run_code")
  end

  def waits_for_python
    host.send(:sts_code_run_waits_for_python?, state)
  end

  it "withholds run_code without starting Python when the status check times out" do
    consent.allow!(chat)
    allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).and_return(nil)
    expect(offered & %w[run_code ask_to_run_code]).to be_empty
    expect(waits_for_python).to be(false)
  end

  it "ends the Python wait when the status check times out" do
    deps = Monadic::Utils::ContainerDependencies
    allow(deps).to receive(:starting?).and_return(true)
    expect(deps).to receive(:container_running?).once.and_return(nil)
    expect(host).not_to receive(:sleep)
    state[:code_run_python] = { chat: chat, token: "token", waiting: true }
    queue = Async::Queue.new
    host.send(:sts_wait_for_python, state, queue, chat, "token")
    expect(queue.dequeue.first).to eq(:code_run_ready)
  end

  it "has run_code wait only for Python in a chat allowed with the tools on, and not otherwise" do
    allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).and_return(false)
    expect(waits_for_python).to be(false)
    consent.allow!(chat)
    expect(waits_for_python).to be(true)
    state[:tools_enabled] = false
    expect(waits_for_python).to be(false)
    state[:tools_enabled] = true
    allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).and_return(true)
    expect(waits_for_python).to be(false)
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

  context "in an app with no tools that run code on request (Live Conversation)" do
    let(:settings) { { tools: [] } }
    let(:session) { { parameters: { "app_name" => "ChatApp" }, messages: [], chat_id: chat, _ws_generation: 1, _sts: state } }
    let(:call) { { name: "run_code", parsed_arguments: { "code" => "print(1)" }, request_id: "r_turn", chat_id: chat, generation: 1 } }
    let(:state) { { tools_enabled: true, provider: "openai", offered_tool_names: %w[run_code ask_to_run_code] } }

    it "offers ask_to_run_code in place of run_code until the user allows the chat, and neither where it may not be" do
      expect(offered).to include("ask_to_run_code")
      expect(offered).not_to include("run_code")
      consent.allow!(chat)
      expect(offered).to include("run_code")
      expect(offered).not_to include("ask_to_run_code")

      allow(Monadic::Utils::Privacy::Taint).to receive(:allows?).and_return(false)
      expect(offered).not_to include("run_code", "ask_to_run_code")
    end

    it "offers neither where the app's desk closes the terminal, nor waits for Python there" do
      stub_const("APPS", { "ChatApp" => Struct.new(:settings).new({ tools: [], desk: { terminal: false } }) })
      expect(offered).not_to include("run_code", "ask_to_run_code")
      consent.allow!(chat)
      expect(offered).not_to include("run_code", "ask_to_run_code")
      allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).and_return(false)
      expect(host.send(:sts_code_run_waits_for_python?, state)).to be(false)
    end

    it "asks with ask_to_run_code in an app that names run_code among the only tools it offers" do
      allow(Monadic::OnlyTools).to receive(:for_session).and_return(Set["run_code"])
      expect(offered).to eq(["ask_to_run_code"])
      consent.allow!(chat)
      expect(offered).to eq(["run_code"])
    end

    it "does not wait for Python in an app whose only tools leave run_code out" do
      allow(Monadic::OnlyTools).to receive(:for_session).and_return(Set["look_at_workbench"])
      allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).and_return(false)
      consent.allow!(chat)
      expect(host.send(:sts_code_run_waits_for_python?, state)).to be(false)
    end

    it "does not run a call that came before the chat was allowed, and runs one that came after" do
      queued = []
      state[:cmd_queue] = Object.new.tap { |q| q.define_singleton_method(:enqueue) { |cmd| queued << cmd } }
      detect = lambda do |id|
        host.send(:sts_handle_tool_call_detected, state, { "response_id" => "r1", "call_id" => id, "name" => "run_code",
                                                           "arguments" => '{"code":"print(1)"}' }, "tab-1")
        queued.last.last
      end
      before = detect.call("c1")
      consent.allow!(chat)
      expect(host.send(:sts_execute_tool_safely, before.merge(request_id: "r_turn"), state, "tab-1", session)).to include("Unknown tool")
      expect(runner.ran).to be_nil

      after = detect.call("c2")
      expect(host.send(:sts_execute_tool_safely, after.merge(request_id: "r_turn"), state, "tab-1", session)).to eq("ran")
    end

    it "does not run code asked for in another chat or on an earlier connection" do
      consent.allow!(chat)
      other = Monadic::Workspace::Ids.generate(:chat)
      consent.allow!(other)
      expect(host.send(:sts_execute_tool_safely, call.merge(chat_id: other), state, "tab-1", session)).to include("conversation changed")
      expect(host.send(:sts_execute_tool_safely, call.merge(generation: 0), state, "tab-1", session)).to include("conversation changed")
      expect(runner.ran).to be_nil
    end
  end
end

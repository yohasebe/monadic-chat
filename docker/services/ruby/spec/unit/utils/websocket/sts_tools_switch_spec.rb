# frozen_string_literal: true

require "spec_helper"
require "async"
require "async/queue"
require "async/condition"
require "json"
require "monadic/utils/extra_logger"
require "monadic/utils/model_spec"
require_relative "../../../../lib/monadic/utils/websocket"
require "monadic/utils/websocket/sts_stream_handler"
require "monadic/utils/container_dependencies"

# The tools switch of a live session takes effect in the conversation that
# is running.
RSpec.describe "Live Conversation tools switch during a conversation" do
  let(:conn_class) do
    Class.new do
      attr_reader :writes

      def initialize
        @inbox = Async::Queue.new
        @writes = []
      end

      def read
        @inbox.dequeue
      end

      def write(body)
        @writes << JSON.parse(body)
      end

      def flush; end
    end
  end
  let(:host) do
    Class.new do
      include WebSocketHelper

      attr_reader :session, :broadcasts

      def initialize
        @session = { parameters: { "app_name" => "Probe" }, messages: [] }
        @broadcasts = []
      end

      def send_or_broadcast(payload, _ws_session_id)
        @broadcasts << JSON.parse(payload)
      end

      def sync_session_state!; end
    end.new
  end

  before do
    stub_const("APPS", {})
    stub_const("CONFIG", { "OPENAI_API_KEY" => "sk-test", "GEMINI_API_KEY" => "g-test" })
    allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).and_return(false)
  end

  def state_for(provider, tools_enabled: false)
    {
      cmd_queue: Async::Queue.new, ready: Async::Condition.new, session_ready: true, seeded: true,
      provider: provider, model: "probe", voice: "alloy", instructions: "Be brief.", language: "auto",
      tools_enabled: tools_enabled, turn: nil
    }
  end

  # A wait that does not end fails the example.
  def within_limit(&block)
    Async do |task|
      task.with_timeout(2) { yield(task) }
    ensure
      task.children&.each(&:stop)
    end.wait
  end

  def taken(queue)
    within_limit { queue.dequeue }
  end

  # The writer takes the commands and then the stop sentinel.
  def write_with(state, *commands)
    conn = conn_class.new
    within_limit do |task|
      writer = task.async { host.send(:sts_writer_loop, conn, state, "ws-test") }
      commands.each { |command| state[:cmd_queue].enqueue(command) }
      task.sleep(0.02)
      state[:cmd_queue].enqueue(nil)
      writer.wait
    end
    conn.writes
  end

  def names(update)
    update.dig("session", "tools").map { |tool| tool["name"] }
  end

  describe "the switch of the parameters" do
    it "goes to the writer of the conversation that is running" do
      state = state_for("openai")
      host.session[:_sts] = state
      host.session[:parameters]["sts_tools"] = "true"
      WebSocketHelper.sts_switch_tools_for(host.session)
      expect(taken(state[:cmd_queue])).to eq([:tools, true])

      host.session[:parameters]["sts_tools"] = false
      WebSocketHelper.sts_switch_tools_for(host.session)
      expect(taken(state[:cmd_queue])).to eq([:tools, false])
    end

    it "is on only as true" do
      [true, "true"].each { |value| expect(WebSocketHelper.sts_tools_on?({ "sts_tools" => value })).to be(true) }
      [false, "false", nil, "", "on", 1].each do |value|
        expect(WebSocketHelper.sts_tools_on?({ "sts_tools" => value })).to be(false)
      end
      expect(WebSocketHelper.sts_tools_on?({})).to be(false)
      expect(WebSocketHelper.sts_tools_on?(nil)).to be(false)
    end

    it "does nothing without a conversation" do
      expect { WebSocketHelper.sts_switch_tools_for(host.session) }.not_to raise_error
      expect(host.session[:_sts]).to be_nil
    end

    it "is sent when the parameters are updated" do
      allow(WebSocketHelper).to receive(:send_to_session)
      state = state_for("openai")
      host.session[:_sts] = state
      host.send(:handle_ws_update_params, nil, { "params" => { "app_name" => "Probe", "sts_tools" => true } },
                host.session)
      expect(taken(state[:cmd_queue])).to eq([:tools, true])
    end
  end

  describe "a session that takes its tools while it runs" do
    it "openai: gets the tools and the instructions that name them" do
      state = state_for("openai")
      writes = write_with(state, [:tools, true])

      expect(writes.length).to eq(1)
      update = writes.first
      expect(update["type"]).to eq("session.update")
      expect(update["session"].keys).to contain_exactly("type", "instructions", "tools")
      expect(names(update)).to include("get_current_time", "look_at_workbench")
      expect(update.dig("session", "instructions")).to include("Be brief.", WebSocketHelper::STS_TOOLS_GUIDANCE)
      expect(state[:tools_enabled]).to be(true)
      expect(state[:offered_tool_names]).to eq(names(update))
    end

    it "openai: is left with the tools that need no switch when it is turned off" do
      state = state_for("openai", tools_enabled: true)
      update = write_with(state, [:tools, false]).first

      expect(names(update)).to include("look_at_workbench")
      expect(names(update)).not_to include("get_current_time")
      expect(update.dig("session", "instructions")).to include("Be brief.")
      expect(update.dig("session", "instructions")).not_to include(WebSocketHelper::STS_TOOLS_GUIDANCE)
      expect(state[:tools_enabled]).to be(false)
      expect(state[:offered_tool_names]).to eq(names(update))
    end

    it "xai: gets them in its own session shape" do
      update = write_with(state_for("xai"), [:tools, true]).first

      expect(update["session"].keys).to contain_exactly("instructions", "tools")
      expect(names(update)).to include("get_current_time")
    end

    it "offers what the chat has closed to neither side of the switch" do
      allow(Monadic::Utils::ProgressiveToolManager).to receive(:closed_tool_names)
        .and_return(Set.new(%w[get_current_time]))
      update = write_with(state_for("openai"), [:tools, true]).first

      expect(names(update)).not_to include("get_current_time")
      expect(names(update)).to include("look_at_workbench")
    end

    it "is sent nothing when the switch is where it was" do
      expect(write_with(state_for("openai", tools_enabled: true), [:tools, true])).to be_empty
    end

    it "takes no call of a tool it was offered before the switch went off" do
      state = state_for("openai", tools_enabled: true)
      write_with(state, [:tools, false])
      host.send(:sts_handle_tool_call_detected, state,
                { "call_id" => "call_1", "name" => "get_current_time", "arguments" => "{}" }, "ws-test")
      expect(state[:cmd_queue].size).to eq(0)
    end

    it "leaves a search xAI runs itself to xAI, and takes a call of the same name from another provider" do
      xai = state_for("xai", tools_enabled: true)
      %w[web_search x_search].each do |name|
        host.send(:sts_handle_tool_call_detected, xai,
                  { "call_id" => "call_#{name}", "name" => name, "arguments" => "{}" }, "ws-test")
      end
      expect(xai[:cmd_queue].size).to eq(0)

      openai = state_for("openai", tools_enabled: true)
      host.send(:sts_handle_tool_call_detected, openai,
                { "call_id" => "call_w", "name" => "web_search", "arguments" => "{}" }, "ws-test")
      expect(openai[:cmd_queue].size).to eq(1)
    end

    it "does not run a call of such a tool that was taken before the switch went off" do
      state = state_for("openai", tools_enabled: true)
      host.session[:_sts] = state
      host.send(:sts_offer_tools, state)
      write_with(state, [:tools, false])
      result = host.send(:sts_execute_tool_safely, { name: "get_current_time", args: {} }, state, "ws-test",
                         host.session)
      expect(result).to eq("❌ Unknown tool: get_current_time")
    end
  end

  describe "a session that takes its tools only when it is set up" do
    it "gemini: is sent nothing, and its connection ends to be made again" do
      state = state_for("gemini")
      conn = conn_class.new
      within_limit do |task|
        state[:reader_task] = task.async { host.send(:sts_reader_loop, conn, state, "ws-test") }
        writer = task.async { host.send(:sts_writer_loop, conn, state, "ws-test") }
        state[:cmd_queue].enqueue([:tools, true])
        # The reader's stop sentinel ends the writer.
        writer.wait
      end

      expect(conn.writes).to be_empty
      expect(state[:tools_enabled]).to be(true)
      expect(state[:retool]).to be(true)
      expect(state[:cmd_queue].size).to eq(0)
      expect(state[:offered_tool_names]).to include("get_current_time")
    end

    it "gemini: may call only the tools that need no switch from the moment it is turned off" do
      state = state_for("gemini", tools_enabled: true)
      host.send(:sts_offer_tools, state)
      write_with(state, [:tools, false])

      expect(state[:offered_tool_names]).to include("look_at_workbench")
      expect(state[:offered_tool_names]).not_to include("get_current_time")
    end

    it "is made again at once, with its history sent again, and not counted as a lost connection" do
      stub_const("WebSocketHelper::STS_HEALTHY_SESSION_SECONDS", 3600)
      handles = []
      sleeps = []
      allow(host).to receive(:sleep) { |seconds| sleeps << seconds }
      allow(host).to receive(:sts_connect_and_run) do |state, _, _|
        handles << state[:resumption_handle]
        if handles.length > WebSocketHelper::STS_MAX_RECONNECTS + 2
          state[:fatal] = true
        else
          state[:retool] = true
          state[:resumption_handle] = "handle-#{handles.length}"
        end
      end

      state = state_for("gemini")
      host.session[:_sts] = state
      within_limit { host.send(:run_sts_bridge!, state, "ws-test") }

      expect(handles).to all(be_nil)
      expect(sleeps).to be_empty
      expect(host.broadcasts.select { |b| b["type"] == "error" }).to be_empty
      expect(host.broadcasts.count { |b| b["state"] == "reconnecting" }).to eq(WebSocketHelper::STS_MAX_RECONNECTS + 2)
    end
  end
end

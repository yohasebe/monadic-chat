# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../../lib/monadic/utils/websocket"
require "monadic/utils/websocket/sts_stream_handler"
require_relative "../../../../lib/monadic/code_run_consent"
require_relative "../../../../lib/monadic/workspace"

# The question a live conversation asks on the screen before its AI may run
# code in the chat (ask_to_run_code): shown near the conversation's
# controls, answered only by the page with the question's id, once.
RSpec.describe "The question about running code in a live conversation" do
  let(:consent) { Monadic::CodeRunConsent }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:queued) { [] }
  let(:state) do
    list = queued
    { tools_enabled: true, provider: "openai", turn: { n: 3 }, spoken_n: 3,
      cmd_queue: Object.new.tap { |q| q.define_singleton_method(:enqueue) { |cmd| list << cmd } } }
  end
  let(:session) { { chat_id: chat, _ws_generation: 1, _sts: state, parameters: {} } }
  let(:host) do
    Class.new do
      include WebSocketHelper
      attr_accessor :session
    end.new.tap { |h| h.session = session }
  end
  let(:sent) { [] }

  before do
    consent.clear!
    allow(Monadic::Consent::Connections).to receive(:live?).and_return(true)
    list = sent
    allow(WebSocketHelper).to receive(:send_to_connection) do |tab, generation, json, chat_id:|
      list << [tab, JSON.parse(json), chat_id, generation]
    end
    allow(WebSocketHelper).to receive(:send_to_live_connection) { |tab, json, chat_id:| list << [tab, JSON.parse(json), chat_id, nil] }
    Thread.current[:websocket_session_id] = "tab-1"
  end

  after do
    consent.clear!
    Thread.current[:websocket_session_id] = nil
  end

  def ask
    WebSocketHelper.sts_ask_code_run(session, { bridge: state, tab: "tab-1", generation: 1 })
  end

  def answer(id, word = "allow")
    host.send(:handle_code_run_live, nil, { "offer_id" => id, "answer" => word })
  end

  def asked_id
    sent.reverse.find { |_tab, message, _chat| message["event"] == "ask" }[1]["offer_id"]
  end

  it "asks the page of the session's tab, with the question's id only, and tells the model to wait" do
    expect(ask).to eq(WebSocketHelper::STS_CODE_RUN_ASKED)
    tab, message, chat_id, generation = sent.last
    expect([tab, chat_id, generation]).to eq(["tab-1", chat, 1])
    expect(message.keys).to contain_exactly("type", "event", "offer_id")
    expect(message["offer_id"]).to match(consent::LIVE_ID)
    expect(ask).to include("already on the screen")
  end

  it "allows the chat on the page's answer, once, and tells the page and the model" do
    ask
    id = asked_id
    answer(id)

    expect(consent.allowed?(chat)).to be(true)
    expect(sent.last[1]).to include("event" => "closed", "offer_id" => id, "state" => "allowed")
    expect(queued.last).to eq([:code_run_outcome, { outcome: "allowed", chat_id: chat }])
    expect { answer(id) }.not_to(change { queued.size })
  end

  it "changes nothing on an answer that is not the question's, from another connection, or of another word" do
    ask
    id = asked_id
    answer("crl_#{'0' * 32}")
    answer(id, "yes")
    session[:_ws_generation] = 2
    answer(id)
    session[:_ws_generation] = 1
    Thread.current[:websocket_session_id] = "tab-2"
    answer(id)

    expect(consent.allowed?(chat)).to be(false)
    expect(consent.live_ask(chat)).not_to be_nil
    expect(queued).to be_empty
  end

  it "does not allow a chat that came to hide words, nor one whose question was forgotten with it" do
    ask
    id = asked_id
    consent.forget(chat)
    answer(id)
    expect(consent.allowed?(chat)).to be(false)

    ask
    allow(Monadic::Utils::Privacy::Taint).to receive(:allows?).and_return(false)
    answer(sent.reverse.find { |_t, m, _c| m["event"] == "ask" }[1]["offer_id"])
    expect(consent.allowed?(chat)).to be(false)
    expect(queued.map { |cmd| cmd.last[:outcome] }).not_to include("allowed")
  end

  it "takes no answer while the session's tools are off, or for a question another session asked" do
    ask
    id = asked_id
    state[:tools_enabled] = false
    answer(id)
    expect(queued).to be_empty

    state[:tools_enabled] = true
    ask
    other = state.merge(cmd_queue: state[:cmd_queue])
    session[:_sts] = other
    answer(sent.reverse.find { |_t, m, _c| m["event"] == "ask" }[1]["offer_id"])
    expect(consent.allowed?(chat)).to be(false)
    expect(queued).to be_empty
  end

  it "does not ask again in the session after the user set it aside, until they speak words again" do
    ask
    answer(asked_id, "decline")
    expect(consent.allowed?(chat)).to be(false)
    expect(queued.last).to eq([:code_run_outcome, { outcome: "declined", chat_id: chat }])

    expect(ask).to include("set running code aside")
    state[:spoken_n] = 4
    expect(ask).to eq(WebSocketHelper::STS_CODE_RUN_ASKED)
  end

  it "closes the question that ran out, and does not ask again until the user speaks" do
    stub_const("Monadic::CodeRunConsent::LIVE_SECONDS", 0.05)
    ask
    id = asked_id
    sleep 0.3
    expect(sent.last[1]).to include("event" => "closed", "offer_id" => id, "state" => "expired")
    expect(queued.last).to eq([:code_run_outcome, { outcome: "expired", chat_id: chat }])
    answer(id)
    expect(consent.allowed?(chat)).to be(false)
    expect(ask).to include("set running code aside")
  end

  it "keeps the question through an utterance of the turn it was asked in" do
    ask
    host.send(:sts_close_press_for_utterance, state, { n: 3 })
    expect(consent.live_ask(chat)).not_to be_nil
    expect(queued).to be_empty
  end

  it "closes the question with the user's next utterance, without keeping them from asking in it" do
    ask
    host.send(:sts_close_press_for_utterance, state, { n: 4 })
    expect(consent.live_ask(chat)).to be_nil
    expect(queued.last).to eq([:code_run_outcome, { outcome: "expired", chat_id: chat }])
    expect(ask).to eq(WebSocketHelper::STS_CODE_RUN_ASKED)
  end

  it "closes the question when the conversation stops or its tools go off" do
    ask
    WebSocketHelper.teardown_sts_session_for(session)
    expect(consent.live_ask(chat)).to be_nil

    session[:_sts] = state
    ask
    conn = Object.new.tap do |c|
      c.define_singleton_method(:write) { |_| nil }
      c.define_singleton_method(:flush) { nil }
    end
    allow(host).to receive(:build_sts_tools_update_payload).and_return({ type: "session.update" })
    host.send(:sts_switch_tools, conn, state, false, "tab-1")
    expect(consent.live_ask(chat)).to be_nil
  end

  it "settles a question that ran out as expired, whether the answer or the timer comes first" do
    ask
    id = asked_id
    allow(consent).to(receive(:live_clock).and_wrap_original { |m| m.call + consent::LIVE_SECONDS })
    answer(id)
    expect(sent.last[1]).to include("event" => "closed", "offer_id" => id, "state" => "expired")
    expect(queued.last).to eq([:code_run_outcome, { outcome: "expired", chat_id: chat }])
    expect(consent.allowed?(chat)).to be(false)
    expect(consent.close_live(chat, id: id, aside: true)).to be_nil
    expect(ask).to include("set running code aside")
  end

  it "keeps a question past its time waiting until its timer settles it, when the AI asks again first" do
    now = 1000.0
    allow(consent).to receive(:live_clock) { now }
    ask
    id = asked_id
    now += consent::LIVE_SECONDS
    expect(ask).to include("already on the screen")
    expect(consent.close_live(chat, id: id, aside: true)&.id).to eq(id)
    expect(ask).to include("set running code aside")
  end

  it "closes the question and tells the chat's live sessions when a typed chat allows the chat" do
    ask
    id = asked_id
    allow(WebSocketHelper).to receive(:live_tabs_for_chat).with(chat).and_return(["tab-1"])
    allow(WebSocketHelper).to receive(:live_session).with("tab-1").and_return(session)
    consent.allow!(chat)
    consent.on_allowed.call(chat, consent.close_live(chat))

    expect(sent.last[1]).to include("event" => "closed", "offer_id" => id, "state" => "allowed")
    expect(queued).to eq([[:code_run_outcome, { outcome: "allowed", chat_id: chat }]])
    answer(id, "decline")
    expect(queued.size).to eq(1)
  end

  context "telling the model" do
    let(:written) { [] }
    let(:conn) do
      list = written
      Object.new.tap do |c|
        c.define_singleton_method(:write) { |json| list << JSON.parse(json) }
        c.define_singleton_method(:flush) { nil }
      end
    end
    let(:tools) { [["run_code", {}]] }

    let(:deps) { Monadic::Utils::ContainerDependencies }

    before do
      allow(deps).to receive(:container_running?).with(:python).and_return(true)
      state.merge!(session_ready: true, seeded: true, offered_tool_names: ["ask_to_run_code"])
      allow(host).to receive(:sts_available_tools) { tools }
      allow(host).to receive(:build_sts_tools_update_payload) do
        state[:offered_tool_names] = tools.map(&:first)
        { type: "session.update" }
      end
      allow(host).to receive(:sts_reply_after_note)
    end

    def allowed
      host.send(:sts_tell_code_run_outcome, conn, state, { outcome: "allowed", chat_id: chat }, "tab-1")
    end

    def notes
      written.select { |w| w["type"] == "conversation.item.create" }.map { |w| w.dig("item", "content", 0, "text") }
    end

    it "offers the tools again before it says the chat is allowed, once" do
      allowed
      expect(written.map { |w| w["type"] }).to eq(%w[session.update conversation.item.create])
      expect(notes.last).to include("run_code is among your tools now")
      host.send(:sts_deliver_code_run, conn, state, "tab-1")
      expect(notes.size).to eq(1)
    end

    it "waits for a session that is not ready, and tells it once it is" do
      state[:session_ready] = false
      allowed
      expect(written).to be_empty
      state[:session_ready] = true
      host.send(:sts_deliver_code_run, conn, state, "tab-1")
      expect(notes.size).to eq(1)
    end

    it "says the code cannot run when run_code is not among the tools it may be given" do
      tools.clear
      allowed
      expect(written.map { |w| w["type"] }).to eq(%w[conversation.item.create])
      expect(notes.last).to include("cannot be used now")
    end

    context "while the Python container is not running" do
      let(:running) { [false] }
      let(:starts) { [] }

      before do
        tools.clear
        flag = running
        started = starts
        allow(deps).to receive(:container_running?).with(:python) { flag[0] }
        allow(deps).to receive(:starting?).with(:python).and_return(false)
        allow(deps).to receive(:start_service_async) { |*args, **opts| started << [args, opts] }
        allow(host).to receive(:sts_code_run_waits_for_python?) { state[:tools_enabled] && !flag[0] }
      end

      # A wait left at the end of an example ends (its thread stops).
      after { state.delete(:code_run_python) }

      # The writer reads only the steps given (then its stop sentinel). What
      # is put on its queue meanwhile is kept in queued, not read: an example
      # passes such a command to a later write, so it fixes the order.
      def write(*steps)
        list = steps + [nil]
        kept = queued
        state[:cmd_queue] = Object.new.tap do |q|
          q.define_singleton_method(:dequeue) { list.shift }
          q.define_singleton_method(:enqueue) { |cmd| kept << cmd }
        end
        host.send(:sts_writer_loop, conn, state, "tab-1")
      end

      def wait_for
        Timeout.timeout(5) { sleep 0.02 until yield }
      end

      # The end of the wait, once the container runs (or the wait ran out).
      def ready
        wait_for { queued.compact.any? { |cmd| cmd.first == :code_run_ready } }
        queued.compact.find { |cmd| cmd.first == :code_run_ready }
      end

      def comes_up
        running[0] = true
        tools << ["run_code", {}]
      end

      it "starts it once, and says the chat is allowed only when the end of the wait comes through the writer" do
        allowed
        allowed
        wait_for { starts.any? }
        expect(starts).to match([[[:python], { reason: kind_of(String) }]])
        expect(written).to be_empty

        comes_up
        write(ready)
        expect(written.map { |w| w["type"] }).to eq(%w[session.update conversation.item.create])
        expect(notes.last).to include("run_code is among your tools now")
        write([:seed, nil])
        expect(notes.size).to eq(1)
        expect(starts.size).to eq(1)
      end

      it "says the code cannot run when it did not start in time, and does not start it again for the chat" do
        stub_const("WebSocketHelper::STS_PYTHON_START_SECONDS", 0.1)
        allowed
        write(ready)
        expect(notes.size).to eq(1)
        expect(notes.last).to include(WebSocketHelper::STS_CODE_RUN_NOT_USABLE)
        expect(state).not_to have_key(:code_run_due)

        allowed
        write([:seed, nil])
        expect(starts.size).to eq(1)
        expect(notes.size).to eq(2)
        expect(notes.last).to include(WebSocketHelper::STS_CODE_RUN_NOT_USABLE)
      end

      it "starts nothing while the tools are off, and says the code cannot run" do
        state[:tools_enabled] = false
        allowed
        write([:seed, nil])
        sleep 0.1
        expect(starts).to be_empty
        expect(notes.size).to eq(1)
        expect(notes.last).to include(WebSocketHelper::STS_CODE_RUN_NOT_USABLE)
      end

      it "starts it for a chat allowed before the session, and offers run_code when it runs, saying nothing" do
        write([:seed, nil])
        wait_for { starts.any? }
        comes_up
        write(ready)
        expect(written.map { |w| w["type"] }).to eq(%w[session.update])
        expect(state[:offered_tool_names]).to include("run_code")
      end

      it "offers run_code as the session seeds when the container came up meanwhile, starting nothing" do
        comes_up
        write([:seed, nil])
        expect(written.map { |w| w["type"] }).to eq(%w[session.update])
        expect(starts).to be_empty
      end

      it "offers run_code at the next seed when the wait ended while the session was not ready" do
        write([:seed, nil])
        wait_for { starts.any? }
        state[:session_ready] = false
        comes_up
        write(ready)
        expect(written).to be_empty
        state[:session_ready] = true
        write([:seed, nil])
        expect(written.map { |w| w["type"] }).to eq(%w[session.update])
        expect(starts.size).to eq(1)
      end

      it "starts nothing where run_code waits for more than the container" do
        allow(host).to receive(:sts_code_run_waits_for_python?).and_return(false)
        write([:seed, nil])
        allowed
        expect(starts).to be_empty
        expect(notes.size).to eq(1)
        expect(notes.last).to include(WebSocketHelper::STS_CODE_RUN_NOT_USABLE)
      end

      it "takes only the end of the session's present wait" do
        allowed
        held = state[:code_run_python]
        write([:code_run_ready, { chat_id: chat, token: "other" }], [:code_run_ready, { chat_id: "c_other", token: held[:token] }],
              [:code_run_ready, nil])
        expect(written).to be_empty
        expect(state[:code_run_python]).to include(waiting: true)
      end

      it "starts nothing for a wait that ended before its thread began" do
        list = []
        q = Object.new.tap { |o| o.define_singleton_method(:enqueue) { |cmd| list << cmd } }
        host.send(:sts_wait_for_python, state, q, chat, "gone")
        expect(starts).to be_empty
        expect(list).to be_empty
      end

      it "ends the wait, and what was due, when the tools go off or the session stops, and is not told of it after" do
        allow(host).to receive(:build_sts_tools_update_payload).and_return({ type: "session.update" })
        allowed
        first = state[:code_run_python][:token]
        host.send(:sts_switch_tools, conn, state, false, "tab-1")
        expect(state).not_to have_key(:code_run_python)
        expect(state).not_to have_key(:code_run_due)

        host.send(:sts_switch_tools, conn, state, true, "tab-1")
        expect(state[:code_run_python]).to include(waiting: true)
        expect(state[:code_run_python][:token]).not_to eq(first)
        WebSocketHelper.teardown_sts_session_for(session)
        expect(state).not_to have_key(:code_run_python)
        sleep 1.5
        expect(queued.compact.map(&:first)).not_to include(:code_run_ready)
      end
    end

    it "with Gemini, connects again for the tools and says so once the new connection is ready" do
      state[:provider] = "gemini"
      reader = double("reader", stop: nil)
      state[:reader_task] = reader
      allow(host).to receive(:sts_write_gemini_note) { |_c, _s, text, _r, _w| written << { "type" => "gemini_note", "text" => text } }
      allowed
      expect(written).to be_empty
      expect(state).to include(retool: true, code_run_due: chat)
      expect(reader).to have_received(:stop)

      state[:offered_tool_names] = ["run_code"]
      host.send(:sts_deliver_code_run, conn, state, "tab-1")
      host.send(:sts_deliver_code_run, conn, state, "tab-1")
      expect(written.map { |w| w["text"] }).to eq([WebSocketHelper::STS_NOTE_PREFIX + WebSocketHelper::STS_CODE_RUN_OUTCOMES["allowed"]])
    end

    it "tells a session resumed before its seed step, through the writer, once" do
      steps = [[:seed, nil], [:seed, nil], nil]
      state[:cmd_queue] = Object.new.tap do |q|
        q.define_singleton_method(:dequeue) { steps.shift }
        q.define_singleton_method(:enqueue) { |cmd| steps.unshift(cmd) }
      end
      state[:code_run_due] = chat
      host.send(:sts_writer_loop, conn, state, "tab-1")
      expect(written.map { |w| w["type"] }).to eq(%w[session.update conversation.item.create])
      expect(state).not_to have_key(:code_run_due)
    end

    it "says nothing of a declined or expired question of another chat" do
      %w[declined expired].each do |outcome|
        host.send(:sts_tell_code_run_outcome, conn, state, { outcome: outcome, chat_id: "c_other" }, "tab-1")
      end
      expect(written).to be_empty
    end

    it "says nothing of a question of a chat the session left" do
      host.send(:sts_tell_code_run_outcome, conn, state, { outcome: "allowed", chat_id: "c_other" }, "tab-1")
      session[:chat_id] = "c_other2"
      state[:code_run_due] = chat
      host.send(:sts_deliver_code_run, conn, state, "tab-1")
      expect(written).to be_empty
    end
  end

  context "a call from a session that is no longer the one running" do
    let(:runner) { Class.new { def run_code(**) = "ran" } }
    let(:call) { { name: "run_code", parsed_arguments: { "code" => "print(1)" }, request_id: "r", chat_id: chat, generation: 1 } }

    before do
      stub_const("APPS", {})
      consent.allow!(chat)
      state[:offered_tool_names] = %w[run_code ask_to_run_code]
      allow(WebSocketHelper).to receive(:sts_tool_host).and_return(runner)
      allow(WebSocketHelper).to receive(:sts_caller).and_return(:caller)
      allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).and_return(true)
      allow(host).to receive(:sts_focus_after)
    end

    def run(with = call)
      host.send(:sts_execute_tool_safely, with, state, "tab-1", session)
    end

    it "runs only while the session, its chat, its connection and its tools are the ones it came in" do
      expect(run).to eq("ran")
      session[:_sts] = state.dup
      expect(run).to include("conversation changed")
      session[:_sts] = state
      state[:tools_enabled] = false
      expect(run).to include("conversation changed")
      state[:tools_enabled] = true
      allow(Monadic::Consent::Connections).to receive(:live?).and_return(false)
      expect(run).to include("conversation changed")
    end

    it "does not ask from a session that is no longer the one running" do
      consent.forget(chat)
      session[:_sts] = state.dup
      expect(run(call.merge(name: "ask_to_run_code", parsed_arguments: {}))).to include("conversation changed")
      expect(sent).to be_empty
    end

    it "takes a call of a tool the session was not given as not to be run" do
      queued.clear
      state[:offered_tool_names] = ["ask_to_run_code"]
      host.send(:sts_handle_tool_call_detected, state, { "response_id" => "r1", "call_id" => "c1", "name" => "run_code",
                                                         "arguments" => "{}" }, "tab-1")
      expect(queued.last.last[:withheld]).to be(true)
    end
  end
end

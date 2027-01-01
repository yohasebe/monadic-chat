# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../../lib/monadic/utils/websocket"
require_relative "../../../../lib/monadic/workspace"

# The page is told when an answer starts running and, exactly once, how it
# ended: "done" when the answer is recorded in the chat, "no_reply" when it
# ends without one. The real streaming and HTML handlers; only the provider
# call is played by a fake app.
RSpec.describe "Reply state sent to the page" do
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:broadcasts) { [] }
  let(:queue) { Queue.new }
  let(:session) { { parameters: {}, messages: [], chat_id: Monadic::Workspace::Ids.generate(:chat) } }

  def fake_app(responses: nil, &during)
    Object.new.tap do |app|
      app.define_singleton_method(:api_request) do |_role, _session, &block|
        block.call({ "type" => "fragment", "content" => "Hello" })
        during&.call
        responses || [{ "choices" => [{ "message" => { "content" => "FINAL" }, "finish_reason" => "stop" }] }]
      end
      app.define_singleton_method(:settings) { {} }
    end
  end

  before do
    allow(host).to receive(:send_or_broadcast) { |msg, *_| broadcasts << msg }
    allow(host).to receive(:initialize_token_counting).and_return(nil)
    allow(host).to receive(:sts_session_capable?).and_return(false)
    allow(host).to receive(:detect_language).and_return("en")
    Thread.current[:rack_session] = session
  end

  after { Thread.current[:rack_session] = nil }

  def start_turn(app)
    stub_const("APPS", { "FakeApp" => app })
    host.send(:handle_ws_streaming, nil, { "message" => "Hi", "app_name" => "FakeApp" }, session, queue)
  end

  def finish_turn(thread)
    host.send(:handle_ws_html, nil, { "type" => "HTML" }, session, thread, queue)
  end

  def states
    broadcasts.map { |m| JSON.parse(m) rescue nil }.compact.select { |m| m["type"] == "reply_state" }
  end

  def request_id
    session[:messages].find { |m| m["role"] == "user" }["request_id"]
  end

  it "numbers a streamed prompt after a stopped prompt and its reply before recording" do
    session[:messages] << { "role" => "user", "mid" => "old", "reply_stopped" => true, "app_name" => "FakeApp" }
    app = fake_app
    app.define_singleton_method(:api_request) do |_, rack, &block|
      block.call("type" => "user", "content" => rack[:messages].last.dup)
      [{ "choices" => [{ "message" => { "content" => "Done" }, "finish_reason" => "stop" }] }]
    end
    finish_turn(start_turn(app))
    frames = broadcasts.map { |json| JSON.parse(json) }.select { |frame| %w[user html].include?(frame["type"]) }
    expect(frames.map { |frame| frame["turn_number"] }).to eq([2, 2])
    expect(session[:messages].to_json).not_to include("turn_number")
  end

  it "says the answer is running, then done once it is recorded" do
    finish_turn(start_turn(fake_app))
    expect(states).to eq([{ "type" => "reply_state", "state" => "running", "request_id" => request_id },
                          { "type" => "reply_state", "state" => "finished", "outcome" => "done",
                            "request_id" => request_id }])
    expect(session[:messages].last["text"]).to eq("FINAL")
    expect(session[:messages].last).not_to have_key("_request_id")
  end

  it "takes nothing the chat agreed on, nor a text's version, from the page" do
    stub_const("APPS", { "FakeApp" => fake_app })
    forged = { "ground_changes" => [{ "op" => "remove" }], "text_rev" => "r1" }
    finish_turn(host.send(:handle_ws_streaming, nil, { "message" => "Hi", "app_name" => "FakeApp" }.merge(forged), session, queue))
    expect(session.to_json).not_to match(/ground_changes|text_rev/)
  end

  it "ends with no_reply when the provider gives no answer" do
    start_turn(fake_app(responses: [])).join
    expect(states.map { |s| [s["state"], s["outcome"]] }).to eq([["running", nil], ["finished", "no_reply"]])
  end

  def attempt(id = request_id)
    chat = session[:chat_id]
    caller = Monadic::Workbench::Caller.new(chat_id: chat, epoch: Monadic::Workspace::Chats.epoch(chat), request_id: id)
    Monadic::Workbench::Terminal.installing(caller)
  end

  context "after an installation attempt" do
    let(:tab) { SecureRandom.hex(10) }
    let(:chat) { session[:chat_id] }
    let(:saved) { [] }

    before do
      session[:_ws_generation] = 1
      Thread.current[:websocket_session_id] = tab
      WebSocketHelper.register_live_session(tab, session, 1)
      allow(host).to receive(:sync_session_state!) { saved << session[:messages].map(&:dup) }
      allow(Monadic::Workbench::Channel).to receive(:changed)
      chat
    end

    after do
      WebSocketHelper.unregister_live_session(tab, 1)
      WebSocketHelper.unregister_live_session(tab, 2)
      Thread.current[:websocket_session_id] = nil
      Monadic::Workbench::Terminal.forget(chat)
      Monadic::Utils::Privacy::Taint::LOCK.synchronize { Monadic::Utils::Privacy::Taint::CHATS.delete(chat) }
    end

    it "saves only the attempt on the stopped prompt, even with a later prompt" do
      thread = start_turn(fake_app { attempt })
      wait_for_answer_made(thread)
      session[:messages] << { "role" => "user", "request_id" => "later" }
      host.send(:stop_running_reply, thread, queue)
      thread.join
      expect(saved.last.first).to include("reply_stopped" => true, "workbench_installed" => true)
      expect(saved.last.last).not_to have_key("workbench_installed")
      expect(session[:messages].first.keys & Monadic::Workbench::Terminal::FIELDS).to eq(["workbench_installed"])
    end

    it "keeps a closing tab's attempt until another connection claims it" do
      expect(WebSocketHelper.claim_session_state(tab)).to eq(1)
      thread = start_turn(fake_app { attempt })
      wait_for_answer_made(thread)
      WebSocketHelper.unregister_live_session(tab, 1)
      host.send(:stop_running_reply, thread, queue)
      thread.join
      expect(saved.last.first).to include("workbench_installed" => true)
    end

    it "saves the attempt when there is no answer" do
      start_turn(fake_app(responses: []) { attempt }).join
      expect(saved.last.first).to include("workbench_installed" => true)
    end

    it "keeps the attempt only on a recorded answer" do
      finish_turn(start_turn(fake_app { attempt }))
      expect(session[:messages].last).to include("role" => "assistant", "workbench_installed" => true)
      expect(session[:messages].first).not_to have_key("workbench_installed")
    end

    it "keeps the attempt and identifies the failed prompt when the worker raises" do
      thread = start_turn(fake_app do
        Thread.current.report_on_exception = false
        attempt
        raise IOError
      end)
      expect { thread.join }.to raise_error(IOError)
      expect(saved.last.first).to include("workbench_installed" => true)
      error = broadcasts.map { |json| JSON.parse(json) }.find { |data| data["type"] == "error" }
      expect(error).to include("reply_request_id" => request_id, "failed_mid" => saved.last.first["mid"])
    end

    it "saves the mark of a stopped reply without an attempt" do
      thread = start_turn(fake_app)
      wait_for_answer_made(thread)
      host.send(:stop_running_reply, thread, queue)
      thread.join
      expect(saved.last.first).to include("reply_stopped" => true)
      expect(saved.last.first).not_to have_key("workbench_installed")
    end

    it "tells the page of a failure once, even when telling it fails" do
      allow(host).to receive(:send_error).and_raise(IOError)
      thread = start_turn(fake_app(responses: [{ "type" => "error", "content" => "boom" }]) { Thread.current.report_on_exception = false })
      expect { thread.join }.to raise_error(IOError)
      expect(host).to have_received(:send_error).once
    end

    ["stopped", "in another chat"].each do |state|
      it "sends no error for a worker that raises when #{state}" do
        app = Object.new
        app.define_singleton_method(:settings) { {} }
        app.define_singleton_method(:api_request) do |_role, rack|
          Thread.current.report_on_exception = false
          if state == "stopped"
            WebSocketHelper::Replies.find(rack[:messages].first["request_id"]).cancel!
          else
            rack[:chat_id] = Monadic::Workspace::Ids.generate(:chat)
          end
          raise IOError
        end
        expect { start_turn(app).join }.to raise_error(IOError)
        expect(broadcasts.count { |json| JSON.parse(json)["type"] == "error" }).to eq(0)
      end
    end

    it "does not mark a prompt for an ordinary run" do
      start_turn(fake_app(responses: []) do
        caller = Monadic::Workbench::Caller.new(chat_id: chat, epoch: Monadic::Workspace::Chats.epoch(chat), request_id: request_id)
        Monadic::Workbench::Terminal.record(caller, tool: "run_code", input: "x", folder: "", output: "ok")
      end).join
      expect(session[:messages].first.keys & Monadic::Workbench::Terminal::FIELDS).to be_empty
    end

    it "does not duplicate the mark if persistence fails after sealing" do
      thread = start_turn(fake_app { attempt })
      wait_for_answer_made(thread)
      allow(host).to receive(:sync_session_state!).and_raise(IOError)
      finish_turn(thread)
      expect(states.last["outcome"]).to eq("done")
      expect(session[:messages].last).to include("role" => "assistant", "workbench_installed" => true)
      expect(session[:messages].first).not_to have_key("workbench_installed")
    end

    it "keeps the attempt on the prompt when HTML delivery fails before recording" do
      allow(host).to receive(:send_or_broadcast) do |json, *_|
        raise IOError if JSON.parse(json)["type"] == "html"

        broadcasts << json
      end
      finish_turn(start_turn(fake_app { attempt }))
      expect(session[:messages].size).to eq(1)
      error = broadcasts.map { |json| JSON.parse(json) }.find { |data| data["type"] == "error" }
      expect(error).to include("reply_request_id" => request_id, "failed_mid" => saved.last.first["mid"])
      expect(saved.last.first).to include("workbench_installed" => true)
    end

    %i[tainted switched replaced claimed epoch other_request].each do |reason|
      it "leaves the prompt unmarked for #{reason}" do
        other = SecureRandom.hex(8)
        start_turn(fake_app(responses: []) do
          attempt(reason == :other_request ? other : request_id)
          case reason
          when :tainted then Monadic::Utils::Privacy::Taint.taint!(session)
          when :switched then session[:chat_id] = Monadic::Workspace::Ids.generate(:chat)
          when :replaced then WebSocketHelper.register_live_session(tab, session.dup, 2)
          when :claimed
            2.times { WebSocketHelper.claim_session_state(tab) }
          when :epoch then Monadic::Workspace::Chats.renew_epoch!(chat)
          end
        end).join
        expect(session[:messages].first).not_to have_key("workbench_installed")
      ensure
        Monadic::Workbench::Terminal.close(other)
      end
    end
  end

  it "blocks deletion during failure cleanup and accepts it at the finished notice" do
    session[:parameters]["app_name"] = "FakeApp"
    session[:_ws_generation] = 1
    tab = "tab-#{SecureRandom.hex(5)}"
    Thread.current[:websocket_session_id] = tab
    WebSocketHelper.register_live_session(tab, session, 1)
    notices = Queue.new
    resume = Queue.new
    sent = []
    allow(host).to receive(:send_to_client) { |_, data| sent << data }
    allow(host).to receive(:send_or_broadcast) do |json, *_|
      data = JSON.parse(json)
      if data["type"] == "error" || data["state"] == "finished"
        notices << data
        resume.pop
      end
    end
    thread = start_turn(fake_app(responses: [{ "type" => "error", "content" => "boom" }]) { attempt })
    error = Timeout.timeout(5) { notices.pop }
    mid = session[:messages].last.fetch("mid")
    expect(error).to include("failed_mid" => mid, "reply_request_id" => request_id)
    plan = { "message" => "DELETE_PLAN", "mid" => mid }
    host.handle_delete_message(nil, plan, thread: thread, queue: queue)
    expect(sent.last).to include("reason" => "busy")
    resume << true
    expect(Timeout.timeout(5) { notices.pop }).to include("state" => "finished", "outcome" => "no_reply")
    host.handle_delete_message(nil, plan, thread: thread, queue: queue)
    expect(sent.last).to include("ok" => true)
    expect(sent.last.fetch("options").last).to include(action: "delete", scope: "message", installed: true)
    obj = plan.merge("message" => "DELETE_APPLY", "action" => "delete", "scope" => "message", "plan" => sent.last.fetch("plan"))
    host.handle_delete_message(nil, obj, thread: thread, queue: queue)
    expect(sent.last).to include("ok" => true, "mids" => [mid])
    expect(session[:messages]).to be_empty
  ensure
    resume&.close
    thread&.join(5)
    WebSocketHelper.unregister_live_session(tab, 1)
    Thread.current[:websocket_session_id] = nil
  end

  it "ends with no_reply when the answer is an error" do
    start_turn(fake_app(responses: [{ "type" => "error", "content" => "boom" }])).join
    expect(states.map { |s| [s["state"], s["outcome"]] }).to eq([["running", nil], ["finished", "no_reply"]])
  end

  it "ends with no_reply when the answer is stopped (Cancel, a closed connection)" do
    gate = Queue.new
    thread = start_turn(fake_app { gate.pop })
    sleep 0.05 until thread.status == "sleep"
    thread.kill
    thread.join
    expect(states.map { |s| [s["state"], s["outcome"]] }).to eq([["running", nil], ["finished", "no_reply"]])
  end

  it "ends with no_reply once when the chat changes after the answer was queued" do
    thread = start_turn(fake_app)
    wait_for_answer_made(thread)
    session[:chat_id] = Monadic::Workspace::Ids.generate(:chat)
    finish_turn(thread)
    expect(states.map { |s| [s["state"], s["outcome"]] }).to eq([["running", nil], ["finished", "no_reply"]])
  end

  it "ends with no_reply when Cancel or Reset drops an answer still waiting in the queue" do
    thread = start_turn(fake_app)
    wait_for_answer_made(thread)
    host.send(:stop_running_reply, thread, queue)
    expect(queue).to be_empty
    expect(states.map { |s| [s["state"], s["outcome"]] }).to eq([["running", nil], ["finished", "no_reply"]])
  end

  it "ends once when the answer is stopped right away, before its thread ran" do
    10.times do
      broadcasts.clear
      thread = start_turn(fake_app)
      host.send(:stop_running_reply, thread, queue)
      thread.join
      finish_turn(nil)
      ends = states.select { |s| s["state"] == "finished" }
      expect(ends.size).to eq(1)
    end
  end

  it "ends once when Cancel stops the answer" do
    gate = Queue.new
    thread = start_turn(fake_app { gate.pop })
    host.send(:stop_reply_work, thread)
    thread.join
    expect(states.map { |s| [s["state"], s["outcome"]] }).to eq([["running", nil], ["finished", "no_reply"]])
  end

  it "starts nothing, and marks the refusal, when the message is not accepted" do
    allow(host).to receive(:sts_session_capable?).and_return(true)
    expect(start_turn(fake_app)).to be_nil
    expect(states).to be_empty
    refusal = broadcasts.map { |m| JSON.parse(m) }.find { |m| m["type"] == "error" }
    expect(refusal["not_accepted"]).to be(true)
  end

  it "ends once for an answer of several parts" do
    two = [{ "choices" => [{ "message" => { "content" => "ONE" }, "finish_reason" => "stop" }] },
           { "choices" => [{ "message" => { "content" => "TWO" }, "finish_reason" => "stop" }] }]
    finish_turn(start_turn(fake_app(responses: two)))
    expect(states.map { |s| [s["state"], s["outcome"]] }).to eq([["running", nil], ["finished", "done"]])
  end

  describe "AI User suggestion" do
    before do
      session[:messages] = [{ "role" => "user", "text" => "a" }, { "role" => "assistant", "text" => "b" }]
    end

    def ask(&during)
      allow(host).to receive(:process_ai_user) do
        during&.call
        { "type" => "ai_user", "content" => "next question" }
      end
      host.send(:handle_ws_ai_user_query, nil, { "contents" => { "request_id" => "q1", "params" => { "ai_user_provider" => "openai" } } }, session, nil)
    end

    it "is running while written and done once given, under an id of the server's own" do
      ask.join
      expect(states.map { |s| [s["state"], s["outcome"]] }).to eq([["running", nil], ["finished", "done"]])
      ids = states.map { |s| s["request_id"] }.uniq
      expect(ids.size).to eq(1)
      expect(ids.first).to match(/\Aai_user:\h{16}\z/)
    end

    it "ends with no_reply when it is stopped" do
      gate = Queue.new
      thread = ask { gate.pop }
      sleep 0.05 until thread.status == "sleep"
      thread.kill
      thread.join
      expect(states.map { |s| [s["state"], s["outcome"]] }).to eq([["running", nil], ["finished", "no_reply"]])
    end
  end

  it "ends with no_reply once when the chat changes while the answer runs" do
    finish_turn(start_turn(fake_app { session[:chat_id] = Monadic::Workspace::Ids.generate(:chat) }))
    expect(states.map { |s| [s["state"], s["outcome"]] }).to eq([["running", nil], ["finished", "no_reply"]])
  end

  describe "the user's operation of the chat's browser" do
    let(:operator) { MonadicSharedTools::BrowserOperator }
    let(:chat) { session[:chat_id] }

    before do
      operator.reset!
      operator.enabled = true
    end

    after do
      operator.reset!
      operator.enabled = true
    end

    it "is ended once the answer is accepted, before the page is told it runs, and given back when it ends" do
      op = operator.claim(chat, 1, Object.new)
      at_running = nil
      allow(host).to receive(:send_or_broadcast) do |msg, *_|
        broadcasts << msg
        at_running ||= [operator.accept?(chat, op), operator.replying?(chat)] if msg.include?('"running"')
      end
      during = nil
      finish_turn(start_turn(fake_app { during = operator.claim(chat, 1, Object.new) }))
      expect(at_running).to eq([false, true])
      expect(during).to eq(:replying)
      expect(operator.replying?(chat)).to be(false)
    end

    it "is given back when the answer ends without a reply" do
      start_turn(fake_app(responses: [])).join
      expect(operator.replying?(chat)).to be(false)
      expect(operator.claim(chat, 1, Object.new)).to be_a(Integer)
    end
  end
end

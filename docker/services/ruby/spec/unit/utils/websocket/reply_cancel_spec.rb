# frozen_string_literal: true

require "spec_helper"
require "json"
require "rack"
require_relative "../../../../lib/monadic/utils/websocket"
require_relative "../../../../lib/monadic/workspace"
require_relative "../../../../lib/monadic/utils/reply_cancel_server"

# Stopping an answer: by HTTP (the token given to its connection) while the
# read loop waits for it, or by the WebSocket Cancel. Whatever stops it, the
# answer ends once, its worker gives that end unless the answer was taken
# to be recorded, and what stops it waits until it has ended. The real
# streaming and HTML handlers; the provider is played by a fake app whose
# steps the examples hold and release.
RSpec.describe "Stopping an answer" do
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:broadcasts) { Queue.new }
  let(:queue) { Queue.new }
  let(:session) do
    { parameters: {}, messages: [], chat_id: Monadic::Workspace::Ids.generate(:chat), _ws_generation: 1 }
  end
  let(:tokens) { [] }

  before do
    WebSocketHelper::Replies.reset!
    allow(Monadic::History).to receive(:enabled?).and_return(false) if defined?(Monadic::History)
    allow(host).to receive(:send_or_broadcast) { |msg, *_| broadcasts << msg }
    allow(host).to receive(:initialize_token_counting).and_return(nil)
    allow(host).to receive(:sts_session_capable?).and_return(false)
    allow(host).to receive(:detect_language).and_return("en")
    allow(WebSocketHelper).to receive(:send_to_connection) do |tab, generation, json, chat_id:|
      tokens << JSON.parse(json).merge("tab" => tab, "generation" => generation, "chat" => chat_id)
      true
    end
    Thread.current[:rack_session] = session
    Thread.current[:websocket_session_id] = "tab-1"
  end

  after do
    Thread.current[:rack_session] = nil
    Thread.current[:websocket_session_id] = nil
  end

  # A provider call that says it began (began) and goes on when released.
  def held_app(began:, release:, responses: nil)
    Object.new.tap do |app|
      app.define_singleton_method(:api_request) do |_role, _session, &block|
        block.call({ "type" => "fragment", "content" => "Hello" })
        began << true
        release.pop
        responses || [{ "choices" => [{ "message" => { "content" => "FINAL" }, "finish_reason" => "stop" }] }]
      end
      app.define_singleton_method(:settings) { {} }
    end
  end

  def start_turn(app)
    stub_const("APPS", { "FakeApp" => app })
    host.send(:handle_ws_streaming, nil, { "message" => "Hi", "app_name" => "FakeApp" }, session, queue)
  end

  def sent
    list = []
    list << JSON.parse(broadcasts.pop) until broadcasts.empty?
    list
  end

  def ends(list)
    list.select { |m| m["type"] == "reply_state" && m["state"] == "finished" }.map { |m| m["outcome"] }
  end

  def http_cancel(token, env = {})
    app = Monadic::Utils::ReplyCancelServer.new(->(_env) { [200, {}, ["app"]] })
    app.call(Rack::MockRequest.env_for("/reply/cancel/#{token}", { method: "POST", "HTTP_SEC_FETCH_SITE" => "same-origin" }.merge(env)))
  end

  def assistant_texts
    session[:messages].select { |m| m["role"] == "assistant" }.map { |m| m["text"] }
  end

  describe "the token" do
    it "is given to the connection the answer runs for only, with the answer it stops" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      expect(tokens.size).to eq(1)
      expect(tokens.first).to include("type" => "reply_cancel", "tab" => "tab-1", "generation" => 1,
                                      "chat" => session[:chat_id], "request_id" => thread[:reply_request_id])
      expect(tokens.first["token"]).to match(WebSocketHelper::Replies::TOKEN)
      release << true
      wait_for_answer_made(thread)
      host.send(:handle_ws_html, nil, {}, session, thread, queue)
      expect(WebSocketHelper::Replies.by_token(tokens.first["token"])).to be_nil
    end

    it "is not given past the limit, and the answers that have one keep it" do
      stub_const("WebSocketHelper::Replies::TOKENS", 1)
      _first, first_token = WebSocketHelper::Replies.open(request_id: "r1", chat_id: "c", tab: "t", generation: 1)
      second, second_token = WebSocketHelper::Replies.open(request_id: "r2", chat_id: "c", tab: "t", generation: 1)
      expect(first_token).not_to be_nil
      expect(second_token).to be_nil
      expect(WebSocketHelper::Replies.find("r2")).to equal(second)
      expect(WebSocketHelper::Replies.by_token(first_token)).not_to be_nil
    end

    it "goes with the connection it was given to" do
      _handle, token = WebSocketHelper::Replies.open(request_id: "r1", chat_id: "c", tab: "t", generation: 1)
      WebSocketHelper::Replies.forget_tokens("t", 2)
      expect(WebSocketHelper::Replies.by_token(token)).not_to be_nil
      WebSocketHelper::Replies.forget_tokens("t", 1)
      expect(WebSocketHelper::Replies.by_token(token)).to be_nil
    end
  end

  describe "by HTTP" do
    it "stops an answer still being written: what was written is kept, it ends once, and the HTML wait is over" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      html = Thread.new do
        Thread.current[:rack_session] = session
        host.send(:handle_ws_html, nil, {}, session, thread, queue)
      end
      status, = http_cancel(tokens.first["token"])
      expect(status).to eq(204)
      expect(html.join(5)).not_to be_nil
      expect(thread.join(5)).not_to be_nil
      expect(thread[:reply_handle]).to be_ended
      expect(assistant_texts).to eq(["Hello"])
      expect(ends(sent)).to eq(["no_reply"])
    end

    it "stops an answer made and not yet taken, with no HTML, Cancel or close after it" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      release << true
      wait_for_answer_made(thread)
      http_cancel(tokens.first["token"])
      expect(thread.join(5)).not_to be_nil
      expect(ends(sent)).to eq(["no_reply"])
      expect(WebSocketHelper::Replies.by_token(tokens.first["token"])).to be_nil
      # What is left in the queue is not recorded again when the HTML comes later.
      host.send(:handle_ws_html, nil, {}, session, thread, queue)
      expect(assistant_texts).to eq(["FINAL"])
      expect(ends(sent)).to eq([])
    end

    it "does not stop an answer already taken to be recorded" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      release << true
      wait_for_answer_made(thread)
      handle = thread[:reply_handle]
      expect(handle.take_for_saving).to be(true)
      expect(handle.cancel!).to eq([nil, []])
      expect(handle).not_to be_cancelled
    end

    it "answers the same not found for what it does not take" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      token = tokens.first["token"]
      expect(http_cancel(token, method: "GET").first).to eq(404)
      expect(http_cancel(token, "HTTP_SEC_FETCH_SITE" => "cross-site").first).to eq(404)
      expect(http_cancel(token, input: "x").first).to eq(404)
      expect(http_cancel(token, "HTTP_TRANSFER_ENCODING" => "chunked").first).to eq(404)
      expect(http_cancel("x" * 43).first).to eq(404)
      expect(http_cancel("short").first).to eq(404)
      expect(thread[:reply_handle]).not_to be_cancelled
      release << true
      wait_for_answer_made(thread)
      host.send(:handle_ws_html, nil, {}, session, thread, queue)
      expect(http_cancel(token).first).to eq(404)
    end

    it "passes on what is not its own" do
      app = Monadic::Utils::ReplyCancelServer.new(->(_env) { [200, {}, ["app"]] })
      expect(app.call(Rack::MockRequest.env_for("/reply/other", method: "POST")).first).to eq(200)
    end
  end

  describe "what an answer made" do
    it "is recorded whole when it is taken, and ends once" do
      two = [{ "choices" => [{ "message" => { "content" => "ONE" }, "finish_reason" => "stop" }] },
             { "choices" => [{ "message" => { "content" => "TWO" }, "finish_reason" => "stop" }] }]
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release, responses: two))
      release << true
      wait_for_answer_made(thread)
      expect(queue.size).to eq(1)
      host.send(:handle_ws_html, nil, {}, session, thread, queue)
      expect(assistant_texts).to eq(%w[ONE TWO])
      expect(ends(sent)).to eq(["done"])
      expect(thread.join(5)).not_to be_nil
    end

    it "lets its worker go when it was recorded and ended before the worker came to wait" do
      handle = WebSocketHelper::ReplyHandle.new(request_id: "r", chat_id: "c", tab: "t", generation: 1)
      handle.attach(Thread.current)
      handle.begin!
      handle.answer! { nil }
      expect(handle.take_for_saving).to be(true)
      handle.end!
      waiter = Thread.new { handle.await_handoff }
      expect(waiter.join(2)).not_to be_nil
    end

    it "puts nothing in the queue when there is nothing, and ends without an answer" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release, responses: []))
      release << true
      expect(thread.join(5)).not_to be_nil
      expect(queue).to be_empty
      expect(ends(sent)).to eq(["no_reply"])
    end

    it "is put in the queue all or not at all against a Cancel" do
      handle = WebSocketHelper::ReplyHandle.new(request_id: "r", chat_id: "c", tab: "t", generation: 1)
      handle.attach(Thread.current)
      expect(handle.begin!).to be(true)
      handle.cancel!
      put = false
      expect(handle.answer! { put = true }).to be(false)
      expect(put).to be(false)
    end
  end

  describe "an answer that could not be recorded" do
    # A response the HTML handler fails on while recording it.
    let(:broken) { { "choices" => [{ "message" => { "content" => "BAD" }, "finish_reason" => "stop" }] } }
    let(:good) { { "choices" => [{ "message" => { "content" => "GOOD" }, "finish_reason" => "stop" }] } }

    before do
      allow(host).to receive(:detect_language) do |text|
        raise ArgumentError, "not recorded" if text.include?("BAD")

        "en"
      end
    end

    def made(responses)
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release, responses: responses))
      release << true
      wait_for_answer_made(thread)
      thread
    end

    it "ends once without an answer when none of it could be recorded" do
      thread = made([broken, broken])
      host.send(:handle_ws_html, nil, {}, session, thread, queue)
      expect(assistant_texts).to eq([])
      expect(ends(sent)).to eq(["no_reply"])
      expect(thread.join(5)).not_to be_nil
      expect(WebSocketHelper::Replies.find(thread[:reply_request_id])).to be_nil
    end

    it "ends once as answered when part of it was recorded" do
      thread = made([broken, good])
      host.send(:handle_ws_html, nil, {}, session, thread, queue)
      expect(assistant_texts).to eq(["GOOD"])
      expect(ends(sent)).to eq(["done"])
      expect(thread.join(5)).not_to be_nil
    end

    it "ends once even when an error leaves the HTML handler" do
      thread = made([broken])
      allow(host).to receive(:send_error).and_raise(IOError, "connection gone")
      expect { host.send(:handle_ws_html, nil, {}, session, thread, queue) }.to raise_error(IOError)
      expect(ends(sent)).to eq(["no_reply"])
      expect(thread.join(5)).not_to be_nil
      expect(WebSocketHelper::Replies.find(thread[:reply_request_id])).to be_nil
    end
  end

  describe "a Cancel against the steps that cannot be split" do
    let(:handle) { WebSocketHelper::ReplyHandle.new(request_id: "r", chat_id: "c", tab: "t", generation: 1) }
    let(:worker) { Thread.new { sleep } }

    before do
      handle.attach(worker)
      handle.begin!
    end

    after { worker.kill }

    it "waits while the answer is put in the queue, and then does not stop the worker that put it" do
      inside = Queue.new
      go_on = Queue.new
      putting = Thread.new do
        handle.answer! do
          inside << true
          go_on.pop
        end
      end
      inside.pop
      cancelling = Thread.new { handle.cancel! }
      expect(cancelling.join(0.2)).to be_nil
      go_on << true
      expect(putting.value).to be(true)
      thread, = cancelling.value
      expect(thread).to be_nil
      expect(handle.cancelled?).to be(true)
      expect(handle.take_for_saving).to be(false)
    end

    it "puts nothing in the queue once cancelled first" do
      thread, = handle.cancel!
      expect(thread).to be(worker)
      put = false
      expect(handle.answer! { put = true }).to be(false)
      expect(put).to be(false)
    end

    it "does not cancel an answer taken to be recorded, and an answer cancelled is not taken" do
      handle.answer! { nil }
      expect(handle.take_for_saving).to be(true)
      expect(handle.cancel!).to eq([nil, []])
      expect(handle.cancelled?).to be(false)

      other = WebSocketHelper::ReplyHandle.new(request_id: "s", chat_id: "c", tab: "t", generation: 1)
      other.attach(worker)
      other.begin!
      other.answer! { nil }
      other.cancel!
      expect(other.take_for_saving).to be(false)
    end
  end

  describe "an answer cancelled before its worker began" do
    it "does nothing and ends once" do
      handle = WebSocketHelper::ReplyHandle.new(request_id: "r", chat_id: "c", tab: "t", generation: 1)
      handle.cancel!
      handle.attach(Thread.current)
      expect(handle.begin!).to be(false)
      expect(handle.worker_owns_end!).to be(true)
    end

    it "is ended by its worker, never begun, when an error came before the worker was attached" do
      handles = []
      workers = []
      allow(WebSocketHelper::ReplyHandle).to receive(:new).and_wrap_original do |make, **args|
        make.call(**args).tap do |made|
          handles << made
          tries = 0
          allow(made).to receive(:attach).and_wrap_original do |attach, thread|
            workers << thread
            tries += 1
            raise IOError, "connection gone" if tries == 1

            attach.call(thread)
          end
        end
      end
      began = Queue.new
      expect { start_turn(held_app(began: began, release: Queue.new)) }.to raise_error(IOError)
      handle = handles.first
      expect(workers.first.join(5)).not_to be_nil
      expect(handle.ended?).to be(true)
      expect(handle.cancelled?).to be(true)
      expect(began).to be_empty
      expect(ends(sent)).to eq(["no_reply"])
      expect(WebSocketHelper::Replies.find(handle.request_id)).to be_nil
      token = tokens.find { |t| t["request_id"] == handle.request_id }["token"]
      expect(WebSocketHelper::Replies.by_token(token)).to be_nil
    end

    it "is ended where it was made when its worker could not be made" do
      allow(Thread).to receive(:new).and_raise(ThreadError, "no thread")
      began = Queue.new
      release = Queue.new
      expect { start_turn(held_app(began: began, release: release)) }.to raise_error(ThreadError)
      expect(ends(sent)).to eq(["no_reply"])
      request_id = session[:messages].find { |m| m["role"] == "user" }["request_id"]
      expect(WebSocketHelper::Replies.find(request_id)).to be_nil
    end
  end

  describe "by the WebSocket Cancel" do
    it "waits until the answer ended, past the time it notes" do
      stub_const("WebSocketHelper::REPLY_STOP_WAIT", 0.05)
      notes = []
      allow(Monadic::Utils::ExtraLogger).to receive(:log) { |&b| notes << b.call }
      handle = WebSocketHelper::ReplyHandle.new(request_id: "r", chat_id: "c", tab: "t", generation: 1)
      # A worker whose own end is held: stopped, it ends only when let go.
      worker = Thread.new do
        handle.begin!
        sleep
      ensure
        Thread.handle_interrupt(Object => :never) { sleep 0.01 until Thread.current[:let_go] }
      end
      handle.attach(worker)
      sleep 0.01 until handle.phase == :running
      stopped = Thread.new { WebSocketHelper::Replies.stop_and_settle(handle) }
      sleep 0.2
      expect(stopped).to be_alive
      worker[:let_go] = true
      worker.join(5)
      handle.end!
      expect(stopped.join(5)).not_to be_nil
      expect(notes.grep(/still stopping/).size).to eq(1)
      expect(notes.grep(/ended after a stop/).size).to eq(1)
      expect(notes.join).not_to include("token")
    end

    it "stops the answer still being written and records nothing" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      host.send(:stop_reply_work, thread)
      expect(thread).not_to be_alive
      expect(thread[:reply_handle]).to be_ended
      expect(ends(sent)).to eq(["no_reply"])
    end

    it "drops an answer made and not yet taken, waiting for its worker to end it" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      release << true
      wait_for_answer_made(thread)
      host.send(:stop_running_reply, thread, queue)
      expect(queue).to be_empty
      expect(thread).not_to be_alive
      expect(ends(sent)).to eq(["no_reply"])
    end

    it "lets a message sent after it start a new answer" do
      began = Queue.new
      release = Queue.new
      first = start_turn(held_app(began: began, release: release))
      began.pop
      host.send(:stop_reply_work, first)
      sent
      second = start_turn(held_app(began: began, release: release))
      began.pop
      expect(host.send(:reply_busy?, second)).to be(true)
      release << true
      wait_for_answer_made(second)
      expect(host.send(:reply_busy?, second)).to be(false)
      host.send(:handle_ws_html, nil, {}, session, second, queue)
      expect(assistant_texts).to eq(["FINAL"])
    end
  end

  describe "the reply a chat begins with" do
    it "is not asked for again while it runs for another connection of the chat, and can be once it ended" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      copied = session.merge(_ws_generation: 2)
      other = session.merge(chat_id: Monadic::Workspace::Ids.generate(:chat))
      told = []
      allow(WebSocketHelper).to receive(:write_to) { |connection, json| told << [connection, JSON.parse(json)] }
      sent
      refused = ->(obj, rack) { host.send(:first_reply_refused?, :second, obj, rack) }
      expect(refused.call({ "app_name" => "FakeApp" }, copied)).to be(true)
      expect(told).to eq([[:second, { "type" => "error", "content" => "answer_still_running", "not_accepted" => true }]])
      expect(sent).to eq([])
      expect(refused.call({ "message" => "Hi" }, copied)).to be(false)
      expect(refused.call({ "message" => true }, copied)).to be(false)
      expect(refused.call({ "message" => "", "images" => [{ "title" => "a.png" }] }, copied)).to be(false)
      expect(refused.call({}, other)).to be(false)
      host.send(:stop_reply_work, thread)
      expect(refused.call({}, copied)).to be(false)
      expect(told.length).to eq(1)
    end

    it "is looked at before a request starts a reply" do
      source = File.read(File.expand_path("../../../../lib/monadic/utils/websocket.rb", __dir__))
      expect(source).to match(/next if first_reply_refused\?\(connection, obj, session\)\n(?:(?!\bwhen\b).)*started = handle_ws_streaming\(/m)
    end
  end

  describe "what waits for an answer" do
    it "a suggestion is not written for an answer that was cancelled" do
      session[:messages] = [{ "role" => "user", "text" => "a" }, { "role" => "assistant", "text" => "b" }]
      allow(host).to receive(:process_ai_user).and_return({ "type" => "ai_user", "content" => "next" })
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      suggestion = host.send(:handle_ws_ai_user_query, nil, { "contents" => { "request_id" => "q1", "params" => { "ai_user_provider" => "openai" } } },
                             session, thread)
      http_cancel(tokens.first["token"])
      expect(suggestion.join(5)).not_to be_nil
      expect(sent.map { |m| m["type"] }).not_to include("ai_user")
      expect(host).not_to have_received(:process_ai_user)
    end

    it "Play waits for the answer and leaves it for the HTML to record" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      allow(host).to receive(:start_tts_playback)
      play = Thread.new { host.send(:handle_ws_play_tts, nil, { "text" => "x", "tts_provider" => "webspeech" }, session, thread) }
      release << true
      expect(play.join(5)).not_to be_nil
      host.send(:handle_ws_html, nil, {}, session, thread, queue)
      expect(assistant_texts).to eq(["FINAL"])
      expect(ends(sent)).to eq(["done"])
    end
  end

  describe "speech for an answer" do
    let(:handle) { WebSocketHelper::ReplyHandle.new(request_id: "r", chat_id: "c", tab: "t", generation: 1) }

    it "is not started once the answer was cancelled" do
      handle.cancel!
      spoken = false
      host.send(:start_reply_speech, handle) { spoken = true }
      sleep 0.05
      expect(spoken).to be(false)
    end

    it "names the answer it is for, so the page can drop what comes for one it stopped" do
      began = Queue.new
      release = Queue.new
      stub_const("APPS", { "FakeApp" => held_app(began: began, release: release) })
      obj = { "message" => "Hi", "app_name" => "FakeApp", "auto_speech" => true, "tts_provider" => "webspeech" }
      # As the app holds it (a number), whatever the config file says.
      allow(CONFIG).to receive(:[]).and_call_original
      allow(CONFIG).to receive(:[]).with("AUTO_TTS_MAX_BYTES").and_return(400)
      thread = host.send(:handle_ws_streaming, nil, obj, session, queue)
      release << true
      frames = []
      Timeout.timeout(5) do
        frames << JSON.parse(broadcasts.pop) until frames.any? { |f| f["type"] == "tts_complete" }
      end
      request_id = frames.find { |f| f["type"] == "reply_state" && f["state"] == "running" }["request_id"]
      speech = frames.select { |f| %w[web_speech tts_complete].include?(f["type"]) }
      expect(speech.map { |f| f["type"] }).to eq(%w[web_speech tts_complete])
      expect(speech.map { |f| f["reply_speech"] }).to all(eq(request_id))
      WebSocketHelper::Replies.cancel(WebSocketHelper::Replies.find(request_id))
      expect(thread.join(5)).not_to be_nil
    end

    it "is not started in a chat that hides its words with a word table" do
      words = Monadic::Utils::Privacy::Words
      words.start!(session).confirm!('Ada Lovelace', 'PERSON')
      app = Object.new.tap do |a|
        a.define_singleton_method(:api_request) do |_role, _session, &block|
          block.call({ "type" => "fragment", "content" => "Hello <<PERSON_1>> and Ada Lovelace." })
          [{ "choices" => [{ "message" => { "content" => "FINAL" }, "finish_reason" => "stop" }] }]
        end
        a.define_singleton_method(:settings) { {} }
      end
      stub_const("APPS", { "FakeApp" => app })
      allow(host).to receive(:start_tts_playback)
      obj = { "message" => "Hi", "app_name" => "FakeApp", "auto_speech" => true, "tts_provider" => "webspeech" }
      thread = host.send(:handle_ws_streaming, nil, obj, session, queue)
      wait_for_answer_made(thread)
      host.send(:handle_ws_html, nil, {}, session, thread, queue)
      expect(thread.join(5)).not_to be_nil
      expect(host).not_to have_received(:start_tts_playback)
      expect(sent.map { |m| m["type"] }).not_to include("web_speech", "tts_complete")
    ensure
      host.send(:stop_reply_work, thread) if thread
      words::LOCK.synchronize { words::TABLES.clear }
    end

    describe "read before a tool that takes a while" do
      # An app that writes before, calls tool, and writes after.
      def maker_app(before:, tool:, after:, says: "", clears: false)
        Object.new.tap do |app|
          app.define_singleton_method(:api_request) do |_role, _session, &block|
            block.call({ "type" => "fragment", "content" => before }) unless before.empty?
            block.call({ "type" => "tool_executing", "content" => tool })
            block.call({ "type" => "tool_says", "content" => says }) if says
            block.call({ "type" => "clear_fragments" }) if clears
            block.call({ "type" => "fragment", "content" => after }) unless after.empty?
            [{ "choices" => [{ "message" => { "content" => before + after }, "finish_reason" => "stop" }] }]
          end
          app.define_singleton_method(:settings) { {} }
        end
      end

      # The speech frames of a turn, up to the end of its last speech.
      def speech_of(app, auto: true, limit: 400, provider: "webspeech", instructions: false)
        allow(Monadic::Utils::TtsMarkerVocabulary).to receive(:instruction_capable?).and_return(true) if instructions
        allow(CONFIG).to receive(:[]).and_call_original
        allow(CONFIG).to receive(:[]).with("AUTO_TTS_MAX_BYTES").and_return(limit)
        stub_const("APPS", { "FakeApp" => app })
        obj = { "message" => "Hi", "app_name" => "FakeApp", "auto_speech" => auto, "tts_provider" => provider }
        thread = host.send(:handle_ws_streaming, nil, obj, session, queue)
        frames = []
        over = ->(f) { auto ? f["type"] == "tts_complete" && !f["reply_continues"] : f["type"] == "streaming_complete" }
        Timeout.timeout(5) { frames << JSON.parse(broadcasts.pop) until frames.any?(&over) }
        frames
      ensure
        host.send(:stop_reply_work, thread) if thread
      end

      def said(frames)
        frames.select { |f| f["type"] == "web_speech" }.map { |f| [f["content"].strip, f["reply_continues"] == true] }
      end

      it "is what was written so far, and the end of the answer reads only the rest" do
        frames = speech_of(maker_app(before: "I will make a cat.", tool: "create_video", after: " Here it is."))
        expect(said(frames)).to eq([["I will make a cat.", true], ["Here it is.", false]])
        expect(frames.select { |f| f.key?("reply_continues") }.map { |f| f["type"] }).to eq(%w[web_speech tts_complete])
      end

      it "leaves the rest when the text before the tool was cleared" do
        frames = speech_of(maker_app(before: "I will make a cat.", tool: "create_music", after: "Here it is.", clears: true))
        expect(said(frames)).to eq([["I will make a cat.", true], ["Here it is.", false]])
      end

      it "is the sentence of the tool's call when nothing was written, shown and kept with the answer" do
        frames = speech_of(maker_app(before: "", tool: "create_video", says: "A cat, then.", after: "Here it is."))
        expect(said(frames)).to eq([["A cat, then.", true], ["Here it is.", false]])
        expect(frames.select { |f| f["type"] == "fragment" }.map { |f| f["content"] }).to eq(["A cat, then.", "\n\nHere it is."])
        expect(frames.map { |f| f["type"] }).not_to include("tool_says")
        answer = Timeout.timeout(5) { queue.pop }
        expect(answer.dig("responses", 0, "choices", 0, "message", "content")).to eq("A cat, then.\n\nHere it is.")
      end

      # The pieces of text the page was sent, of an app that gives these.
      def shown_of(*pieces)
        app = Object.new
        app.define_singleton_method(:api_request) do |_role, _session, &block|
          pieces.each { |piece| block.call(piece) }
          [{ "choices" => [{ "message" => { "content" => "Done." }, "finish_reason" => "stop" }] }]
        end
        app.define_singleton_method(:settings) { {} }
        speech_of(app, auto: false).select { |f| f["type"] == "fragment" }.map { |f| f["content"] }
      end

      it "parts the sentence from the text after it once that has words" do
        said = { "type" => "tool_says", "content" => "A cat, then." }
        text = ->(content, **rest) { { "type" => "fragment", "content" => content }.merge(rest.transform_keys(&:to_s)) }
        expect(shown_of(said, text.("\n"), text.("Here"), text.(" it is."))).to eq(["A cat, then.", "\n", "\n\nHere", " it is."])
        expect(shown_of(said, text.("Here", is_first: true))).to eq(["A cat, then.", "Here"])
        expect(shown_of(said, { "type" => "clear_fragments" }, text.("Here"))).to eq(["A cat, then.", "Here"])
      end

      it "parts the sentence also from a text held back to the end of the reply" do
        app = maker_app(before: "", tool: "create_video", says: "A cat, then.", after: "<<")
        frames = speech_of(app, instructions: true)
        expect(frames.select { |f| f["type"] == "fragment" }.map { |f| f["content"] }).to eq(["A cat, then.", "\n\n<<"])
      end

      it "shows and reads no directive the model writes again after the tool" do
        directive = "<<TTS:Voice: warm.\nPacing: steady.>>"
        app = maker_app(before: "#{directive}I will make a cat.", tool: "create_video", after: "#{directive}Here it is.")
        frames = speech_of(app, provider: "webspeech", instructions: true)
        shown = frames.select { |f| f["type"] == "fragment" }.map { |f| f["content"] }.join
        expect(shown).to eq("I will make a cat.\n\nHere it is.")
        expect(said(frames)).to eq([["I will make a cat.", true], ["Here it is.", false]])

        app = maker_app(before: "#{directive}I will look.", tool: "tavily_search", says: nil, after: "#{directive}Done.")
        expect(said(speech_of(app, instructions: true))).to eq([["I will look. Done.", false]])
      end

      it "reads the line of a reply that made an image in the language of the page, without the path" do
        offer = Monadic::Workbench::Offer
        session[:parameters]["ui_language"] = "de"
        line = offer.reply_text(Struct.new(:path, :notice).new("a/b.jpg", nil))
        frames = speech_of(maker_app(before: "", tool: "create_image", says: "A cat, then.", after: line))
        expect(said(frames)).to eq([["A cat, then.", true], [offer::SPOKEN["de"], false]])
      end

      it "ends the speech when nothing follows the tool" do
        frames = speech_of(maker_app(before: "I will make a cat.", tool: "create_image", after: ""))
        expect(said(frames)).to eq([["I will make a cat.", true]])
        expect(frames.last).to include("type" => "tts_complete", "total_segments" => 0)
      end

      it "is left for the end before any other tool, with nothing written, or past the limit" do
        frames = speech_of(maker_app(before: "I will look.", tool: "tavily_search", after: " Done.", says: nil))
        expect(said(frames)).to eq([["I will look. Done.", false]])
        frames = speech_of(maker_app(before: "", tool: "create_video", after: "Done."))
        expect(said(frames)).to eq([["Done.", false]])
        frames = speech_of(maker_app(before: "I will make a cat.", tool: "create_video", after: " Done."), limit: 10)
        expect(said(frames).map(&:last)).to eq([false])
      end

      # What a turn asks to be read: the arguments of each speech, to its end.
      def readings_of(app, count:, auto: true)
        allow(CONFIG).to receive(:[]).and_call_original
        allow(CONFIG).to receive(:[]).with("AUTO_TTS_MAX_BYTES").and_return(100)
        allow(Monadic::Utils::TtsMarkerVocabulary).to receive(:instruction_capable?).and_return(true)
        asked = Queue.new
        allow(host).to receive(:start_tts_playback) { |**args| asked << args && nil }
        allow(host).to receive(:start_reply_speech).and_call_original
        allow(host).to receive(:stop_tts_threads).and_call_original
        stub_const("APPS", { "FakeApp" => app })
        obj = { "message" => "Hi", "app_name" => "FakeApp", "auto_speech" => auto, "tts_provider" => "webspeech" }
        thread = host.send(:handle_ws_streaming, nil, obj, session, queue)
        wait_for_answer_made(thread)
        readings = Array.new(count) { Timeout.timeout(5) { asked.pop } }
        sleep 0.05 if count.zero?
        expect(asked).to be_empty
        readings
      ensure
        host.send(:stop_reply_work, thread) if thread
      end

      it "is not read with reading aloud off, nor is anything else" do
        app = maker_app(before: "I will make a cat.", tool: "create_video", after: " Done.")
        expect(readings_of(app, count: 0, auto: false)).to eq([])
        expect(host).not_to have_received(:start_reply_speech)
      end

      it "leaves the rest what the limit of the answer has left, spoken the same way" do
        app = maker_app(before: "<<TTS:warm>>I will make a cat.", tool: "create_video", after: " Done.")
        first, rest = readings_of(app, count: 2)
        expect(first).to include(text: "I will make a cat.", instructions: "warm", reply_continues: true)
        expect(rest).to include(text: "Done.", instructions: "warm", max_bytes: 100 - "I will make a cat.".bytesize)
      end

      it "stops the speech of the answer before it once, and not its own" do
        before = Thread.new { sleep }
        host.instance_variable_set(:@tts_thread, before)
        readings_of(maker_app(before: "I will make a cat.", tool: "create_video", after: " Done."), count: 2)
        expect(before.join(5)).not_to be_nil
        expect(host).to have_received(:stop_tts_threads).with("a new answer").once
      end

      it "is held, as the rest is, to the chat it began in" do
        begun = Queue.new
        allow(CONFIG).to receive(:[]).and_call_original
        allow(CONFIG).to receive(:[]).with("AUTO_TTS_MAX_BYTES").and_return(400)
        allow(host).to receive(:start_reply_speech) do |_handle, over:, **|
          begun << over
          Thread.new {}
        end
        stub_const("APPS", { "FakeApp" => maker_app(before: "I will make a cat.", tool: "create_video", after: " Done.") })
        obj = { "message" => "Hi", "app_name" => "FakeApp", "auto_speech" => true, "tts_provider" => "webspeech" }
        thread = host.send(:handle_ws_streaming, nil, obj, session, queue)
        overs = Array.new(2) { Timeout.timeout(5) { begun.pop } }
        expect(overs.map(&:call)).to eq([false, false])
        session[Monadic::Workspace::Chats::SESSION_KEY] = Monadic::Workspace::Ids.generate(:chat)
        expect(overs.map(&:call)).to all(be(true))
      ensure
        host.send(:stop_reply_work, thread) if thread
      end

      it "is the last that is read when the user stops the reading after it was sent" do
        release = Queue.new
        app = Object.new.tap do |a|
          a.define_singleton_method(:api_request) do |_role, _session, &block|
            block.call({ "type" => "fragment", "content" => "I will make a cat." })
            block.call({ "type" => "tool_says", "content" => "" })
            release.pop
            block.call({ "type" => "fragment", "content" => " Done." })
            [{ "choices" => [{ "message" => { "content" => "I will make a cat. Done." }, "finish_reason" => "stop" }] }]
          end
          a.define_singleton_method(:settings) { {} }
        end
        allow(CONFIG).to receive(:[]).and_call_original
        allow(CONFIG).to receive(:[]).with("AUTO_TTS_MAX_BYTES").and_return(400)
        stub_const("APPS", { "FakeApp" => app })
        obj = { "message" => "Hi", "app_name" => "FakeApp", "auto_speech" => true, "tts_provider" => "webspeech" }
        thread = host.send(:handle_ws_streaming, nil, obj, session, queue)
        frames = []
        Timeout.timeout(5) { frames << JSON.parse(broadcasts.pop) until frames.any? { |f| f["type"] == "tts_complete" } }
        host.send(:handle_ws_stop_tts, nil, {}, session)
        release << true
        wait_for_answer_made(thread)
        sleep 0.05
        expect(said(frames + sent)).to eq([["I will make a cat.", true]])
      ensure
        host.send(:stop_reply_work, thread) if thread
      end

      it "tells no error when it fails: the page would take the answer for over" do
        speaking = lambda do |text, **|
          text.include?("cat") ? { "type" => "error", "content" => "no speech" } : { "type" => "audio", "content" => "QQ==" }
        end
        allow(host).to receive(:tts_api_request, &speaking)
        audio = Queue.new
        allow(WebSocketHelper).to receive(:send_audio_to_session) { |json, _| audio << JSON.parse(json) }
        errors = []
        allow(host).to receive(:send_error) { |content, *_| errors << content }
        speech_of(maker_app(before: "I will make a cat.", tool: "create_video", after: " Done."), provider: "elevenlabs-v3")
        expect(errors).to eq([])
        expect(audio.pop).not_to have_key("reply_continues")
        expect(audio).to be_empty
      end
    end

    describe "after another of the same answer" do
      let(:started) { Queue.new }
      let(:go_on) { Queue.new }

      def first_speech
        host.send(:start_reply_speech, handle) do
          thread = Thread.new { go_on.pop }
          host.instance_variable_set(:@tts_thread, thread)
          started << thread
          thread
        end
      end

      it "waits until that one was sent" do
        first = first_speech
        started.pop
        second = host.send(:start_reply_speech, handle, after: first) { started << :second }
        sleep 0.05
        expect(started).to be_empty
        go_on << true
        expect(second.join(5)).not_to be_nil
        expect(started.pop).to eq(:second)
      end

      it "is not started when it is over by then" do
        first = first_speech
        started.pop
        over = false
        second = host.send(:start_reply_speech, handle, after: first, over: -> { over }) { started << :second }
        first.join(5)
        over = true
        go_on << true
        expect(second.join(5)).not_to be_nil
        expect(started).to be_empty
      end

      it "is not started when the answer was cancelled meanwhile" do
        first = first_speech
        speech = started.pop
        second = host.send(:start_reply_speech, handle, after: first) { started << :second }
        first.join(5)
        WebSocketHelper::Replies.cancel(handle)
        expect(speech.join(5)).not_to be_nil
        expect(second.join(5)).not_to be_nil
        expect(started).to be_empty
      end
    end

    it "played by hand names no answer" do
      host.send(:start_tts_playback, text: "Hello there.", provider: "webspeech", voice: nil, speed: 1,
                                     response_format: "mp3", language: "en", manual_play: true, ws_session_id: "tab-1")
      frames = sent
      expect(frames.map { |f| f["type"] }).to include("web_speech", "tts_complete")
      expect(frames).to all(satisfy { |f| !f.key?("reply_speech") })
    end

    it "made after the stop, while its start was held up, is stopped, and the stop does not wait for it" do
      WebSocketHelper::Replies.instance_variable_get(:@handles)["r"] = handle
      token = "B" * 43
      WebSocketHelper::Replies.instance_variable_get(:@tokens)[token] = handle
      starter_holds = Queue.new
      go_on = Queue.new
      made = Queue.new
      host.send(:start_reply_speech, handle) do
        starter_holds << true
        go_on.pop
        Thread.new { sleep }.tap { |speech| made << speech }
      end
      starter_holds.pop
      status, = http_cancel(token)
      expect(status).to eq(204)
      go_on << true
      expect(made.pop.join(5)).not_to be_nil
    end

    it "made before the stop is stopped by it, with its prefetches" do
      speech = nil
      prefetch = nil
      starter = nil
      host.send(:start_reply_speech, handle) do
        starter = Thread.current
        prefetch = Thread.new { sleep }
        speech = Thread.new { sleep }.tap { |t| t[:tts_futures] = [prefetch] }
      end
      Timeout.timeout(5) { sleep 0.01 until starter && !starter.alive? }
      WebSocketHelper::Replies.cancel(handle)
      expect(speech.join(5)).not_to be_nil
      expect(prefetch.join(5)).not_to be_nil
    end
  end

  # A stopped reply's message is marked for the model (StoppedReplies): the
  # stop is noted as it takes, before the worker has ended, so a new
  # connection of the tab that builds the next request finds it.
  describe "the message of a stopped reply" do
    let(:stopped) { Monadic::Workspace::StoppedReplies }

    before { stopped.reset! }

    def user_turn(of = session)
      of[:messages].find { |m| m["role"] == "user" }
    end

    it "is noted when Cancel takes, before the worker ends, and a new connection's copy is marked from it" do
      began = Queue.new
      release = Queue.new
      in_ensure = Queue.new
      go_on = Queue.new
      allow(host).to receive(:mark_stopped_turn) do
        in_ensure << true
        go_on.pop
      end
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      # The copy a new connection of the tab restores: the message unmarked.
      restored = Marshal.load(Marshal.dump(session.except(:messages))).merge(messages: Marshal.load(Marshal.dump(session[:messages])))
      request_id = thread[:reply_request_id]
      WebSocketHelper::Replies.cancel(thread[:reply_handle])
      in_ensure.pop
      # The worker is held before marking and before its end.
      expect(stopped.recorded?(session[:chat_id], request_id)).to be(true)
      expect(thread[:reply_handle]).not_to be_ended
      expect(stopped.apply!(restored)).to be(true)
      expect(user_turn(restored)["reply_stopped"]).to be(true)
      go_on << true
      expect(thread.join(5)).not_to be_nil
      expect(ends(sent)).to eq(["no_reply"])
    end

    it "is marked in the connection's own chat when the worker ends" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      status, = http_cancel(tokens.first["token"])
      expect(status).to eq(204)
      expect(thread.join(5)).not_to be_nil
      expect(user_turn["reply_stopped"]).to be(true)
      expect(user_turn["text"]).to eq("Hi")
    end

    it "still ends the reply when marking fails" do
      began = Queue.new
      release = Queue.new
      allow(host).to receive(:mark_stopped_turn).and_raise(IOError, "state not saved")
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      WebSocketHelper::Replies.cancel(thread[:reply_handle])
      expect(thread.join(5)).not_to be_nil
      expect(thread[:reply_handle]).to be_ended
      expect(ends(sent)).to eq(["no_reply"])
      expect(stopped.recorded?(session[:chat_id], thread[:reply_request_id])).to be(true)
    end

    it "is not marked when the reply ends with an error" do
      app = Object.new.tap do |a|
        a.define_singleton_method(:api_request) { |*_| raise IOError, "provider down" }
        a.define_singleton_method(:settings) { {} }
      end
      allow(host).to receive(:send_error)
      thread = start_turn(app)
      thread.report_on_exception = false if thread
      begin
        thread&.join(5)
      rescue IOError
        nil
      end
      expect(user_turn).not_to have_key("reply_stopped")
      expect(stopped.recorded?(session[:chat_id], thread && thread[:reply_request_id])).to be(false)
    end

    # A provider call that keeps what the conversation was when it was made.
    def seeing_app(seen, also: nil)
      Object.new.tap do |app|
        app.define_singleton_method(:api_request) do |_role, sess, &_block|
          seen << Marshal.load(Marshal.dump(sess[:messages]))
          also&.call(sess)
          [{ "choices" => [{ "message" => { "content" => "OK" }, "finish_reason" => "stop" }] }]
        end
        app.define_singleton_method(:settings) { {} }
      end
    end

    # A whole turn on sess: its answer made and recorded.
    def turn_on(sess, app, text)
      stub_const("APPS", { "FakeApp" => app })
      Thread.current[:rack_session] = sess
      thread = host.send(:handle_ws_streaming, nil, { "message" => text, "app_name" => "FakeApp" }, sess, queue)
      wait_for_answer_made(thread)
      host.send(:handle_ws_html, nil, {}, sess, thread, queue)
      thread.join(5)
    end

    it "is marked for the next request of a new connection before the provider is called" do
      began = Queue.new
      release = Queue.new
      allow(host).to receive(:mark_stopped_turn)
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      restored = session.except(:messages).merge(messages: Marshal.load(Marshal.dump(session[:messages])), _ws_generation: 2)
      WebSocketHelper::Replies.cancel(thread[:reply_handle])
      thread.join(5)
      seen = []
      turn_on(restored, seeing_app(seen), "Hello")
      stopped_turn, current = seen.first.select { |m| m["role"] == "user" }
      expect(stopped_turn).to include("text" => "Hi", "reply_stopped" => true)
      expect(current).to include("text" => "Hello")
      expect(current).not_to have_key("reply_stopped")
    end

    it "reaches the request after when the stop is noted only after the next one began, and drops its compaction" do
      seen = []
      turn_on(session, seeing_app(seen), "Hi")
      stopped_id = user_turn["request_id"]
      # The next request (B) is built and compacts what it has, before the
      # stop of the first is noted.
      turn_on(session, seeing_app(seen, also: ->(sess) { sess[:grok_compaction] = { "blob" => {} } }), "Hello")
      stopped.record(session[:chat_id], stopped_id)
      turn_on(session, seeing_app(seen), "Again")
      expect(seen[1].find { |m| m["request_id"] == stopped_id }).not_to have_key("reply_stopped")
      expect(seen[2].find { |m| m["request_id"] == stopped_id }).to include("reply_stopped" => true)
      expect(session).not_to have_key(:grok_compaction)
    end

    it "is not marked when Cancel comes after the answer was taken to be recorded" do
      began = Queue.new
      release = Queue.new
      thread = start_turn(held_app(began: began, release: release))
      began.pop
      release << true
      wait_for_answer_made(thread)
      handle = thread[:reply_handle]
      expect(handle.take_for_saving).to be(true)
      WebSocketHelper::Replies.cancel(handle)
      expect(stopped.recorded?(session[:chat_id], handle.request_id)).to be(false)
      expect(user_turn).not_to have_key("reply_stopped")
    end
  end
end

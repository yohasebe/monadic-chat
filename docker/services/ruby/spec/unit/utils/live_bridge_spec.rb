# frozen_string_literal: true

require 'spec_helper'
require 'timeout'
require 'async'
require 'async/semaphore'
require 'monadic/utils/live_bridge'

# The provider's socket is always a fake: read parks on a queue the example
# fills, write keeps what was written.
RSpec.describe Monadic::LiveBridge do
  class LiveFakeConn
    attr_reader :writes, :closes

    def initialize
      @inbox = Async::Queue.new
      @writes = []
      @closes = 0
    end

    def push(event)
      @inbox.enqueue(event.to_json)
    end

    def drop
      @inbox.enqueue(nil)
    end

    def read
      @inbox.dequeue
    end

    def write(body)
      @writes << body
    end

    def flush; end

    def close
      @closes += 1
    end

    def sent
      @writes.map { |body| JSON.parse(body) }
    end

    def types
      sent.map { |event| event["type"] }
    end
  end

  INSTRUCTIONS = "Marrowfen instructions."
  KEY = "sk-test-Dunmoor"
  AUDIO = ["\x01\x02\x03\x04"].pack("m0")

  let(:conn) { LiveFakeConn.new }
  let(:slot) { Async::Semaphore.new(1) }
  let(:page) { [] }
  let(:cards) { [] }
  let(:endings) { [] }
  let(:logs) { [] }
  let(:clock) { { now: 100.0 } }
  let(:connects) { [] }
  let(:forgotten) { [] }

  around { |example| Timeout.timeout(10) { example.run } }

  before do
    allow(Async::WebSocket::Client).to receive(:connect) do |endpoint, **options|
      connects << [endpoint, options]
      conn
    end
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |*args, &block| logs << (block ? block.call : args.first).to_s }
  end

  # The ticker is left out of the way: the examples look at the clocks
  # themselves (bridge.tick) with a clock they move.
  def bridge(limits: {}, greeting: nil, backend: nil, run: nil)
    @bridge ||= described_class.new(
      model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot, tag: "tab", greeting: greeting,
      backend: backend, run: run, forget: ->(made) { forgotten << made },
      page: ->(message) { page << message },
      said: ->(said) { cards << [said.speaker, said.text] },
      ended: ->(_bridge, **how) { endings << how },
      clock: -> { clock[:now] },
      limits: { tick: 3600 }.merge(limits)
    )
  end

  def wait_until
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    until yield
      raise "wait_until timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > 2

      sleep 0.002
    end
  end

  def begun(limits: {})
    bridge(limits: limits).start
    wait_until { conn.types.include?("session.start") }
    conn.push("type" => "session.started", "session" => { "id" => "sess_1", "model" => "gpt-live-1.2", "store" => false })
    wait_until { bridge.open? }
    bridge
  end

  def ended(reason = nil)
    conn.push("type" => "session.closed", "reason" => "close_requested", "usage" => { "seconds" => 7 }) if reason != :silent
    wait_until { bridge.finished? }
  end

  def said(speaker, text, start_ms, end_ms)
    conn.push("type" => "session.#{speaker == :user ? 'input' : 'output'}_transcript.delta", "delta" => text,
              "start_ms" => start_ms, "end_ms" => end_ms)
  end

  describe ".start_event" do
    it "has these fields and no other" do
      event = described_class.start_event(model: "gpt-live-1.2", instructions: "Be brief.")
      expect(event.keys).to contain_exactly("type", "event_id", "session")
      expect(event["session"]).to eq(
        "model" => "gpt-live-1.2",
        "instructions" => "Be brief.",
        "audio" => { "format" => { "type" => "audio/pcm", "rate" => 24_000 }, "output" => { "voice" => "marin" } },
        "store" => false,
        "delegation" => { "type" => "client" }
      )
    end

    it "asks for a greeting in one message of the developer, when it is given one" do
      session = described_class.start_event(model: "gpt-live-1.2", instructions: "Be brief.", greeting: " Greet. ")["session"]
      expect(session.keys).to contain_exactly("model", "instructions", "audio", "store", "delegation", "input")
      expect(session["input"]).to eq(
        [{ "type" => "message", "role" => "developer", "content" => [{ "type" => "input_text", "text" => "Greet." }] }]
      )
      expect(described_class.start_event(model: "gpt-live-1.2", instructions: "Be brief.", greeting: " ")["session"])
        .not_to have_key("input")
    end

    it "leaves the instructions out when there are none, and still says not to store" do
      session = described_class.start_event(model: "gpt-live-1.2", instructions: "  ")["session"]
      expect(session.keys).to contain_exactly("model", "audio", "store", "delegation")
      expect(session["store"]).to be(false)
    end
  end

  describe ".too_long?" do
    it "takes instructions under the provider's limit and refuses ones over it" do
      expect(described_class.too_long?("a" * 30_000)).to be(false)
      expect(described_class.too_long?("a" * 60_000)).to be(true)
      expect(described_class.too_long?("あ" * 12_000)).to be(true)
    end
  end

  it "connects to the address with no query and only the key in the headers" do
    Async do
      begun
      bridge.close(:stop)
      ended
    end
    endpoint, options = connects.first
    expect(connects.size).to eq(1)
    expect(endpoint.url.to_s).to eq("wss://api.openai.com/v1/live/sessions")
    expect(endpoint.url.query).to be_nil
    expect(options).to eq(headers: { "Authorization" => "Bearer #{KEY}" })
  end

  it "sends no audio before the provider says the session started, and keeps none for later" do
    Async do
      bridge.start
      wait_until { conn.types.include?("session.start") }
      bridge.audio(AUDIO)
      conn.push("type" => "session.started", "session" => { "store" => false })
      wait_until { bridge.open? }
      expect(conn.types).to eq(["session.start"])
      bridge.audio(AUDIO)
      wait_until { conn.types.size == 2 }
      expect(conn.sent.last).to eq("type" => "session.input_audio.append", "audio" => AUDIO)
      bridge.close(:stop)
      ended
    end
  end

  it "sends audio only of whole samples in base64" do
    Async do
      begun
      bridge.audio(["\x01\x02\x03"].pack("m0"))
      bridge.audio("not base64!")
      bridge.audio("")
      bridge.audio(nil)
      bridge.close(:stop)
      ended
    end
    expect(conn.types).to eq(%w[session.start session.close])
    expect(logs.join("\n")).to include("audio_dropped=4")
  end

  it "drops the audio that waits beyond the limit" do
    Async do
      begun
      (described_class::BACKLOG + 10).times { bridge.audio(AUDIO) }
      bridge.close(:stop)
      ended
    end
    expect(conn.types.count("session.input_audio.append")).to eq(described_class::BACKLOG)
  end

  it "writes four kinds of message in a whole conversation, each with its own fields" do
    Async do
      begun
      bridge.audio(AUDIO)
      conn.push("type" => "session.delegation.created", "delegation" => { "id" => "dlg_1", "target" => "client" })
      wait_until { conn.types.include?("session.commentary.append") }
      bridge.close(:stop)
      ended
    end
    shapes = conn.sent.to_h { |event| [event["type"], event.keys.sort] }
    expect(shapes).to eq(
      "session.start" => %w[event_id session type],
      "session.input_audio.append" => %w[audio type],
      "session.commentary.append" => %w[content delegation_id type],
      "session.close" => %w[type]
    )
  end

  it "answers a request to delegate once, with the same text, and only so many in a minute" do
    limit = described_class::DELEGATION_REPLIES
    Async do
      begun
      (limit + 2).times do |n|
        2.times { conn.push("type" => "session.delegation.created", "delegation" => { "id" => "dlg_#{n}" }) }
      end
      conn.push("type" => "session.delegation.created", "delegation" => { "text" => "no id" })
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 3 })
      wait_until { bridge.seconds == 3 }
      clock[:now] += 60
      said(:user, "Still here", 0, 400)
      conn.push("type" => "session.delegation.created", "delegation" => { "id" => "dlg_later" })
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 4 })
      wait_until { bridge.seconds == 4 }
      bridge.close(:stop)
      ended
    end
    answers = conn.sent.select { |event| event["type"] == "session.commentary.append" }
    expect(answers.map { |event| event["delegation_id"] }).to eq(Array.new(limit) { |n| "dlg_#{n}" } + ["dlg_later"])
    expect(answers.map { |event| event["content"] }.uniq).to eq([described_class::NO_TOOLS])
    said = logs.grep(/delegation id=/).map { |line| line[/(answered before|not answered|passed over|answered)\z/] }
    expect(said.tally).to eq("answered" => limit + 1, "answered before" => limit, "not answered" => 4, "passed over" => 1)
  end

  it "takes a session whose delegation is the client's, whatever else is said of it" do
    Async do
      bridge.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started",
                "session" => { "store" => false, "delegation" => { "type" => "client", "acknowledgement_delay_ms" => 400 } })
      wait_until { bridge.open? }
      bridge.close(:stop)
      ended
    end
    expect(endings.map { |how| how[:reason] }).to eq([:stop])
  end

  it "closes a session in which the provider would run tools of its own" do
    Async do
      bridge.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started", "session" => { "store" => false, "delegation" => { "type" => "responses" } })
      ended
    end
    expect(conn.types).to eq(%w[session.start session.close])
    expect(endings.map { |how| how[:reason] }).to eq([:delegation])
    expect(page).to eq([])
  end

  it "closes a session the provider says it stores" do
    Async do
      bridge.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started", "session" => { "store" => true })
      wait_until { bridge.closing? }
      bridge.audio(AUDIO)
      ended
    end
    expect(conn.types).to eq(%w[session.start session.close])
    expect(endings.map { |how| how[:reason] }).to eq([:store])
    expect(page).to eq([])
  end

  it "closes a session of another model, and takes a dated version of the one asked for" do
    Async do
      bridge.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started", "session" => { "model" => "gpt-live-9" })
      ended
    end
    expect(endings.map { |how| how[:reason] }).to eq([:model])

    other = LiveFakeConn.new
    allow(Async::WebSocket::Client).to receive(:connect).and_return(other)
    @bridge = nil
    Async do
      bridge.start
      wait_until { other.types.include?("session.start") }
      other.push("type" => "session.started", "session" => { "model" => "gpt-live-1.2-2026-12-01" })
      wait_until { bridge.open? }
      bridge.close(:stop)
      other.push("type" => "session.closed", "usage" => { "seconds" => 1 })
    end
    expect(endings.last[:reason]).to eq(:stop)
  end

  it "says the close once when it is asked to close from two places" do
    Async do
      begun
      bridge.close(:stop)
      bridge.close(:left)
      bridge.show(clock[:now] + 10_000)
      ended
    end
    expect(conn.types.count("session.close")).to eq(1)
    expect(endings).to eq([{ reason: :stop, confirmed: true, seconds: 7, code: nil }])
    expect(slot.count).to eq(0)
    expect(conn.closes).to eq(1)
  end

  it "ends by itself after a while with nothing said, which audio and usage do not put off" do
    Async do
      begun
      clock[:now] += 100
      said(:user, "Hello", 0, 400)
      wait_until { page.any? { |message| message["type"] == "stt_partial" } }
      clock[:now] += described_class::IDLE_LIMIT - 1
      conn.push("type" => "session.output_audio.delta", "delta" => AUDIO)
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 200 })
      wait_until { bridge.seconds == 200 }
      bridge.tick
      expect(bridge.closing?).to be(false)
      clock[:now] += 1
      bridge.tick
      expect(bridge.closing?).to be(true)
      ended
    end
    expect(endings.first).to include(reason: :idle, confirmed: true)
    expect(conn.types.count("session.close")).to eq(1)
    expect(cards).to eq([[:user, "Hello"]])
  end

  it "ends at the longest a conversation lasts, though something is being said" do
    Async do
      begun
      clock[:now] += described_class::TOTAL_LIMIT - 1
      said(:user, "Still here", 0, 400)
      wait_until { page.any? { |message| message["type"] == "stt_partial" } }
      bridge.tick
      expect(bridge.closing?).to be(false)
      clock[:now] += 1
      bridge.tick
      ended
    end
    expect(endings.first).to include(reason: :time_limit)
    expect(conn.types.count("session.close")).to eq(1)
  end

  it "ends when the provider does not say the session started" do
    Async do
      bridge.start
      wait_until { conn.types.include?("session.start") }
      clock[:now] += described_class::START_WAIT
      bridge.tick
      ended
    end
    expect(endings.first).to include(reason: :start_timeout)
    expect(conn.types).to eq(%w[session.start session.close])
    expect(slot.count).to eq(0)
  end

  it "gives its place back when the provider does not say it closed" do
    Async do
      begun(limits: { close: 0.05 })
      bridge.close(:stop)
      ended(:silent)
    end
    expect(endings).to eq([{ reason: :stop, confirmed: false, seconds: nil, code: nil }])
    expect(conn.types.count("session.close")).to eq(1)
    expect(slot.count).to eq(0)
    expect(logs.join("\n")).to include("end=not confirmed")
  end

  it "says no close to a connection that is gone" do
    Async do
      begun
      conn.drop
      wait_until { bridge.finished? }
    end
    expect(endings.first).to include(reason: :connection_lost, confirmed: false)
    expect(conn.types).not_to include("session.close")
    expect(slot.count).to eq(0)
  end

  it "says no close to a session the provider closed" do
    Async do
      begun
      conn.push("type" => "session.closed", "reason" => "expired", "usage" => { "seconds" => 1800 })
      wait_until { bridge.finished? }
    end
    expect(endings).to eq([{ reason: :provider, confirmed: true, seconds: 1800, code: "expired" }])
    expect(conn.types).not_to include("session.close")
  end

  it "never connects when it is closed while it waits for a place" do
    Async do
      held = Async { slot.acquire { sleep 0.05 } }
      bridge.start
      bridge.close(:stop)
      held.wait
      wait_until { bridge.finished? }
    end
    expect(connects).to eq([])
    expect(endings.first).to include(reason: :stop, confirmed: false)
    expect(slot.count).to eq(0)
  end

  it "starts no session when it is closed while it connects" do
    Async do
      allow(Async::WebSocket::Client).to receive(:connect) do
        bridge.close(:stop)
        conn
      end
      bridge.start
      wait_until { bridge.finished? }
    end
    expect(conn.writes).to eq([])
    expect(conn.closes).to eq(1)
  end

  it "ends when the connection cannot be made" do
    Async do
      allow(Async::WebSocket::Client).to receive(:connect).and_raise(Errno::ECONNREFUSED)
      bridge.start
      wait_until { bridge.finished? }
    end
    expect(endings).to eq([{ reason: :no_connection, confirmed: false, seconds: nil, code: nil }])
    expect(slot.count).to eq(0)
  end

  it "ends as a lost connection when what it writes does not go, and says no close" do
    Async do
      begun
      allow(conn).to receive(:write).and_raise(IOError)
      bridge.audio(AUDIO)
      wait_until { bridge.finished? }
    end
    expect(endings.first).to include(reason: :connection_lost, confirmed: false)
    expect(conn.types).to eq(["session.start"])
    expect(slot.count).to eq(0)
  end

  it "goes on, and keeps its clocks, when the page cannot be told" do
    Async do
      begun(limits: { tick: 0.01 })
      page.define_singleton_method(:<<) { |_message| raise IOError }
      said(:user, "Hello", 0, 400)
      conn.push("type" => "session.output_audio.delta", "delta" => AUDIO)
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 2 })
      wait_until { bridge.seconds == 2 }
      expect(bridge.open?).to be(true)
      clock[:now] += described_class::IDLE_LIMIT
      wait_until { bridge.closing? }
      ended
    end
    expect(endings.first).to include(reason: :idle)
    expect(cards).to eq([[:user, "Hello"]])
    expect(logs.join("\n")).to include("page not told: IOError")
  end

  it "keeps looking at its clocks after a look that failed" do
    Async do
      failing = true
      times = described_class.new(
        model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot,
        page: ->(message) { page << message }, said: ->(_said) {}, ended: ->(_bridge, **how) { endings << how },
        clock: lambda {
          raise IOError if failing && page.any?

          clock[:now]
        },
        limits: { tick: 0.01 }
      )
      times.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started", "session" => { "store" => false })
      wait_until { logs.any? { |line| line.include?("tick failed") } }
      failing = false
      clock[:now] += described_class::IDLE_LIMIT
      wait_until { times.closing? }
      conn.push("type" => "session.closed", "usage" => { "seconds" => 1 })
      wait_until { times.finished? }
    end
    expect(endings.first).to include(reason: :idle)
  end

  it "passes over an event of a form it does not expect, and still says the close" do
    Async do
      begun
      conn.push("type" => "session.usage.updated", "usage" => 3)
      conn.push("type" => "session.delegation.created", "delegation" => "dlg")
      conn.push("type" => "session.input_transcript.delta", "delta" => { "text" => "x" }, "start_ms" => "soon")
      conn.push("type" => "session.started", "session" => "again")
      conn.push("type" => "error", "error" => "text")
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 6 })
      wait_until { bridge.seconds == 6 }
      expect(bridge.open?).to be(true)
      bridge.close(:stop)
      ended
    end
    expect(conn.types).to eq(%w[session.start session.close])
    expect(endings.first).to include(reason: :stop, confirmed: true)
    expect(logs.join("\n")).to include("event not taken: session.usage.updated TypeError")
  end

  it "ends within the time for closing though the provider reads nothing more" do
    cuts = 0
    shut = Async::Condition.new
    socket = Object.new
    socket.define_singleton_method(:shutdown) do |how|
      cuts += 1 if how == Socket::SHUT_RDWR
      shut.signal
    end
    stream = Object.new
    stream.define_singleton_method(:to_io) { socket }
    framer = Object.new
    framer.instance_variable_set(:@stream, stream)
    framer.define_singleton_method(:close) { sleep }
    conn.define_singleton_method(:framer) { framer }
    waiting = []
    Async do
      begun(limits: { tick: 0.01 })
      conn.define_singleton_method(:write) do |body|
        waiting << body
        sleep
      end
      conn.define_singleton_method(:close) { shut.wait }
      bridge.audio(AUDIO)
      sleep 0.02
      bridge.close(:stop)
      clock[:now] += described_class::CLOSE_WAIT - 1
      sleep 0.05
      expect(bridge.finished?).to be(false)
      clock[:now] += 1 + described_class::EXIT_WAIT
      wait_until { bridge.finished? }
    end
    expect(endings).to eq([{ reason: :stop, confirmed: false, seconds: nil, code: nil }])
    expect(slot.count).to eq(0)
    expect(cuts).to be >= 1
    expect(waiting.size).to eq(1)
    expect(logs.join("\n")).to include("the connection is cut")
  end

  it "gives what was left at a closing by its clocks before it tells the end" do
    order = []
    Async do
      timed = described_class.new(
        model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot,
        page: ->(_message) {},
        said: lambda { |_said|
          sleep 0.02
          order << :card
        },
        ended: ->(_bridge, **how) { order << how[:reason] },
        clock: -> { clock[:now] }, limits: { tick: 0.01 }
      )
      timed.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started", "session" => { "store" => false })
      wait_until { timed.open? }
      said(:user, "Hello", 0, 400)
      sleep 0.03
      clock[:now] += described_class::IDLE_LIMIT
      wait_until { conn.types.include?("session.close") }
      conn.push("type" => "session.closed", "usage" => { "seconds" => 3 })
      wait_until { timed.finished? }
    end
    expect(order).to eq(%i[card idle])
  end

  [["and gives what is left after it", "Second"], ["with nothing left", nil]].each do |name, left|
    it "waits at a closing for what it is giving already, #{name}" do
      order = []
      Async do
        slow = described_class.new(
          model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot,
          page: ->(_message) {},
          said: lambda { |said|
            order << "#{said.text} begun"
            sleep 0.1
            order << said.text
          },
          ended: ->(_bridge, **how) { order << how[:reason] },
          clock: -> { clock[:now] }, limits: { tick: 0.01 }
        )
        slow.start
        wait_until { conn.types.include?("session.start") }
        conn.push("type" => "session.started", "session" => { "store" => false })
        wait_until { slow.open? }
        said(:user, "First", 0, 400)
        sleep 0.03
        clock[:now] += 30
        wait_until { order == ["First begun"] }
        said(:user, left, 9000, 9400) if left
        sleep 0.03
        slow.close(:stop, settle: true, apart: true)
        wait_until { conn.types.include?("session.close") }
        conn.push("type" => "session.closed", "usage" => { "seconds" => 3 })
        wait_until { slow.finished? }
      end
      expect(order).to eq(["First begun", "First", *(left && ["#{left} begun", left]), :stop])
    end
  end

  { provider: "the provider closes by itself", connection_lost: "the connection is lost",
    write: "what is written does not go" }.each do |how, name|
    it "gives what was left when #{name}, before it tells the end" do
      order = []
      Async do
        cut_off = described_class.new(
          model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot,
          page: ->(_message) {},
          said: lambda { |said|
            sleep 0.02
            order << said.text
          },
          ended: ->(_bridge, **ending) { order << ending[:reason] },
          clock: -> { clock[:now] }, limits: { tick: 3600 }
        )
        cut_off.start
        wait_until { conn.types.include?("session.start") }
        conn.push("type" => "session.started", "session" => { "store" => false })
        wait_until { cut_off.open? }
        said(:user, "Last words", 0, 400)
        sleep 0.03
        case how
        when :provider then conn.push("type" => "session.closed", "reason" => "expired", "usage" => { "seconds" => 3 })
        when :connection_lost then conn.drop
        else
          conn.define_singleton_method(:write) { |_body| raise IOError, "closed" }
          cut_off.audio(AUDIO)
        end
        wait_until { cut_off.finished? }
      end
      expect(order).to eq(["Last words", how == :provider ? :provider : :connection_lost])
    end
  end

  it "gives nothing that was left when the connection is lost after a closing without settling" do
    Async do
      begun
      said(:user, "Last words", 0, 400)
      sleep 0.03
      bridge.close(:left)
      conn.drop
      wait_until { bridge.finished? }
      sleep 0.03
    end
    expect(endings.first).to include(reason: :left)
    expect(cards).to be_empty
  end

  it "gives what was left at a Stop before it tells the end, though the provider answers first" do
    order = []
    Async do |task|
      slow = described_class.new(
        model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot,
        page: ->(_message) {},
        said: lambda { |said|
          sleep 0.02
          order << said.text
        },
        ended: ->(_bridge, **how) { order << how[:reason] },
        clock: -> { clock[:now] }, limits: { tick: 3600 }
      )
      slow.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started", "session" => { "store" => false })
      wait_until { slow.open? }
      said(:user, "One", 0, 400)
      said(:assistant, "Two", 500, 900)
      said(:user, "Three", 5000, 5400)
      sleep 0.02
      task.async { slow.close(:stop, settle: true) }
      wait_until { conn.types.include?("session.close") }
      conn.push("type" => "session.closed", "usage" => { "seconds" => 3 })
      wait_until { slow.finished? }
    end
    expect(order).to eq(["One", "Two", "Three", :stop])
  end

  { time_limit: described_class::TOTAL_LIMIT, idle: described_class::IDLE_LIMIT }.each do |reason, limit|
    it "keeps its clocks at a closing by #{reason} though what was left is not taken" do
      Async do |task|
        held = described_class.new(
          model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot,
          page: ->(_message) {}, said: ->(_said) { sleep }, ended: ->(_bridge, **how) { endings << how },
          clock: -> { clock[:now] }, limits: { tick: 0.01, close: 1.5 }
        )
        held.start
        wait_until { conn.types.include?("session.start") }
        conn.push("type" => "session.started", "session" => { "store" => false })
        wait_until { held.open? }
        said(:user, "Hello", 0, 400)
        sleep 0.03
        clock[:now] += limit
        wait_until { conn.types.include?("session.close") }
        clock[:now] += 2
        wait_until { held.finished? }
        task.children.each(&:stop)
      end
      expect(endings).to eq([{ reason: reason, confirmed: false, seconds: nil, code: nil }])
      expect(logs.join("\n")).to include("the connection is cut")
      expect(logs.join("\n")).not_to include("tick failed")
    end
  end

  it "shuts the socket under TLS, not TLS itself, when it cuts a connection" do
    near, far = UNIXSocket.pair
    stream = Object.new
    secure = OpenSSL::SSL::SSLSocket.new(near)
    stream.define_singleton_method(:to_io) { secure }
    framer = Object.new
    framer.instance_variable_set(:@stream, stream)
    conn.define_singleton_method(:framer) { framer }
    cutter = described_class.new(
      model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot,
      page: ->(_message) {}, said: ->(_said) {}, ended: ->(_bridge, **_how) {}
    )
    cutter.send(:sever, conn)
    expect(far.wait_readable(1)).to be_truthy
    expect(far.read_nonblock(1, exception: false)).to be_nil
  ensure
    [near, far].each { |socket| socket&.close }
  end

  it "keeps only so many messages for a page that takes none, and counts the rest" do
    Async do |task|
      held = described_class.new(
        model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot,
        page: ->(_message) { sleep }, said: ->(_said) {}, ended: ->(_bridge, **how) { endings << how },
        clock: -> { clock[:now] }, limits: { tick: 3600 }
      )
      held.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started", "session" => { "store" => false })
      wait_until { held.open? }
      # The page is told once that the user began, then each word.
      (described_class::PAGE_BACKLOG + 10).times { |n| said(:user, "w#{n} ", n * 10, (n * 10) + 5) }
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 2 })
      wait_until { held.seconds == 2 }
      held.close(:stop)
      wait_until { conn.types.include?("session.close") }
      conn.push("type" => "session.closed", "usage" => { "seconds" => 3 })
      wait_until { held.finished? }
      task.children.each(&:stop)
    end
    expect(endings.first).to include(reason: :stop, confirmed: true)
    expect(logs.join("\n")).to include("page_dropped=11")
  end

  it "ends at its time limit though the page takes none of the assistant's words" do
    Async do |task|
      held = described_class.new(
        model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot,
        page: ->(message) { sleep if message["type"] == "fragment" },
        said: ->(_said) {}, ended: ->(_bridge, **how) { endings << how },
        clock: -> { clock[:now] }, limits: { tick: 0.01, exit: 0.05 }
      )
      held.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started", "session" => { "store" => false })
      wait_until { held.open? }
      said(:assistant, "Hello", 0, 400)
      sleep 0.03
      clock[:now] += described_class::TOTAL_LIMIT
      wait_until { conn.types.include?("session.close") }
      conn.push("type" => "session.closed", "usage" => { "seconds" => 9 })
      wait_until { held.finished? }
      task.children.each(&:stop)
    end
    expect(endings).to eq([{ reason: :time_limit, confirmed: true, seconds: 9, code: nil }])
    expect(logs.join("\n")).not_to include("Hello")
  end

  it "ends at its limits though the page takes nothing more" do
    Async do |task|
      stuck = false
      held = described_class.new(
        model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot,
        page: lambda { |message|
          stuck = true if message["type"] == "sts_audio_done"
          sleep if stuck
        },
        said: ->(_said) { sleep }, ended: ->(_bridge, **how) { endings << how },
        clock: -> { clock[:now] }, limits: { tick: 0.01, speech_gap: 1, exit: 0.05 }
      )
      held.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started", "session" => { "store" => false })
      wait_until { held.open? }
      conn.push("type" => "session.output_audio.delta", "delta" => AUDIO)
      said(:user, "Hello", 0, 400)
      sleep 0.03
      clock[:now] += 1
      wait_until { stuck }
      clock[:now] += described_class::TOTAL_LIMIT
      wait_until { conn.types.include?("session.close") }
      conn.push("type" => "session.closed", "usage" => { "seconds" => 9 })
      wait_until { held.finished? }
      task.children.each(&:stop)
    end
    expect(endings).to eq([{ reason: :time_limit, confirmed: true, seconds: 9, code: nil }])
    expect(slot.count).to eq(0)
  end

  it "asks for the closing before it gives what was left, which may not be taken" do
    Async do |task|
      held = described_class.new(
        model: "gpt-live-1.2", instructions: INSTRUCTIONS, api_key: KEY, slot: slot,
        page: ->(_message) {}, said: ->(_said) { sleep }, ended: ->(_bridge, **how) { endings << how },
        clock: -> { clock[:now] }, limits: { tick: 3600 }
      )
      held.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started", "session" => { "store" => false })
      wait_until { held.open? }
      said(:user, "Hello", 0, 400)
      sleep 0.02
      stopper = task.async { held.close(:stop, settle: true) }
      wait_until { conn.types.include?("session.close") }
      conn.push("type" => "session.closed", "usage" => { "seconds" => 2 })
      wait_until { held.finished? }
      stopper.stop
    end
    expect(endings.first).to include(reason: :stop, confirmed: true)
  end

  it "goes on to its close though the task that began it is stopped" do
    Async do |task|
      beginner = task.async do
        begun
        sleep
      end
      wait_until { bridge.open? }
      beginner.stop
      sleep 0.02
      expect(bridge.open?).to be(true)
      expect(conn.types).to eq(["session.start"])
      bridge.close(:stop)
      ended
    end
    expect(endings).to eq([{ reason: :stop, confirmed: true, seconds: 7, code: nil }])
  end

  it "writes a provider's error text with what looks like a key replaced" do
    Async do
      begun
      conn.push("type" => "error", "error" => { "code" => "bad", "message" => "Incorrect key sk-abcdefghijklmnopqrstuvwx given" })
      wait_until { page.any? { |message| message["type"] == "error" } }
      bridge.close(:stop)
      ended
    end
    text = logs.join("\n")
    expect(text).to include("message=Incorrect key")
    expect(text).not_to include("abcdefghijklmnopqrstuvwx")
  end

  it "shows neither the key nor the instructions when it is written out" do
    text = [bridge.inspect, { live: bridge }.inspect, "#{bridge}"].join
    expect(text).not_to include("Dunmoor")
    expect(text).not_to include("Marrowfen")
  end

  it "ends when the connection is not made in time" do
    Async do
      allow(Async::WebSocket::Client).to receive(:connect) { sleep 5 }
      bridge(limits: { start: 0.05 }).start
      wait_until { bridge.finished? }
    end
    expect(endings.first).to include(reason: :start_timeout)
    expect(slot.count).to eq(0)
  end

  it "sends nothing after it is closed, and connects once" do
    Async do
      begun
      bridge.close(:stop)
      ended
      bridge.audio(AUDIO)
      bridge.take("type" => "session.delegation.created", "delegation" => { "id" => "dlg_late" })
      bridge.tick(clock[:now] + 10_000)
      bridge.show(clock[:now] + 10_000)
      sleep 0.02
    end
    expect(conn.types).to eq(%w[session.start session.close])
    expect(connects.size).to eq(1)
  end

  it "says a short goodbye when its task is stopped from outside" do
    Async do
      begun(limits: { exit: 0.05, tick: 0.01 })
      bridge.instance_variable_get(:@task).stop
      wait_until { bridge.finished? }
    end
    expect(logs.join("\n")).not_to include("tick failed")
    expect(conn.types).to eq(%w[session.start session.close])
    expect(endings.first).to include(reason: :exit, confirmed: false)
    expect(slot.count).to eq(0)
  end

  it "hears the provider say it closed after its task is stopped, though it is stopped again" do
    Async do
      begun(limits: { exit: 1 })
      task = bridge.instance_variable_get(:@task)
      task.stop
      sleep 0.01
      expect(conn.types).to eq(%w[session.start session.close])
      task.stop
      sleep 0.01
      expect(bridge.finished?).to be(false)
      conn.push("type" => "session.closed", "reason" => "close_requested", "usage" => { "seconds" => 5 })
      wait_until { bridge.finished? }
    end
    expect(endings).to eq([{ reason: :exit, confirmed: true, seconds: 5, code: nil }])
    expect(conn.types.count("session.close")).to eq(1)
    expect(slot.count).to eq(0)
  end

  it "ends a session the provider refuses before it starts, and tells the code alone" do
    Async do
      bridge.start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "error", "error" => { "code" => "unknown_parameter", "message" => "Marrowfen echoed" })
      ended
    end
    expect(endings.first).to include(reason: :refused, code: "unknown_parameter")
    expect(page).to eq([])
  end

  it "tells the page a provider's error by its code, not by its text, and ends after too many" do
    Async do
      begun
      (described_class::ERRORS + 1).times do
        conn.push("type" => "error", "error" => { "code" => "content_policy", "message" => "Thistlewick said aloud" })
      end
      wait_until { bridge.closing? }
      ended
    end
    errors = page.select { |message| message["type"] == "error" }
    expect(errors.size).to eq(described_class::ERRORS)
    expect(errors.map { |message| message["content"] }.uniq).to eq(["Live conversation: the provider reported an error (content_policy)."])
    expect(endings.first).to include(reason: :errors)
  end

  it "tells the page that the user began to speak, before the first words of each stretch alone" do
    Async do
      begun
      said(:user, "Good ", 0, 300)
      said(:user, "morning", 300, 700)
      said(:assistant, "Hello.", 800, 1200)
      wait_until { page.any? { |message| message["type"] == "fragment" } }
      clock[:now] += 3600
      bridge.show(clock[:now])
      wait_until { cards.size == 2 }
      said(:user, "Again", 5000, 5400)
      wait_until { page.count { |message| message["type"] == "stt_partial" } == 3 }
      bridge.close(:stop)
      ended
    end
    told = page.select { |message| %w[sts_vad stt_partial].include?(message["type"]) }
    expect(told.map { |message| message["event"] || message["content"] })
      .to eq(["speech_started", "Good ", "Good morning", "speech_started", "Again"])
  end

  it "gives the user's words to the page as they come" do
    Async do
      begun
      said(:user, "Good ", 0, 300)
      said(:user, "morning", 300, 700)
      wait_until { page.count { |message| message["type"] == "stt_partial" } == 2 }
      bridge.close(:stop)
      ended
    end
    expect(page.first).to eq("type" => "sts_session", "state" => "started")
    expect(page.select { |message| message["type"] == "stt_partial" }.map { |message| message["content"] })
      .to eq(["Good ", "Good morning"])
  end

  it "gives the assistant's words to the page as they come, the first of each marked" do
    Async do
      begun
      said(:assistant, "It is ", 0, 400)
      conn.push("type" => "session.output_audio.delta", "delta" => AUDIO)
      said(:assistant, "sunny.", 400, 800)
      said(:assistant, "", 800, 900)
      wait_until { page.count { |message| message["type"] == "fragment" } == 2 }
      clock[:now] += 3
      bridge.show
      said(:assistant, "Anything else?", 5000, 5600)
      wait_until { page.count { |message| message["type"] == "fragment" } == 3 }
      bridge.close(:stop)
      ended
    end
    fragments = page.select { |message| message["type"] == "fragment" }
    stretch = page.find { |message| message["type"] == "sts_audio_delta" }["turn_id"]
    expect(fragments.map { |message| message["content"] }).to eq(["It is ", "sunny.", "Anything else?"])
    expect(fragments.map { |message| message["is_first"] }).to eq([true, nil, true])
    expect(fragments.map { |message| message["segment_id"] }).to eq([nil, stretch, nil])
  end

  [[" Greet. ", { "greeting" => true }], [" ", {}]].each do |greeting, more|
    it "tells the page that a greeting was asked for, and only where one was (#{greeting.strip.empty? ? 'none' : 'one'})" do
      Async do
        bridge(greeting: greeting)
        begun
        bridge.close(:stop)
        ended
      end
      expect(page.first).to eq({ "type" => "sts_session", "state" => "started" }.merge(more))
    end
  end

  it "counts the characters said in each stretch of speech apart" do
    silence = [([0] * 2400).pack("s<*")].pack("m0")
    Async do
      begun
      [["abc", 0], ["de", 2000]].each do |text, at|
        conn.push("type" => "session.output_audio.delta", "delta" => AUDIO)
        said(:assistant, text, at, at + 300)
        6.times { conn.push("type" => "session.output_audio.delta", "delta" => silence) }
      end
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 2 })
      wait_until { bridge.seconds == 2 }
      bridge.close(:stop)
      ended
    end
    expect(logs.grep(/speech chunks=/).map { |line| line[/characters=\d+/] }).to eq(%w[characters=3 characters=2])
  end

  it "gives the page only the last of the silence before speech, and ends a stretch of speech at a while of silence" do
    silence = [([0, -3, 5] * 800).pack("s<*")].pack("m0")
    Async do
      begun
      4.times { conn.push("type" => "session.output_audio.delta", "delta" => silence) }
      conn.push("type" => "session.output_audio.delta", "delta" => AUDIO)
      said(:assistant, "Hello ", 0, 300)
      said(:assistant, "there.", 300, 600)
      7.times { conn.push("type" => "session.output_audio.delta", "delta" => silence) }
      conn.push("type" => "session.output_audio.delta", "delta" => AUDIO)
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 2 })
      wait_until { bridge.seconds == 2 }
      bridge.close(:stop)
      ended
    end
    audio = page.select { |message| message["type"].start_with?("sts_audio") }
    first, second = audio.map { |message| message["turn_id"] }.uniq
    expect(audio.map { |message| [message["type"], message["turn_id"], message["content"] == silence] }).to eq(
      ([["sts_audio_delta", first, true]] * 2) + [["sts_audio_delta", first, false]] +
      ([["sts_audio_delta", first, true]] * 6) +
      [["sts_audio_done", first, false], ["sts_audio_delta", second, true], ["sts_audio_delta", second, false]]
    )
    expect(first).not_to eq(second)
    expect(logs.join("\n")).to include("silent_chunks=11 loudest=1027")
    expect(logs.grep(/speech chunks=/).map { |line| line[/speech .*/] }).to eq(["speech chunks=7 loudest=1027 characters=12 audio=0.6s took=0.0s"])
  end

  it "keeps a stretch of speech whole across short silences, each shorter than the one that ends it" do
    silence = [([0] * 2400).pack("s<*")].pack("m0")
    Async do
      begun
      3.times do
        conn.push("type" => "session.output_audio.delta", "delta" => AUDIO)
        3.times { conn.push("type" => "session.output_audio.delta", "delta" => silence) }
      end
      conn.push("type" => "session.output_audio.delta", "delta" => AUDIO)
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 2 })
      wait_until { bridge.seconds == 2 }
      bridge.close(:stop)
      ended
    end
    audio = page.select { |message| message["type"].start_with?("sts_audio") }
    expect(audio.map { |message| message["type"] }.uniq).to eq(["sts_audio_delta"])
    expect(audio.size).to eq(13)
    expect(audio.map { |message| message["turn_id"] }.uniq.size).to eq(1)
  end

  it "gives the provider's audio to the page in stretches, each ended by a while without audio" do
    Async do
      begun(limits: { speech_gap: 2 })
      2.times { conn.push("type" => "session.output_audio.delta", "delta" => AUDIO) }
      wait_until { page.count { |message| message["type"] == "sts_audio_delta" } == 2 }
      clock[:now] += 1
      bridge.show
      expect(page.map { |message| message["type"] }).not_to include("sts_audio_done")
      clock[:now] += 1
      2.times { bridge.show }
      conn.push("type" => "session.output_audio.delta", "delta" => AUDIO)
      wait_until { page.count { |message| message["type"] == "sts_audio_delta" } == 3 }
      bridge.close(:stop)
      ended
    end
    audio = page.select { |message| message["type"].start_with?("sts_audio") }
    first, second = audio.map { |message| message["turn_id"] }.uniq
    expect(audio.map { |message| [message["type"], message["turn_id"]] })
      .to eq([["sts_audio_delta", first], ["sts_audio_delta", first], ["sts_audio_done", first], ["sts_audio_delta", second]])
    expect(first).not_to eq(second)
    expect(audio.first).to eq("type" => "sts_audio_delta", "turn_id" => first, "content" => AUDIO, "sample_rate" => 24_000)
  end

  it "gives what was said in the order it began, and the rest when it is asked to settle" do
    Async do
      begun
      said(:assistant, "It is sunny.", 3000.4, 4000)
      said(:user, "How is the weather?", 2000.2, 2800)
      wait_until { page.any? { |message| message["type"] == "stt_partial" } }
      clock[:now] += 3
      bridge.tick
      expect(cards).to eq([])
      bridge.show
      expect(cards).to eq([[:user, "How is the weather?"], [:assistant, "It is sunny."]])
      said(:user, "Thanks", 9000, 9300)
      wait_until { page.count { |message| message["type"] == "stt_partial" } == 2 }
      bridge.close(:stop, settle: true)
      said(:user, " a lot", 9300, 9600)
      ended
    end
    expect(cards.last).to eq([:user, "Thanks"])
    expect(cards.size).to eq(3)
    expect(page.count { |message| message["type"] == "stt_partial" }).to eq(2)
  end

  it "drops what was said and not settled when it is closed without settling" do
    Async do
      begun
      said(:user, "Half a sentence", 0, 500)
      wait_until { page.any? { |message| message["type"] == "stt_partial" } }
      bridge.close(:left)
      clock[:now] += 1
      bridge.show
      bridge.tick
      ended
    end
    expect(cards).to eq([])
  end

  it "keeps the most seconds the provider reported" do
    Async do
      begun
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 9 })
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 4 }, "context_window" => { "usage_ratio" => 0.2 })
      wait_until { logs.count { |line| line.include?("usage seconds=") } == 2 }
      expect(bridge.seconds).to eq(9)
      bridge.close(:stop)
      conn.push("type" => "session.closed", "reason" => "close_requested", "usage" => { "seconds" => 11 })
      wait_until { bridge.finished? }
    end
    expect(endings.first).to include(seconds: 11)
  end

  it "writes no instructions, words, audio or key to the log" do
    Async do
      begun
      conn.push("type" => "session.started", "session" => { "instructions" => INSTRUCTIONS, "store" => false })
      bridge.audio(AUDIO)
      said(:user, "Quillmarsh spoken", 0, 500)
      said(:assistant, "Brindlecove answered", 600, 900)
      conn.push("type" => "session.output_audio.delta", "delta" => AUDIO)
      conn.push("type" => "session.delegation.created", "delegation" => { "id" => "dlg_Fennelgate" })
      conn.push("type" => "session.novel", "detail" => "Tarnwick", "session" => { "instructions" => INSTRUCTIONS })
      conn.push("type" => "Tarnwick type that is no word", "detail" => 1)
      wait_until { logs.any? { |line| line.include?("characters) ") || line.include?("event (") } }
      bridge.close(:stop, settle: true)
      ended
    end
    text = logs.join("\n")
    %w[Marrowfen Quillmarsh Brindlecove Fennelgate Tarnwick Dunmoor].each { |word| expect(text).not_to include(word) }
    expect(text).not_to include(AUDIO)
    expect(text).to include("started id=(6 characters) store=false")
    expect(text).to include("delegation id=(14 characters)")
    expect(text).to include("event session.novel")
    expect(text).to include("closed reason=close_requested seconds=7")
  end

  it "has the limits the conversations are held to" do
    expect([described_class::START_WAIT, described_class::CLOSE_WAIT, described_class::EXIT_WAIT,
            described_class::IDLE_LIMIT, described_class::TOTAL_LIMIT]).to eq([15, 5, 0.5, 120, 1800])
    expect(described_class::URL).to eq("wss://api.openai.com/v1/live/sessions")
  end

  describe ".input_of" do
    def texts(input) = input.map { |m| [m["role"], m["content"].first["type"], m["content"].first["text"]] }

    it "gives what was said as messages of one part of text, the assistant's as output" do
      input = described_class.input_of([["user", "Hello"], ["assistant", "Hi"]])
      expect(input).to eq([{ "type" => "message", "role" => "user", "content" => [{ "type" => "input_text", "text" => "Hello" }] },
                           { "type" => "message", "role" => "assistant", "content" => [{ "type" => "output_text", "text" => "Hi" }] }])
    end

    it "keeps the latest so many, with room for the greeting" do
      expect([described_class::INPUT_MESSAGES, described_class::INPUT_TOKENS]).to eq([128, 8_192])
      said = Array.new(130) { |n| ["user", "m#{n}"] }
      expect(texts(described_class.input_of(said)).map(&:last)).to eq(Array.new(128) { |n| "m#{n + 2}" })
      expect(described_class.input_of(said, greeting: "Greet.").size).to eq(127)
      expect(described_class.input_of(said, greeting: " ").size).to eq(128)
    end

    it "keeps the latest whose tokens fit with the greeting's, and cuts none" do
      each = described_class.tokens_about("x" * 3000)
      fit = described_class::INPUT_TOKENS / each
      said = Array.new(fit + 2) { |n| ["user", "#{n}#{'x' * 2999}"] }
      kept = described_class.input_of(said)
      expect(kept.size).to eq(fit)
      expect(kept.map { |m| m["content"].first["text"].length }.uniq).to eq([3000])
      expect(kept.last["content"].first["text"]).to start_with((fit + 1).to_s)
      left = described_class::INPUT_TOKENS - fit * each
      greeting = "g" * (left * 3 + 3)
      expect(described_class.input_of(said, greeting: greeting).size).to eq(fit - 1)
      expect(described_class.input_of([["user", "x" * 30_000], ["user", "short"]]).size).to eq(1)
      expect(described_class.input_of([["user", "short"], ["user", "x" * 30_000]])).to eq([])
      expect(texts(described_class.input_of([["user", "early"], ["user", "x" * 30_000], ["user", "late"]])).map(&:last)).to eq(["late"])
    end

    it "is put at the start before the greeting, and left out where there is none" do
      history = described_class.input_of([["user", "Hello"]])
      event = described_class.start_event(model: "gpt-live-1.2", instructions: "Be brief.", greeting: "Greet.", history: history)
      expect(texts(event["session"]["input"])).to eq([%w[user input_text Hello], %w[developer input_text Greet.]])
      expect(described_class.start_event(model: "gpt-live-1.2", instructions: "Be brief.")["session"]).not_to have_key("input")
    end
  end

  describe "with tools" do
    BACKEND = { model: "backend-model", instructions: "Thornwick backend.",
                tools: [{ type: "function", name: "tell_time", description: "The time.", parameters: { type: "object" } }] }.freeze

    let(:runs) { [] }

    def tooled(limits: {}, run: ->(call, answer) { runs << [call, answer] })
      bridge(limits: limits, backend: BACKEND, run: run).start
      wait_until { conn.types.include?("session.start") }
      conn.push("type" => "session.started", "session" => { "store" => false })
      wait_until { bridge.open? }
      bridge
    end

    def backend(inner, id = "item_1")
      conn.push("type" => "response.event", "delegation_id" => id, "event" => inner)
    end

    def call(call_id, name = "tell_time", arguments = "{}", id = "item_1")
      backend({ "type" => "response.output_item.done",
                "item" => { "type" => "function_call", "call_id" => call_id, "name" => name, "arguments" => arguments } }, id)
    end

    # What was read so far is taken before the example goes on.
    def taken
      @marks = @marks.to_i + 1
      conn.push("type" => "session.usage.updated", "usage" => { "seconds" => @marks })
      wait_until { bridge.seconds == @marks }
    end

    def outputs
      conn.sent.select { |event| event["type"] == "response.item.create" }.map { |event| event["item"] }
    end

    def stop
      bridge.close(:stop)
      ended
    end

    it "asks at the start for a backend with the model, instructions and tools given, one call at a time" do
      event = described_class.start_event(model: "gpt-live-1.2", instructions: "Be brief.", backend: BACKEND)
      expect(event["session"].keys).to contain_exactly("model", "instructions", "audio", "store", "delegation")
      expect(event["session"]["delegation"]).to eq(
        "type" => "responses",
        "responses" => { "model" => "backend-model", "instructions" => "Thornwick backend.", "tools" => BACKEND[:tools],
                         "tool_choice" => "auto", "parallel_tool_calls" => false }
      )
    end

    it "asks for none where nothing would run its calls" do
      Async do
        bridge(backend: BACKEND).start
        wait_until { conn.types.include?("session.start") }
        bridge.close(:stop)
        ended
      end
      expect(conn.sent.first["session"]["delegation"]).to eq("type" => "client")
    end

    it "runs a call of the backend's and gives its result back, then asks the backend to go on" do
      Async do
        tooled
        conn.push("type" => "session.delegation.created",
                  "delegation" => { "id" => "item_1", "target" => "responses", "response_id" => "resp_Corvane" })
        backend("type" => "response.created", "response" => { "id" => "resp_Corvane" })
        call("call_1", "tell_time", '{"zone":"utc"}')
        taken
        expect(runs.map(&:first)).to eq([{ delegation: "item_1", call_id: "call_1", name: "tell_time",
                                           arguments: { "zone" => "utc" }, round: 1 }])
        backend("type" => "response.completed")
        taken
        expect(conn.types).not_to include("response.item.create", "response.create")
        Thread.new { runs.first.last.call("It is noon.") }.join
        2.times { bridge.answers }
        wait_until { conn.types.include?("response.create") }
        stop
      end
      made = conn.sent.select { |event| event["type"].start_with?("response.") }
      expect(made.map { |event| event.except("event_id") }).to eq(
        [{ "type" => "response.item.create",
           "item" => { "type" => "function_call_output", "call_id" => "call_1", "output" => "It is noon." } },
         { "type" => "response.create" }]
      )
      expect(conn.types).not_to include("session.commentary.append")
      expect(page.select { |m| m["type"] == "sts_tool_call" }).to eq(
        [{ "type" => "sts_tool_call", "name" => "tell_time", "status" => "running", "call_id" => "call_1" },
         { "type" => "sts_tool_call", "name" => "tell_time", "status" => "done", "call_id" => "call_1" }]
      )
      expect(logs.join("\n")).not_to include("Corvane")
    end

    it "asks the backend to go on once every call of the request is answered, and not before" do
      Async do
        tooled
        call("call_1")
        call("call_2")
        call("call_3", "tell_time", "{}", "item_2")
        taken
        runs[0].last.call("Noon.")
        bridge.answers
        taken
        expect(conn.types.count("response.item.create")).to eq(1)
        expect(conn.types).not_to include("response.create")
        runs[1].last.call("Noon.")
        bridge.answers
        wait_until { conn.types.count("response.create") == 1 }
        runs[2].last.call("Noon.")
        bridge.answers
        wait_until { conn.types.count("response.create") == 2 }
        stop
      end
    end

    it "keeps count of a request's rounds and of its calls, whenever the end of a response is told" do
      Async do
        tooled
        call("call_1")
        taken
        runs.last.last.call("Noon.")
        bridge.answers
        wait_until { conn.types.count("response.create") == 1 }
        backend("type" => "response.completed")
        call("call_2")
        taken
        runs.last.last.call("Noon.")
        bridge.answers
        backend("type" => "response.completed")
        call("call_1")
        call("call_3")
        call("call_9", "tell_time", "{}", "item_2")
        taken
        backend("type" => "response.completed")
        taken
        stop
      end
      expect(runs.map { |made, _| [made[:delegation], made[:call_id], made[:round]] })
        .to eq([["item_1", "call_1", 1], ["item_1", "call_2", 2], ["item_1", "call_3", 3], ["item_2", "call_9", 1]])
      expect(conn.types.count("response.create")).to eq(2)
    end

    it "answers a call that is no call of a tool without running it" do
      long = JSON.generate("text" => "x" * described_class::ARGUMENTS)
      Async do
        tooled
        call("call_1", "tell_time", "[1]")
        call("call_2", "tell_time", "{not json")
        call("call_3", "tell time; Hollowfen", "{}")
        call("call_4", "tell_time", long)
        call("call_5", "tell_time", nil)
        call("call_6", "tell_time", "")
        taken
        stop
      end
      expect(runs.map { |made, _| [made[:call_id], made[:arguments]] }).to eq([["call_6", {}]])
      expect(outputs.map { |item| [item["call_id"], item["output"]] })
        .to eq(%w[call_1 call_2 call_3 call_4 call_5].map { |id| [id, described_class::NOT_A_CALL] })
      expect(page.select { |m| m["type"] == "sts_tool_call" }.map { |m| m["status"] }).to eq(%w[error error error error error running])
      expect(logs.join("\n")).not_to include("Hollowfen")
    end

    it "runs only so many calls in a minute of the conversation, whatever request they are of" do
      limit = described_class::TOOL_RUNS
      expect(limit).to eq(20)
      Async do
        tooled
        (limit + 2).times { |n| call("call_#{n}", "tell_time", "{}", "item_#{n}") }
        taken
        expect(runs.size).to eq(limit)
        clock[:now] += 59.9
        call("call_soon", "tell_time", "{}", "item_soon")
        taken
        clock[:now] += 0.1
        call("call_later", "tell_time", "{}", "item_later")
        taken
        stop
      end
      expect(runs.map { |made, _| made[:call_id] }).to eq(Array.new(limit) { |n| "call_#{n}" } + ["call_later"])
      refused = outputs.select { |item| item["output"] == described_class::TOO_MANY }.map { |item| item["call_id"] }
      expect(refused).to eq(["call_#{limit}", "call_#{limit + 1}", "call_soon"])
    end

    it "runs a call once and gives one result for it, and none for a call it did not take" do
      Async do
        tooled
        2.times { call("call_1") }
        call("call bad id")
        backend({ "type" => "response.output_item.done", "item" => { "type" => "message", "call_id" => "call_7" } })
        conn.push("type" => "response.event", "delegation_id" => "bad id", "event" => { "type" => "response.output_item.done",
                  "item" => { "type" => "function_call", "call_id" => "call_8", "name" => "tell_time", "arguments" => "{}" } })
        taken
        answer = runs.first.last
        2.times { answer.call("Noon.") }
        bridge.answers
        backend("type" => "response.completed")
        wait_until { conn.types.include?("response.create") }
        call("call_1")
        taken
        stop
      end
      expect(runs.size).to eq(1)
      expect(outputs.map { |item| item["call_id"] }).to eq(["call_1"])
      expect(conn.types.count("response.create")).to eq(1)
    end

    it "cuts a result that is too long, and answers for a call whose run could not begin" do
      Async do
        tooled(run: lambda { |made, answer|
          raise "Hollowmere" if made[:call_id] == "call_2"

          answer.call("y" * (described_class::OUTPUT + 5))
        })
        call("call_1")
        call("call_2", "tell_time", "{}", "item_2")
        taken
        bridge.answers
        taken
        stop
      end
      expect(outputs.map { |item| [item["call_id"], item["output"].length] })
        .to contain_exactly(["call_1", described_class::OUTPUT], ["call_2", described_class::NOT_RUN.length])
      expect(logs.join("\n")).not_to include("Hollowmere")
    end

    it "cuts what an image is said to be to the length of a result" do
      Async do
        tooled
        call("call_1")
        taken
        runs[0].last.call("A board.", { data_url: "data:image/png;base64,SWxsdW1icmE=", caption: "x" * (described_class::OUTPUT + 1) })
        bridge.answers
        wait_until { conn.types.include?("response.create") }
        stop
      end
      expect(outputs.last["content"].first["text"].length).to eq(described_class::OUTPUT)
    end

    it "gives the responses the backend made to be deleted, once it is over, with whether each ended, those that came while it closed too" do
      Async do
        tooled
        conn.push("type" => "session.delegation.created",
                  "delegation" => { "id" => "item_1", "target" => "responses", "response_id" => "resp_0" })
        backend({ "type" => "response.created", "response" => { "id" => "resp_a" } })
        backend({ "type" => "response.created", "response" => { "id" => "resp_b" } })
        backend({ "type" => "response.failed", "response" => { "id" => "resp_a" } })
        backend({ "type" => "response.in_progress", "response" => { "id" => "resp_a" } })
        backend({ "type" => "response.created", "response" => { "id" => 7 } })
        backend({ "type" => "response.created", "response" => "resp_x" })
        taken
        expect(forgotten).to eq([])
        bridge.close(:stop)
        backend({ "type" => "response.completed", "response" => { "id" => "resp_c" } })
        backend({ "type" => "response.incomplete", "response" => { "id" => "resp_d" } })
        ended
      end
      expect(forgotten).to eq([{ "resp_0" => false, "resp_a" => true, "resp_b" => false, "resp_c" => true, "resp_d" => true }])
      expect(logs.join("\n")).not_to include("resp_0", "resp_a", "resp_b", "resp_c", "resp_d")
    end

    it "gives them where the connection was lost, and ends though they cannot be given" do
      allow(forgotten).to receive(:<<).and_raise("Harrowgate")
      Async do
        tooled
        backend({ "type" => "response.created", "response" => { "id" => "resp_a" } })
        taken
        conn.drop
        wait_until { bridge.finished? }
      end
      expect(forgotten).to have_received(:<<).with({ "resp_a" => false }).once
      expect(endings.map { |how| how[:reason] }).to eq([:connection_lost])
      expect(logs).to include("[Live session=tab] backend responses not deleted: RuntimeError")
    end

    it "gives none where the backend made none" do
      Async do
        tooled
        stop
      end
      expect(forgotten).to eq([])
    end

    it "gives the image a result came with after it and before it asks to go on, for that result alone" do
      picture = "data:image/png;base64,SWxsdW1icmE="
      Async do
        tooled
        call("call_1")
        call("call_2")
        taken
        runs[0].last.call("A board.", { data_url: picture, caption: "Harrowgate board" })
        bridge.answers
        taken
        expect(conn.types.last(2)).to eq(%w[response.item.create response.item.create])
        runs[1].last.call("Noon.")
        bridge.answers
        wait_until { conn.types.include?("response.create") }
        stop
      end
      made = conn.sent.select { |event| event["type"].start_with?("response.") }
      expect(made.map { |event| event["item"]&.fetch("type") || event["type"] })
        .to eq(%w[function_call_output message function_call_output response.create])
      expect(made[1]["item"]).to eq("type" => "message", "role" => "user",
                                    "content" => [{ "type" => "input_text", "text" => "Harrowgate board" },
                                                  { "type" => "input_image", "image_url" => picture }])
      expect(logs.join("\n")).not_to include("SWxsdW1icmE=", "Harrowgate")
      expect(logs).to include("[Live session=tab] tool result name=tell_time output=(8 characters) image=(34 characters)",
                              "[Live session=tab] tool result name=tell_time output=(5 characters) image=none")
    end

    it "gives no result once the conversation is closing" do
      Async do
        tooled
        call("call_1")
        backend("type" => "response.completed")
        taken
        bridge.close(:stop)
        runs.first.last.call("Noon.", { data_url: "data:image/png;base64,SWxsdW1icmE=", caption: "" })
        bridge.answers
        call("call_2")
        taken
        ended
      end
      expect(runs.size).to eq(1)
      expect(conn.types).not_to include("response.item.create", "response.create")
      expect(page.select { |m| m["type"] == "sts_tool_call" }.map { |m| m["status"] }).to eq(["running"])
    end

    it "keeps the backend's text from the page and the log, and shows its length" do
      Async do
        tooled
        backend("type" => "response.output_text.delta", "delta" => "Pellmarsh ")
        backend("type" => "response.output_text.delta", "delta" => "forecast")
        backend("type" => "response.completed")
        backend("type" => "response.unheard_of", "text" => "Pellmarsh")
        taken
        stop
      end
      expect(page.to_json).not_to include("Pellmarsh")
      expect(logs.join("\n")).not_to include("Pellmarsh")
      expect(logs).to include("[Live session=tab] backend response.completed text=(18 characters)")
      expect(logs.grep(/backend event/)).to eq(
        ["[Live session=tab] backend event response.output_text.delta", "[Live session=tab] backend event response.completed",
         "[Live session=tab] backend event response.unheard_of"]
      )
    end

    it "runs nothing for a conversation that asked for no backend" do
      ran = []
      Async do
        begun
        conn.push("type" => "response.event", "delegation_id" => "item_1", "event" => { "type" => "response.output_item.done",
                  "item" => { "type" => "function_call", "call_id" => "call_1", "name" => "tell_time", "arguments" => "{}" } })
        conn.push("type" => "session.usage.updated", "usage" => { "seconds" => 3 })
        wait_until { bridge.seconds == 3 }
        bridge.answers
        bridge.close(:stop)
        ended
      end
      expect(ran).to eq([])
      expect(conn.types).to eq(%w[session.start session.close])
      expect(page.map { |m| m["type"] }).not_to include("sts_tool_call")
    end

    {
      "the client's" => { "type" => "client" },
      "a backend of another model" => { "type" => "responses", "responses" => { "model" => "other-model" } },
      "of a kind not asked for" => { "type" => "decisions" }
    }.each do |what, reported|
      it "closes a session whose requests would be answered by #{what}" do
        Async do
          bridge(backend: BACKEND, run: ->(*) {}).start
          wait_until { conn.types.include?("session.start") }
          conn.push("type" => "session.started", "session" => { "store" => false, "delegation" => reported })
          ended
        end
        expect(endings.map { |how| how[:reason] }).to eq([:delegation])
      end
    end

    [{ "type" => "responses" }, { "type" => "responses", "responses" => { "model" => "backend-model-2026-12-01" } }].each do |reported|
      it "takes a session whose backend is the one asked for (#{reported.keys.size} said of it)" do
        Async do
          bridge(backend: BACKEND, run: ->(*) {}).start
          wait_until { conn.types.include?("session.start") }
          conn.push("type" => "session.started", "session" => { "store" => false, "delegation" => reported })
          wait_until { bridge.open? }
          stop
        end
        expect(endings.map { |how| how[:reason] }).to eq([:stop])
      end
    end

    it "closes a conversation whose backend's settings the provider did not take" do
      Async do
        tooled
        conn.push("type" => "error", "error" => { "code" => "responses_validation_failed", "message" => "Bad tools." })
        ended
      end
      expect(endings.map { |how| [how[:reason], how[:code]] }).to eq([[:backend, "responses_validation_failed"]])
    end
  end
end

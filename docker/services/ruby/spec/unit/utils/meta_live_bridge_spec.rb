# frozen_string_literal: true

require 'spec_helper'
require 'timeout'
require 'async'
require 'async/semaphore'
require 'monadic/utils/meta_live_bridge'

# The provider's socket is always a fake, as is what does the work.
RSpec.describe Monadic::MetaLiveBridge do
  conn_class = Class.new do
    attr_reader :writes, :closes

    def initialize
      @inbox = Async::Queue.new
      @writes = []
      @closes = 0
    end

    def push(type, fields = {})
      @inbox.enqueue({ "event_id" => "e", "type" => type, "message" => { "type" => type }.merge(fields) }.to_json)
    end

    def drop = @inbox.enqueue(nil)
    def read = @inbox.dequeue
    def write(body) = @writes << body
    def flush; end
    def close = @closes += 1
    def sent = @writes.map { |body| JSON.parse(body) }
    def after = sent.drop(1).map { |event| event["message"] }
  end

  worker_class = Class.new do
    attr_reader :asked

    def initialize(replies)
      @replies = replies
      @asked = []
    end

    def input_of(said) = said.map { |role, text| { "role" => role, "text" => text } }

    def ask(input, last: false)
      @asked << [input, last]
      @replies.shift || Monadic::MetaLiveBackend::Reply.new(error: "none left")
    end
  end

  let(:conn) { conn_class.new }
  let(:page) { [] }
  let(:cards) { [] }
  let(:endings) { [] }
  let(:logs) { [] }
  let(:clock) { { now: 100.0 } }
  let(:connects) { [] }
  let(:replies) { [] }
  let(:worker) { worker_class.new(replies) }
  let(:runs) { [] }
  let(:audio) { ["\x01\x02\x03\x04"].pack("m0") }
  let(:model) { "muse-realtime-voice-1.0" }
  let(:backend) { { model: "m", policy: "Hand over what needs a tool." } }

  around { |example| Timeout.timeout(10) { example.run } }

  before do
    allow(Async::WebSocket::Client).to receive(:connect) do |endpoint, **options|
      connects << [endpoint.url.to_s, options]
      conn
    end
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |*args, &block| logs << (block ? block.call : args.first).to_s }
  end

  def reply(text: "", calls: [])
    calls = calls.map { |id, name| { "type" => "function_call", "call_id" => id, "name" => name, "arguments" => "{}" } }
    Monadic::MetaLiveBackend::Reply.new(text: text, calls: calls, items: calls)
  end

  def bridge(**more)
    @bridge ||= described_class.new(**{
      model: model, instructions: "Marrowfen instructions.", api_key: "key-Dunmoor", slot: Async::Semaphore.new(1), tag: "tab",
      page: ->(message) { page << message }, said: ->(said) { cards << [said.speaker, said.text] },
      ended: ->(_bridge, **how) { endings << how }, clock: -> { clock[:now] }, limits: { tick: 3600 },
      backend: backend, worker: worker, run: ->(call, answer) { runs << [call, answer] }
    }.merge(more))
  end

  def wait_until
    till = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 1
    until yield
      raise "not reached" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > till

      sleep 0.002
    end
  end

  def talk(**more)
    Async do
      bridge(**more).start
      wait_until { conn.writes.any? }
      conn.push("session.created", "session" => { "model" => model })
      wait_until { bridge.open? }
      yield
    ensure
      bridge.close(:left)
      wait_until { bridge.finished? }
    end.wait
  end

  def types = page.map { |message| message["type"] }

  it "gives the key and the settings in the first frame alone, and the key to no log" do
    talk(voice: "lamp", delay: 750, history: [{ "role" => "user", "text" => "Earlier." }]) { nil }
    expect(connects).to eq([["wss://api.meta.ai/v1/voice/realtime", {}]])
    first = conn.sent.first
    expect(first.keys).to eq(%w[model authorization session])
    expect(first).to include("model" => model, "authorization" => { "access_token" => "key-Dunmoor" })
    expect(first["session"]).to include("instructions" => "Marrowfen instructions.", "delegation" => { "type" => "CLIENT" },
                                        "delegation_instructions" => "Hand over what needs a tool.",
                                        "preseeded_history" => [{ "role" => "user", "text" => "Earlier." }])
    expect(first.dig("session", "audio", "output", "voice")).to eq("lamp")
    expect(first.dig("session", "audio", "input", "turn_detection", "vad_settings", "endpointing_delay_ms")).to eq(800)
    expect((logs + [bridge.inspect]).join).not_to include("Dunmoor")
    expect(conn.closes).to eq(1)
    expect(endings.first).to include(reason: :left)
  end

  it "hands nothing over where the conversation has no tools" do
    talk(backend: nil, worker: nil) do
      conn.push("conversation.delegation.created", "delegation_id" => "d1")
      wait_until { conn.after.size == 2 }
    end
    expect(conn.sent.first["session"].keys).not_to include("delegation", "delegation_instructions")
    expect(conn.after.first.dig("item", "content", 0, "text")).to eq(described_class::NO_TOOLS)
  end

  it "asks for a greeting once the session is made" do
    talk(greeting: "Greet the user.") { wait_until { conn.after.size == 2 } }
    expect(conn.after.first["item"]).to include("type" => "instruction", "role" => "developer")
    expect(conn.after.last).to eq("type" => "response.create")
    expect(page.first).to include("state" => "started", "greeting" => true)
  end

  it "closes a session of another model" do
    Async do
      bridge.start
      wait_until { conn.writes.any? }
      conn.push("session.created", "session" => { "model" => "other" })
      wait_until { bridge.finished? }
    end.wait
    expect(endings.first).to include(reason: :model)
  end

  it "sends the microphone's audio, and silence while it gives none" do
    talk do
      bridge.audio(audio)
      clock[:now] += 5
      bridge.tick
      wait_until { conn.after.size == 1 }
      clock[:now] += described_class::KEEP
      bridge.tick
      wait_until { conn.after.size == 2 }
    end
    expect(conn.after).to eq([{ "type" => "input_audio_buffer.append", "audio" => audio },
                              { "type" => "input_audio_buffer.append", "audio" => described_class::SILENCE }])
  end

  it "shows a reply as it is spoken, and makes a card of each turn in its order" do
    talk do
      conn.push("input_audio_buffer.speech_started")
      conn.push("input_audio_buffer.speech_stopped")
      conn.push("response.created")
      conn.push("response.output_audio.delta", "delta" => audio)
      conn.push("response.output_audio_transcript.delta", "delta" => "Fern ")
      conn.push("response.output_audio_transcript.delta", "delta" => "and moss.")
      conn.push("response.output_audio_transcript.done", "transcript" => "Fern and moss.")
      conn.push("response.done", "status" => "completed")
      conn.push("conversation.item.input_audio_transcription.completed", "transcript" => "What grows here?")
      wait_until { types.include?("sts_audio_done") }
      sleep 0.02
      bridge.show
    end
    expect(cards).to eq([[:user, "What grows here?"], [:assistant, "Fern and moss."]])
    pieces = page.select { |message| message["type"] == "fragment" }
    expect(pieces.map { |piece| [piece["content"], piece["is_first"]] }).to eq([["Fern ", true], ["and moss.", nil]])
    stretch = page.find { |message| message["type"] == "sts_audio_delta" }["turn_id"]
    expect(pieces.map { |piece| piece["segment_id"] }.uniq).to eq([stretch])
    expect(page.find { |message| message["type"] == "sts_audio_done" }["turn_id"]).to eq(stretch)
  end

  it "stops what is being said when the user speaks, and drops what still comes of it" do
    talk do
      conn.push("response.created")
      conn.push("response.output_audio.delta", "delta" => audio)
      conn.push("response.output_audio_transcript.delta", "delta" => "Fern")
      conn.push("input_audio_buffer.speech_started")
      conn.push("response.output_audio.delta", "delta" => audio)
      conn.push("response.output_audio_transcript.done", "transcript" => "Fern and moss.")
      conn.push("response.done", "status" => "cancelled")
      conn.push("response.created")
      conn.push("response.output_audio.delta", "delta" => audio)
      wait_until { page.count { |message| message["type"] == "sts_audio_delta" } == 2 }
      bridge.show
    end
    first, second = page.select { |message| message["type"] == "sts_audio_delta" }.map { |message| message["turn_id"] }
    expect(first).not_to eq(second)
    expect(page.select { |message| message["type"] == "sts_audio_cancelled" }).to eq([{ "type" => "sts_audio_cancelled", "turn_id" => first }])
    expect(cards.first).to eq([:assistant, "Fern"])
  end

  it "does the work with the words of the user, runs its calls, and has the result told" do
    replies.push(reply(calls: [%w[c1 look]]), reply(text: "A map of Marrowfen."))
    talk(said_before: [["assistant", "Hello."]]) do
      conn.push("input_audio_buffer.speech_started")
      conn.push("conversation.delegation.created", "delegation_id" => "d1")
      conn.push("conversation.delegation.created", "delegation_id" => "d1")
      sleep 0.02
      bridge.answers
      expect(worker.asked).to eq([])
      conn.push("conversation.item.input_audio_transcription.completed", "transcript" => "What is on the board?")
      wait_until { bridge.answers.then { runs.any? } }
      expect(runs.first.first).to include(delegation: "d1", call_id: "c1", name: "look", arguments: {})
      runs.first.last.call("A map", { data_url: "data:image/png;base64,AA", caption: "The board" })
      wait_until { bridge.answers.then { conn.after.size == 2 } }
    end
    first, second = worker.asked.map(&:first)
    expect(first).to eq([{ "role" => "assistant", "text" => "Hello." }, { "role" => "user", "text" => "What is on the board?" }])
    expect(second.drop(2).map { |item| item["type"] || item["role"] }).to eq(%w[function_call function_call_output user])
    expect(conn.after.first["item"]).to eq("type" => "commentary", "role" => "delegation_output", "delegation_id" => "d1",
                                           "content" => [{ "type" => "input_text", "text" => "A map of Marrowfen." }])
    expect(conn.after.last).to eq("type" => "response.create")
    expect(page.select { |message| message["type"] == "sts_tool_call" }.map { |message| message["status"] }).to eq(%w[running done])
  end

  it "asks again only when every call has its result" do
    replies.push(reply(calls: [%w[c1 look], ["c2", "bad name!"]]), reply(text: "Done."))
    talk do
      conn.push("conversation.delegation.created", "delegation_id" => "d1")
      wait_until { bridge.answers.then { runs.any? } }
      bridge.answers
      expect(worker.asked.size).to eq(1)
      runs.first.last.call("ok")
      wait_until { bridge.answers.then { conn.after.size == 2 } }
    end
    expect(worker.asked.size).to eq(2)
    expect(runs.size).to eq(1)
  end

  it "says that a work failed, and ends one that goes round too often" do
    talk do
      conn.push("conversation.delegation.created", "delegation_id" => "d1")
      wait_until { bridge.answers.then { conn.after.size == 2 } }
      expect(conn.after.first.dig("item", "content", 0, "text")).to eq(described_class::WORK_FAILED)

      described_class::ROUNDS.times { |n| replies.push(reply(calls: [["r#{n}", "look"]])) }
      conn.push("conversation.delegation.created", "delegation_id" => "d2")
      done = 0
      wait_until do
        bridge.answers
        runs.drop(done).each { |_, answer| answer.call("ok") }
        done = runs.size
        conn.after.size == 4
      end
    end
    expect(worker.asked.last.last).to be(true)
    expect(runs.size).to eq(described_class::ROUNDS - 1)
  end

  def told_back = conn.after.filter_map { |message| message.dig("item", "content", 0, "text") }

  it "sends nothing for a work once Tools is off, at its beginning or between its rounds" do
    on = true
    replies.push(reply(calls: [%w[c1 look]]), reply(text: "Never asked."))
    talk(tools_on: -> { on }) do
      conn.push("conversation.delegation.created", "delegation_id" => "d1")
      wait_until { bridge.answers.then { runs.any? } }
      on = false
      runs.first.last.call("ok")
      wait_until { bridge.answers.then { told_back.size == 1 } }
      conn.push("conversation.delegation.created", "delegation_id" => "d2")
      wait_until { bridge.answers.then { told_back.size == 2 } }
    end
    expect(told_back).to eq([described_class::NO_TOOLS] * 2)
    expect(worker.asked.size).to eq(1)
  end

  it "does not do an earlier request again when the words of the last did not come" do
    talk(said_before: [["user", "Delete the fern note."], ["assistant", "Deleted."]]) do
      conn.push("input_audio_buffer.speech_started")
      conn.push("conversation.delegation.created", "delegation_id" => "d1")
      sleep 0.02
      bridge.answers
      expect(told_back).to eq([])
      clock[:now] += described_class::WORDS_WAIT
      wait_until { bridge.answers.then { told_back.any? } }
    end
    expect(told_back).to eq([described_class::NOT_HEARD])
    expect(worker.asked).to eq([])
  end

  it "does a work with the words that came, when their end did not" do
    replies.push(reply(text: "Done."))
    talk do
      conn.push("input_audio_buffer.speech_started")
      conn.push("conversation.item.input_audio_transcription.delta", "delta" => "Draw a fern")
      conn.push("conversation.delegation.created", "delegation_id" => "d1")
      wait_until { page.any? { |message| message["type"] == "stt_partial" } }
      sleep 0.02
      clock[:now] += described_class::WORDS_WAIT
      wait_until { bridge.answers.then { told_back.any? } }
    end
    expect(worker.asked.first.first).to eq([{ "role" => "user", "text" => "Draw a fern" }])
  end

  it "does a work once for its id, and only so many in a minute" do
    limit = described_class::DELEGATION_REPLIES
    (limit + 1).times { replies.push(reply(text: "Done.")) }
    talk do
      2.times { conn.push("conversation.delegation.created", "delegation_id" => "d0") }
      (1..limit).each { |n| conn.push("conversation.delegation.created", "delegation_id" => "d#{n}") }
      wait_until { bridge.answers.then { told_back.size == limit + 1 } }
    end
    expect(worker.asked.size).to eq(limit)
    expect(told_back.count("Done.")).to eq(limit)
    expect(told_back).to include(described_class::WORK_FAILED)
  end

  it "stops the work and runs no tool of it when the conversation ends" do
    gate = Thread::Queue.new
    threads = []
    allow(worker).to receive(:ask) do
      threads << Thread.current
      gate.pop
    end
    talk do
      conn.push("conversation.delegation.created", "delegation_id" => "d1")
      wait_until { bridge.answers.then { threads.any? } }
    end
    wait_until { threads.none?(&:alive?) }
    sent = conn.writes.size
    bridge.instance_variable_get(:@replies) << ["d1", reply(calls: [%w[c1 look]])]
    bridge.answers
    expect(runs).to eq([])
    expect(conn.writes.size).to eq(sent)
  end

  it "keeps a result within what one item takes" do
    long = "moss " * 5_000
    expect(described_class.tokens_about(described_class.cut(long))).to be <= described_class::ITEM_TOKENS
    expect(described_class.cut(" fern ")).to eq("fern")
  end

  it "keeps of what was said the latest that fits" do
    said = [["user", "a" * 60_000], ["assistant", "Fern."], ["user", "Moss."]]
    expect(described_class.input_of(said)).to eq([{ "role" => "assistant", "text" => "Fern." }, { "role" => "user", "text" => "Moss." }])
  end

  it "ends and says so when the connection is lost, and makes no other" do
    Async do
      bridge.start
      wait_until { conn.writes.any? }
      conn.push("session.created")
      wait_until { bridge.open? }
      conn.drop
      wait_until { bridge.finished? }
    end.wait
    expect(endings.first).to include(reason: :connection_lost)
    expect(connects.size).to eq(1)
    expect(conn.closes).to eq(1)
  end

  it "ends with the provider's word when the first frame is refused" do
    Async do
      bridge.start
      wait_until { conn.writes.any? }
      conn.push("error", "error" => { "type" => "invalid_request_error", "param" => "authorization.access_token", "message" => "bad" })
      wait_until { bridge.finished? }
    end.wait
    expect(endings.first).to include(reason: :refused, code: "invalid_request_error")
  end

  it "closes the connection when the server goes down" do
    Async do |task|
      inner = task.async { bridge.start; sleep }
      wait_until { conn.writes.any? }
      conn.push("session.created")
      wait_until { bridge.open? }
      inner.stop
      bridge.instance_variable_get(:@task).stop
      wait_until { bridge.finished? }
    end.wait
    expect(conn.closes).to eq(1)
  end
end

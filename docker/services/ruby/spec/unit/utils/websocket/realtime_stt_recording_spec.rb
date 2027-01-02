# frozen_string_literal: true

require "spec_helper"
require "async"
require "monadic/utils/websocket"
require "monadic/utils/websocket/audio_stream_handler"

# A stand-in for the provider's socket: it answers each frame it is sent as
# the block of the example says.
class StandInSocket
  attr_reader :sent

  def initialize(&answer)
    @answer = answer
    @sent = []
    @replies = Async::Queue.new
  end

  def write(body)
    frame = JSON.parse(body)
    [@answer.call(frame, self)].flatten.compact.each { |reply| say(reply) }
    @sent << frame
  end

  def flush; end

  def say(reply) = @replies.enqueue(reply)

  def read
    reply = @replies.dequeue
    raise reply if reply.is_a?(Exception)

    reply == :close ? nil : reply.to_json
  end

  def audio
    sent.filter_map { |frame| frame.dig("realtimeInput", "audio", "data") || (frame["audio"] if frame["type"] == "input_audio_buffer.append") }
  end
end

RSpec.describe Monadic::Utils::RealtimeSttRecording do
  let(:host) do
    Class.new do
      include WebSocketHelper
      attr_reader :session, :told

      def initialize
        @session = {}
        @told = []
      end

      def send_or_broadcast(payload, _id) = @told << JSON.parse(payload)
      def send_error(message, _id) = @told << { "type" => "error", "content" => message }
    end.new
  end
  let(:sockets) { [] }
  # A tenth of a second that can hold speech, and one that cannot.
  let(:voice) { [([3000, -3000] * 800).pack("s<*")].pack("m0") }
  let(:hush) { [([30, -30] * 800).pack("s<*")].pack("m0") }
  let(:connections) { [] }
  let(:slots) { Async::Semaphore.new(1) }
  let(:model) { "gemini-transcribe-live-1" }
  let(:refusal) { Protocol::WebSocket::ClosedError.new("API key not valid", 1007) }

  before do
    stub_const("CONFIG", { "GEMINI_API_KEY" => "test-key", "OPENAI_API_KEY" => "open-key" })
    { SETTLE: 0.03, SETTLE_LIMIT: 0.15, ANSWER_LIMIT: 0.3, READY_LIMIT: 0.3 }.each do |name, seconds|
      stub_const("#{described_class}::#{name}", seconds)
    end
    stub_const("Monadic::Utils::RealtimeSttWire::Gemini::SILENCE_LIMIT", 1)
    allow(WebSocketHelper).to receive(:realtime_stt_semaphore).and_return(slots)
    allow(Async::WebSocket::Client).to receive(:connect) do |endpoint, headers:, &block|
      connections << [endpoint.url.to_s, headers]
      block.call(sockets.fetch(connections.size - 1))
    end
  end

  def interim(text) = { serverContent: { interimInputTranscription: { text: text } } }
  def piece(text) = { serverContent: { inputTranscription: { text: text } } }
  def turn_end = { serverContent: { turnComplete: true } }

  def input(frame) = frame["realtimeInput"] || {}

  def socket(audio: [], finish: [])
    StandInSocket.new do |frame, _socket|
      if frame["setup"] then { setupComplete: {} }
      elsif input(frame)["audio"] then audio.shift
      elsif input(frame)["activityEnd"] then finish
      end
    end
  end

  def later(seconds)
    Async { |task| task.sleep(seconds); yield }
    nil
  end

  def play(limit: 5)
    Async { |task| task.with_timeout(limit) { yield task } }.wait
  end

  def say(task, chunk, lang: "en", id: "")
    host.handle_audio_chunk(nil, { "content" => chunk, "stt_model" => model, "lang_code" => lang, "recording_id" => id })
    task.sleep(0.005)
  end

  def recording = host.session[:_realtime_stt]

  def record(chunks, lang: "en")
    play do |task|
      chunks.each { |chunk| say(task, chunk, lang: lang) }
      one = recording
      host.handle_audio_commit(nil, {})
      one.wait
    end
  end

  def of(type) = host.told.select { |message| message["type"] == type }.map { |message| message["content"] }
  def results = host.told.select { |message| message["type"] == "stt" }

  it "sends the setup, then the recording as one activity" do
    sockets << socket(audio: [nil, interim("hello")], finish: [piece("hello there"), turn_end])
    record(%w[QQ== Qg==])

    expect(connections).to eq([[Monadic::Utils::RealtimeSttWire::Gemini::URL, { "x-goog-api-key" => "test-key" }]])
    expect(sockets.first.sent).to eq([
      { "setup" => { "model" => "models/#{model}", "generationConfig" => { "responseModalities" => ["TEXT"] },
                     "inputAudioTranscription" => { "languageCodes" => ["en-US"] },
                     "realtimeInputConfig" => { "automaticActivityDetection" => { "disabled" => true } } } },
      { "realtimeInput" => { "activityStart" => {} } },
      { "realtimeInput" => { "audio" => { "data" => "QQ==", "mimeType" => "audio/pcm;rate=16000" } } },
      { "realtimeInput" => { "audio" => { "data" => "Qg==", "mimeType" => "audio/pcm;rate=16000" } } },
      { "realtimeInput" => { "activityEnd" => {} } }
    ])
    expect(of("stt_partial").first).to eq("hello")
    expect(results).to eq([{ "type" => "stt", "content" => "hello there", "logprob" => nil }])
    expect(of("error")).to be_empty
    expect(recording).to be_over
    expect(host.session[:parameters]["stt_model"]).to eq(model)
  end

  it "shows the finished pieces with the present guess and joins them once" do
    sockets << socket(audio: [interim("今日"), piece("今日 は"), interim("晴れ")], finish: [piece("晴れ です"), turn_end])
    record(%w[QQ== QQ== QQ==], lang: "ja")
    expect(of("stt_partial")).to eq(%w[今日 今日は 今日は晴れ 今日は晴れです])
    expect(of("stt")).to eq(["今日は晴れです"])
  end

  it "waits for the first text, and for each further piece, after the end of the turn is reported" do
    sockets << StandInSocket.new do |frame, socket|
      if frame["setup"] then { setupComplete: {} }
      elsif input(frame)["activityEnd"]
        later(0.08) { socket.say(piece("good")) }
        later(0.10) { socket.say(piece("morning")) }
        turn_end
      end
    end
    record(%w[QQ==])
    expect(of("stt")).to eq(["good morning"])
  end

  it "keeps the last guess when its finished text never comes" do
    sockets << socket(audio: [interim("good mor")], finish: [turn_end])
    record(%w[QQ==])
    expect(of("stt")).to eq(["good mor"])
  end

  it "gives an empty result for a recording without speech, with or without the end of the turn" do
    stub_const("Monadic::Utils::RealtimeSttWire::Gemini::SILENCE_LIMIT", 0.05)
    stub_const("#{described_class}::ANSWER_LIMIT", 60)
    [[turn_end], []].each do |finish|
      sockets << socket(finish: finish)
      record([hush])
    end
    expect(results).to eq([{ "type" => "stt", "content" => "", "logprob" => nil }] * 2)
    expect(of("error")).to be_empty
  end

  it "waits for the first text of what can be speech, and says so when none comes" do
    stub_const("Monadic::Utils::RealtimeSttWire::Gemini::SILENCE_LIMIT", 0.02)
    sockets << StandInSocket.new do |frame, socket|
      if frame["setup"] then { setupComplete: {} }
      elsif input(frame)["activityEnd"] then later(0.1) { socket.say(piece("yes")); socket.say(turn_end) }
      end
    end
    sockets << socket
    2.times { record([hush, voice]) }
    expect(results).to eq([{ "type" => "stt", "content" => "yes", "logprob" => nil }])
    expect(of("error")).to eq(["Realtime STT timed out waiting for transcript"])
  end

  it "waits longer than for silence once there is text" do
    stub_const("Monadic::Utils::RealtimeSttWire::Gemini::SILENCE_LIMIT", 0.05)
    sockets << StandInSocket.new do |frame, socket|
      if frame["setup"] then { setupComplete: {} }
      elsif input(frame)["activityEnd"]
        later(0.03) { socket.say(interim("good")) }
        later(0.12) { socket.say(piece("good morning")); socket.say(turn_end) }
      end
    end
    record(%w[QQ==])
    expect(results).to eq([{ "type" => "stt", "content" => "good morning", "logprob" => nil }])
  end

  it "closes a recording that was never stopped when the next one begins" do
    sockets << socket << socket(audio: [piece("hello")], finish: [turn_end])
    play do |task|
      say(task, "QQ==", id: "r1")
      say(task, "Qg==", id: "r2")
      task.sleep(0.01)
      host.handle_audio_commit(nil, {})
      recording.wait
    end
    expect(sockets.map(&:audio)).to eq([["QQ=="], ["Qg=="]])
    expect(of("stt")).to eq(["hello"])
  end

  it "keeps what was heard when the end is never reported" do
    sockets << socket(audio: [piece("hello")])
    record(%w[QQ==])
    expect(results).to eq([{ "type" => "stt", "content" => "hello", "logprob" => nil, "incomplete" => true }])
  end

  describe "a recording that takes several connections" do
    it "goes on in another when it is longer than one allows" do
      stub_const("Monadic::Utils::RealtimeSttWire::Gemini::SESSION_SECONDS", 0)
      sockets << socket(audio: [piece("one")], finish: [turn_end])
      sockets << socket(audio: [piece("two")], finish: [turn_end])
      record(%w[QQ== Qg==])
      expect(sockets.map(&:audio)).to eq([["QQ=="], ["Qg=="]])
      expect(of("stt_partial").last).to eq("one two")
      expect(results).to eq([{ "type" => "stt", "content" => "one two", "logprob" => nil }])
    end

    it "goes on in another when a long silence gets no answer" do
      stub_const("Monadic::Utils::RealtimeSttWire::Gemini::SESSION_SECONDS", 0)
      stub_const("#{described_class}::ANSWER_LIMIT", 0.03)
      sockets << socket << socket(audio: [piece("two")], finish: [turn_end])
      record(%w[QQ== Qg==])
      expect(results).to eq([{ "type" => "stt", "content" => "two", "logprob" => nil }])
    end

    it "marks the result when one that can hold speech was never answered, first or last" do
      stub_const("Monadic::Utils::RealtimeSttWire::Gemini::SESSION_SECONDS", 0)
      stub_const("Monadic::Utils::RealtimeSttWire::Gemini::SILENCE_LIMIT", 0.02)
      stub_const("#{described_class}::ANSWER_LIMIT", 0.06)
      sockets << socket << socket(audio: [piece("two")], finish: [turn_end])
      record([voice, voice])
      sockets << socket(audio: [piece("one")], finish: [turn_end]) << socket
      record([voice, voice])
      expect(results).to eq(%w[two one].map { |text| { "type" => "stt", "content" => text, "logprob" => nil, "incomplete" => true } })
    end

    it "goes on in another when one is closed after the end of its turn" do
      stub_const("Monadic::Utils::RealtimeSttWire::Gemini::SESSION_SECONDS", 0)
      sockets << socket(audio: [piece("one")], finish: [turn_end, :close])
      sockets << socket(audio: [piece("two")], finish: [turn_end])
      record(%w[QQ== Qg==])
      expect(results).to eq([{ "type" => "stt", "content" => "one two", "logprob" => nil }])
    end

    it "goes on in another when one is closed midway, and says that some may be missing" do
      sockets << socket(audio: [piece("one")]) << socket(audio: [piece("two")], finish: [turn_end])
      play do |task|
        say(task, "QQ==")
        sockets.first.say(:close)
        task.sleep(0.01)
        say(task, "Qg==")
        host.handle_audio_commit(nil, {})
        recording.wait
      end
      expect(results).to eq([{ "type" => "stt", "content" => "one two", "logprob" => nil, "incomplete" => true }])
      expect(of("error")).to be_empty
    end

    it "gives the kept text only when stopped, once the next one hears nothing" do
      sockets << socket(audio: [piece("one")]) << StandInSocket.new { |frame, _s| :close if frame["setup"] }
      play do |task|
        say(task, "QQ==")
        sockets.first.say(:close)
        task.sleep(0.01)
        3.times { say(task, "Qg==") }
        expect(results).to be_empty
        expect(connections.size).to eq(2)
        host.handle_audio_commit(nil, {})
      end
      expect(results).to eq([{ "type" => "stt", "content" => "one", "logprob" => nil, "incomplete" => true }])
      expect(connections.size).to eq(2)
    end

    it "ends without an empty activity when stopped just after one was closed" do
      sockets << socket(audio: [piece("one")]) << socket
      play do |task|
        say(task, "QQ==")
        sockets.first.say(:close)
        task.sleep(0.01)
        host.handle_audio_commit(nil, {})
        recording.wait
      end
      expect(sockets.last.sent.size).to eq(1)
      expect(of("stt")).to eq(["one"])
    end

    it "sends again only the chunk whose arrival is not known" do
      broken = socket(audio: [piece("one")])
      allow(broken).to receive(:flush) { raise IOError, "broken pipe" if input(broken.sent.last).dig("audio", "data") == "Qg==" }
      sockets << broken << socket(audio: [piece("two")], finish: [turn_end])
      record(%w[QQ== Qg==])
      expect(sockets.map(&:audio)).to eq([%w[QQ== Qg==], ["Qg=="]])
      expect(results).to eq([{ "type" => "stt", "content" => "one two", "logprob" => nil, "incomplete" => true }])
    end

    it "takes no more text from one that was replaced" do
      sockets << socket(audio: [piece("one")]) << socket(audio: [piece("two")], finish: [turn_end])
      play do |task|
        say(task, "QQ==")
        replaced = recording.instance_variable_get(:@connection)
        sockets.first.say(:close)
        task.sleep(0.01)
        recording.send(:take, :message, replaced, JSON.parse({ error: { message: "late" } }.to_json))
        say(task, "Qg==")
        host.handle_audio_commit(nil, {})
        recording.wait
      end
      expect(of("stt")).to eq(["one two"])
      expect(of("error")).to be_empty
    end

    it "sends audio again that could not be written" do
      broken = StandInSocket.new do |frame, _s|
        if frame["setup"] then { setupComplete: {} }
        elsif input(frame)["audio"]
          raise IOError, "broken pipe" if input(frame).dig("audio", "data") == "Qg=="

          piece("one")
        end
      end
      sockets << broken << socket(audio: [piece("two")], finish: [turn_end])
      record(%w[QQ== Qg==])
      expect(sockets.map(&:audio)).to eq([["QQ=="], ["Qg=="]])
      expect(of("stt")).to eq(["one two"])
    end
  end

  describe "a recording that fails" do
    it "opens no more connections and gives the reason again when it is stopped" do
      sockets << StandInSocket.new { |frame, _s| refusal if frame["setup"] }
      record(%w[QQ== QQ== QQ==])
      expect(connections.size).to eq(1)
      expect(of("error")).to eq(["Realtime STT: the connection was closed: API key not valid"] * 2)

      sockets << socket(audio: [piece("hello")], finish: [turn_end])
      record(%w[QQ==])
      expect(of("stt")).to eq(["hello"])
    end

    it "frees its slot at an error sent while it waits for audio, and takes the next recording" do
      sockets << socket(audio: [{ error: { message: "Quota exceeded" } }])
      play do |task|
        say(task, "QQ==")
        recording.wait
        expect(of("error")).to eq(["Realtime STT: Quota exceeded"])
        expect(slots.count).to eq(0)
        say(task, "Qg==")
        host.handle_audio_commit(nil, {})
        sockets << socket(audio: [piece("hello")], finish: [turn_end])
        say(task, "Qw==")
        host.handle_audio_commit(nil, {})
        recording.wait
      end
      expect(of("error")).to eq(["Realtime STT: Quota exceeded"] * 2)
      expect(sockets.last.audio).to eq(["Qw=="])
      expect(of("stt")).to eq(["hello"])
    end

    it "takes the next recording even when it was never stopped" do
      sockets << StandInSocket.new { |frame, _s| refusal if frame["setup"] }
      sockets << socket(audio: [piece("hello")], finish: [turn_end])
      play do |task|
        say(task, "QQ==", id: "r1")
        say(task, "Qg==", id: "r2")
        host.handle_audio_commit(nil, {})
        recording.wait
      end
      expect(sockets.last.audio).to eq(["Qg=="])
      expect(of("stt")).to eq(["hello"])
    end

    it "gives the reason once when it is stopped before the error is handled" do
      sockets << socket
      play do |task|
        say(task, "QQ==")
        sockets.first.say({ error: { message: "Quota exceeded" } })
        host.handle_audio_commit(nil, {})
        recording.wait
      end
      expect(of("error")).to eq(["Realtime STT: Quota exceeded"])
    end

    it "keeps what was heard before an error, stopped before or after it" do
      [true, false].each do |stopped_first|
        sockets << socket(audio: [piece("one")])
        play do |task|
          say(task, "QQ==")
          host.handle_audio_commit(nil, {}) if stopped_first
          sockets.last.say({ error: { message: "Quota exceeded" } })
          task.sleep(0.01)
          host.handle_audio_commit(nil, {}) unless stopped_first
        end
      end
      expect(results).to eq([{ "type" => "stt", "content" => "one", "logprob" => nil, "incomplete" => true }] * 2)
      expect(of("error")).to be_empty
    end

    it "keeps the text of the connection before one that is refused" do
      sockets << socket(audio: [piece("one")])
      sockets << StandInSocket.new { |frame, _s| { error: { message: "Too many sessions" } } if frame["setup"] }
      play do |task|
        say(task, "QQ==")
        sockets.first.say(:close)
        task.sleep(0.01)
        host.handle_audio_commit(nil, {})
        recording.wait
      end
      expect(results).to eq([{ "type" => "stt", "content" => "one", "logprob" => nil, "incomplete" => true }])
    end

    it "does not wait for ever after a second word that the session is ready" do
      sockets << socket(finish: [{ setupComplete: {} }])
      record(%w[QQ==])
      expect(of("stt")).to eq([""])
    end

    it "does not wait for ever for a frame to be written" do
      stub_const("#{described_class}::WRITE_LIMIT", 0.03)
      stuck = socket(audio: [piece("one")])
      allow(stuck).to receive(:flush) { Async::Task.current.sleep(10) if input(stuck.sent.last)["activityEnd"] }
      sockets << stuck << socket
      play(limit: 1) do |task|
        say(task, "QQ==")
        host.handle_audio_commit(nil, {})
        recording.wait
      end
      expect(results).to eq([{ "type" => "stt", "content" => "one", "logprob" => nil, "incomplete" => true }])
      expect(slots.count).to eq(0)
    end

    it "does not wait for a session that is never ready" do
      stub_const("#{described_class}::READY_LIMIT", 0.03)
      sockets << StandInSocket.new { nil }
      play do |task|
        say(task, "QQ==")
        task.sleep(0.05)
        expect(of("error").size).to eq(1)
        expect(slots.count).to eq(0)
      end
    end

    it "names the missing key and opens no connection" do
      stub_const("CONFIG", { "OPENAI_API_KEY" => "other" })
      play { |task| say(task, "QQ==") }
      expect(connections).to be_empty
      expect(of("error")).to eq(["GEMINI_API_KEY is not configured"])
    end
  end

  describe "a recording that is given up" do
    it "sends no text" do
      sockets << socket(audio: [piece("hello")], finish: [turn_end])
      play do |task|
        say(task, "QQ==")
        one = recording
        host.handle_audio_abort(nil, {})
        one.wait
      end
      expect(of("stt") + of("error")).to be_empty
      expect(slots.count).to eq(0)
    end

    it "leaves the wait for a slot, and the next recording has only its own audio" do
      sockets << socket(audio: [piece("hello")], finish: [turn_end])
      play do |task|
        slots.acquire
        say(task, "QQ==")
        host.handle_audio_abort(nil, {})
        say(task, "Qg==")
        slots.release
        task.sleep(0.01)
        host.handle_audio_commit(nil, {})
        recording.wait
      end
      expect(connections.size).to eq(1)
      expect(sockets.first.audio).to eq(["Qg=="])
      expect(of("stt")).to eq(["hello"])
    end

    it "ends by itself when no more audio comes" do
      stub_const("#{described_class}::IDLE_LIMIT", 0.03)
      sockets << socket
      play { |task| say(task, "QQ=="); recording.wait }
      expect(recording).to be_over
      expect(host.told).to be_empty
    end
  end

  it "gives its result when stopped while held audio takes longer to send than the page may be silent" do
    stub_const("#{described_class}::IDLE_LIMIT", 0.05)
    slow = StandInSocket.new { |frame, _s| [piece("hello"), turn_end] if input(frame)["activityEnd"] }
    allow(slow).to receive(:flush) { Async::Task.current.sleep(0.025) if input(slow.sent.last)["audio"] }
    sockets << slow
    play do |task|
      %w[QQ== Qg== Qw==].each { |chunk| say(task, chunk) }
      slow.say({ setupComplete: {} })
      task.sleep(0.02)
      host.handle_audio_commit(nil, {})
      recording.wait
    end
    expect(slow.audio).to eq(%w[QQ== Qg== Qw==])
    expect(input(slow.sent.last)).to have_key("activityEnd")
    expect(results).to eq([{ "type" => "stt", "content" => "hello", "logprob" => nil }])
    expect(slots.count).to eq(0)
  end

  it "drops a chunk that arrives just after the stop" do
    sockets << socket(audio: [piece("hello")], finish: [turn_end])
    play do |task|
      say(task, "QQ==", id: "r1")
      host.handle_audio_commit(nil, {})
      say(task, "Qg==", id: "r1")
      recording.wait
      say(task, "Qg==", id: "r1")
    end
    expect(sockets.first.audio).to eq(["QQ=="])
    expect(connections.size).to eq(1)
    expect(of("stt")).to eq(["hello"])
  end

  it "says that nothing was recorded when stopped without audio" do
    host.handle_audio_commit(nil, {})
    expect(of("error")).to eq(["No audio captured"])
    expect { host.handle_audio_abort(nil, {}) }.not_to raise_error
  end

  context "with an OpenAI model" do
    let(:model) { "gpt-realtime-whisper" }
    let(:kind) { "conversation.item.input_audio_transcription" }

    def open_socket(on_audio: nil, on_commit: nil)
      StandInSocket.new do |frame, socket|
        case frame["type"]
        when "session.update" then { type: "session.updated" }
        when "input_audio_buffer.append" then on_audio
        when "input_audio_buffer.commit" then on_commit&.call(socket)
        end
      end
    end

    it "keeps to its own service and frames" do
      sockets << open_socket(on_audio: { type: "#{kind}.delta", delta: "hel" },
                             on_commit: ->(socket) { later(0.01) { socket.say({ type: "#{kind}.completed", transcript: "hello" }) } })
      record(%w[QQ==])
      expect(connections).to eq([[Monadic::Utils::RealtimeSttWire::OpenAI::URL, { "Authorization" => "Bearer open-key" }]])
      expect(sockets.first.sent.map { |frame| frame["type"] }).to eq(%w[session.update input_audio_buffer.append input_audio_buffer.commit])
      expect(of("stt_partial")).to eq(["hel"])
      expect(results).to eq([{ "type" => "stt", "content" => "hello", "logprob" => nil }])
    end

    it "says so when no answer comes" do
      sockets << open_socket
      record(%w[QQ==])
      expect(of("error")).to eq(["Realtime STT timed out waiting for transcript"])
      expect(results).to be_empty
    end

    it "gives the text as the service wrote it" do
      sockets << open_socket(on_audio: { type: "#{kind}.delta", delta: " 東京 大" },
                             on_commit: ->(_s) { { type: "#{kind}.completed", transcript: "東京 大学 " } })
      record(%w[QQ==])
      expect(of("stt_partial")).to eq([" 東京 大"])
      expect(of("stt")).to eq(["東京 大学 "])
    end

    it "gives the reason for an error when it is stopped, and frees its slot" do
      sockets << open_socket(on_audio: { type: "error", error: { message: "Invalid model" } })
      record(%w[QQ== Qg==])
      expect(of("error")).to eq(["Realtime STT: Invalid model"] * 2)
      expect(slots.count).to eq(0)
    end
  end
end

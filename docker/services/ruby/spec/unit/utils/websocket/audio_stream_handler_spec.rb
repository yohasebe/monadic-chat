# frozen_string_literal: true

require 'spec_helper'
require 'async'
require 'async/semaphore'
require 'json'
require 'monadic/utils/extra_logger'
require 'monadic/utils/websocket/audio_stream_handler'
require 'monadic/utils/websocket/sts_stream_handler'
require 'monadic/utils/websocket'

# The `session.update` payload sent to OpenAI and the cap on connections; the
# recording itself is in realtime_stt_recording_spec.rb.
RSpec.describe "WebSocketHelper realtime STT bridge — wire contract" do
  describe "the session setup" do
    def setup_of(model:, lang:)
      JSON.parse(Monadic::Utils::RealtimeSttWire::OpenAI.setup(model, lang).to_json)
    end

    def parsed_audio_input(model:, lang:)
      setup_of(model: model, lang: lang).dig("session", "audio", "input")
    end

    it "emits a session.update envelope with type=transcription" do
      body = setup_of(model: "gpt-realtime-whisper", lang: nil)
      expect(body["type"]).to eq("session.update")
      expect(body.dig("session", "type")).to eq("transcription")
    end

    it "pins the audio format to audio/pcm @ 24kHz" do
      audio_in = parsed_audio_input(model: "gpt-realtime-whisper", lang: nil)
      expect(audio_in["format"]).to eq({ "type" => "audio/pcm", "rate" => 24_000 })
    end

    it "carries the transcription model in transcription.model" do
      audio_in = parsed_audio_input(model: "gpt-4o-transcribe", lang: nil)
      expect(audio_in.dig("transcription", "model")).to eq("gpt-4o-transcribe")
    end

    it "omits turn_detection entirely for gpt-realtime-whisper (server rejects it)" do
      audio_in = parsed_audio_input(model: "gpt-realtime-whisper", lang: nil)
      expect(audio_in.key?("turn_detection")).to be(false)
    end

    it "sends turn_detection: null for gpt-4o-transcribe to disable server VAD" do
      audio_in = parsed_audio_input(model: "gpt-4o-transcribe", lang: nil)
      expect(audio_in.key?("turn_detection")).to be(true)
      expect(audio_in["turn_detection"]).to be_nil
    end

    it "sends turn_detection: null for gpt-4o-mini-transcribe" do
      audio_in = parsed_audio_input(model: "gpt-4o-mini-transcribe", lang: nil)
      expect(audio_in["turn_detection"]).to be_nil
    end

    it "omits transcription.language when lang is nil ('auto')" do
      audio_in = parsed_audio_input(model: "gpt-realtime-whisper", lang: nil)
      expect(audio_in["transcription"].key?("language")).to be(false)
    end

    it "sets transcription.language when lang is provided" do
      audio_in = parsed_audio_input(model: "gpt-realtime-whisper", lang: "ja")
      expect(audio_in.dig("transcription", "language")).to eq("ja")
    end

    it "gives a model that takes a list of languages the list, and no single one" do
      audio_in = parsed_audio_input(model: "gpt-live-transcribe", lang: "ja")
      expect(audio_in["transcription"]).to eq("model" => "gpt-live-transcribe", "languages" => ["ja"])
    end

    it "always requests near_field noise reduction" do
      audio_in = parsed_audio_input(model: "gpt-realtime-whisper", lang: nil)
      expect(audio_in.dig("noise_reduction", "type")).to eq("near_field")
    end
  end

  describe "constants" do
    it "uses the documented OpenAI Realtime transcription endpoint" do
      expect(Monadic::Utils::RealtimeSttWire::OpenAI::URL).to eq(
        "wss://api.openai.com/v1/realtime?intent=transcription"
      )
    end

    it "defaults to gpt-realtime-whisper (the natively-streaming variant)" do
      expect(WebSocketHelper::REALTIME_STT_DEFAULT_MODEL).to eq("gpt-realtime-whisper")
    end

    it "caps concurrent upstream WS connections at 8 by default" do
      expect(WebSocketHelper::REALTIME_STT_MAX_CONCURRENT).to eq(8)
    end

    it "reads REALTIME_STT_MAX_CONCURRENT from the loaded config when called" do
      stub_const("CONFIG", { "REALTIME_STT_MAX_CONCURRENT" => "12" })
      expect(WebSocketHelper.realtime_stt_max_concurrent).to eq(12)
      stub_const("CONFIG", { "REALTIME_STT_MAX_CONCURRENT" => "0" })
      expect(WebSocketHelper.realtime_stt_max_concurrent).to eq(8)
      stub_const("CONFIG", { "STS_MAX_CONCURRENT" => 6 })
      expect(WebSocketHelper.sts_max_concurrent).to eq(6)
    end
  end

  describe "upstream concurrency cap" do
    # The shared singleton across the process; we exercise it directly
    # instead of going through #run_realtime_stt_bridge! (which would
    # require a live OpenAI socket). This pins the wiring: the helper
    # returns a real Async::Semaphore with the documented limit.
    it "exposes a singleton Async::Semaphore with the configured limit" do
      sem = WebSocketHelper.realtime_stt_semaphore
      expect(sem).to be_an(Async::Semaphore)
      expect(sem.limit).to eq(WebSocketHelper.realtime_stt_max_concurrent)
      # Singleton: every call returns the same object.
      expect(WebSocketHelper.realtime_stt_semaphore).to equal(sem)
    end

    it "queues acquires past the limit and releases them in order" do
      # End-to-end check that the cap actually serialises beyond limit.
      # Uses a local semaphore (limit=2) so the test does not interfere
      # with the production singleton and stays deterministic.
      sem = Async::Semaphore.new(2)
      events = []

      Async do |task|
        bridges = Array.new(4) do |i|
          task.async do
            sem.acquire do
              events << "start:#{i}"
              task.sleep(0.01)
              events << "end:#{i}"
            end
          end
        end
        bridges.each(&:wait)
      end

      # First two bridges enter together (cap=2). Bridges 2 and 3 only
      # see their "start" event after one of the earlier ones emits
      # its "end" — i.e. never more than two in-flight at once.
      in_flight = 0
      max_in_flight = 0
      events.each do |e|
        if e.start_with?("start:")
          in_flight += 1
          max_in_flight = in_flight if in_flight > max_in_flight
        else
          in_flight -= 1
        end
      end
      expect(max_in_flight).to eq(2)
      expect(events.length).to eq(8) # 4 starts + 4 ends
    end
  end
end

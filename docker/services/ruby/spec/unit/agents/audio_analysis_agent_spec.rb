# frozen_string_literal: true

require 'spec_helper'
require 'base64'
require 'tmpdir'
require 'fileutils'
require_relative '../../../lib/monadic/agents/audio_analysis_agent'

RSpec.describe AudioAnalysisAgent do
  # The audio is a file of a temporary shared folder; the agent reads it
  # through SharedPathGuard.
  around do |example|
    Dir.mktmpdir("audio-analysis") do |dir|
      @root = File.join(dir, "data")
      @outside = File.join(dir, "outside")
      FileUtils.mkdir_p([@root, @outside])
      File.binwrite(File.join(@root, "perf.mp3"), "RAWBYTES")
      example.run
    end
  end

  before do
    stub_const("CONFIG", { "GEMINI_API_KEY" => "test-gemini-key" })
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@root)
  end

  let(:audio_path) { File.join(@root, "perf.mp3") }

  describe '.analyze' do
    context 'guards' do
      it 'errors when GEMINI_API_KEY is missing' do
        stub_const("CONFIG", {})
        result = described_class.analyze(audio_path: audio_path, prompt: "x", model: "gemini-3.6-flash")
        expect(result).to match(/GEMINI_API_KEY not configured/)
      end

      it 'errors when the file does not exist' do
        result = described_class.analyze(audio_path: File.join(@root, "missing.mp3"), prompt: "x", model: "gemini-3.6-flash")
        expect(result).to match(/Audio file not found/)
      end

      it 'sends nothing from outside the shared folder when the file is a link' do
        File.write(File.join(@outside, "env"), "OPENAI_API_KEY=secret")
        File.symlink(File.join(@outside, "env"), File.join(@root, "link.mp3"))
        expect(described_class).not_to receive(:post_and_parse)
        result = described_class.analyze(audio_path: File.join(@root, "link.mp3"), prompt: "x", model: "gemini-3.6-flash")
        expect(result).to match(/Audio file not found/)
      end
    end

    context 'building the Gemini generateContent request' do

      it 'sends audio inline_data + the prompt and returns the model text' do
        captured = {}
        allow(described_class).to receive(:post_and_parse) do |uri, body|
          captured[:uri] = uri
          captured[:body] = body
          described_class::Result.new(:done, "Great expressive performance.")
        end

        result = described_class.analyze(audio_path: audio_path, prompt: "Critique it.", model: "gemini-3.6-flash")

        expect(result).to eq("Great expressive performance.")
        expect(captured[:uri]).to include("models/gemini-3.6-flash:generateContent")
        parts = captured[:body][:contents][0][:parts]
        expect(parts[0][:inline_data][:mime_type]).to eq("audio/mpeg")
        expect(parts[0][:inline_data][:data]).to eq(Base64.strict_encode64("RAWBYTES"))
        expect(parts[1][:text]).to eq("Critique it.")
      end

      # The Gemini 3 Developer Guide strongly recommends the default
      # temperature (1.0) for all Gemini 3 models and advises removing
      # explicitly set low values (risk: looping / degraded performance).
      # A low temperature makes the critique lose candor.
      # Pin that NO sampling config is sent so it can't quietly come back.
      it 'sends no generationConfig (Gemini 3 guidance: keep default temperature)' do
        captured = {}
        allow(described_class).to receive(:post_and_parse) do |_uri, body|
          captured[:body] = body
          "ok"
        end

        described_class.analyze(audio_path: audio_path, prompt: "x", model: "gemini-3.6-flash")
        expect(captured[:body]).not_to have_key(:generationConfig)
      end
    end

    context 'when the file exceeds the inline size limit' do
      it 'returns a clear error instead of sending an oversized request' do
        # Simulate a file that could not be compressed below the limit.
        stub_const("#{described_class}::MAX_INLINE_BYTES", 3)

        result = described_class.analyze(audio_path: audio_path, prompt: "x", model: "gemini-3.6-flash")
        expect(result).to match(/too large to analyze/i)
      end
    end
  end

  # A request that may have reached Gemini is never sent a second time: it
  # could be billed twice. Only a connection that was not made is tried again.
  describe '.request' do
    let(:client) { double('client') }
    let(:sent) { [] }

    before do
      allow(HTTP).to receive(:headers).and_return(client)
      allow(client).to receive(:timeout).and_return(client)
      allow(described_class).to receive(:sleep)
    end

    def answer(status, body)
      double('response', status: double(success?: status == 200, server_error?: status >= 500, to_s: status.to_s), body: body)
    end

    def ask
      described_class.request(audio_path: audio_path, prompt: "Critique it.", model: "gemini-3.6-flash")
    end

    it 'gives the analysis of a request that was answered' do
      allow(client).to receive(:post) { |*| sent << 1; answer(200, '{"candidates":[{"content":{"parts":[{"text":"Lively."}]}}]}') }

      expect(ask).to have_attributes(status: :done, text: "Lively.")
      expect(sent.size).to eq(1)
    end

    it 'gives all the parts of the answer in order, without its thoughts' do
      body = { candidates: [{ content: { parts: [{ text: "hm", thought: true }, { text: "Lively, " }, { inline_data: {} },
                                                  { text: "then rushed." }] } }] }.to_json
      allow(client).to receive(:post) { |*| answer(200, body) }

      expect(ask).to have_attributes(status: :done, text: "Lively, then rushed.")
    end

    it 'does not send again when the answer was lost after sending' do
      [HTTP::TimeoutError.new("read timed out"), HTTP::ConnectionError.new("error reading from socket")].each do |error|
        sent.clear
        allow(client).to receive(:post) { |*| sent << 1; raise error }

        expect(ask).to have_attributes(status: :unknown)
        expect(sent.size).to eq(1)
      end
    end

    it 'tries once more when the connection was not made, then says nothing was sent' do
      allow(client).to receive(:post) { |*| sent << 1; raise HTTP::ConnectTimeoutError, "connect timed out" }

      expect(ask).to have_attributes(status: :not_sent)
      expect(sent.size).to eq(2)
    end

    it 'says what is known of a request Gemini did not answer with an analysis, and does not send again' do
      {
        answer(400, '{"error":{"message":"bad audio"}}') => [:refused, "bad audio"],
        answer(500, '{"error":{"message":"overloaded"}}') => [:unknown, "overloaded"],
        answer(200, '{"candidates":[]}') => [:empty, "without an analysis"],
        answer(200, '{"candidates":[{"content":{"parts":[{"text":"  "}]}}]}') => [:empty, "without an analysis"],
        answer(200, '') => [:empty, "without an analysis"],
        answer(200, '[]') => [:empty, "without an analysis"],
        answer(200, 'not json') => [:unknown, "could not be read"],
        answer(503, '["busy"]') => [:unknown, "busy"],
        answer(502, '<html>bad gateway</html>') => [:unknown, "bad gateway"],
        answer(400, '{"error":"bad"}') => [:refused, "bad"]
      }.each do |response, (status, said)|
        sent.clear
        allow(client).to receive(:post) { |*| sent << 1; response }

        expect(ask).to have_attributes(status: status, text: a_string_including(said))
        expect(sent.size).to eq(1)
      end
    end

    it 'sends only the file the caller checked, and only when the caller says so just before' do
      allow(client).to receive(:post) { |*| sent << 1; answer(200, '{"candidates":[{"content":{"parts":[{"text":"Lively."}]}}]}') }
      digest = Digest::SHA256.file(audio_path).hexdigest
      asked = []
      ask_with = lambda do |sha256, allowed|
        described_class.request(audio_path: audio_path, prompt: "x", model: "m", sha256: sha256,
                                before_send: -> { asked << sha256; allowed })
      end

      expect(ask_with.call("0" * 64, true)).to have_attributes(status: :not_sent, text: a_string_including("changed"))
      expect(asked).to be_empty
      expect(ask_with.call(digest, false)).to have_attributes(status: :not_sent)
      expect(sent).to be_empty
      expect(ask_with.call(digest, true)).to have_attributes(status: :done)
      expect(asked).to eq([digest, digest])
      expect(sent.size).to eq(1)
    end

    it 'sends nothing without a key or a file' do
      allow(client).to receive(:post) { |*| sent << 1 }
      missing = described_class.request(audio_path: File.join(@root, "none.mp3"), prompt: "x", model: "m")
      stub_const("CONFIG", {})

      expect([missing.status, ask.status]).to eq(%i[not_sent not_sent])
      expect(sent).to be_empty
    end

    it 'says the same to a caller that takes a String' do
      allow(client).to receive(:post) { |*| raise HTTP::TimeoutError, "read timed out" }
      expect(described_class.analyze(audio_path: audio_path, prompt: "x", model: "m")).to start_with("ERROR: Gemini request failed")
    end
  end

  describe '.prepare_audio' do
    it 'gives ffmpeg a large file as the format of its extension, from files only' do
      runs = []
      allow(File).to receive(:size).and_call_original
      allow(File).to receive(:size).with("/x/long.m4a").and_return(described_class::COMPRESS_THRESHOLD_BYTES)
      allow(described_class).to receive(:system) { |*command| runs << command; false }

      described_class.prepare_audio("/x/long.m4a")

      expect(runs.size).to eq(1)
      expect(runs.first.first(8)).to eq(["ffmpeg", "-y", "-protocol_whitelist", "file,pipe", "-f", "mov", "-i", "/x/long.m4a"])
      expect(runs.first.count("-i")).to eq(1)
    end

    it 'does not run ffmpeg on a file whose extension it knows no format for' do
      allow(File).to receive(:size).with("/x/long.xyz").and_return(described_class::COMPRESS_THRESHOLD_BYTES)
      expect(described_class).not_to receive(:system)
      expect(described_class.prepare_audio("/x/long.xyz").first).to eq("/x/long.xyz")
    end

    it 'passes small files through without compression' do
      allow(File).to receive(:size).with("/x/small.wav").and_return(1024)
      path, mime, cleanup = described_class.prepare_audio("/x/small.wav")
      expect(path).to eq("/x/small.wav")
      expect(mime).to eq("audio/wav")
      expect(cleanup).to be_nil
    end
  end
end

# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/stt_utils"
require_relative "../../../lib/monadic/agents/audio_transcription_agent"

RSpec.describe Monadic::Utils::GeminiTranscription do
  let(:model) { "gemini-transcribe-1" }
  let(:sent) { [] }
  let(:success) { true }
  let(:answer) { { status: "completed", steps: [{ content: [{ type: "text", text: "Hello " }, { type: "text", text: "there" }] }] }.to_json }
  let(:client) { double("client") }
  let(:voice) { Class.new { include InteractionUtils }.new }
  let(:agent) { Class.new { include AudioTranscriptionAgent }.new }

  before do
    stub_const("CONFIG", { "GEMINI_API_KEY" => "test-key" })
    %w[OPEN_TIMEOUT READ_TIMEOUT WRITE_TIMEOUT].each { |name| stub_const("InteractionUtils::#{name}", 1) }
    allow(described_class).to receive(:sleep)
    allow(HTTP).to receive(:headers) { |headers| @headers = headers; client }
    allow(client).to receive(:timeout).and_return(client)
    allow(client).to receive(:post) do |url, json:|
      sent << { url: url, headers: @headers, body: json }
      double("response", status: double(success?: success, to_s: "400 Bad Request"), body: answer)
    end
  end

  def transcription_config
    sent.last[:body]["generation_config"]["transcription_config"]
  end

  it "serves the models that declare the Interactions API" do
    expect(described_class.serves?(model)).to be true
    expect(described_class.serves?(Monadic::Utils::ModelSpec.default_audio_model("gemini"))).to be false
  end

  it "sends voice input to the Interactions API without storage" do
    expect(voice.gemini_stt_api_request("sound", "mp3", "en", model)).to eq("text" => "Hello there", "logprobs" => [])
    expect(sent.size).to eq(1)
    expect(sent.last).to include(url: described_class::ENDPOINT)
    expect(sent.last[:headers]).to include("x-goog-api-key" => "test-key")
    expect(sent.last[:body]).to include("model" => model, "store" => false)
    expect(sent.last[:body]["input"]).to eq([{ "type" => "audio", "data" => Base64.strict_encode64("sound"), "mime_type" => "audio/mpeg" }])
    expect(transcription_config).to eq("language_codes" => ["en-US"])
  end

  it "leaves the language to the model when none is chosen" do
    [nil, "", "auto"].each do |chosen|
      voice.gemini_stt_api_request("sound", "webm", chosen, model)
      expect(transcription_config).to eq("language_codes" => [])
    end
    expect(sent.last[:body]["input"].first["mime_type"]).to eq("audio/webm")
  end

  it "sends an audio file the same way" do
    expect(agent.transcribe_audio_bytes("google", "sound", "wav", model, "ja")).to eq("Hello there")
    expect(sent.last).to include(url: described_class::ENDPOINT)
    expect(sent.last[:body]["input"].first["mime_type"]).to eq("audio/wav")
    expect(transcription_config).to eq("language_codes" => ["ja-JP"])
  end

  it "keeps the other models on generateContent" do
    voice.gemini_stt_api_request("sound", "wav", "en", Monadic::Utils::ModelSpec.default_audio_model("gemini"))
    expect(sent.last[:url]).to end_with(":generateContent")
  end

  it "leaves a language Google does not list to the model" do
    voice.gemini_stt_api_request("sound", "wav", "cy", model)
    expect(transcription_config).to eq("language_codes" => [])
  end

  it "names only languages of the conversation language list" do
    listed = Monadic::Utils::LanguageConfig::LANGUAGES.keys
    expect(described_class::LANGUAGE_CODES.keys - listed).to be_empty
    expect(listed - described_class::LANGUAGE_CODES.keys).to contain_exactly("auto", "cy", "mi", "ta", "ur")
  end

  it "sends a recording of the streaming model to the model for recordings" do
    live = "gemini-transcribe-live-1"
    expect(voice.stt_request_model(live)).to eq(model)
    expect(AudioTranscriptionAgent.model_for("google", live)).to eq(model)
    expect(voice.stt_request_model(model)).to eq(model)
  end

  context "with Japanese text" do
    let(:answer) { { steps: [{ content: [{ type: "text", text: "今日 は 良い 天気 GPT で" }] }] }.to_json }

    it "takes out the spaces between the words" do
      expect(voice.gemini_stt_api_request("sound", "wav", "auto", model)["text"]).to eq("今日は良い天気 GPT で")
    end
  end

  it "joins pieces of a transcript with a space between words only" do
    join = ->(*pieces) { pieces.reduce { |before, piece| described_class.join(before, piece) } }
    expect(join.("Hello", "world")).to eq("Hello world")
    expect(join.("Hello", ", world")).to eq("Hello, world")
    expect(join.("don", "'t")).to eq("don't")
    expect(join.("3", ".14")).to eq("3.14")
    expect(join.("Hello ", "world")).to eq("Hello world")
    expect(join.("", "Hello")).to eq("Hello")
    expect(join.("Hello", "")).to eq("Hello")
    expect(join.("今日は", "晴れです")).to eq("今日は晴れです")
  end

  context "with an answer that says it failed" do
    let(:answer) { { status: "failed", steps: [] }.to_json }

    it "is an error, not silence" do
      expect(voice.gemini_stt_api_request("sound", "wav", "en", model)).to include("type" => "error")
      expect(agent.transcribe_audio_bytes("google", "sound", "wav", model)).to start_with("ERROR:")
    end
  end

  context "with a refused request" do
    let(:success) { false }
    let(:answer) { { error: { message: "Unsupported audio" } }.to_json }

    it "returns the reason and does not send it again" do
      expect(voice.gemini_stt_api_request("sound", "wav", "en", model))
        .to eq("type" => "error", "content" => "Gemini API error (400 Bad Request): Unsupported audio")
      expect(agent.transcribe_audio_bytes("google", "sound", "wav", model)).to start_with("ERROR: Gemini STT API error").and include("Unsupported audio")
      expect(sent.size).to eq(2)
    end
  end

  context "with a connection that fails" do
    before do
      allow(client).to receive(:post) do
        sent << :try
        raise HTTP::TimeoutError, "timed out"
      end
    end

    it "tries as often as the caller asks" do
      expect { described_class.transcribe("sound", "wav", model, "k", nil, timeout: { connect: 1 }, retries: 2) }.to raise_error(HTTP::TimeoutError)
      expect(sent.size).to eq(3)
      sent.clear
      expect(agent.transcribe_audio_bytes("google", "sound", "wav", model)).to start_with("ERROR:")
      expect(sent.size).to eq(1)
    end
  end
end

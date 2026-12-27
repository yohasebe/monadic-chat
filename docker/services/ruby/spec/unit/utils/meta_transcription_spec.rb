# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/interaction_utils"

RSpec.describe "Speech recognition by Meta" do
  let(:transcription) { Monadic::Utils::MetaTranscription }
  let(:host) { Class.new { include InteractionUtils }.new }
  let(:requests) { [] }
  let(:client) { double("client") }
  let(:model) { Monadic::Utils::ModelSpec.default_audio_model("meta") }

  def answering(code, answer)
    allow(client).to receive(:post) do |url, body: nil|
      requests << [url, body]
      double("response", status: double(success?: code < 400, to_s: code.to_s), body: JSON.generate(answer))
    end
  end

  before do
    stub_const("CONFIG", { "META_API_KEY" => "test-key" })
    allow(transcription).to receive(:wav).and_return("RIFFwav")
    allow(HTTP).to receive(:headers).and_return(client)
    allow(client).to receive(:timeout).and_return(client)
  end

  it "sends the recording as WAV with its settings, and gives the text" do
    answering(200, { transcript: " Hello there ", audioDurationMs: 1500 })
    result = host.stt_api_request("blob", "webm", "ja", model)

    expect(result).to eq("text" => "Hello there", "logprobs" => [{ "logprob" => 0.0 }] * 2, "duration" => 1.5)
    url, body = requests.first
    expect(url).to eq("https://api.meta.ai/v1/asr/transcribe")
    expect(body).to include('"languageBias":["Japanese"]', '"audioEncoding":"WAV"', "RIFFwav", "Content-Type: application/json")
  end

  it "gives a language hint only for a language chosen that the service knows" do
    expect(transcription.settings("m", "zh-TW")[:languageBias]).to eq(["Mandarin Chinese"])
    ["auto", nil, "", "sv"].each { |code| expect(transcription.settings("m", code)).not_to have_key(:languageBias) }
  end

  it "sends nothing without a key, for a recording it cannot convert, or for one over 10 minutes" do
    answering(200, { transcript: "x" })
    allow(transcription).to receive(:wav).and_return(nil)
    expect(host.stt_api_request("blob", "webm", "en", model)["type"]).to eq("error")
    allow(transcription).to receive(:wav).and_return("x" * ((600 * 32_000) + 5000))
    expect(host.stt_api_request("blob", "webm", "en", model)["content"]).to include("10 minutes")
    expect(host.stt_api_request("blob", "webm", "en", "#{model}-contributor")["content"]).to include("not a model of the catalog")
    stub_const("CONFIG", {})
    expect(host.stt_api_request("blob", "webm", "en", model)["content"]).to include("key is not configured")
    expect(requests).to be_empty
  end

  it "tells why the service refused" do
    answering(400, { error: { message: "unsupported" } })
    expect(host.stt_api_request("blob", "webm", "en", model)).to eq("type" => "error", "content" => "Meta STT Error (400): unsupported")
  end

  it "reads a recording as the format it is named, and no other kind" do
    allow(transcription).to receive(:wav).and_call_original
    expect(transcription).not_to receive(:system)
    expect(transcription.wav("#EXTM3U", "m3u8")).to be_nil
  end

  it "is not offered as a chat model" do
    expect(MetaHelper.offered_model?(model)).to be(false)
    expect(MetaHelper.offered_model?(SystemDefaults.get_default_model("meta"))).to be(true)
  end
end

# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/tts_utils"

# The request each TTS selector value builds, from the value to the URL and
# body sent: the model comes from ttsChoices, and how ElevenLabs models are
# sent from the model's entry (endpoint, latency option, previous_text).
RSpec.describe "TTS request shapes", :no_api do
  let(:host) do
    Class.new do
      include InteractionUtils
      def settings = Struct.new(:api_key).new("sk-test")
    end.new
  end
  let(:sent) { [] }

  before do
    stub_const("CONFIG", CONFIG.merge("ELEVENLABS_API_KEY" => "el-test", "OPENAI_API_KEY" => "sk-test"))
    chain = double("http")
    allow(HTTP).to receive(:headers).and_return(chain)
    allow(chain).to receive(:timeout).and_return(chain)
    allow(chain).to receive(:post) do |url, json:|
      sent << [url, json]
      # OpenAI's audio model reads back the text after the label.
      body = if url.end_with?("/chat/completions")
               read = json["messages"].last["content"].delete_prefix("Text to read:\n")
               JSON.generate(choices: [{ finish_reason: "stop",
                                         message: { audio: { data: Base64.strict_encode64("ID3audio"), transcript: read } } }])
             else
               "ID3audio"
             end
      double(status: double(success?: true, code: 200), body: body)
    end
  end

  # The text an OpenAI request asks to be read.
  def read_text(body) = body["messages"].last["content"].delete_prefix("Text to read:\n")

  def speak(provider, previous_text: nil)
    host.tts_api_request("Hello.", provider: provider, voice: "v1", response_format: "mp3", previous_text: previous_text)
    sent.last
  end

  it "leaves pictographs out of the text sent, keeping the words" do
    host.tts_api_request("Great! \u{1F60A} What do you like \u{1F44D}\u{1F3FD} to do?\u{2764}\u{FE0F}",
                         provider: "openai-audio", voice: "alloy", response_format: "mp3")
    expect(read_text(sent.last[1])).to eq("Great! What do you like to do?")
  end

  it "keeps digits, the number sign and line breaks" do
    host.tts_api_request("Room #12, 3 pm.\nSee you.", provider: "openai-audio", voice: "alloy", response_format: "mp3")
    expect(read_text(sent.last[1])).to eq("Room #12, 3 pm.\nSee you.")
  end

  it "sends nothing for a text of pictographs only" do
    expect(host.tts_api_request("\u{1F60A}\u{1F1EF}\u{1F1F5}", provider: "openai-audio", voice: "alloy",
                                                               response_format: "mp3")).to be_nil
    expect(sent).to be_empty
  end

  it "sends Eleven v3 to the convert endpoint, without previous_text" do
    url, body = speak("elevenlabs-v3", previous_text: "Hi.")
    expect(url).to eq("https://api.elevenlabs.io/v1/text-to-speech/v1?output_format=mp3_44100_128")
    expect(body).to include("model_id" => "eleven_v3")
    expect(body).not_to have_key("previous_text")
  end

  it "streams the other ElevenLabs models with the latency option and previous_text" do
    { "elevenlabs-flash" => "eleven_flash_v2_5", "elevenlabs-multilingual" => "eleven_multilingual_v2",
      "elevenlabs" => "eleven_flash_v2_5" }.each do |label, model|
      url, body = speak(label, previous_text: "Hi.")
      expect(url).to eq("https://api.elevenlabs.io/v1/text-to-speech/v1/stream?output_format=mp3_44100_128&optimize_streaming_latency=3"), label
      expect(body).to include("model_id" => model, "previous_text" => "Hi."), label
    end
  end

  it "streams Eleven v4 and v4 Turbo without the latency option they refuse" do
    { "elevenlabs-v4" => "eleven_v4", "elevenlabs-v4-turbo" => "eleven_v4_turbo" }.each do |label, model|
      url, body = speak(label, previous_text: "Hi.")
      expect(url).to eq("https://api.elevenlabs.io/v1/text-to-speech/v1/stream?output_format=mp3_44100_128"), label
      expect(body).to include("model_id" => model, "previous_text" => "Hi."), label
    end
  end

  it "sends OpenAI's audio model the text after the label, for the choice and for values saved before" do
    %w[openai-audio openai openai-tts-4o openai-tts-hd openai-tts].each do |label|
      result = host.tts_api_request("Hello.", provider: label, voice: "marin", response_format: "mp3")
      url, body = sent.last
      expect(url).to eq("https://api.openai.com/v1/chat/completions"), label
      expect(body).to include("model" => "gpt-audio-1.5", "audio" => { "voice" => "marin", "format" => "mp3" }), label
      expect(read_text(body)).to eq("Hello."), label
      expect(result).to eq("type" => "audio", "content" => Base64.strict_encode64("ID3audio")), label
    end
  end

  it "reads a long text in parts and joins their audio, with a voice the model has" do
    text = Array.new(30) { |i| "Sentence #{i} is here and it says a few words more." }.join(" ")
    result = host.tts_api_request(text, provider: "openai-audio", voice: "v1", response_format: "mp3")
    parts = sent.map { |_, body| read_text(body) }
    expect(parts.size).to be > 1
    expect(parts).to all(satisfy { |part| part.length <= 500 })
    expect(parts.join(" ")).to eq(text)
    expect(sent.map { |_, body| body.dig("audio", "voice") }.uniq).to eq(["coral"])
    expect(Base64.strict_decode64(result["content"])).to eq("ID3audio" * parts.size)
  end

  it "refuses a value it does not know instead of sending it elsewhere" do
    result = host.tts_api_request("Hello.", provider: "no-such-tts", voice: "v1", response_format: "mp3")
    expect(result).to include("type" => "error")
    expect(sent).to be_empty
  end
end

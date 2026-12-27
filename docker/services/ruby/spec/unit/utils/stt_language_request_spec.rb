# frozen_string_literal: true

require "spec_helper"
require "ostruct"
require_relative "../../../lib/monadic/utils/interaction_utils"
require_relative "../../../lib/monadic/agents/audio_transcription_agent"

# The language a transcription request to OpenAI names, and the line the
# detail log keeps of a recognition.
RSpec.describe "the language of a speech-to-text request" do
  let(:host) do
    Class.new do
      include InteractionUtils

      def settings
        OpenStruct.new(api_key: "test-key")
      end
    end.new
  end
  let(:posted) { [] }

  before do
    response = double("response", status: double("status", success?: true), body: { "text" => "Good morning" }.to_json)
    chain = double("http")
    allow(chain).to receive(:timeout).and_return(chain)
    allow(chain).to receive(:post) { |_url, body:| posted << body; response }
    allow(HTTP).to receive(:headers).and_return(chain)
  end

  it "is a list for a model that takes one, and a single field for the others" do
    host.stt_api_request("sound", "mp3", "ja", "gpt-transcribe")
    expect(posted.last).to match(/name="languages\[\]"\s+ja\s/)
    expect(posted.last).not_to include('name="language"')

    host.stt_api_request("sound", "mp3", "ja", "gpt-4o-transcribe-diarize")
    expect(posted.last).to match(/name="language"\s+ja\s/)
    expect(posted.last).not_to include("languages")
  end

  it "is the same for an audio file the chat asks about" do
    agent = Object.new.extend(AudioTranscriptionAgent)
    allow(agent).to receive(:audio_bytes).and_return("sound")
    agent.send(:transcribe_openai, "talk.mp3", "gpt-transcribe", "test-key", "text", "ja")
    expect(posted.last).to match(/name="languages\[\]"\s+ja\s/)
    expect(posted.last).not_to include('name="language"')
    agent.send(:transcribe_openai, "talk.mp3", "gpt-4o-transcribe-diarize", "test-key", "text", "ja")
    expect(posted.last).to match(/name="language"\s+ja\s/)
  end

  it "is left out when the model is to find it" do
    ["auto", nil, ""].each do |code|
      host.stt_api_request("sound", "mp3", code, "gpt-transcribe")
      expect(posted.last).not_to include("language")
    end
  end

  it "is logged with the model and the outcome, without what was said" do
    lines = []
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |&block| lines << block.call }
    host.stt_api_request("sound", "mp3", "ja", "whisper-1")
    expect(lines).to eq(["[STT] route=file provider=openai requested=whisper-1 model=gpt-transcribe language=ja result=text"])
  end
end

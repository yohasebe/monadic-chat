# frozen_string_literal: true

require "spec_helper"
require "base64"
require_relative "../../../../lib/monadic/workspace"
require_relative "../../../../lib/monadic/utils/websocket"

# Voice input with no model chosen and none to fall back to (no key for the
# default) is answered with a message the page translates, and the audio is
# sent nowhere.
RSpec.describe "Voice input without a speech-to-text model" do
  let(:host) do
    Class.new do
      include WebSocketHelper

      def errors
        @errors ||= []
      end

      def send_error(content, *_rest)
        errors << content
      end
    end.new
  end
  let(:session) do
    { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [], parameters: { "app_name" => "TextApp" } }
  end

  before { Thread.current[:rack_session] = session }
  after { Thread.current[:rack_session] = nil }

  def audio(model)
    { "content" => Base64.strict_encode64("audio"), "stt_model" => model }
  end

  it "says that none is available when none was chosen and there is no key for the default" do
    stub_const("CONFIG", {})
    expect(host).not_to receive(:process_transcription)

    host.handle_audio_message(nil, audio(""))

    expect(host.errors).to eq(["voice_input_needs_model"])
  end

  it "uses the default when none was chosen and its key is set" do
    stub_const("CONFIG", { "OPENAI_API_KEY" => "test-key" })
    allow(host).to receive(:stt_language).and_return("en")
    expect(host).to receive(:process_transcription)
      .with(nil, "audio", "webm", "en", Monadic::Utils::ModelSpec.default_audio_model("openai"), anything)

    host.handle_audio_message(nil, audio(""))

    expect(host.errors).to be_empty
  end

  it "uses the chosen model without the key of the default" do
    stub_const("CONFIG", {})
    allow(host).to receive(:stt_language).and_return("en")
    expect(host).to receive(:process_transcription).with(nil, "audio", "webm", "en", "scribe_v3", anything)

    host.handle_audio_message(nil, audio("scribe_v3"))

    expect(host.errors).to be_empty
  end
end

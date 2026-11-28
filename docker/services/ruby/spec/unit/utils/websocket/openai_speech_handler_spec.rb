# frozen_string_literal: true

require "spec_helper"
require "json"
require "timeout"
require_relative "../../../../lib/monadic/utils/websocket"
require_relative "../../../../lib/monadic/workspace"
require_relative "../../../../lib/monadic/utils/tts_utils"

# OpenAI's speech sent to the page part by part: in the order of the text
# whichever part is ready first, parts read otherwise left out and counted,
# stopped with the speech, never into another chat, at the page's speed. The
# real handler; only the reading of each part is played, each held until the
# test releases it.
RSpec.describe "OpenAI's speech, part by part" do
  let(:session) { { parameters: {}, messages: [], chat_id: Monadic::Workspace::Ids.generate(:chat) } }
  let(:frames) { [] }
  let(:gates) { Hash.new { |hash, key| hash[key] = Queue.new } }
  let(:answers) { {} }
  let(:host) do
    s = session
    # As the server mixes them in (helpers InteractionUtils, WebSocketHelper).
    Class.new do
      include InteractionUtils
      include WebSocketHelper
    end.new.tap do |h|
      h.define_singleton_method(:session) { s }
      h.define_singleton_method(:settings) { Struct.new(:api_key).new("sk-test") }
    end
  end
  # The first part is short (SpeechParts::FIRST), so that the speech starts soon.
  let(:first) { "First paragraph, with a few words." }
  let(:second) { "Second paragraph, #{'with other words in it. ' * 14}".strip }
  let(:text) { "#{first}\n\n#{second}" }

  before do
    allow(Monadic::Utils::OpenAIAudioSpeech).to receive(:speak) do |part, **|
      index = part.start_with?("First") ? 0 : 1
      gates[index].pop
      answer = answers.fetch(index, { audio: "AUDIO#{index}" })
      raise answer if answer.is_a?(Exception)

      answer
    end
    allow(host).to receive(:send_or_broadcast) { |msg, *_| frames << JSON.parse(msg) }
    allow(WebSocketHelper).to receive(:send_audio_to_session) { |msg, *_| frames << JSON.parse(msg) }
    allow(WebSocketHelper).to receive(:broadcast_to_all) { |msg, *_| frames << JSON.parse(msg) }
  end

  def speak(speed: 1.0, instructions: nil)
    host.start_single_tts_request(text: text, provider: "openai-audio", voice: "marin", speed: speed,
                                  response_format: "aac", language: "en", ws_session_id: "tab-1",
                                  instructions: instructions)
    host.instance_variable_get(:@tts_thread)
  end

  def types = frames.map { |frame| frame["type"] }
  def audio = frames.select { |frame| frame["type"] == "audio" }

  it "sends the parts in the order of the text, the second held until the first is decided" do
    thread = speak
    gates[1] << true
    sleep 0.1
    expect(audio).to be_empty
    gates[0] << true
    thread.join(5)
    expect(audio.map { |frame| Base64.strict_decode64(frame["content"]) }).to eq(%w[AUDIO0 AUDIO1])
    expect(audio.map { |frame| frame["parts_pending"] }).to eq([true, false])
    expect(audio).to all(include("mime_type" => "audio/mpeg", "is_segment" => false))
    expect(audio.map { |frame| frame["sequence_id"] }.uniq.size).to eq(2)
    expect(types.count("tts_complete")).to eq(1)
    expect(types.last).to eq("tts_complete")
  end

  it "leaves out a part read otherwise, says how many, and still ends once" do
    answers[0] = { reason: "mismatch" }
    thread = speak
    gates[0] << true
    gates[1] << true
    thread.join(5)
    expect(audio.map { |frame| Base64.strict_decode64(frame["content"]) }).to eq(["AUDIO1"])
    notice = frames.find { |frame| frame["type"] == "tts_notice" }
    expect(notice["content"]).to eq("notice_type" => "not_as_written", "count" => 1)
    expect(types.count("tts_complete")).to eq(1)
    expect(JSON.generate(frames)).not_to include("First paragraph", "Second paragraph")
  end

  it "ends with a fixed error when the key is refused, sending nothing after it" do
    answers[0] = { reason: "unauthorized" }
    thread = speak
    gates[0] << true
    gates[1] << true
    thread.join(5)
    expect(audio).to be_empty
    expect(frames.find { |frame| frame["type"] == "error" }["content"]).to include("OpenAI speech failed (unauthorized)")
    expect(types.count("tts_complete")).to eq(1)
  end

  it "holds the speech back when a part holds a word the chat hides" do
    answers[0] = Monadic::Utils::Privacy::Outbound::Refused.new("hidden")
    thread = speak
    gates[0] << true
    gates[1] << true
    thread.join(5)
    expect(audio).to be_empty
    expect(frames).to include(include("type" => "tts_notice", "content" => { "notice_type" => "privacy_withheld" }))
  end

  it "gives the page the speed to play at, and none at 1" do
    thread = speak(speed: 1.5)
    gates[0] << true
    gates[1] << true
    thread.join(5)
    expect(audio.map { |frame| frame["playback_rate"] }).to eq([1.5, 1.5])
    frames.clear
    thread = speak(speed: 1.0)
    gates[0] << true
    gates[1] << true
    thread.join(5)
    expect(audio).to all(satisfy { |frame| !frame.key?("playback_rate") })
  end

  it "stops the speech and its readers when the chat is reset, sending nothing more" do
    thread = speak
    sleep 0.05
    workers = thread[:tts_futures]
    host.send(:handle_ws_reset, session)
    thread.join(5)
    expect(thread.alive?).to be(false)
    expect(Array(workers).none?(&:alive?)).to be(true)
    expect(types).not_to include("audio", "tts_complete")
  end

  it "drops what comes back after the chat changed" do
    thread = speak
    session[:chat_id] = Monadic::Workspace::Ids.generate(:chat)
    gates[0] << true
    gates[1] << true
    thread.join(5)
    expect(types).not_to include("audio", "tts_complete")
  end

  ["Speak like Zebulon Quartzfield", "Speak like Zebulon\u00A0Quartzfield", "Speak like Zebulon\nQuartzfield",
   "Speak like Zebu\u200Blon Quartzfield"].each do |style|
    it "holds back a style that holds a word the chat hides (#{style.inspect}), asking for nothing" do
      allow(Monadic::Utils::Privacy::Outbound).to receive(:terms_of).and_return(["Zebulon Quartzfield"])
      speak(instructions: style)
      expect(Monadic::Utils::OpenAIAudioSpeech).not_to have_received(:speak)
      expect(frames).to include(include("type" => "tts_notice", "content" => { "notice_type" => "privacy_withheld" }))
    end
  end

  it "speaks with a style that holds none of the words the chat hides" do
    allow(Monadic::Utils::Privacy::Outbound).to receive(:terms_of).and_return(["Zebulon Quartzfield"])
    thread = speak(instructions: "Speak warmly")
    gates[0] << true
    gates[1] << true
    thread.join(5)
    expect(Monadic::Utils::OpenAIAudioSpeech).to have_received(:speak).with(anything, hash_including(style: "Speak warmly")).twice
  end

  it "speaks a text the page asks for directly (TTS) the same way, stopping the one before" do
    before = speak
    host.send(:handle_ws_tts, nil, { "provider" => "openai-audio", "voice" => "marin", "text" => text, "speed" => 2 }, session)
    before.join(2)
    expect(before.alive?).to be(false)
    thread = host.instance_variable_get(:@tts_thread)
    gates[0] << true
    gates[1] << true
    gates[0] << true
    gates[1] << true
    thread.join(5)
    expect(audio.map { |frame| frame["playback_rate"] }).to eq([2.0, 2.0])
  end
end

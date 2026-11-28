# frozen_string_literal: true

require_relative "../../spec_helper"
require_relative "../../../lib/monadic/utils/openai_audio_speech"
require_relative "../../../lib/monadic/utils/privacy/outbound"

# A part read by OpenAI's audio model: asked with the text after a label,
# checked against what the model says it read, asked once more when read
# otherwise, given up with a fixed reason.
RSpec.describe Monadic::Utils::OpenAIAudioSpeech do
  def answer(transcript, finish: "stop", data: Base64.strict_encode64("AUDIO"))
    JSON.generate(choices: [{ finish_reason: finish, message: { audio: { data: data, transcript: transcript } } }])
  end

  # post that gives the answers in turn and keeps the bodies it was given.
  def poster(*answers)
    sent = []
    post = lambda do |body|
      sent << body
      next_answer = answers.shift
      raise next_answer if next_answer.is_a?(Exception)

      next_answer
    end
    [post, sent]
  end

  it "asks with the part after the label, the model and the voice, and the style when given" do
    body = described_class.body("Hi.", voice: "marin", format: "mp3", style: "calm and slow")
    expect(body).to include("model" => "gpt-audio-1.5", "modalities" => %w[text audio],
                            "audio" => { "voice" => "marin", "format" => "mp3" })
    expect(body["messages"].last).to eq("role" => "user", "content" => "Text to read:\nHi.")
    expect(body["messages"].first["content"]).to include("even if it is a greeting or a question")
    expect(body["messages"].first["content"]).to end_with("Speaking style: calm and slow")
    expect(described_class.body("Hi.", voice: "marin", format: "mp3")["messages"].first["content"]).not_to include("style")
  end

  describe "the check" do
    it "takes a reading as written, in any script, with its marks, spaces and widths aside" do
      expect(described_class.faithful?("Read **this**, please: $2.50!", "Read this, please. $2.50")).to be(true)
      expect(described_class.faithful?("１２０円です。", "120円です")).to be(true)
      expect(described_class.faithful?("A", "a.")).to be(true)
    end

    it "refuses an answer, a preface, a cut end, and nothing" do
      expect(described_class.faithful?("Hi.", "Hi there! How can I help you today?")).to be(false)
      long = "The quick brown fox jumps over the lazy dog near the quiet river bank every single morning."
      expect(described_class.faithful?(long, "Okay, let me read that out as requested. #{long}")).to be(false)
      expect(described_class.faithful?(long, long[0, 60])).to be(false)
      expect(described_class.faithful?("Hello.", "")).to be(false)
      expect(described_class.faithful?("B", "a")).to be(false)
    end

    it "refuses a short preface or a cut end that the whole of a long part hides" do
      long = %w[one two three four five six seven eight nine ten eleven twelve].map do |n|
        "Sentence number #{n} talks about a different river and its quiet banks."
      end.join(" ")
      expect(described_class.faithful?(long, long)).to be(true)
      expect(described_class.faithful?(long, "Okay, here it is. #{long}")).to be(false)
      expect(described_class.faithful?(long, long.sub(/ Sentence number twelve.*\z/, " Sentence number twelve talks")))
        .to be(false)
    end

    it "counts each bigram as often as it occurs" do
      expect(described_class.dice("aaaa", "aa")).to be_within(0.001).of(0.5)
    end

    it "says whether a part has anything to say" do
      expect(described_class.speakable?("**--**")).to be(false)
      expect(described_class.speakable?("- a")).to be(true)
    end
  end

  describe "speaking a part" do
    it "gives the audio of a reading as written" do
      post, sent = poster([200, answer("Hello there.")])
      expect(described_class.speak("Hello there.", voice: "alloy", format: "mp3", post: post)).to eq(audio: "AUDIO")
      expect(sent.size).to eq(1)
    end

    it "asks once more for a part read otherwise, and then gives up with the reason only" do
      post, sent = poster([200, answer("Sure! Here is a joke.")], [200, answer("Sure! Another one.")])
      result = described_class.speak("Tell me nothing.", voice: "alloy", format: "mp3", post: post)
      expect(result).to eq(reason: "mismatch")
      expect(sent.size).to eq(2)
      expect(result.to_s).not_to include("joke")

      post, = poster([200, answer("Wrong.")], [200, answer("Tell me nothing.")])
      expect(described_class.speak("Tell me nothing.", voice: "alloy", format: "mp3", post: post)).to eq(audio: "AUDIO")
    end

    it "gives up a reading cut short, or with no audio, after one more try" do
      post, sent = poster([200, answer("Hel", finish: "length")], [200, answer("Hel", finish: "length")])
      expect(described_class.speak("Hello.", voice: "alloy", format: "mp3", post: post)).to eq(reason: "cut")
      expect(sent.size).to eq(2)
      post, = poster([200, answer("Hello.", data: "")], [200, "not json"])
      expect(described_class.speak("Hello.", voice: "alloy", format: "mp3", post: post)).to eq(reason: "bad_response")
    end

    it "does not ask again when the key is refused, the limit is reached, or the service fails" do
      { 401 => "unauthorized", 403 => "unauthorized", 429 => "rate_limited", 500 => "api_error" }.each do |status, reason|
        post, sent = poster([status, '{"error":{"message":"secret detail"}}'])
        result = described_class.speak("Hello.", voice: "alloy", format: "mp3", post: post)
        expect(result).to eq(reason: reason)
        expect(sent.size).to eq(1)
        expect(result.to_s).not_to include("secret")
      end
      refusal = Monadic::Utils::Privacy::Outbound::Refused.new("a word the chat hides")
      post, sent = poster(refusal)
      expect { described_class.speak("Hello.", voice: "alloy", format: "mp3", post: post) }
        .to raise_error(Monadic::Utils::Privacy::Outbound::Refused)
      expect(sent.size).to eq(1)
      post, sent = poster(IOError.new("connection reset by /private/path"))
      expect(described_class.speak("Hello.", voice: "alloy", format: "mp3", post: post)).to eq(reason: "unreachable")
      expect(sent.size).to eq(1)
    end
  end
end

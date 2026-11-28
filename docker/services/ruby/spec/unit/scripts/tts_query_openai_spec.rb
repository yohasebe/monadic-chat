# frozen_string_literal: true

require "spec_helper"
require "base64"
require "json"
require_relative "../../../lib/monadic/utils/model_spec"

# OpenAI's speech for a file (tts_query.rb): the parts of the text read by
# the audio model and checked, their MP3 joined, the speed applied with
# ffmpeg, and what was left out said.
RSpec.describe "tts_query.rb with OpenAI's audio model" do
  let(:script_path) { File.expand_path("../../../scripts/cli_tools/tts_query.rb", __dir__) }
  let(:script) do
    # Only the definitions, in a receiver of their own (no CLI, no process).
    Object.new.tap do |receiver|
      receiver.instance_eval(File.read(script_path).split("# Usage:", 2).first, script_path)
    end
  end

  def answer_for(body, said: nil)
    read = body["messages"].last["content"].delete_prefix("Text to read:\n")
    JSON.generate(choices: [{ finish_reason: "stop",
                              message: { audio: { data: Base64.strict_encode64("MP3[#{read[0, 5]}]"),
                                                  transcript: said || read } } }])
  end

  it "reads the parts of a long text with the style, joins their audio, and keeps a voice the model has" do
    text = Array.new(30) { |i| "Sentence #{i} is here and it says a few words more." }.join(" ")
    bodies = []
    post = ->(body) { bodies << body; [200, answer_for(body)] }
    result = script.openai_file_speech(text, api_key: "k", voice: "no-such", speed: "1.0", style: "warm", post: post)
    expect(bodies.size).to be > 1
    expect(bodies.map { |body| body.dig("audio", "voice") }.uniq).to eq(["coral"])
    expect(bodies.first["messages"].first["content"]).to end_with("Speaking style: warm")
    expect(result[:audio_data]).to start_with("MP3[Sente]")
    expect(result[:skipped]).to eq(0)
  end

  it "leaves out a part read otherwise twice, and counts it" do
    calls = 0
    post = lambda do |body|
      calls += 1
      [200, calls <= 2 ? answer_for(body, said: "Sure, here is a joke.") : answer_for(body)]
    end
    text = "#{'First part goes on and on with words. ' * 12}\n\n#{'Second part goes on and on with words. ' * 12}"
    result = script.openai_file_speech(text, api_key: "k", voice: "alloy", speed: "1.0", style: "", post: post)
    expect(result[:skipped]).to eq(1)
    expect(result[:audio_data]).not_to be_empty
  end

  it "ends with a fixed reason when the key is refused, never the provider's words" do
    post = ->(_body) { [401, '{"error":{"message":"Incorrect API key sk-abc"}}'] }
    result = script.openai_file_speech("Hello.", api_key: "k", voice: "alloy", speed: "1.0", style: "", post: post)
    expect(result).to eq(type: "error", content: "ERROR: OpenAI speech failed (unauthorized).")
  end

  it "chains atempo filters within 0.5 to 2 whose product is the speed, and none at 1" do
    expect(script.atempo_filters("1.0")).to eq([])
    expect(script.atempo_filters("1.5")).to eq([1.5])
    expect(script.atempo_filters("4")).to eq([2.0, 2.0])
    expect(script.atempo_filters("3")).to eq([2.0, 1.5])
    expect(script.atempo_filters("0.25")).to eq([0.5, 0.5])
    expect(script.atempo_filters("0.3")).to eq([0.5, 0.6])
    expect(script.atempo_filters("9")).to eq([2.0, 2.0])
  end

  it "applies the speed with ffmpeg, and gives nothing when ffmpeg fails" do
    allow(Open3).to receive(:capture3) do |*args|
      File.binwrite(args.last, "FAST")
      ["", "", double(success?: true)]
    end
    expect(script.at_speed("MP3", "2")).to eq("FAST")
    expect(Open3).to have_received(:capture3).with("ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i",
                                                   anything, "-filter:a", "atempo=2.0", "-b:a", "96k", anything)
    expect(script.at_speed("MP3", "1.0")).to eq("MP3")
    allow(Open3).to receive(:capture3).and_return(["", "", double(success?: false)])
    expect(script.at_speed("MP3", "1.5")).to be_nil
  end

  it "takes an option's value whole, an = in it included" do
    stub_const("ARGV", ["in.md", "--instructions=Tone: calm = slow", "--speed=1.2"])
    expect(script.option_value("instructions")).to eq("Tone: calm = slow")
    expect(script.option_value("speed")).to eq("1.2")
    expect(script.option_value("voice")).to be_nil
  end

  it "lists the voices of the model OpenAI's choice sends" do
    ids = script.list_openai_voices.map { |entry| entry["voice_id"] }
    expect(ids).to eq(Monadic::Utils::ModelSpec.get_model_property("gpt-audio-1.5", "tts_voices"))
  end
end

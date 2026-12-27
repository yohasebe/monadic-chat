# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require_relative "../../../lib/monadic/shared_tools/music_critique"
require_relative "../../../lib/monadic/workspace"

# critique_music asks Gemini for a critique of a recording of the chat's work
# screen, in one request, and gives a critique kept in the chat again
# without sending. The sends are counted on a stand-in for Gemini.
RSpec.describe MonadicSharedTools::MusicCritique::Tools do
  let(:tool) { Class.new { include MonadicSharedTools::MusicCritique::Tools }.new }
  let(:texts) { MonadicSharedTools::MusicCritique }
  let(:result) { AudioAnalysisAgent::Result }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:item) { "i_#{'a' * 20}" }
  let(:sent) { [] }
  let(:answers) { [] }
  let(:session) { { Monadic::Workspace::Chats::SESSION_KEY => chat, messages: [] } }

  around do |example|
    Dir.mktmpdir("music-critique-spec") do |dir|
      @data = File.realpath(FileUtils.mkdir_p(File.join(dir, "data")).first)
      @state = File.join(dir, "state")
      example.run
    end
  end

  before do
    stub_const("CONFIG", { "GEMINI_API_KEY" => "test-key" })
    allow(Monadic::Utils::Environment).to receive_messages(data_path: @data, state_path: @state)
    allow(Monadic::Utils::ModelSpec).to receive(:default_audio_model).with("gemini").and_return("gemini-audio")
    put("take.mp3", "a" * 64)
    allow(AudioAnalysisAgent).to receive(:request) do |audio_path:, prompt:, model:, sha256:|
      sent << { path: audio_path, prompt: prompt, model: model, sha256: sha256 }
      answers.shift || result.new(:done, "A lively, slightly rushed performance.")
    end
  end

  def desk(turn)
    Struct.new(:chat_id, :request_id).new(chat, turn)
  end

  # The item the user put on the work screen, as MediaItem finds it.
  def put(name, sha256, kind: "audio")
    allow(Monadic::Workbench::MediaItem).to receive(:found)
      .with(anything, item, kinds: %w[audio midi], placed_by_user: true)
      .and_return({ kind: kind, name: name, sha256: sha256, record: { path: "/kept/#{name}", relative_path: "a/#{name}" } })
  end

  def critique(turn, **given)
    tool.critique_music(item: item, workbench: desk(turn), **given)
  end

  it "sends the recording once, and says who made the critique" do
    said = critique("q1", focus: "the piano solo")

    expect(sent.size).to eq(1)
    expect(sent.first).to include(path: "/kept/take.mp3", model: "gemini-audio", sha256: "a" * 64)
    expect(sent.first[:prompt]).to include("user: the piano solo\n")
    expect(said).to start_with("A lively").and include("made by Gemini (gemini-audio) from the recording take.mp3")
  end

  it "gives the critique made earlier for the same recording and focus without sending" do
    critique("q1")
    again = critique("later")

    expect(sent.size).to eq(1)
    expect(again).to start_with("A lively").and include(texts::REUSED)
  end

  it "sends for another recording or another focus" do
    critique("q1")
    critique("q2", focus: "intonation")
    put("other.mp3", "b" * 64)
    critique("q3")

    expect(sent.size).to eq(3)
  end

  it "says how the request ended when the answer was lost, refused or empty, and keeps no critique" do
    {
      result.new(:unknown, "Gemini request failed") => texts::LOST,
      result.new(:refused, "Gemini API error (400): bad audio") => "❌ The critique was not made: Gemini API error (400): bad audio",
      result.new(:empty, "Gemini answered without an analysis") => "❌ The critique was not made: Gemini answered without an analysis"
    }.each do |answer, told|
      answers << answer
      expect(critique("q1")).to eq(told)
    end
    expect(sent.size).to eq(3)
    expect(Monadic::Workbench::RunRecord.find(chat, texts::RECORD, { "chat_id" => chat })).to be_nil
  end

  it "gives the critique it got even when it could not be kept, and says so" do
    allow(Monadic::Workbench::RunRecord).to receive(:write).and_return(false)
    said = critique("q1")

    expect(said).to start_with("A lively").and include(texts::NOT_KEPT)
    expect(sent.size).to eq(1)
  end

  it "sends nothing without a Gemini key" do
    stub_const("CONFIG", { "GEMINI_API_KEY" => " " })
    expect(critique("q1")).to eq(texts::NO_KEY)
    expect(sent).to be_empty
  end

  it "sends nothing for a MIDI file, an item that is refused, or no item" do
    put("piece.mid", "c" * 64, kind: "midi")
    expect(critique("q1")).to eq(texts::NOT_AUDIO)

    allow(Monadic::Workbench::MediaItem).to receive(:found)
      .and_raise(Monadic::Workbench::MediaItem::Refused, Monadic::Workbench::MediaItem::NOT_PLACED_BY_USER)
    expect(critique("q1")).to eq("❌ The critique was not made: #{Monadic::Workbench::MediaItem::NOT_PLACED_BY_USER}")
    expect(tool.critique_music(item: " ", workbench: desk("q1"))).to eq(texts::NO_ITEM)
    expect(sent).to be_empty
  end

  it "takes no path and no attachment id" do
    expect { critique("q1", file_path: "other-chat/take.mp3") }.to raise_error(ArgumentError)
    expect { critique("q1", attachment_id: "x") }.to raise_error(ArgumentError)
    expect(sent).to be_empty
  end

  it "cuts a long focus" do
    critique("q1", focus: "x" * 1000)

    expect(sent.first[:prompt]).to include("user: #{'x' * 300}\n").and(satisfy { |prompt| !prompt.include?("x" * 301) })
  end

  describe "what Gemini is asked for" do
    let(:prompt) { tool.send(:build_critique_prompt, nil) }

    it "names an instrument or an effect only when it is clearly heard" do
      expect(prompt).to match(/clearly and directly hear/i)
      expect(prompt).to match(/do not infer instruments from the genre/i)
      expect(prompt).to match(/describe the sound/i)
      expect(prompt).to match(/under-counting/i)
      expect(prompt).to match(/effects and signal processing.*do not assert their use/im)
    end

    it "judges neither the production nor the sound quality" do
      expect(prompt).to match(/production judgement/i)
      expect(prompt).to match(/16 ?kHz mono/i)
    end

    it "hedges the genre, and keeps what is heard apart from what is inferred" do
      expect(prompt).to match(/Genre\/style is an INFERENCE/i)
      expect(prompt).to match(/never state one genre as a fact/i)
      expect(prompt).to match(/Keep what you HEAR separate from what you INFER/i)
      expect(prompt).to match(/do not flatten the prose/i)
    end

    it "gives both strengths and weaknesses, plainly" do
      expect(prompt).to match(/BOTH notable strengths AND concrete weaknesses/i)
      expect(prompt).to match(/timing that rushes or drags/i)
      expect(prompt).to match(/never soften a real observation into a compliment/i)
    end
  end
end

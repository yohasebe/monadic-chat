# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require_relative "../../../lib/monadic/shared_tools/music_critique"
require_relative "../../../lib/monadic/workspace"

# critique_music sends a recording of the chat's work screen to Gemini, which
# costs: the same critique is sent for once. The sends are counted on a
# stand-in for Gemini.
RSpec.describe MonadicSharedTools::MusicCritique::Tools do
  let(:tool) { Class.new { include MonadicSharedTools::MusicCritique::Tools }.new }
  let(:orders) { Monadic::Workbench::Orders }
  let(:result) { AudioAnalysisAgent::Result }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:item) { "i_#{'a' * 20}" }
  let(:sent) { [] }
  let(:answers) { [] }

  around do |example|
    Dir.mktmpdir("music-critique-spec") do |dir|
      @data = File.realpath(FileUtils.mkdir_p(File.join(dir, "data")).first)
      @state = File.join(dir, "state")
      example.run
    end
  end

  before do
    orders.reset!
    allow(Monadic::Utils::Environment).to receive_messages(data_path: @data, state_path: @state)
    allow(Monadic::Utils::ModelSpec).to receive(:default_audio_model).with("gemini").and_return("gemini-audio")
    put("take.mp3", "a" * 64)
    allow(AudioAnalysisAgent).to receive(:request) do |audio_path:, prompt:, model:|
      sent << { path: audio_path, prompt: prompt, model: model }
      answers.shift || result.new(:done, "A lively, slightly rushed performance.")
    end
  end

  def desk(turn = "r1")
    Struct.new(:chat_id, :request_id).new(chat, turn)
  end

  # The item the user put on the work screen, as MediaItem finds it.
  def put(name, sha256, kind: "audio")
    allow(Monadic::Workbench::MediaItem).to receive(:found)
      .with(anything, item, kinds: %w[audio midi], placed_by_user: true)
      .and_return({ kind: kind, name: name, sha256: sha256, record: { path: "/kept/#{name}", relative_path: "a/#{name}" } })
  end

  # Until thread waits (for the order it joined, or in the stand-in) or ends.
  def waited(thread)
    deadline = Time.now + 5
    sleep 0.01 while thread.alive? && thread.status != "sleep" && Time.now < deadline
  end

  def critique(turn = "r1", **given)
    tool.critique_music(item: item, workbench: desk(turn), **given)
  end

  it "sends the recording to Gemini once and says where it was sent" do
    said = critique

    expect(sent).to match([{ path: "/kept/take.mp3", prompt: a_string_matching(/interpretive, qualitative critique/i),
                             model: "gemini-audio" }])
    expect(said).to start_with("A lively, slightly rushed performance.")
    expect(said).to include("made by Gemini (gemini-audio), which was sent the recording take.mp3")
  end

  it "gives the critique made earlier for the same recording and focus, in any later turn, without sending" do
    critique
    again = critique("r2")

    expect(sent.size).to eq(1)
    expect(again).to start_with("A lively, slightly rushed performance.").and include("nothing was sent again")
    expect(Dir.glob(File.join(@data, "conversations", "*", "artifacts", "*", "critique.json")).size).to eq(1)
  end

  it "sends again for another focus or another version of the recording" do
    critique
    critique(focus: "the  piano\nsolo")
    critique(focus: "the piano solo")
    put("take.mp3", "b" * 64)
    critique

    expect(sent.size).to eq(3)
    expect(sent[1][:prompt]).to include("Additional focus requested by the user: the piano solo")
  end

  it "sends once for two calls made together" do
    started = Queue.new
    release = Queue.new
    allow(AudioAnalysisAgent).to receive(:request) do |**|
      sent << 1
      started << true
      release.pop
      result.new(:done, "Critique.")
    end
    first = Thread.new { critique }
    started.pop
    second = Thread.new { critique }
    waited(second)
    2.times { release << true }

    expect([first, second].map { |thread| thread.join(5)&.value }).to all(start_with("Critique."))
    expect(sent.size).to eq(1)
  end

  it "does not send again in the same reply after the answer was lost, and sends when asked in a later turn" do
    answers << result.new(:unknown, "Gemini request failed: read timed out")

    expect(critique).to eq(MonadicSharedTools::MusicCritique::LOST)
    expect(critique).to eq(MonadicSharedTools::MusicCritique::LOST)
    expect(sent.size).to eq(1)

    expect(critique("r2")).to start_with("A lively, slightly rushed performance.")
    expect(sent.size).to eq(2)
  end

  it "says why a critique was not made, keeps nothing, and can be asked again" do
    answers << result.new(:not_sent, "GEMINI_API_KEY not configured") << result.new(:refused, "Gemini API error (500): overloaded")

    expect(critique).to eq("❌ The critique was not made: GEMINI_API_KEY not configured")
    expect(critique).to eq("❌ The critique was not made: Gemini API error (500): overloaded")
    expect(Dir.glob(File.join(@data, "conversations", "*", "artifacts", "*", "critique.json"))).to be_empty
    expect(critique).to start_with("A lively")
    expect(sent.size).to eq(3)
  end

  it "sends nothing for a MIDI file, an item that is refused, or no item" do
    put("piece.mid", "c" * 64, kind: "midi")
    expect(critique).to eq(MonadicSharedTools::MusicCritique::NOT_AUDIO)

    allow(Monadic::Workbench::MediaItem).to receive(:found)
      .and_raise(Monadic::Workbench::MediaItem::Refused, Monadic::Workbench::MediaItem::NOT_PLACED_BY_USER)
    expect(critique).to eq("❌ The critique was not made: #{Monadic::Workbench::MediaItem::NOT_PLACED_BY_USER}")
    expect(tool.critique_music(item: " ", workbench: desk)).to eq(MonadicSharedTools::MusicCritique::NO_ITEM)
    expect(sent).to be_empty
  end

  it "takes no path and no attachment id" do
    expect { critique(file_path: "other-chat/take.mp3") }.to raise_error(ArgumentError)
    expect { critique(attachment_id: "x") }.to raise_error(ArgumentError)
    expect(sent).to be_empty
  end

  it "cuts a long focus" do
    critique(focus: "x" * 1000)
    expect(sent.first[:prompt]).to include("user: #{'x' * 300}\n").and(satisfy { |prompt| !prompt.include?("x" * 301) })
  end
end

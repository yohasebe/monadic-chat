# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../lib/monadic/shared_tools/music_features"

# measure_music: the measured features of an audio or MIDI item of the
# chat's work screen. It takes the item's id only, never a path.
RSpec.describe MonadicSharedTools::MusicFeatures::Tools do
  let(:tool) do
    Class.new do
      include MonadicSharedTools::MusicFeatures::Tools

      attr_reader :commands

      def send_command(command:, stdin: nil, **)
        (@commands ||= []) << { command: command, stdin: stdin }
        JSON.generate({ "success" => true, "duration_seconds" => 125, "tempo" => { "bpm" => 96.04 },
                        "key" => { "key" => "D", "mode" => "minor" } })
      end
    end.new
  end
  let(:workbench) { Struct.new(:chat_id).new("c") }
  let(:deps) { Monadic::Utils::ContainerDependencies }
  let(:item) { "i_#{'a' * 20}" }

  before do
    allow(deps).to receive(:container_running?).with(:python).and_return(true)
    allow(deps).to receive(:start_service_async)
    allow(Monadic::Workbench::ChatOutput).to receive(:show)
    allow(Monadic::Workbench::MediaItem).to receive(:resolve).with(workbench, item, kinds: %w[audio midi])
      .and_return({ record: { relative_path: "conversations/c/attachments/piece.mid", path: "/kept/piece.mid" } })
  end

  it "measures the item's file in the Python container and says the features in a few lines" do
    result = tool.measure_music(item: item, workbench: workbench)

    expect(result).to include("Duration: 2:05", "Tempo: 96.0 BPM", "Key: D minor")
    expect(tool.commands.size).to eq(1)
    expect(tool.commands.first[:command]).to eq(%w[python3 /monadic/scripts/music/music_analyzer.py analyze --params=-])
    expect(JSON.parse(tool.commands.first[:stdin])["file_path"]).to end_with("/conversations/c/attachments/piece.mid")
  end

  it "takes no path and no attachment id" do
    expect { tool.measure_music(item: item, file_path: "other-chat/secret.mp3", workbench: workbench) }
      .to raise_error(ArgumentError)
    expect { tool.measure_music(item: item, attachment_id: "x", workbench: workbench) }.to raise_error(ArgumentError)
    expect(tool.measure_music(item: " ", workbench: workbench)).to start_with("❌ Give the id")
    expect(tool.commands).to be_nil
  end

  it "says why an item that is not read was not measured, and starts and runs nothing" do
    allow(deps).to receive(:container_running?).with(:python).and_return(false)
    allow(Monadic::Workbench::MediaItem).to receive(:resolve)
      .and_raise(Monadic::Workbench::MediaItem::Refused, Monadic::Workbench::MediaItem::NOT_ON_SCREEN)

    expect(tool.measure_music(item: item, workbench: workbench))
      .to eq("❌ The music was not measured: #{Monadic::Workbench::MediaItem::NOT_ON_SCREEN}")
    expect(deps).not_to have_received(:start_service_async)
    expect(tool.commands).to be_nil
  end

  it "says the Music Analysis package is needed for an audio file without it" do
    allow(Monadic::Workbench::MediaItem).to receive(:resolve)
      .and_return({ record: { relative_path: "conversations/c/attachments/take.mp3", path: "/kept/take.mp3" } })
    allow(Monadic::Utils::MusicFeatures).to receive(:package_enabled?).and_return(false)

    expect(tool.measure_music(item: item, workbench: workbench)).to eq(Monadic::Utils::MusicFeatures::PACKAGE_NEEDED)
    expect(tool.commands).to be_nil
  end

  it "starts the Python container when it is not running, and asks to be called again" do
    allow(deps).to receive(:container_running?).with(:python).and_return(false)

    expect(tool.measure_music(item: item, workbench: workbench)).to start_with("❌").and include("starting", "again")
    expect(deps).to have_received(:start_service_async).with(:python, anything)
    expect(tool.commands).to be_nil
  end

  it "does not start Python or measure when the status check times out" do
    allow(deps).to receive(:container_running?).with(:python).and_return(nil)

    expect(tool.measure_music(item: item, workbench: workbench)).to include("could not be checked")
    expect(deps).not_to have_received(:start_service_async)
    expect(tool.commands).to be_nil
  end

  describe "what is said of a measurement" do
    let(:measured) do
      { "success" => true, "file_type" => "audio", "duration_seconds" => 125, "tempo" => { "bpm" => 120 },
        "key" => { "key" => "C", "mode" => "major", "confidence" => 0.85 },
        "time_signature" => { "beats_per_bar" => 4, "note_value" => 4 } }
    end

    def chord(name, time, duration)
      { "chord" => name, "time" => time, "duration" => duration }
    end

    def said(more)
      allow(tool).to receive(:send_command).and_return(JSON.generate(measured.merge(more)))
      tool.measure_music(item: item, workbench: workbench)
    end

    it "gives the key with its confidence, the meter, the sections with their times and the summary" do
      text = said("sections" => [{ "label" => "intro", "start" => 0.0, "end" => 30.0 }, { "label" => "verse" }],
                  "description" => "A calm piece.")
      expect(text).to include("Key: C major (confidence 85%)", "Time signature: 4/4",
                              "Sections: intro (0:00-0:30), verse", "Summary: A calm piece.")
    end

    # At 120 beats a minute in 4/4, a bar lasts two seconds.
    it "gives the chords one cell a bar, a chord that goes on again in each bar" do
      text = said("chords" => [chord("C", 0.0, 4.0), chord("Am", 4.0, 2.0), chord("F", 6.0, 2.0), chord("G", 8.0, 2.0)])
      expect(text).to include("Chords, one cell a bar:\n  | C | C | Am | F |\n  | G |")
    end

    it "keeps a chord that begins just before its bar" do
      expect(said("chords" => [chord("C", 0.0, 1.9), chord("Am", 1.9, 2.1)])).to include("| C | Am |")
    end

    it "gives a bar the chord that sounds longest in it" do
      expect(said("chords" => [chord("C", 0.0, 0.5), chord("G7", 0.5, 1.5)])).to include("| G7 |")
    end

    it "gives the chords in order when the beat or their times are not known" do
      in_order = [chord("Dm", 0.0, 2.0), chord("Dm", 2.0, 2.0), chord("Gm", 4.0, 2.0)]
      expect(said("tempo" => { "bpm" => 0 }, "chords" => in_order)).to include("Tempo: unknown", "- Chords: Dm - Gm")
      expect(said("chords" => [{ "chord" => "Dm" }, { "chord" => "A7" }])).to include("- Chords: Dm - A7")
    end

    it "leaves out a short stretch without a chord, and keeps a long one" do
      text = said("chords" => [chord("N.C.", 0.0, 0.3), chord("C", 0.3, 1.7), chord("N.C.", 2.0, 4.0)])
      expect(text).to include("| C | N.C. | N.C. |")
    end

    it "shows at most #{MonadicSharedTools::MusicFeatures::BARS_SHOWN} bars and says how many there are" do
      text = said("chords" => [chord("C", 0.0, 500.0)])
      expect(text).to include("(the first 200 of 250 bars)")
      expect(text.scan("| C ").size).to eq(200)
    end

    it "names the tracks of a MIDI file with their instruments" do
      expect(said("tracks" => [{ "name" => "Piano", "instrument" => "Acoustic Grand" }, { "instrument" => "Bass" }]))
        .to include("Tracks: Piano (Acoustic Grand), Bass")
    end

    it "says why the analyzer gave no measurement" do
      allow(tool).to receive(:send_command).and_return('{"success": false, "error": "bad file"}')
      expect(tool.measure_music(item: item, workbench: workbench)).to match(/❌.*bad file/)
      allow(tool).to receive(:send_command).and_return("no result")
      expect(tool.measure_music(item: item, workbench: workbench)).to start_with("❌")
    end
  end
end

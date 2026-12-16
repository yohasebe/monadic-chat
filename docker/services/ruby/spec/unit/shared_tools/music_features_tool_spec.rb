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
end

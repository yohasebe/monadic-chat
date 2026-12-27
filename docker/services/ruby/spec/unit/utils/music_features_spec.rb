# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require_relative "../../../lib/monadic/utils/music_features"

RSpec.describe Monadic::Utils::MusicFeatures do
  let(:app) do
    Class.new do
      include Monadic::Utils::MusicFeatures
      attr_reader :commands

      def send_command(command:, container:, stdin: nil, log: true, **_)
        (@commands ||= []) << [command, container, stdin, log]
        'Done. {"success": true, "tempo": {"bpm": 120}} bye'
      end
    end.new
  end
  let(:shown) { [] }

  around do |example|
    Dir.mktmpdir("music-features") do |dir|
      @data = File.realpath(dir)
      example.run
    end
  end

  before do
    stub_const("CONFIG", { "PYOPT_LIBROSA" => "true" })
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Workbench::ChatOutput).to receive(:show) { |path, workbench| shown << [path, workbench] }
    FileUtils.mkdir_p(File.join(@data, "sub"))
    File.write(File.join(@data, "song.mp3"), "ID3")
    File.write(File.join(@data, "sub", "piece.mid"), "MThd")
  end

  describe "#music_file" do
    let(:record) { { relative_path: "conversations/c1/attachments/song.mp3", path: "/somewhere/song.mp3", purpose: "audio" } }

    def on_screen(found)
      allow(Monadic::Workbench::MediaItem).to receive(:resolve).with(:wb, "i_1", kinds: %w[audio midi]).and_return(found)
      app.music_file(item: "i_1", workbench: :wb)
    end

    it "finds a file put on the work screen as its attachment, and one opened there by its path" do
      expect(on_screen(record: record))
        .to eq(relative: "conversations/c1/attachments/song.mp3", absolute: "/somewhere/song.mp3")
      expect(on_screen(path: "sub/piece.mid")).to eq(relative: "sub/piece.mid", absolute: File.join(@data, "sub", "piece.mid"))
      expect(on_screen(path: "/monadic/data/song.mp3")).to eq(relative: "song.mp3", absolute: File.join(@data, "song.mp3"))
    end

    it "shows audio on the work screen of the reply, and not MIDI" do
      on_screen(record: record)
      on_screen(path: "sub/piece.mid")
      expect(shown).to eq([["conversations/c1/attachments/song.mp3", :wb]])
    end

    it "says why an item is not read" do
      allow(Monadic::Workbench::MediaItem).to receive(:resolve)
        .and_raise(Monadic::Workbench::MediaItem::Refused, "that item is not audio or midi")
      expect(app.music_file(item: "i_text", workbench: :wb)).to eq(error: "that item is not audio or midi")
    end

    it "takes no path that leaves the shared folder, by its name or through a link" do
      Dir.mktmpdir("outside") do |outside|
        File.write(File.join(outside, "secret.mp3"), "ID3")
        File.symlink(File.join(outside, "secret.mp3"), File.join(@data, "link.mp3"))
        ["", "/etc/passwd", "../song.mp3", "sub/../../song.mp3", "/monadic/data/../config/env", "link.mp3"].each do |path|
          expect(on_screen(path: path)).to include(:error), path
        end
      end
      expect(shown).to be_empty
    end
  end

  describe "#measure_music_features" do
    it "runs the analyzer once in the Python container, on the file as that container sees it" do
      expect(app.measure_music_features({ relative: "song.mp3" })).to eq("success" => true, "tempo" => { "bpm" => 120 })
      expect(app.commands.size).to eq(1)
      command, container, stdin, log = app.commands.first
      expect(container).to eq("python")
      # An argv; the parameters (the file's name) go on stdin, and nothing is logged.
      expect(command).to eq(%w[python3 /monadic/scripts/music/music_analyzer.py analyze --params=-])
      expect(JSON.parse(stdin)).to eq("file_path" => "/monadic/data/song.mp3")
      expect(stdin).not_to include(@data)
      expect(log).to be(false)
    end

    it "asks for the Music Analysis package for audio, and still reads MIDI without it" do
      stub_const("CONFIG", { "PYOPT_LIBROSA" => "false" })
      expect(app.measure_music_features({ relative: "song.MP3" }))
        .to include("success" => false, "package_needed" => true, "error" => a_string_including("Music Analysis package"))
      expect(app.commands).to be_nil
      expect(app.measure_music_features({ relative: "sub/piece.mid" })).to include("success" => true)
    end
  end

  describe ".parse" do
    it "says there is no result for output with no JSON object, or one that cannot be read" do
      expect(described_class.parse(nil)).to include("success" => false)
      expect(described_class.parse("no result")).to include("success" => false)
      expect(described_class.parse("{not json}")).to include("success" => false, "error" => a_string_including("could not be read"))
    end
  end
end

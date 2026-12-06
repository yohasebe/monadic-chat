require_relative '../../spec_helper'
require 'json'
require 'tmpdir'
require 'fileutils'

# Load MusicLabTools and classes
app_base_dir = File.expand_path('../../../apps', __dir__)
tools_file = File.join(app_base_dir, 'music_lab', 'music_lab_tools.rb')
require tools_file if File.exist?(tools_file)

RSpec.describe 'MusicLabTools' do
  # As with the Python container running, which the app starts.
  before do
    allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).with(:python).and_return(true)
  end

  describe 'Class definitions' do
    it 'defines MusicLabOpenAI class' do
      expect(Object.const_defined?('MusicLabOpenAI')).to be true
    end

    it 'defines MusicLabClaude class' do
      expect(Object.const_defined?('MusicLabClaude')).to be true
    end

    it 'defines MusicLabGemini class' do
      expect(Object.const_defined?('MusicLabGemini')).to be true
    end

    it 'defines MusicLabGrok class' do
      expect(Object.const_defined?('MusicLabGrok')).to be true
    end

    it 'MusicLabOpenAI includes MusicLabTools' do
      expect(MusicLabOpenAI.ancestors).to include(MusicLabTools)
    end

    it 'MusicLabClaude includes MusicLabTools' do
      expect(MusicLabClaude.ancestors).to include(MusicLabTools)
    end

    it 'MusicLabGemini includes MusicLabTools' do
      expect(MusicLabGemini.ancestors).to include(MusicLabTools)
    end

    it 'MusicLabGrok includes MusicLabTools' do
      expect(MusicLabGrok.ancestors).to include(MusicLabTools)
    end
  end

  describe 'Tool method availability' do
    let(:openai_instance) { MusicLabOpenAI.new }
    let(:claude_instance) { MusicLabClaude.new }
    let(:gemini_instance) { MusicLabGemini.new }
    let(:grok_instance) { MusicLabGrok.new }

    %i[play_chord play_scale play_interval play_progression generate_backing_track].each do |method|
      it "MusicLabOpenAI responds to #{method}" do
        expect(openai_instance).to respond_to(method)
      end

      it "MusicLabClaude responds to #{method}" do
        expect(claude_instance).to respond_to(method)
      end

      it "MusicLabGemini responds to #{method}" do
        expect(gemini_instance).to respond_to(method)
      end

      it "MusicLabGrok responds to #{method}" do
        expect(grok_instance).to respond_to(method)
      end
    end
  end

  describe 'Method signatures' do
    let(:instance) { MusicLabOpenAI.new }

    it 'play_chord accepts chord_name, voicing, instrument, octave, session' do
      method = instance.method(:play_chord)
      param_names = method.parameters.map(&:last)
      expect(param_names).to include(:chord_name)
      expect(param_names).to include(:voicing)
      expect(param_names).to include(:instrument)
      expect(param_names).to include(:octave)
      expect(param_names).to include(:session)
    end

    it 'play_scale accepts scale_name, root, octave, direction, instrument, session' do
      method = instance.method(:play_scale)
      param_names = method.parameters.map(&:last)
      expect(param_names).to include(:scale_name)
      expect(param_names).to include(:root)
      expect(param_names).to include(:direction)
    end

    it 'play_interval accepts root, interval, octave, instrument, session' do
      method = instance.method(:play_interval)
      param_names = method.parameters.map(&:last)
      expect(param_names).to include(:root)
      expect(param_names).to include(:interval)
    end

    it 'play_progression accepts chords, tempo, instrument, bars_per_chord, octave, session' do
      method = instance.method(:play_progression)
      param_names = method.parameters.map(&:last)
      expect(param_names).to include(:chords)
      expect(param_names).to include(:tempo)
    end

    it 'generate_backing_track accepts chords, tempo, style, bars, instruments, octave, melody, melody_instrument, melody_style, melody_seed, session' do
      method = instance.method(:generate_backing_track)
      param_names = method.parameters.map(&:last)
      expect(param_names).to include(:chords)
      expect(param_names).to include(:style)
      expect(param_names).to include(:instruments)
      expect(param_names).to include(:melody)
      expect(param_names).to include(:melody_instrument)
      expect(param_names).to include(:melody_style)
      expect(param_names).to include(:melody_seed)
    end
  end

  describe 'the music generator command' do
    let(:instance) { MusicLabOpenAI.new }

    def sent_for(action, params)
      sent = nil
      allow(instance).to receive(:send_command) do |command:, container:, stdin: nil, log: true, **_|
        sent = { command: command, container: container, stdin: stdin, log: log }
        '{"success": false, "error": "stop"}'
      end
      instance.send(:run_music_action, action, params, nil, nil)
      sent
    end

    it 'runs the generator as an argv with the action as one argument and the parameters on stdin' do
      sent = sent_for("chord", { "chord_name" => "F#dim7; $(id)" })
      expect(sent[:command]).to eq(%w[python3 /monadic/scripts/music/music_generator.py chord --params=-])
      expect(sent[:container]).to eq("python")
      expect(JSON.parse(sent[:stdin])).to eq("chord_name" => "F#dim7; $(id)")
      expect(sent[:log]).to be(false)
    end

    it 'passes the melody settings of a backing track on stdin' do
      params = { "chords" => ["Am", "G"], "melody" => "E5:1 D5:0.5 C5:0.5", "melody_instrument" => "strings",
                 "melody_style" => "jazz", "melody_seed" => 42 }
      expect(JSON.parse(sent_for("backing", params)[:stdin])).to eq(params)
    end
  end

  describe '#parse_music_result' do
    let(:instance) { MusicLabOpenAI.new }

    it 'parses valid JSON output' do
      json = '{"success": true, "abc": "X:1", "description": "Cmaj7", "notes": ["C4", "E4"]}'
      result = instance.send(:parse_music_result, json)
      expect(result["success"]).to be true
      expect(result["abc"]).to eq("X:1")
      expect(result["notes"]).to eq(["C4", "E4"])
    end

    it 'handles JSON with prefix text from send_command' do
      output = "Command has been executed with the following output: \n{\"success\": true, \"abc\": \"X:1\"}"
      result = instance.send(:parse_music_result, output)
      expect(result["success"]).to be true
    end

    it 'returns error for empty output' do
      result = instance.send(:parse_music_result, "")
      expect(result["success"]).to be false
      expect(result["error"]).to include("No output")
    end

    it 'returns error for nil output' do
      result = instance.send(:parse_music_result, nil)
      expect(result["success"]).to be false
    end

    it 'returns error for invalid JSON' do
      result = instance.send(:parse_music_result, "not json at all")
      expect(result["success"]).to be false
      expect(result["error"]).to include("Failed to parse")
    end

    it 'parses error response from Python' do
      json = '{"success": false, "error": "Unknown chord quality: xyz"}'
      result = instance.send(:parse_music_result, json)
      expect(result["success"]).to be false
      expect(result["error"]).to include("Unknown chord")
    end
  end

  describe '#run_music_action' do
    let(:instance) { MusicLabOpenAI.new }
    let(:session) { { parameters: {} } }

    around do |example|
      Dir.mktmpdir('music-lab-spec') do |dir|
        @data = File.join(dir, 'data')
        @state = File.join(dir, 'state')
        FileUtils.mkdir_p(@data)
        @data = File.realpath(@data)
        example.run
      end
    end

    before do
      allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
      allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
      allow(MonadicSharedTools::WorkbenchTools).to receive(:show_file).and_return('{"status":"shown_in_work_screen"}')
    end

    let(:workbench) { Struct.new(:chat_id).new(Monadic::Workspace::Ids.generate(:chat)) }
    let(:abc) { "X:1\nT:Cmaj7\nM:4/4\nL:1/8\nQ:1/4=120\nK:C clef=treble\n| [CEG]4 z4 |" }

    it "keeps the score in the chat's folder, shows it on the work screen, and gives the model only its path" do
      json_output = JSON.generate('success' => true, 'abc' => abc, 'description' => 'Cmaj7 chord, root position, piano',
                                  'notes' => %w[C4 E4 G4])
      allow(instance).to receive(:send_command).and_return(json_output)

      result = instance.send(:run_music_action, "chord", { "chord_name" => "Cmaj7" }, session, workbench)
      expect(result).to include("Cmaj7 chord, root position, piano", "Notes: C4, E4, G4", "work screen")
      expect(result).not_to include("X:1")
      path = result[%r{conversations/\S+/artifacts/j_[a-z0-9]+/Cmaj7\.abc}]
      expect(File.read(File.join(@data, path))).to eq(abc)
      expect(MonadicSharedTools::WorkbenchTools).to have_received(:show_file).with(path, workbench)
      expect(session[:tool_html_fragments]).to be_nil
    end

    it 'says the score could not be kept without a chat' do
      json_output = JSON.generate('success' => true, 'abc' => abc, 'description' => 'C chord', 'notes' => ['C4'])
      allow(instance).to receive(:send_command).and_return(json_output)

      result = instance.send(:run_music_action, "chord", { "chord_name" => "C" }, nil, nil)
      expect(result).to include("C chord", "could not be kept")
      expect(Dir.exist?(File.join(@data, 'conversations'))).to be false
    end

    it 'returns error text on failure' do
      json_output = '{"success": false, "error": "Unknown chord quality: xyz"}'
      allow(instance).to receive(:send_command).and_return(json_output)

      result = instance.send(:run_music_action, "chord", { "chord_name" => "Cxyz" }, session, workbench)
      expect(result).to start_with("Error:")
      expect(result).to include("Unknown chord")
    end

    it 'returns error text on exception' do
      allow(instance).to receive(:send_command).and_raise(RuntimeError, "container not found")

      result = instance.send(:run_music_action, "chord", { "chord_name" => "C" }, session, workbench)
      expect(result).to start_with("Error:")
      expect(result).to include("container not found")
    end
  end

  describe '#generate_backing_track melody forwarding' do
    let(:instance) { MusicLabOpenAI.new }
    let(:session) { { parameters: {} } }

    it 'forwards melody and melody_instrument to the command' do
      allow(instance).to receive(:send_command) do |command:, container:, stdin: nil, **_|
        # What the script is given: its argv, then the parameters on its stdin.
        sent = "#{command.join(' ')} #{stdin}"
        # Verify that the command includes melody params
        expect(sent).to include("melody")
        expect(sent).to include("E5:1")
        expect(sent).to include("vibraphone")
        '{"success": true, "abc": "X:1\nT:Test\nM:4/4\nL:1/8\nK:C\n| C2 |", "description": "Backing track with melody", "notes": ["C4"]}'
      end

      instance.generate_backing_track(
        chords: ["Am", "G"],
        melody: "E5:1 D5:0.5 C5:0.5 B4:2",
        melody_instrument: "vibraphone",
        session: session
      )
    end

    it 'works without melody parameter (backward compatible)' do
      json_output = '{"success": true, "abc": "X:1\nT:Test\nM:4/4\nL:1/8\nK:C\n| C2 |", "description": "Backing track", "notes": ["C4"]}'
      allow(instance).to receive(:send_command).and_return(json_output)

      result = instance.generate_backing_track(chords: ["C", "G"], session: session)
      expect(result).to include("Backing track")
    end
  end

  describe '#generate_backing_track melody_style forwarding' do
    let(:instance) { MusicLabOpenAI.new }
    let(:session) { { parameters: {} } }

    it 'forwards melody_style to the command' do
      allow(instance).to receive(:send_command) do |command:, container:, stdin: nil, **_|
        # What the script is given: its argv, then the parameters on its stdin.
        sent = "#{command.join(' ')} #{stdin}"
        expect(sent).to include("melody_style")
        expect(sent).to include("jazz")
        '{"success": true, "abc": "X:1\nT:Test\nM:4/4\nL:1/8\nK:C\n| C2 |", "description": "Backing track with algorithmic melody", "notes": ["C4"]}'
      end

      instance.generate_backing_track(
        chords: ["Dm7", "G7", "Cmaj7"],
        style: "jazz",
        melody_style: "jazz",
        session: session
      )
    end

    it 'forwards melody_seed to the command' do
      allow(instance).to receive(:send_command) do |command:, container:, stdin: nil, **_|
        # What the script is given: its argv, then the parameters on its stdin.
        sent = "#{command.join(' ')} #{stdin}"
        expect(sent).to include("melody_seed")
        expect(sent).to include("42")
        '{"success": true, "abc": "X:1\nT:Test\nM:4/4\nL:1/8\nK:C\n| C2 |", "description": "Backing track", "notes": ["C4"]}'
      end

      instance.generate_backing_track(
        chords: ["C", "Am", "F", "G"],
        melody_style: "lyrical",
        melody_seed: 42,
        session: session
      )
    end

    it 'does not include melody_style when not provided' do
      allow(instance).to receive(:send_command) do |command:, container:, stdin: nil, **_|
        # What the script is given: its argv, then the parameters on its stdin.
        sent = "#{command.join(' ')} #{stdin}"
        expect(sent).not_to include("melody_style")
        '{"success": true, "abc": "X:1\nT:Test\nM:4/4\nL:1/8\nK:C\n| C2 |", "description": "Backing track", "notes": ["C4"]}'
      end

      instance.generate_backing_track(chords: ["C", "G"], session: session)
    end

    it 'explicit melody takes priority over melody_style (both passed to Python)' do
      allow(instance).to receive(:send_command) do |command:, container:, stdin: nil, **_|
        # What the script is given: its argv, then the parameters on its stdin.
        sent = "#{command.join(' ')} #{stdin}"
        # Both should be in the command; Python decides priority
        expect(sent).to include("melody")
        expect(sent).to include("E5:1")
        '{"success": true, "abc": "X:1\nT:Test\nM:4/4\nL:1/8\nK:C\n| C2 |", "description": "Backing track", "notes": ["C4"]}'
      end

      instance.generate_backing_track(
        chords: ["C", "Am"],
        melody: "E5:1 D5:0.5 C5:0.5",
        melody_style: "jazz",
        session: session
      )
    end
  end

  describe '#analyze_audio_file' do
    let(:instance) { MusicLabOpenAI.new }

    # The audio path is gated on the optional Music Analysis package; treat it
    # as installed for the path/format tests below (merge-preserve other config).
    before do
      base = defined?(CONFIG) && CONFIG.is_a?(Hash) ? CONFIG : {}
      stub_const("CONFIG", base.merge("PYOPT_LIBROSA" => "true"))
    end

    it 'responds to analyze_audio_file' do
      expect(instance).to respond_to(:analyze_audio_file)
    end

    it 'points the user to Install Options when the Music Analysis package is off (audio file)' do
      base = defined?(CONFIG) && CONFIG.is_a?(Hash) ? CONFIG : {}
      stub_const("CONFIG", base.merge("PYOPT_LIBROSA" => "false"))
      expect(instance).not_to receive(:send_command)
      result = instance.analyze_audio_file(file_path: "song.mp3")
      expect(result).to match(/❌.*Music Analysis package/)
      expect(result).to match(/Install Options/)
    end

    it 'accepts file_path and session parameters' do
      method = instance.method(:analyze_audio_file)
      param_names = method.parameters.map(&:last)
      expect(param_names).to include(:file_path)
      expect(param_names).to include(:session)
    end

    it 'prefixes bare filename with /monadic/data/' do
      allow(instance).to receive(:send_command) do |command:, container:, stdin: nil, **_|
        # What the script is given: its argv, then the parameters on its stdin.
        sent = "#{command.join(' ')} #{stdin}"
        expect(sent).to include("/monadic/data/song.mp3")
        '{"success": true, "file_type": "audio", "file_name": "song.mp3", "duration_seconds": 60, "tempo": {"bpm": 120}, "key": {"key": "C", "mode": "major", "confidence": 0.8}, "time_signature": {"beats_per_bar": 4, "note_value": 4}, "chords": [], "description": "Test"}'
      end

      instance.analyze_audio_file(file_path: "song.mp3")
    end

    it 'preserves full /monadic/data/ paths' do
      allow(instance).to receive(:send_command) do |command:, container:, stdin: nil, **_|
        # What the script is given: its argv, then the parameters on its stdin.
        sent = "#{command.join(' ')} #{stdin}"
        expect(sent).to include("/monadic/data/subdir/song.mp3")
        expect(sent).not_to include("/monadic/data//monadic/data/")
        '{"success": true, "file_type": "audio", "file_name": "song.mp3", "duration_seconds": 60, "tempo": {"bpm": 120}, "key": {"key": "C", "mode": "major", "confidence": 0.8}, "time_signature": {"beats_per_bar": 4, "note_value": 4}, "chords": [], "description": "Test"}'
      end

      instance.analyze_audio_file(file_path: "/monadic/data/subdir/song.mp3")
    end

    it 'invokes music_analyzer.py via send_command' do
      allow(instance).to receive(:send_command) do |command:, container:, stdin: nil, **_|
        # What the script is given: its argv, then the parameters on its stdin.
        sent = "#{command.join(' ')} #{stdin}"
        expect(sent).to include("music_analyzer.py")
        expect(sent).to include("analyze")
        expect(container).to eq("python")
        '{"success": true, "file_type": "audio", "file_name": "test.mp3", "duration_seconds": 30, "tempo": {"bpm": 100}, "key": {"key": "A", "mode": "minor", "confidence": 0.7}, "time_signature": {"beats_per_bar": 4, "note_value": 4}, "chords": [], "description": "Test"}'
      end

      result = instance.analyze_audio_file(file_path: "test.mp3")
      expect(result).to be_a(String)
      expect(result).to include("Audio Analysis")
    end

    it 'returns formatted error on failure' do
      json_output = '{"success": false, "error": "File not found: /monadic/data/missing.mp3"}'
      allow(instance).to receive(:send_command).and_return(json_output)

      result = instance.analyze_audio_file(file_path: "missing.mp3")
      expect(result).to start_with("Error:")
      expect(result).to include("File not found")
    end

    it 'handles exceptions gracefully' do
      allow(instance).to receive(:send_command).and_raise(RuntimeError, "container unavailable")

      result = instance.analyze_audio_file(file_path: "test.mp3")
      expect(result).to start_with("Error:")
      expect(result).to include("container unavailable")
    end
  end

  describe '#format_analysis_result' do
    let(:instance) { MusicLabOpenAI.new }

    let(:audio_result) do
      {
        "success" => true,
        "file_type" => "audio",
        "file_name" => "song.mp3",
        "duration_seconds" => 195,
        "tempo" => { "bpm" => 120.5 },
        "key" => { "key" => "C", "mode" => "major", "confidence" => 0.85 },
        "time_signature" => { "beats_per_bar" => 4, "note_value" => 4 },
        "chords" => [
          { "time" => 0.0, "duration" => 2.0, "chord" => "C" },
          { "time" => 2.0, "duration" => 2.0, "chord" => "Am" }
        ],
        "description" => "Audio: 3:15, 120 BPM, C major"
      }
    end

    let(:midi_result) do
      {
        "success" => true,
        "file_type" => "midi",
        "file_name" => "piece.mid",
        "duration_seconds" => 180,
        "tempo" => { "bpm" => 140.0 },
        "key" => { "key" => "G", "mode" => "major", "source" => "midi_metadata" },
        "time_signature" => { "beats_per_bar" => 3, "note_value" => 4 },
        "tracks" => [
          { "name" => "Piano", "instrument" => "Acoustic Grand Piano", "note_count" => 342, "pitch_range" => "C3-C6", "is_drum" => false },
          { "name" => "Drums", "instrument" => "Drums", "note_count" => 456, "is_drum" => true }
        ],
        "chords" => [
          { "time" => 0.0, "duration" => 2.0, "chord" => "G" }
        ],
        "description" => "MIDI: 3:00, 140 BPM, G major"
      }
    end

    it 'formats audio analysis with confidence' do
      text = instance.send(:format_analysis_result, audio_result)
      expect(text).to include("Audio Analysis: song.mp3")
      expect(text).to include("Duration: 3:15")
      expect(text).to include("Tempo: 120.5 BPM")
      expect(text).to include("Key: C major (confidence: 85%)")
      expect(text).to include("Time Signature: 4/4")
    end

    it 'formats MIDI analysis with source' do
      text = instance.send(:format_analysis_result, midi_result)
      expect(text).to include("MIDI Analysis: piece.mid")
      expect(text).to include("Duration: 3:00")
      expect(text).to include("Tempo: 140.0 BPM")
      expect(text).to include("Key: G major (source: midi_metadata)")
      expect(text).to include("Time Signature: 3/4")
    end

    it 'formats MIDI tracks including drum tracks' do
      text = instance.send(:format_analysis_result, midi_result)
      expect(text).to include("## Tracks:")
      expect(text).to include("Piano (Acoustic Grand Piano) - 342 notes")
      expect(text).to include("C3-C6")
      expect(text).to include("Drums (Drums) - 456 hits")
    end

    it 'formats chord progression as bar-aligned chart' do
      text = instance.send(:format_analysis_result, audio_result)
      expect(text).to include("Chord Progression")
      # Bar-aligned chart uses pipe-separated cells with centered chord names
      expect(text).to match(/\|.*C.*\|/)
      expect(text).to match(/\|.*Am.*\|/)
      expect(text).to include("unique chords")
    end

    it 'includes sections when present' do
      result_with_sections = audio_result.merge(
        "sections" => [
          { "label" => "verse", "start" => 0.0, "end" => 30.0 },
          { "label" => "chorus", "start" => 30.0, "end" => 60.0 }
        ]
      )
      text = instance.send(:format_analysis_result, result_with_sections)
      expect(text).to include("## Sections:")
      expect(text).to include("Verse: 0:00 - 0:30")
      expect(text).to include("Chorus: 0:30 - 1:00")
    end

    it 'handles missing optional fields gracefully' do
      minimal_result = {
        "success" => true,
        "file_type" => "audio",
        "duration_seconds" => 0,
        "description" => "Minimal"
      }
      text = instance.send(:format_analysis_result, minimal_result)
      expect(text).to include("Audio Analysis: unknown")
      expect(text).to include("Duration: 0:00")
    end

    it 'says the tempo is unknown when no steady beat was found' do
      [nil, 0].each do |bpm|
        text = instance.send(:format_analysis_result, audio_result.merge("tempo" => { "bpm" => bpm }))
        expect(text).to include("Tempo: unknown")
        expect(text).not_to include("Tempo: 0")
      end
    end

    it 'renders many chords as bar-aligned chart with bar count' do
      many_chords = (0..90).step(2).map { |t| { "time" => t.to_f, "duration" => 2.0, "chord" => "C" } }
      result = audio_result.merge("chords" => many_chords)
      text = instance.send(:format_analysis_result, result)
      expect(text).to include("bars")
      expect(text).to include("unique chords")
      expect(text).to match(/\|.*C.*\|/)
    end
  end

  describe '#quantize_chords_to_bars' do
    let(:instance) { MusicLabOpenAI.new }

    it 'quantizes chords into bar positions based on tempo' do
      chords = [
        { "time" => 0.0, "duration" => 2.0, "chord" => "C" },
        { "time" => 2.0, "duration" => 2.0, "chord" => "Am" },
        { "time" => 4.0, "duration" => 2.0, "chord" => "F" },
        { "time" => 6.0, "duration" => 2.0, "chord" => "G" }
      ]
      # 120 BPM, 4/4 → bar_duration = 2.0s
      bars = instance.send(:quantize_chords_to_bars, chords, 120, 4)
      expect(bars).to eq(["C", "Am", "F", "G"])
    end

    it 'fills empty bars with preceding chord' do
      chords = [
        { "time" => 0.0, "duration" => 4.0, "chord" => "C" },
        { "time" => 4.0, "duration" => 4.0, "chord" => "G" }
      ]
      # 120 BPM, 4/4 → bar_duration = 2.0s, total ~4s = 4 bars
      bars = instance.send(:quantize_chords_to_bars, chords, 120, 4)
      expect(bars[0]).to eq("C")
      expect(bars[1]).to eq("C")
      expect(bars[2]).to eq("G")
    end

    it 'returns empty array for empty chords' do
      bars = instance.send(:quantize_chords_to_bars, [], 120, 4)
      expect(bars).to eq([])
    end

    it 'returns empty array for zero tempo' do
      chords = [{ "time" => 0.0, "duration" => 2.0, "chord" => "C" }]
      bars = instance.send(:quantize_chords_to_bars, chords, 0, 4)
      expect(bars).to eq([])
    end

    it 'caps at 200 bars maximum' do
      # Very slow tempo with long audio → many bars
      chords = (0..1000).step(1).map { |t| { "time" => t.to_f, "duration" => 1.0, "chord" => "C" } }
      bars = instance.send(:quantize_chords_to_bars, chords, 120, 4)
      expect(bars.length).to be <= 200
    end
  end

  describe 'orchestration flag' do
    it 'MusicLabOpenAI does not set @clear_orchestration_history (multi-turn conversation)' do
      instance = MusicLabOpenAI.new
      expect(instance.instance_variable_get(:@clear_orchestration_history)).to be_nil
    end

    it 'MusicLabClaude does not set @clear_orchestration_history (multi-turn conversation)' do
      instance = MusicLabClaude.new
      expect(instance.instance_variable_get(:@clear_orchestration_history)).to be_nil
    end
  end
end

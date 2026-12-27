# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/mdsl_source"
require "json"
require "open3"
require_relative "../../../lib/monadic/shared_tools/music_examples"
require_relative "../../../lib/monadic/shared_tools/registry"

# The score tools of the `music_examples` and `backing_track` groups: the
# generator in the Python container writes a score on this computer.
RSpec.describe MonadicSharedTools::MusicExamples do
  let(:tool) do
    Class.new do
      include MonadicSharedTools::MusicExamples::ExampleTools
      include MonadicSharedTools::MusicExamples::BackingTools

      attr_reader :commands
      attr_accessor :answer

      def send_command(command:, container:, stdin: nil, log: true, **)
        (@commands ||= []) << { command: command, container: container, stdin: stdin, log: log }
        answer || JSON.generate({ "success" => true, "description" => "C major 7th", "notes" => %w[C E G B],
                                  "abc" => "X:1\nT:Cmaj7 chord\nK:C\n[CEGB]4|" })
      end
    end.new
  end
  let(:deps) { Monadic::Utils::ContainerDependencies }
  let(:output) { Monadic::Workbench::ChatOutput }
  let(:workbench) { Struct.new(:chat_id).new("c") }

  before do
    allow(deps).to receive(:container_running?).with(:python).and_return(true)
    allow(deps).to receive(:start_service_async)
    allow(output).to receive(:run_folder).and_return("job")
    allow(output).to receive(:keep) { |_job, name, _abc| "conversations/c/outputs/run/#{name}" }
    allow(output).to receive(:show).and_return(true)
  end

  it "runs the generator once in the Python container, with the values on stdin and nothing logged" do
    tool.play_chord(chord_name: "Cmaj7; rm -rf /", voicing: "drop2", workbench: workbench)

    expect(tool.commands.size).to eq(1)
    sent = tool.commands.first
    expect(sent[:command]).to eq(%w[python3 /monadic/scripts/music/music_generator.py chord --params=-])
    expect(sent[:container]).to eq("python")
    expect(sent[:log]).to be(false)
    expect(JSON.parse(sent[:stdin])).to eq({ "chord_name" => "Cmaj7; rm -rf /", "voicing" => "drop2" })
  end

  {
    play_scale: [{ root: "D", scale_name: "dorian", direction: "both" }, "scale"],
    play_interval: [{ root: "C", interval: "tritone" }, "interval"],
    play_progression: [{ chords: %w[Dm7 G7 Cmaj7], tempo: 100 }, "progression"],
    generate_backing_track: [{ chords: %w[Dm7 G7 Cmaj7], style: "jazz", melody_style: "jazz", melody_seed: 7 }, "backing"]
  }.each do |name, (args, action)|
    it "#{name} asks the generator for a #{action} with the values it was given" do
      tool.public_send(name, **args, workbench: workbench)

      expect(tool.commands.first[:command][2]).to eq(action)
      expect(JSON.parse(tool.commands.first[:stdin])).to eq(JSON.parse(JSON.generate(args)))
    end
  end

  it "keeps the score as a .abc file named after its title and says it is on the work screen" do
    result = tool.play_chord(chord_name: "Cmaj7", workbench: workbench)

    expect(output).to have_received(:keep).with("job", "Cmaj7 chord.abc", a_string_including("K:C"))
    expect(output).to have_received(:show).with("conversations/c/outputs/run/Cmaj7 chord.abc", workbench)
    expect(result).to include("C major 7th", "Notes: C, E, G, B", "work screen")
    expect(result).not_to include("K:C")
  end

  it "names the file after the tool's action when the title is empty or starts with a dot" do
    ["X:1\nT:../../escape\nK:C\nC4|", "X:1\nT:.hidden\nK:C\nC4|", "X:1\nK:C\nC4|"].each do |abc|
      tool.answer = JSON.generate({ "success" => true, "description" => "A chord", "abc" => abc })
      tool.play_chord(chord_name: "C", workbench: workbench)
    end

    expect(output).to have_received(:keep).with("job", "chord.abc", anything).exactly(3).times
  end

  it "does not start Python or write a score when the status check times out" do
    allow(deps).to receive(:container_running?).with(:python).and_return(nil)
    expect(tool.play_scale(root: "C", scale_name: "major")).to include("could not be checked")
    expect(deps).not_to have_received(:start_service_async)
    expect(tool.commands).to be_nil
  end

  it "starts the Python container and asks for the call again while it is not running" do
    allow(deps).to receive(:container_running?).with(:python).and_return(false)

    expect(tool.play_scale(root: "C", scale_name: "major")).to eq(described_class::PYTHON_STARTING)
    expect(deps).to have_received(:start_service_async).with(:python, reason: "writing a score")
    expect(tool.commands).to be_nil
  end

  it "says what the generator refused and that the call is not to be repeated" do
    tool.answer = JSON.generate({ "success" => false, "error" => "Unknown scale: zzz" })

    result = tool.play_scale(root: "C", scale_name: "zzz", workbench: workbench)

    expect(result).to include("Unknown scale: zzz", "do not call it again with the same values")
    expect(output).not_to have_received(:keep)
  end

  it "reads the generator's result out of the text around it" do
    expect(tool.send(:parse_music_result, "Command has been executed with the following output: \n{\"success\": true, \"abc\": \"X:1\"}"))
      .to eq("success" => true, "abc" => "X:1")
  end

  it "says there is no score for output that is empty or cannot be read, and for an error on the way" do
    [nil, "", "not json at all"].each do |output|
      allow(tool).to receive(:send_command).and_return(output)
      expect(tool.play_chord(chord_name: "C")).to start_with("Error:")
    end
    allow(tool).to receive(:send_command).and_raise(RuntimeError, "container not found")
    expect(tool.play_chord(chord_name: "C")).to start_with("Error:").and include("container not found")
  end

  describe "the names the tools' descriptions give" do
    # What the generator itself takes, read from its tables in the source.
    def generator_names(file, table)
      source = File.read(File.expand_path("../../../../python/scripts/music/#{file}", __dir__))
      body = source[/^#{table} = \{\n(.*?)^\}/m, 1]
      body.scan(/^    "([^"]+)":/).flatten
    end

    it "are the generator's instruments, scales and intervals" do
      expect(described_class::INSTRUMENTS).to eq(generator_names("music_generator.py", "GM_INSTRUMENTS"))
      expect(described_class::SCALES).to eq(generator_names("music_generator.py", "SCALE_TYPES"))
      expect(described_class::INTERVALS).to eq(generator_names("music_generator.py", "INTERVAL_TYPES"))
    end

    it "are the generator's melody styles" do
      expect(described_class::MELODY_STYLES).to eq(generator_names("melody_generator.py", "MELODY_STYLE_PARAMS"))
    end

    it "are the generator's voicings and backing styles" do
      source = File.read(File.expand_path("../../../../python/scripts/music/music_generator.py", __dir__))
      expect(described_class::VOICINGS - ["root"]).to eq(source[/^def apply_voicing.*?^def /m].scan(/voicing == "(\w+)" and/).flatten)
      expect(described_class::STYLES).to eq(source[/style_defaults = \{(.*?)\n    \}/m, 1].scan(/^        "(\w+)":/).flatten)
    end

    it "are the choices of the tools' arguments" do
      tools = %i[music_examples backing_track].flat_map { |g| MonadicSharedTools::Registry::TOOL_GROUPS[g][:tools] }
      choices = lambda do |tool_name, param|
        tools.find { |t| t[:name] == tool_name }[:parameters].find { |p| p[:name] == param }[:enum]
      end

      expect(choices.call("play_scale", :scale_name)).to eq(described_class::SCALES)
      expect(choices.call("play_interval", :interval)).to eq(described_class::INTERVALS)
      expect(choices.call("play_chord", :voicing)).to eq(described_class::VOICINGS)
      expect(choices.call("generate_backing_track", :style)).to eq(described_class::STYLES)
      expect(choices.call("generate_backing_track", :melody_style)).to eq(described_class::MELODY_STYLES)
    end
  end

  it "are opened by Chat on the providers that take them, Live Conversation and the apps based on them, and by no other app" do
    apps = File.expand_path("../../../apps", __dir__)
    files = Dir[File.join(apps, "**", "*.mdsl")]
    opening = files.select { |f| MdslSource.read(f).match?(/reachable_skills.*:music_examples, :backing_track/) }
    expected = MdslSource.with_based(%w[chat_claude.mdsl chat_gemini.mdsl chat_grok.mdsl chat_meta.mdsl chat_openai.mdsl
                                         live_conversation_gemini.mdsl live_conversation_grok.mdsl live_conversation_openai.mdsl])

    expect(opening.map { |f| File.basename(f) }.sort).to eq(expected.sort)
    expect(files.reject { |f| expected.include?(File.basename(f)) }
                .select { |f| MdslSource.read(f).match?(/:music_examples|:backing_track/) }).to be_empty
  end
end

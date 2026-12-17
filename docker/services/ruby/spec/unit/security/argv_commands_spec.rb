# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "open3"
require "json"
require_relative "../../../lib/monadic/app"
require_relative "../../../lib/monadic/shared_tools/python_execution"
require_relative "../../../lib/monadic/shell"
require_relative "../../../lib/monadic/adapters/jupyter_helper"
require_relative "../../../lib/monadic/adapters/bash_command_helper"
require_relative "../../../lib/monadic/utils/music_features"
require_relative "../../../lib/monadic/utils/container_dependencies"

# Commands are argv arrays: a value with shell syntax arrives as one argument
# (or is refused), free text goes on stdin and never in argv, and a command
# whose arguments come from the user or a model is kept out of the command
# log.
RSpec.describe "commands run as argv" do
  SHELL_VALUES = [
    "a; touch PWNED",
    "a | touch PWNED",
    "$(touch PWNED)",
    "`touch PWNED`",
    "a\ntouch PWNED",
    "-rf"
  ].freeze

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      Dir.chdir(dir) { example.run }
    end
  end

  # Runs argv with printf in place of its program (no shell reads it) and
  # gives back the arguments as they arrived.
  def arrived(argv)
    expect(argv).to be_an(Array)
    stdout, stderr, status = Open3.capture3("printf", "%s\\0", *argv.drop(1).map(&:to_s))
    expect(status.success?).to be(true), stderr
    expect(File.exist?(File.join(@dir, "PWNED"))).to be(false)
    stdout.split("\0", -1)[0...-1]
  end

  # A helper object whose send_command records each call.
  def recorder(*modules)
    Class.new do
      modules.each { |m| include m }
      attr_reader :calls

      def send_command(command:, container: "python", stdin: nil, log: true, chdir: nil, **_)
        (@calls ||= []) << { command: command, container: container, stdin: stdin, log: log, chdir: chdir }
        block_given? ? yield("", "", OpenStruct.new(success?: true)) : "done"
      end
    end.new
  end

  describe "Monadic::Shell.exec" do
    it "writes stdin to the command and asks docker for it (-i)" do
      seen = nil
      allow(Open3).to receive(:capture3) do |*argv, **opts|
        seen = [argv, opts]
        ["", "", double(success?: true)]
      end
      Monadic::Shell.exec(container: :python, argv: ["tool.py", "-"], stdin: "free text", log: false)
      argv, opts = seen
      expect(argv.first(3)).to eq(%w[docker exec -i])
      expect(argv.last(2)).to eq(["tool.py", "-"])
      expect(opts[:stdin_data]).to eq("free text")
    end

    it "writes stdin under a time limit as well" do
      out, _err, status = Monadic::Shell.capture(["cat"], timeout: 5, stdin: "from stdin")
      expect(status.success?).to be(true)
      expect(out).to eq("from stdin")
    end

    # One marker probe for the command log: a command run with log: false
    # leaves neither its arguments nor its stdin there.
    it "keeps a command out of the command log with log: false" do
      log = File.join(@dir, "command.log")
      allow(Monadic::Shell).to receive(:command_log_file).and_return(log)
      marker = "MARKER-#{rand(1_000_000)}"
      Monadic::Shell.run(argv: ["printf", "%s", marker], stdin: "#{marker}-stdin", log: false)
      expect(File.exist?(log) ? File.read(log) : "").not_to include(marker)
      Monadic::Shell.run(argv: ["printf", "%s", "control"])
      expect(File.read(log)).to include("control")
    end
  end

  describe "MonadicApp#send_command" do
    let(:app) { MonadicApp.new }

    it "runs an argv in the container as it is, not through bash" do
      SHELL_VALUES.each do |value|
        expect(app).to receive(:capture_command)
          .with(["tool.py", "--", value], hash_including(container: :python, log: false, stdin: "text"))
          .and_return(["ok", "", OpenStruct.new(success?: true)])
        app.send(:send_command, command: ["tool.py", "--", value], container: "python", stdin: "text", log: false)
      end
    end

    it "runs a command on this side only as an argv" do
      expect { MonadicApp.capture_command("echo hi") }.to raise_error(ArgumentError)
    end
  end

  describe "MonadicApp.doc2markdown" do
    it "passes the path as one absolute argument and logs nothing" do
      SHELL_VALUES.each do |value|
        sent = nil
        allow(Monadic::Shell).to receive(:exec) do |container:, argv:, log: true, **|
          sent = { container: container, argv: argv, log: log }
          ["text", "", double(success?: true)]
        end
        MonadicApp.doc2markdown("#{value}.pdf")
        expect(sent[:argv]).to eq(["pdf2txt.py", "--format", "md", "/monadic/data/#{value}.pdf"])
        expect(sent[:log]).to be(false)
      end
    end
  end

  describe "Jupyter notebooks" do
    let(:helper) { recorder(MonadicHelper) }

    it "gives a notebook name as one argument after --" do
      SHELL_VALUES.each do |value|
        helper.delete_jupyter_cell(filename: value, index: 1)
        call = helper.calls.last
        expect(arrived(call[:command])).to eq(["delete", "--", value, "1"])
        expect(call[:log]).to be(false)
      end
    end

    it "sends a cell's content on stdin, never as an argument" do
      SHELL_VALUES.each do |value|
        helper.update_jupyter_cell(filename: "nb", index: 0, content: value, cell_type: "code")
        call = helper.calls.last
        expect(arrived(call[:command])).to eq(["update", "--", "nb", "0", "-", "code"])
        expect(call[:stdin]).to eq(value)
        expect(call[:log]).to be(false)
      end
    end

    it "refuses an index that is not a whole number" do
      helper.update_jupyter_cell(filename: "nb", index: "1; touch PWNED", content: "x")
      helper.delete_jupyter_cell(filename: "nb", index: "-1")
      expect(helper.calls).to be_nil
    end
  end

  describe "lib_installer" do
    let(:helper) { recorder(MonadicSharedTools::PythonExecution) }
    let(:env) { { 'VIRTUAL_ENV' => 'chat/py' } }

    before do
      allow(Monadic::Workspace::Packages).to receive(:with_env).and_yield(env)
    end

    it "selects the chat interpreter for uv and keeps apt on the image" do
      allow(helper).to receive(:send_command)
      helper.lib_installer(command: 'demo', packager: 'uv')
      expect(helper).to have_received(:send_command).with(hash_including(
        command: %w[/usr/local/bin/uv pip install --no-cache --python chat/py/bin/python demo], env: env
      ))
      helper.lib_installer(command: 'demo', packager: 'gem')
      expect(helper).to have_received(:send_command).with(hash_including(command: %w[/usr/bin/gem install --no-document demo], env: env))
      helper.lib_installer(command: 'demo', packager: 'apt')
      expect(helper).to have_received(:send_command).with(hash_including(command: %w[/usr/bin/apt-get install -y demo], env: {}))
    end

    it "gives each package name as its own argument" do
      helper.lib_installer(command: "numpy; touch PWNED $(id)", packager: "pip")
      expect(helper.calls.last[:command].first).to eq("chat/py/bin/python")
      expect(arrived(helper.calls.last[:command])).to eq(["-I", "-m", "pip", "install", "numpy;", "touch", "PWNED", "$(id)"])
    end

    it "refuses a name that would be read as an option, and an unknown packager" do
      expect(helper.lib_installer(command: "-r /etc/passwd", packager: "pip")).to start_with("Error occurred:")
      expect(helper.lib_installer(command: "numpy", packager: "pip; touch PWNED")).to start_with("Error occurred:")
      expect(helper.calls).to be_nil
    end
  end

  describe "the music analyzer" do
    let(:helper) { recorder(Monadic::Utils::MusicFeatures) }

    it "sends the file on stdin and logs nothing" do
      SHELL_VALUES.each do |value|
        helper.measure_music_features({ relative: "#{value}.mid" })
        call = helper.calls.last
        expect(call[:command]).to eq(%w[python3 /monadic/scripts/music/music_analyzer.py analyze --params=-])
        expect(JSON.parse(call[:stdin])).to eq("file_path" => "/monadic/data/#{value}.mid")
        expect(call[:log]).to be(false)
      end
    end
  end

  describe "the container check on this side" do
    it "asks docker with an argv, not a shell string" do
      expect(Monadic::Shell).to receive(:run)
        .with(argv: ["docker", "ps", "--format", "{{.Names}}", "--filter", "name=monadic-chat-python-container"],
              timeout: Monadic::Utils::ContainerDependencies::PS_TIMEOUT, log: false)
        .and_return(["monadic-chat-python-container\n", "", double(success?: true)])
      expect(Monadic::Utils::ContainerDependencies.container_running?(:python)).to be(true)
    end
  end

  describe "run_bash_command in a run folder" do
    let(:helper) { recorder(MonadicHelper) }

    it "gives the folder as the working directory, not in the command line" do
      helper.send(:bash_command_in, "ls", "/monadic/data/a; touch PWNED")
      call = helper.calls.last
      expect(call[:command]).to eq("ls")
      expect(call[:chdir]).to eq("/monadic/data/a; touch PWNED")
    end
  end
end

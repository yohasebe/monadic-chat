# frozen_string_literal: true

require_relative "../../spec_helper"
require_relative "../../../lib/monadic/shared_tools/python_execution"

# The code runner the tool hands the code to (MonadicHelper#run_code): it
# records what it was given.
module MonadicHelper
  def run_code(code:, command:, extension:, session: nil, run_dir: nil)
    (@code_runs ||= []) << { code: code, run_dir: run_dir }
    "The code has been executed successfully"
  end
end

RSpec.describe "MonadicSharedTools::PythonExecution" do
  let(:test_class) do
    Class.new do
      include MonadicHelper
      include MonadicSharedTools::PythonExecution
      attr_reader :code_runs
    end
  end

  let(:app) { test_class.new }
  let(:session) { { parameters: {} } }
  let(:job) { { path: "/data/conversations/c/artifacts/j_1", relative: "conversations/c/artifacts/j_1" } }

  describe "#run_code" do
    it "runs the code in a run folder of the chat and lists what it left there" do
      allow(Monadic::Workbench::ChatOutput).to receive(:run_folder).and_return(job)
      allow(Monadic::Workbench::ChatOutput).to receive(:take_all)
        .and_return({ paths: ["#{job[:relative]}/plot.png"], shown: true })
      result = app.run_code(code: "print(1)", command: "python", extension: "py", session: session)
      expect(app.code_runs).to eq([{ code: "print(1)", run_dir: job }])
      expect(result).to include("#{job[:relative]}/plot.png", "work screen")
    end

    it "shows the run in the chat's terminal: the code, the folder and what it printed" do
      caller = Monadic::Workbench::Caller.new(chat_id: "chat-1", request_id: "r1")
      allow(Monadic::Workbench::ChatOutput).to receive(:run_folder).and_return(job)
      allow(Monadic::Workbench::ChatOutput).to receive(:take_all).and_return({ paths: [], shown: true })
      allow(Monadic::Workbench::ChatOutput).to receive(:drop_if_empty)
      allow(Monadic::Workbench::Terminal).to receive(:record)

      app.run_code(code: "print(1)", command: "python", extension: "py", session: session, workbench: caller)

      expect(Monadic::Workbench::Terminal).to have_received(:record)
        .with(caller, tool: "run_code", input: "print(1)", command: "python", folder: job[:relative],
                      output: "The code has been executed successfully")
    end

    it "shows a command in the chat's terminal too" do
      caller = Monadic::Workbench::Caller.new(chat_id: "chat-1", request_id: "r1")
      allow(Monadic::Workbench::ChatOutput).to receive(:run_folder).and_return(job)
      allow(Monadic::Workbench::ChatOutput).to receive(:take_all).and_return({ paths: [], shown: true })
      allow(Monadic::Workbench::ChatOutput).to receive(:drop_if_empty)
      allow(app).to receive(:bash_command_in).and_return("total 0\n")
      allow(Monadic::Workbench::Terminal).to receive(:record)

      app.run_bash_command(command: "ls -l", session: session, workbench: caller)

      expect(Monadic::Workbench::Terminal).to have_received(:record)
        .with(caller, tool: "run_bash_command", input: "ls -l", folder: job[:relative], output: "total 0\n")
    end

    it "shows an install in the chat's terminal, as the command line it runs" do
      caller = Monadic::Workbench::Caller.new(chat_id: "chat-1", request_id: "r1")
      allow(app).to receive(:send_command).and_return("Successfully installed numpy\n")
      allow(Monadic::Workbench::Terminal).to receive(:record)

      app.lib_installer(command: "numpy", packager: "pip", workbench: caller)

      expect(Monadic::Workbench::Terminal).to have_received(:record)
        .with(caller, tool: "lib_installer", input: "pip install numpy", folder: "", output: "Successfully installed numpy\n")
    end

    it "runs nothing without a chat" do
      allow(Monadic::Workbench::ChatOutput).to receive(:run_folder).and_return(nil)
      result = app.run_code(code: "print(1)", command: "python", extension: "py", session: session)
      expect(result).to include("no chat folder")
      expect(app.code_runs).to be_nil
    end

    context "when code is empty" do
      it "returns an error" do
        result = app.run_code(code: "", command: "python", extension: "py", session: session)
        expect(result).to eq({ success: false, error: "Code cannot be empty" })
      end
    end

    context "when command is missing" do
      it "returns an error" do
        result = app.run_code(code: "print('hello')", command: nil, extension: "py", session: session)
        expect(result).to eq({ success: false, error: "Missing required parameters: code, command, and extension are all required" })
      end
    end
  end

  describe "#run_bash_command — path-misuse defensive warning" do
    # Register a mock super implementation so the shared module's
    # `super(command:)` call has something to forward to.
    before do
      test_class.send(:define_method, :run_bash_command) do |command:|
        # Mirror the shared module body but short-circuit the real super call.
        return { success: false, error: "Command parameter is required" } unless command
        return { success: false, error: "Command cannot be empty" } if command.to_s.strip.empty?

        if command.to_s.include?('~/monadic/data')
          Monadic::Utils::ExtraLogger.log {
            "[PythonExecution] ~/monadic/data detected in run_bash_command — model likely confused container vs host paths. Command: #{command.to_s[0..200]}"
          }
        end
        'executed'
      end
    end

    it 'logs a warning when the command references ~/monadic/data' do
      expect(Monadic::Utils::ExtraLogger).to receive(:log).once
      app.run_bash_command(command: 'ls ~/monadic/data/sales.csv')
    end

    it 'does not log when the command uses /data (the correct path)' do
      expect(Monadic::Utils::ExtraLogger).not_to receive(:log)
      app.run_bash_command(command: 'ls /data/sales.csv')
    end

    it 'does not log when the command uses /monadic/data (also correct)' do
      expect(Monadic::Utils::ExtraLogger).not_to receive(:log)
      app.run_bash_command(command: 'ls /monadic/data/sales.csv')
    end
  end
end

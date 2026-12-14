# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/workbench/caller"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/workbench/terminal"
require_relative "../../../lib/monadic/workbench/retention"
require_relative "../../../lib/monadic/utils/privacy/taint"
require_relative "../../../lib/monadic/utils/privacy/words"

# The terminal tab: which apps have it, and the runs it keeps for a chat.
RSpec.describe Monadic::Workbench::Terminal do
  let(:terminal) { described_class }
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:chat_id) { Monadic::Workspace::Ids.generate(:chat) }
  let(:caller) { Monadic::Workbench::Caller.new(chat_id: chat_id, request_id: "r1", epoch: Monadic::Workspace::Chats.epoch(chat_id)) }

  before { allow(Monadic::Workbench::Channel).to receive(:changed) }

  after do
    terminal.forget(chat_id)
    words::LOCK.synchronize { words::TABLES.clear }
    taint::LOCK.synchronize { taint::CHATS.clear }
  end

  def tool(name) = { "type" => "function", "function" => { "name" => name } }

  def apps(**given)
    stub_const("APPS", given.to_h { |name, settings| [name.to_s, Struct.new(:settings).new(settings)] })
  end

  def record(output, tool: "run_bash_command", input: "ls")
    terminal.record(caller, tool: tool, input: input, folder: "chats/x/runs/1", output: output)
  end

  describe ".available?" do
    it "is the app's when its desk allows the terminal and it offers a tool that runs code or commands" do
      apps(Runs: { tools: [tool("run_code")] },
           RunsOff: { tools: [tool("run_bash_command")], desk: { terminal: false } },
           NoRuns: { tools: [tool("search_wikipedia")] },
           RunsNotNamed: { tools: [tool("run_code"), tool("save_translation")], only_tools: ["save_translation"] })

      expect(terminal.available?("Runs")).to be(true)
      expect(terminal.available?("RunsOff")).to be(false)
      expect(terminal.available?("NoRuns")).to be(false)
      expect(terminal.available?("RunsNotNamed")).to be(false)
      expect(terminal.available?("Unknown")).to be(false)
    end
  end

  describe ".record" do
    it "keeps a run of the chat and tells the chat's tabs" do
      expect(record("a.txt\n")).to be(true)

      run = terminal.runs(chat_id).last
      expect(run).to include("tool" => "run_bash_command", "input" => "ls", "folder" => "chats/x/runs/1",
                             "output" => "a.txt\n", "truncated" => false, "request_id" => "r1")
      expect(Monadic::Workbench::Channel).to have_received(:changed).with(chat_id)
    end

    it "keeps text only: escape sequences and other controls go, newlines and tabs stay" do
      record("\e[31mred\e[0m\tcell\n\e]52;c;Y2xpcA==\aafter\r\nbell\a done")

      expect(terminal.runs(chat_id).last["output"]).to eq("red\tcell\nafter\nbell done")
    end

    it "starts a line at a carriage return, so nothing printed is written over" do
      record("10%\r20%\r\nend")

      expect(terminal.runs(chat_id).last["output"]).to eq("10%\n20%\nend")
    end

    it "keeps what code ran with, and says when what ran was shortened" do
      terminal.record(caller, tool: "run_code", input: "x" * (terminal::INPUT_CHARS + 1), command: "python",
                              folder: "f", output: "")

      run = terminal.runs(chat_id).last
      expect(run).to include("command" => "python", "input_truncated" => true)
      expect(run["input"].length).to eq(terminal::INPUT_CHARS)
    end

    it "keeps nothing for a run that began before the chat changed" do
      stale = Monadic::Workbench::Caller.new(chat_id: chat_id, request_id: "r1", epoch: "not-the-chat's-epoch")

      expect(terminal.record(stale, tool: "run_code", input: "x", folder: "f", output: "y")).to be(false)
      expect(terminal.runs(chat_id)).to be_empty
    end

    it "keeps an install too, with the command line it ran" do
      expect(record("Successfully installed\n", tool: "lib_installer", input: "pip install numpy")).to be(true)

      expect(terminal.runs(chat_id).last).to include("tool" => "lib_installer", "input" => "pip install numpy")
    end

    it "replaces a known secret in what ran and in what it printed" do
      secret = "spec-secret-value-#{SecureRandom.hex(8)}"
      stub_const("CONFIG", { "SPEC_SERVICE_API_KEY" => secret })

      record("token=#{secret}\n", input: "echo #{secret}")
      terminal.record(caller, tool: "run_code", input: "x", command: "python #{secret}", folder: "f", output: "")

      run, code = terminal.runs(chat_id).last(2)
      expect(run["input"]).not_to include(secret)
      expect(run["output"]).not_to include(secret)
      expect(code["command"]).not_to include(secret)
    end

    it "shortens a long output and says so" do
      record("line\n" * (terminal::OUTPUT_LINES + 10))

      run = terminal.runs(chat_id).last
      expect(run["output"].lines.size).to eq(terminal::OUTPUT_LINES)
      expect(run["truncated"]).to be(true)
    end

    it "keeps the latest runs of a chat, up to its limit" do
      (terminal::ENTRIES + 3).times { |n| record("#{n}\n") }

      kept = terminal.runs(chat_id)
      expect(kept.size).to eq(terminal::ENTRIES)
      expect(kept.first["output"]).to eq("3\n")
    end

    it "keeps the latest runs of a chat within its characters" do
      big = "x" * (terminal::OUTPUT_CHARS - 1)
      count = (terminal::CHAT_CHARS / big.length) + 3
      count.times { record(big) }

      kept = terminal.runs(chat_id)
      expect(kept.size).to be < count
      expect(kept.sum { |run| run["input"].length + run["output"].length }).to be <= terminal::CHAT_CHARS
    end

    it "forgets what a chat kept once it hides words" do
      record("before\n")
      session = { chat_id: chat_id, parameters: {}, messages: [] }
      words.start!(session).confirm!("Ada Lovelace", "PERSON")
      taint.taint!(session)

      expect(terminal.runs(chat_id)).to be_empty
      expect(terminal.instance_variable_get(:@chats)).not_to have_key(chat_id)
    end

    it "forgets a chat whose work screen is discarded, and that it was allowed to run code" do
      record("out\n")
      Monadic::CodeRunConsent.allow!(chat_id)
      Monadic::Workbench::Retention.discard(chat_id, store: Monadic::Workbench::Store.new(Dir.mktmpdir))

      expect(terminal.runs(chat_id)).to be_empty
      expect(Monadic::CodeRunConsent.allowed?(chat_id)).to be(false)
    end

    it "keeps nothing for a chat that hides words, and shows it none" do
      session = { chat_id: chat_id, parameters: {}, messages: [] }
      words.start!(session).confirm!("Ada Lovelace", "PERSON")
      taint.taint!(session)

      expect(taint.allows?(chat_id, :work_screen)).to be(false)
      expect(record("x\n")).to be(false)
      expect(terminal.runs(chat_id)).to be_empty
    end

    it "keeps nothing without a chat, or for another tool" do
      expect(terminal.record(nil, tool: "run_code", input: "x", folder: "", output: "y")).to be(false)
      expect(record("y", tool: "open_in_browser")).to be(false)
      expect(terminal.runs(chat_id)).to be_empty
    end
  end

  describe ".view" do
    it "gives the runs only to a chat whose app has the terminal" do
      apps(Runs: { tools: [tool("run_code")] }, NoRuns: { tools: [] })
      record("out\n")

      expect(terminal.view({ parameters: { "app_name" => "Runs" } }, chat_id))
        .to include("available" => true, "runs" => [a_hash_including("output" => "out\n")])
      expect(terminal.view({ parameters: { "app_name" => "NoRuns" } }, chat_id)).to eq({ "available" => false })
    end

    it "goes to the page with the work screen's view" do
      apps(Runs: { tools: [tool("run_code")] })
      record("out\n")
      session = { Monadic::Workspace::Chats::SESSION_KEY => chat_id, parameters: { "app_name" => "Runs" } }

      view = Monadic::Workbench::Channel.view(session, tab: "t1", generation: 1, live: ->(_tab) { 1 })

      expect(view["terminal"]).to include("available" => true, "runs" => [a_hash_including("output" => "out\n")])
    end
  end
end

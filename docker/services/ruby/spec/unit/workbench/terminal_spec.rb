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

  describe "a run's id and lines" do
    it "gives each run an id of its own, found only in its chat" do
      record("a\n")
      record("b\n")
      first, second = terminal.runs(chat_id).map { |run| run["id"] }

      expect([first, second]).to all(match(terminal::ID))
      expect(first).not_to eq(second)
      expect(terminal.run(chat_id, second)["output"]).to eq("b\n")
      expect(terminal.run(Monadic::Workspace::Ids.generate(:chat), second)).to be_nil
      expect(terminal.run(chat_id, 1)).to be_nil

      # Runs kept again from nothing (as after a restart) take none of the ids before.
      terminal.forget(chat_id)
      record("c\n")
      expect(terminal.runs(chat_id).last["id"]).not_to eq(first)
      expect(terminal.run(chat_id, first)).to be_nil
    end

    it "splits a part into lines one way: a final line break ends a line, the code is run_code's and the command the others'" do
      record("a\n\nb\n")
      terminal.record(caller, tool: "run_code", input: "x = 1\nprint(x)", command: "python", folder: "f", output: "")
      command, code = terminal.runs(chat_id)

      expect(terminal.lines_of(command, "output")).to eq(["a", "", "b"])
      expect(terminal.lines_of(command, "code")).to be_nil
      expect(terminal.lines_of(command, "command")).to eq(["ls"])
      expect(terminal.lines_of(code, "command")).to be_nil
      expect(terminal.lines_of(code, "code")).to eq(["x = 1", "print(x)"])
      expect(terminal.lines_of(code, "output")).to eq([])
      expect(terminal.lines_of(code, "input")).to be_nil
    end

    it "is sent to the page as lines, with no request" do
      apps(Runs: { tools: [tool("run_code")] })
      record("out\n")
      terminal.record(caller, tool: "run_code", input: "print(1)", command: "python", folder: "f", output: "1\n")

      command, code = terminal.view({ parameters: { "app_name" => "Runs" } }, chat_id)["runs"]
      expect(command).to include("command_lines" => ["ls"], "output_lines" => ["out"])
      expect(command.keys).not_to include("input", "code_lines", "output", "request_id")
      expect(code).to include("command" => "python", "code_lines" => ["print(1)"], "output_lines" => ["1"])
      expect(code.keys).not_to include("input", "command_lines", "output", "request_id")
    end
  end

  describe ".view" do
    it "gives the runs only to a chat whose app has the terminal" do
      apps(Runs: { tools: [tool("run_code")] }, NoRuns: { tools: [] })
      record("out\n")

      expect(terminal.view({ parameters: { "app_name" => "Runs" } }, chat_id))
        .to include("available" => true, "runs" => [a_hash_including("output_lines" => ["out"])])
      expect(terminal.view({ parameters: { "app_name" => "NoRuns" } }, chat_id)).to eq({ "available" => false })
    end

    it "marks the runs of earlier replies, so the page shows those of the newest reply that ran something" do
      apps(Runs: { tools: [tool("run_code")] })
      session = { parameters: { "app_name" => "Runs" }, Monadic::Workspace::Chats::SESSION_KEY => chat_id,
                  messages: [{ "role" => "assistant", "mid" => "m1", "text" => "one" }] }
      seen = -> { terminal.view(session, chat_id)["runs"].map { |run| [run["output_lines"].first, run["earlier"]] } }
      requests = Array.new(3) { Monadic::Workspace::Ids.generate(:request) }
      caller.request_id = requests[0]
      record("one")
      record("two")
      terminal.seal(session, requests[0], session[:messages].last)
      expect(seen.call).to eq([["one", nil], ["two", nil]])

      # A reply of text only changes nothing; the next one that runs
      # something does, from its first run on.
      session[:messages] << { "role" => "assistant", "mid" => "m2", "text" => "words" }
      terminal.seal(session, requests[1], session[:messages].last)
      expect(seen.call).to eq([["one", nil], ["two", nil]])
      caller.request_id = requests[2]
      record("three")
      expect(seen.call).to eq([["one", true], ["two", true], ["three", nil]])
      session[:messages] << { "role" => "assistant", "mid" => "m3", "text" => "three" }
      terminal.seal(session, requests[2], session[:messages].last)
      expect(seen.call).to eq([["one", true], ["two", true], ["three", nil]])

      # Every run is still kept, and each turn's card shows those its
      # terminal had.
      expect(terminal.runs(chat_id).size).to eq(3)
      outputs = ->(mid) { terminal.past(session, mid)["runs"].flat_map { |run| run["output_lines"] } }
      expect(%w[m1 m2 m3].map(&outputs)).to eq([%w[one two], %w[one two], %w[three]])

      # The newest one deleted, the one before is the newest.
      gone = session[:messages].pop
      terminal.changed!(session, removed: gone)
      expect(seen.call).to eq([["one", nil], ["two", nil]])
    end

    it "shows the last reply that ran something in the order of the messages, whatever is added to an earlier card" do
      apps(Runs: { tools: [tool("run_code")] })
      session = { parameters: { "app_name" => "Runs" }, Monadic::Workspace::Chats::SESSION_KEY => chat_id, messages: [] }
      caller.session = session
      seen = -> { terminal.view(session, chat_id)["runs"].reject { |run| run["earlier"] }.flat_map { |run| run["output_lines"] } }
      card = ->(mid) { terminal.past(session, mid)["runs"].flat_map { |run| run["output_lines"] } }
      a, b, c = Array.new(3) { Monadic::Workspace::Ids.generate(:request) }
      { a => %w[m1 one], b => %w[m2 two] }.each do |id, (mid, output)|
        caller.request_id = id
        record(output)
        session[:messages] << { "role" => "assistant", "mid" => mid, "text" => output }
        terminal.seal(session, id, session[:messages].last)
      end
      caller.request_id = a
      record("three")
      expect(seen.call).to eq(%w[two])
      expect([card.call("m1"), card.call("m2")]).to eq([%w[one three], %w[two]])
      terminal.replace_from_messages!(session)
      expect(seen.call).to eq(%w[two])

      # A request that runs something is shown from its first run, and an
      # earlier card added to meanwhile does not take its place.
      caller.request_id = c
      record("four")
      expect(seen.call).to eq(%w[four])
      terminal.close(c)
      gone = session[:messages].pop
      terminal.changed!(session, removed: gone)
      expect(seen.call).to eq(%w[one three])
    end

    it "keeps to the request that runs now while an earlier card is added to" do
      apps(Runs: { tools: [tool("run_code")] })
      session = { parameters: { "app_name" => "Runs" }, Monadic::Workspace::Chats::SESSION_KEY => chat_id,
                  messages: [{ "role" => "assistant", "mid" => "m1", "text" => "one" }] }
      caller.session = session
      a, b = Array.new(2) { Monadic::Workspace::Ids.generate(:request) }
      caller.request_id = a
      record("one")
      terminal.seal(session, a, session[:messages].last)
      caller.request_id = b
      record("two")
      caller.request_id = a
      record("three")
      shown = terminal.view(session, chat_id)["runs"].reject { |run| run["earlier"] }
      expect(shown.flat_map { |run| run["output_lines"] }).to eq(%w[two])
    end

    it "tells two replies apart before their messages are kept" do
      apps(Runs: { tools: [tool("run_code")] })
      session = { parameters: { "app_name" => "Runs" }, Monadic::Workspace::Chats::SESSION_KEY => chat_id }
      %w[one two].each do |name|
        caller.request_id = Monadic::Workspace::Ids.generate(:request)
        record(name)
      end
      expect(terminal.view(session, chat_id)["runs"].map { |run| run["earlier"] }).to eq([true, nil])
    end

    it "shows the request that began to run something last, of two that run at once" do
      apps(Runs: { tools: [tool("run_code")] })
      session = { parameters: { "app_name" => "Runs" }, Monadic::Workspace::Chats::SESSION_KEY => chat_id }
      a, b = Array.new(2) { Monadic::Workspace::Ids.generate(:request) }
      [a, b, a].each do |id|
        caller.request_id = id
        record("out")
      end
      expect(terminal.view(session, chat_id)["runs"].map { |run| run["earlier"] }).to eq([true, nil, true])
    end

    it "counts on a turn's card only the runs its own reply lost" do
      apps(Runs: { tools: [tool("run_code")] })
      session = { parameters: { "app_name" => "Runs" }, Monadic::Workspace::Chats::SESSION_KEY => chat_id,
                  messages: [{ "role" => "assistant", "mid" => "m1", terminal::OMITTED => 4 },
                             { "role" => "assistant", "mid" => "m2", terminal::OMITTED => 1 },
                             { "role" => "user", "mid" => "m3" }] }
      expect(%w[m1 m2 m3].map { |mid| terminal.past(session, mid)["omitted"] }).to eq([4, 1, 1])
    end

    it "goes to the page with the work screen's view" do
      apps(Runs: { tools: [tool("run_code")] })
      record("out\n")
      session = { Monadic::Workspace::Chats::SESSION_KEY => chat_id, parameters: { "app_name" => "Runs" } }

      view = Monadic::Workbench::Channel.view(session, tab: "t1", generation: 1, live: ->(_tab) { 1 })

      expect(view["terminal"]).to include("available" => true, "runs" => [a_hash_including("output_lines" => ["out"])])
    end

    it "tells only the page that asked for a run that it did, never which connection asked" do
      apps(Runs: { tools: [tool("run_code")] })
      asker = Monadic::Workbench::Caller.new(chat_id: chat_id, request_id: "r1", epoch: Monadic::Workspace::Chats.epoch(chat_id),
                                             tab: "t1", generation: 2)
      terminal.record(asker, tool: "run_code", input: "print(1)", command: "python", folder: "f", output: "1\n")
      session = { Monadic::Workspace::Chats::SESSION_KEY => chat_id, parameters: { "app_name" => "Runs" } }

      run = Monadic::Workbench::Channel.view(session, tab: "t1", generation: 2, live: ->(_tab) { 2 })["terminal"]["runs"].first
      expect(run).to include("asked" => true)
      expect(run.keys).not_to include("asker", "tab", "generation", "voice", "since")
      [["t2", 2], ["t1", 3]].each do |tab, generation|
        other = Monadic::Workbench::Channel.view(session, tab: tab, generation: generation, live: ->(_tab) { generation })
        expect(other["terminal"]["runs"].first.keys).not_to include("asked", "asker")
      end
    end

    it "tells the page of a voice turn the tab the user had in front as they began to speak" do
      apps(Runs: { tools: [tool("run_code")] })
      voice = Monadic::Workbench::Caller.new(chat_id: chat_id, request_id: "r1", epoch: Monadic::Workspace::Chats.epoch(chat_id),
                                             tab: "t1", generation: 1, voice: true, attention: "files")
      terminal.record(voice, tool: "run_code", input: "print(1)", command: "python", folder: "f", output: "1\n")

      run = terminal.view({ parameters: { "app_name" => "Runs" } }, chat_id, tab: "t1", generation: 1)["runs"].first
      expect(run).to include("asked" => true, "voice" => true, "since" => "files")
    end
  end
end

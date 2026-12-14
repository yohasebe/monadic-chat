# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/workbench/look"

# A look while the terminal is in front (as in a Live Conversation, which
# sends no message): the page says which lines are marked, by their
# numbers, and the lines are given from the run as kept.
RSpec.describe "A look at the terminal" do
  let(:look) { Monadic::Workbench::Look }
  let(:terminal) { Monadic::Workbench::Terminal }
  let(:capture) { Monadic::Workbench::Capture }
  let(:chat_id) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) do
    { Monadic::Workspace::Chats::SESSION_KEY => chat_id, parameters: { "app_name" => "Runs" } }
  end
  let(:caller) do
    Monadic::Workbench::Caller.new(chat_id: chat_id, epoch: Monadic::Workspace::Chats.epoch(chat_id), request_id: "r1",
                                   session: session, tab: "t1", generation: 1, attention: "terminal", voice: true)
  end

  before do
    allow(Monadic::Workbench::Channel).to receive(:changed)
    stub_const("APPS", { "Runs" => Struct.new(:settings).new({ tools: [{ "type" => "function", "function" => { "name" => "run_code" } }] }) })
    allow(Monadic::Consent::Connections).to receive(:live?).and_return(true)
    terminal.record(caller, tool: "run_code", input: "print(1)\nprint(2)\n", command: "python", folder: "f", output: "1\n2\n")
  end

  after { terminal.forget(chat_id) }

  def answered(answer)
    allow(capture).to receive(:request).and_return(answer)
    look.run(caller)
  end

  it "gives the lines marked, from the run as kept, asking the page for their numbers only" do
    run = terminal.runs(chat_id).last
    result = answered({ "run" => run["id"], "part" => "output", "first" => 2, "last" => 2 })

    expect(result).to start_with("The user marked lines 2 to 2 of the output of code you ran in the terminal")
    expect(result).to end_with("```\n2\n```")
    expect(capture).to have_received(:request).with(hash_including(tab: "t1", generation: 1, chat_id: chat_id,
                                                                    wants: ["terminal"]))
  end

  it "gives no lines when the reply was stopped while the page answered" do
    run = terminal.runs(chat_id).last
    allow(capture).to receive(:request) do
      session[Monadic::Workspace::Chats::SESSION_KEY] = Monadic::Workspace::Ids.generate(:chat)
      { "run" => run["id"], "part" => "output", "first" => 1, "last" => 1 }
    end
    expect(look.run(caller)).to start_with("❌ Nothing was looked at in the work screen (cancelled)")
  end

  it "says no lines are marked, or that the terminal is not in front, without a board" do
    expect(Monadic::Workbench::Board.existing(chat_id)).to be_nil
    expect(answered({ "note" => "no_mark" })).to eq(look::NO_TERMINAL_MARK)
    expect(answered({ "note" => "not_shown" })).to eq(look::TERMINAL_NOT_SHOWN)
  end

  it "says the lines could not be taken when they are not the chat's to give" do
    run = terminal.runs(chat_id).last
    allow(Monadic::Consent::Connections).to receive(:live?).and_return(false)
    expect(answered({ "run" => run["id"], "part" => "output", "first" => 1, "last" => 1 }))
      .to start_with("❌ Nothing was looked at in the work screen (not_shown)")
  end

  it "does not ask the page in a typed reply: the message took the lines marked with it" do
    typed = caller.dup.tap { |c| c.voice = false }
    allow(capture).to receive(:request)
    expect(look.run(typed)).to eq(look::TERMINAL_IN_MESSAGE)
    expect(capture).not_to have_received(:request)
  end

  it "looks at the files as before when another tab is in front" do
    files = caller.dup.tap { |c| c.attention = "files" }
    allow(capture).to receive(:request)
    expect(look.run(files)).to include("(no_selection)")
    expect(capture).not_to have_received(:request)
  end
end

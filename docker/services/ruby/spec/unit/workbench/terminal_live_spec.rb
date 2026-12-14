# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/websocket"
require "monadic/utils/websocket/sts_stream_handler"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/workbench/look"

# The terminal in a live session: its app runs code with the session's own
# run_code, which the terminal shows; the tab in front is kept for a chat
# with no board yet; a look as the user speaks gives the lines marked.
RSpec.describe "The terminal in a live session" do
  let(:terminal) { Monadic::Workbench::Terminal }
  let(:channel) { Monadic::Workbench::Channel }
  let(:chat_id) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) do
    { Monadic::Workspace::Chats::SESSION_KEY => chat_id, _ws_generation: 1,
      parameters: { "app_name" => "LiveProbe", "model" => "spec-live-model" } }
  end
  let(:live) { ->(_tab) { 1 } }

  before do
    allow(Monadic::Workbench::Channel).to receive(:changed)
    stub_const("APPS", { "LiveProbe" => Struct.new(:settings).new({ tools: [] }),
                         "LiveNoTerminal" => Struct.new(:settings).new({ tools: [], desk: { terminal: false } }) })
    allow(Monadic::Utils::ModelSpec).to receive(:supports_speech_to_speech?) { |model| model == "spec-live-model" }
    allow(Monadic::Consent::Connections).to receive(:live?).and_return(true)
  end

  after { terminal.forget(chat_id) }

  def select(area, generation: 1, tab: "tab-1")
    channel.select({ "area" => area }, session, tab: tab, generation: generation, live: ->(_tab) { generation })
  end

  it "has the terminal where its app's desk allows it, though the app lists no tool that runs code" do
    expect(terminal.available_for_session?(session)).to be(true)
    expect(terminal.available_for_session?(session.merge(parameters: { "app_name" => "LiveNoTerminal", "model" => "spec-live-model" })))
      .to be(false)
    expect(terminal.available_for_session?(session.merge(parameters: { "app_name" => "LiveProbe", "model" => "typed" })))
      .to be(false)
  end

  it "shows the session's runs of its own run_code in the terminal" do
    entry = WebSocketHelper::STS_TOOLS["run_code"]
    expect(entry[:records]).to be(true)

    given = nil
    host = Class.new { define_method(:run_code) { |**args| given = args; "ran" } }
    allow(WebSocketHelper).to receive(:sts_tool_host).and_return(host)
    caller = WebSocketHelper.sts_caller(session, tab: "tab-1", request_id: "r1")
    expect(entry[:call].call({ "code" => "print(1)" }, session, { workbench: caller })).to eq("ran")
    expect(given).to include(code: "print(1)", workbench: caller)
  end

  it "keeps the tab in front for a chat with no board, for the connection that said it" do
    expect(Monadic::Workbench::Board.existing(chat_id)).to be_nil
    select("terminal")
    expect(WebSocketHelper.sts_attention(session, tab: "tab-1")).to eq("terminal")
    expect(WebSocketHelper.sts_attention(session.merge(_ws_generation: 2), tab: "tab-1")).to be_nil
    expect(WebSocketHelper.sts_attention(session, tab: "tab-2")).to be_nil

    select("files")
    expect(WebSocketHelper.sts_attention(session, tab: "tab-1")).to eq("files")
    terminal.forget(chat_id)
    expect(WebSocketHelper.sts_attention(session, tab: "tab-1")).to be_nil
  end

  it "gives a look as the user speaks the lines marked in the terminal in front, or says none are" do
    record = WebSocketHelper.sts_caller(session, tab: "tab-1", request_id: "r0")
    terminal.record(record, tool: "run_code", input: "x = 1\nprint(x)\n", command: "python", folder: "f", output: "1\n")
    run = terminal.runs(chat_id).last
    select("terminal")

    attention = WebSocketHelper.sts_attention(session, tab: "tab-1")
    caller = WebSocketHelper.sts_caller(session, tab: "tab-1", request_id: "r1", attention: attention)
    allow(Monadic::Workbench::Capture).to receive(:request)
      .and_return({ "run" => run["id"], "part" => "code", "first" => 2, "last" => 2 }, { "note" => "no_mark" })

    expect(Monadic::Workbench::Look.run(caller)).to end_with("```\nprint(x)\n```")
    expect(Monadic::Workbench::Look.run(caller)).to eq(Monadic::Workbench::Look::NO_TERMINAL_MARK)

    select("files")
    files = WebSocketHelper.sts_caller(session, tab: "tab-1", request_id: "r2",
                                                attention: WebSocketHelper.sts_attention(session, tab: "tab-1"))
    expect(Monadic::Workbench::Look.run(files)).to include("(no_selection)")
  end
end

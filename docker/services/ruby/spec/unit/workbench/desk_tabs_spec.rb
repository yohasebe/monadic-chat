# frozen_string_literal: true

require_relative "../../spec_helper"
require "json"
require "tmpdir"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/attention"
require_relative "../../../lib/monadic/workbench/focus"
require_relative "../../../lib/monadic/workbench/observation"
require_relative "../../../lib/monadic/workbench/whiteboard"
require_relative "../../../lib/monadic/shared_tools/workbench_tools"

# The work screen's three tabs on the server: the tab the user had in front
# when they sent (attention: one of three words, fixed with the message and
# told only where the app's desk lets the AI use it), the tab the AI's work
# brings forward (focus: once, for the asking connection, for the running
# reply), looks and drawers by tab, and the tab a live conversation reads
# as the user begins to speak.
RSpec.describe "The work screen's tabs" do
  around do |example|
    Dir.mktmpdir("workbench-tabs-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:epoch) { Monadic::Workspace::Chats.epoch(chat) }
  let(:board) { Monadic::Workbench::Board.for(chat) }
  let(:attention) { Monadic::Workbench::Attention }
  let(:observation) { Monadic::Workbench::Observation }
  let(:focus) { Monadic::Workbench::Focus }
  let(:look) { Monadic::Workbench::Look }
  let(:desk) { Monadic::Workbench::Desk }
  let(:user) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
  let(:live_tabs) { { "tab-1" => 1 } }
  let(:session) { { chat_id: chat, messages: [], parameters: { "app_name" => "DeskApp" } } }
  let(:request_id) { Monadic::Workspace::Ids.generate(:request) }
  let(:tools) { Object.new.extend(MonadicSharedTools::WorkbenchTools) }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { live_tabs[t] }
    Monadic::Workbench::Look::Ledger.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
    apps(nil)
  end

  after do
    Monadic::Workbench::Board.live = nil
    Monadic::Workspace::Ledger.clear_unsettled!
  end

  def apps(value)
    stub_const("APPS", { "DeskApp" => Struct.new(:settings).new(value ? { desk: value } : {}) })
  end

  def open_file(name, content = "one\ntwo\n")
    File.write(File.join(@data, name), content)
    board.add_file(path: name, origin: user, epoch: epoch).first
  end

  def open_whiteboard
    Monadic::Workbench::Whiteboard.create(chat, app_name: "ChatOpenAI", origin: user, epoch: epoch)
  end

  def put_away(item)
    board.accept(item_id: item["id"], action: "stash", operation_id: SecureRandom.uuid, epoch: epoch,
                 sha256: item.dig("file", "sha256"))
  end

  def caller_for(attention: nil, voice: nil, generation: 1)
    Monadic::Workbench::Caller.new(chat_id: chat, epoch: epoch, request_id: request_id, session: session, tab: "tab-1",
                                   generation: generation, attention: attention, voice: voice)
  end

  def held = board.selected_at(tab: "tab-1", generation: 1)

  # What the page sent of the tab in front (nil: a page that sends none).
  def observe(sent, reported: nil, setting: desk::DEFAULTS)
    observation.for_request(chat_id: chat, tab: "tab-1", generation: 1, request_id: request_id, reported: reported,
                            desk: setting, attention: sent, attention_sent: !sent.nil?)
  end

  def screen(sent, **opts) = observe(sent, **opts).data["work_screen"]

  def tab_of(area, item = nil)
    { "area" => area, "item_id" => item && item["id"], "version" => item && item.dig("file", "sha256") }
  end

  describe "the attention sent with a message" do
    it "is exactly one of the three tabs; any other word is refused" do
      notes = open_file("notes.txt")
      board.select(tab: "tab-1", generation: 1, item_id: notes["id"])
      %w[files whiteboard browser].each do |area|
        expect(attention.accept({ "area" => area }, board: board, tab: "tab-1", generation: 1).area).to eq(area)
      end
      ["library", "Files", "", nil, 3, ["files"]].each do |word|
        expect { attention.accept({ "area" => word }, board: board, tab: "tab-1", generation: 1) }
          .to raise_error(attention::Refused)
      end
      expect { attention.accept("files", board: board, tab: "tab-1", generation: 1) }.to raise_error(attention::Refused)
      expect { attention.accept(nil, board: board, tab: "tab-1", generation: 1) }.to raise_error(attention::Refused)
    end

    it "keeps the file opened only when it is the one the connection holds, at its version, area and selection" do
      notes = open_file("notes.txt")
      other = open_file("other.txt", "x\n")
      board.select(tab: "tab-1", generation: 1, item_id: notes["id"])
      sent = { "area" => "files", "item_id" => notes["id"], "version" => notes.dig("file", "sha256"), "serial" => held[:serial] }
      take = ->(data) { attention.accept(data, board: board, tab: "tab-1", generation: 1).item_id }
      expect(take.call(sent)).to eq(notes["id"])
      expect(take.call(sent.except("serial"))).to eq(notes["id"])
      expect(take.call(sent.merge("item_id" => other["id"]))).to be_nil
      expect(take.call(sent.merge("version" => "f" * 64))).to be_nil
      expect(take.call(sent.merge("serial" => held[:serial] + 1))).to be_nil
      expect(take.call(sent.merge("area" => "whiteboard"))).to be_nil
      expect(take.call({ "area" => "files", "item_id" => nil })).to be_nil
    end

    it "is the held selection's tab for a page that sends none, and nothing without a selection" do
      notes = open_file("notes.txt")
      board_item = open_whiteboard
      board.select(tab: "tab-1", generation: 1, item_id: nil)
      expect(screen(nil)).not_to have_key("attention")
      board.select(tab: "tab-1", generation: 1, item_id: board_item["id"])
      expect(screen(nil)).to include("attention" => "whiteboard")
      board.select(tab: "tab-1", generation: 1, item_id: notes["id"])
      expect(screen(nil)).to include("attention" => "files", "selected" => include("id" => notes["id"]))
    end

    it "is not told when the page sends a word that is not a tab's, and nothing else is told in its place" do
      notes = open_file("notes.txt")
      board.select(tab: "tab-1", generation: 1, item_id: notes["id"])
      expect(screen({ "area" => "library" })).not_to have_key("attention")
    end

    it "is told with the file opened in the Files tab as selected, and none when nothing was opened there" do
      notes = open_file("notes.txt")
      board.select(tab: "tab-1", generation: 1, item_id: notes["id"])
      opened = screen(tab_of("files", notes))
      expect(opened["attention"]).to eq("files")
      expect(opened["selected"]["id"]).to eq(notes["id"])
      none = screen(tab_of("files"))
      expect(none["attention"]).to eq("files")
      expect(none["selected"]).to be_nil
    end

    it "lists in view only what the page reported of the tab in front" do
      notes = open_file("notes.txt")
      board_item = open_whiteboard
      reported = { "in_view" => [{ "item_id" => notes["id"], "version" => notes.dig("file", "sha256") },
                                 { "item_id" => board_item["id"], "version" => board_item.dig("file", "sha256") }] }
      expect(screen(tab_of("whiteboard"), reported: reported)["in_view"]).to eq([board_item["id"]])
      expect(screen(tab_of("files"), reported: reported)["in_view"]).to eq([notes["id"]])
      told = screen(tab_of("files"))["items"]
      expect(told.find { |item| item["id"] == board_item["id"] }["tab"]).to eq("whiteboard")
      expect(told.find { |item| item["id"] == notes["id"] }).not_to have_key("tab")
    end

    it "is never told for a tab the desk turns off, and no other tab is told in its place" do
      open_file("notes.txt")
      open_whiteboard
      setting = desk::DEFAULTS.merge(whiteboard: :off)
      told = screen(tab_of("whiteboard"), setting: setting)
      expect(told).not_to have_key("attention")
      expect(told["selected"]).to be_nil
      expect(told["in_view"]).to be_nil
      expect(screen(tab_of("files"), setting: setting)["attention"]).to eq("files")
    end

    it "tells nothing of an empty work screen, whatever tab was in front" do
      notes = open_file("notes.txt")
      board.accept(item_id: notes["id"], action: "remove", operation_id: SecureRandom.uuid, epoch: epoch,
                   sha256: notes.dig("file", "sha256"))
      board.told!(10_000)
      [nil, tab_of("files"), tab_of("whiteboard"), tab_of("browser")].each { |sent| expect(observe(sent)).to be_nil }
    end

    it "is read by the AI's tools from the observation, and named in what the model is told" do
      open_file("notes.txt")
      told = observe(tab_of("browser"))
      expect(told.attention).to eq("browser")
      expect(told.render).to include('"attention" is the tab the user had in front')
    end
  end

  describe "the AI's focus" do
    it "is taken once per success, for the running reply and the connection that asked" do
      board.begin_reply(request_id)
      expect(board.focus!(tab: "tab-1", generation: 1, area: "whiteboard", request_id: request_id)).to be(true)
      first = board.focus_for(tab: "tab-1", generation: 1)
      expect(first["area"]).to eq("whiteboard")
      board.focus!(tab: "tab-1", generation: 1, area: "files", request_id: request_id)
      expect(board.focus_for(tab: "tab-1", generation: 1)["serial"]).to be > first["serial"]
      expect(board.focus_for(tab: "tab-2", generation: 1)).to be_nil
    end

    it "is taken for work that follows the end of its reply, unless another reply runs" do
      expect(board.focus!(tab: "tab-1", generation: 1, area: "browser", request_id: request_id, ended: true)).to be(true)
      board.begin_reply("r_other")
      expect(board.focus!(tab: "tab-1", generation: 1, area: "browser", request_id: request_id, ended: true)).to be(false)
    end

    it "is not taken for a job whose reply ended, another reply, an old connection or another word" do
      expect(board.focus!(tab: "tab-1", generation: 1, area: "files", request_id: request_id)).to be(false)
      board.begin_reply(request_id)
      expect(board.focus!(tab: "tab-1", generation: 1, area: "files", request_id: "r_other")).to be(false)
      expect(board.focus!(tab: "tab-1", generation: 2, area: "files", request_id: request_id)).to be(false)
      expect(board.focus!(tab: "tab-1", generation: 1, area: "library", request_id: request_id)).to be(false)
      expect(board.focus!(tab: "tab-1", generation: 1, area: "files", request_id: nil, voice: true)).to be(true)
    end

    it "names, for a voice turn, the tab the user had in front as they began to speak" do
      board.focus!(tab: "tab-1", generation: 1, area: "whiteboard", request_id: nil, voice: true, since: "files")
      expect(board.focus_for(tab: "tab-1", generation: 1)).to include("voice" => true, "since" => "files")
      board.begin_reply(request_id)
      board.focus!(tab: "tab-1", generation: 1, area: "files", request_id: request_id, since: "browser")
      expect(board.focus_for(tab: "tab-1", generation: 1).keys).to eq(%w[area serial])
      voice = caller_for(attention: "browser", voice: true)
      focus.after_tool(voice, "draw_on_whiteboard", {}, '{"status":"drawn"}')
      expect(board.focus_for(tab: "tab-1", generation: 1)).to include("area" => "whiteboard", "since" => "browser")
    end

    it "goes in a connection's later views, never in its first one, nor to a newer connection" do
      board.begin_reply(request_id)
      board.focus!(tab: "tab-1", generation: 1, area: "browser", request_id: request_id)
      view = ->(initial) { Monadic::Workbench::Channel.view(session, tab: "tab-1", generation: 1, live: ->(_t) { 1 }, initial: initial) }
      expect(view.call(false)["focus"]).to include("area" => "browser")
      expect(view.call(true)).not_to have_key("focus")
      live_tabs["tab-1"] = 2
      expect(board.focus_for(tab: "tab-1", generation: 2)).to be_nil
    end

    it "follows a tool that succeeded on a tab, never one refused, nor a tab the desk turns off" do
      notes = open_file("notes.txt")
      board.begin_reply(request_id)
      caller = caller_for
      expect(focus.after_tool(caller, "draw_on_whiteboard", {}, '{"status":"drawn"}')).to be(true)
      expect(board.focus_for(tab: "tab-1", generation: 1)["area"]).to eq("whiteboard")
      expect(focus.after_tool(caller, "draw_on_whiteboard", {}, "❌ Nothing was drawn: no.")).to be(false)
      expect(focus.after_tool(caller, "put_on_workbench", {}, '{"status":"written_not_shown"}')).to be(false)
      expect(focus.after_tool(caller, "open_in_browser", {}, { success: false, error: "x" })).to be(false)
      expect(focus.after_tool(caller, "show_on_workbench", { item: notes["id"] }, '{"status":"shown_in_work_screen"}')).to be(true)
      expect(board.focus_for(tab: "tab-1", generation: 1)["area"]).to eq("files")
      expect(focus.after_tool(caller, "look_at_workbench", {}, look::Result.new(observation_id: "x", text: "{}"))).to be(false)
      expect(focus.after_tool(caller, "look_at_workbench", { item: notes["id"] }, look::Result.new(observation_id: "x", text: "{}"))).to be(false)
      expect(focus.after_tool(caller, "look_at_workbench", { item: "whiteboard" }, look::Result.new(observation_id: "x", text: "{}"))).to be(false)
      apps(browser: :off, whiteboard: :draw, files: true)
      expect(focus.after_tool(caller, "open_in_browser", {}, { success: true })).to be(false)
      expect(focus.after_tool(nil, "draw_on_whiteboard", {}, '{"status":"drawn"}')).to be(false)
    end
  end

  describe "the end of a reply that ran something" do
    let(:agent) { { actor: :agent, source: "tool", tab: "tab-1", generation: 1, request_id: request_id } }
    let(:held) { -> { board.focus_for(tab: "tab-1", generation: 1) } }

    def made(name, origin)
      File.write(File.join(@data, name), "x\n")
      board.add_file(path: name, origin: origin, epoch: epoch).first
    end

    it "brings the files tab forward last when the reply made files" do
      board.begin_reply(request_id)
      made("chart.txt", agent)
      board.focus!(tab: "tab-1", generation: 1, area: "terminal", request_id: request_id)
      serial = held.call["serial"]
      board.end_reply(request_id)
      expect(held.call["area"]).to eq("files")
      expect(held.call["serial"]).to be > serial
    end

    it "leaves the terminal in front when the reply made none" do
      open_file("notes.txt")
      board.begin_reply(request_id)
      board.focus!(tab: "tab-1", generation: 1, area: "terminal", request_id: request_id)
      before = held.call
      board.end_reply(request_id)
      expect(held.call).to eq(before)
    end

    it "leaves another tab the AI worked on last in front" do
      board.begin_reply(request_id)
      made("chart.txt", agent)
      board.focus!(tab: "tab-1", generation: 1, area: "terminal", request_id: request_id)
      board.focus!(tab: "tab-1", generation: 1, area: "whiteboard", request_id: request_id)
      board.end_reply(request_id)
      expect(held.call["area"]).to eq("whiteboard")
    end

    it "moves nothing for a connection an earlier reply brought the terminal to" do
      live_tabs["tab-2"] = 1
      board.begin_reply(request_id)
      board.focus!(tab: "tab-1", generation: 1, area: "terminal", request_id: request_id)
      board.end_reply(request_id)
      before = held.call
      later = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(later)
      made("chart.txt", agent.merge(tab: "tab-2", request_id: later))
      board.focus!(tab: "tab-2", generation: 1, area: "terminal", request_id: later)
      board.end_reply(later)
      expect(held.call).to eq(before)
      expect(board.focus_for(tab: "tab-2", generation: 1)["area"]).to eq("files")
    end
  end

  describe "a look by tab" do
    it "reads the whiteboard open in its tab when the user has a file in front, and only at its version" do
      notes = open_file("notes.txt")
      open_whiteboard
      board.select(tab: "tab-1", generation: 1, item_id: notes["id"])
      out = JSON.parse(look.run(caller_for, item: "whiteboard").to_s)
      expect(out.dig("item", "kind")).to eq("whiteboard")
      expect(out["scope"]).to eq("whole")
    end

    it "reads the tab the user had in front when it names nothing" do
      notes = open_file("notes.txt")
      open_whiteboard
      board.select(tab: "tab-1", generation: 1, item_id: notes["id"])
      expect(JSON.parse(look.run(caller_for(attention: "whiteboard")).to_s).dig("item", "kind")).to eq("whiteboard")
      expect(JSON.parse(look.run(caller_for(attention: "files"), scope: "whole").to_s).dig("item", "kind")).to eq("text")
    end

    it "is refused for a tab with nothing open, an old connection, and a tab the desk turns off" do
      open_file("notes.txt")
      expect(look.run(caller_for, item: "browser")).to include("(not_on_screen)")
      open_whiteboard
      expect(look.run(caller_for(generation: 2), item: "whiteboard")).to include("(connection_gone)")
      apps(browser: :look, whiteboard: :off, files: true)
      expect(look.run(caller_for, item: "whiteboard")).to include("(not_in_this_app)")
      expect(look.run(caller_for(attention: "whiteboard"))).to include("(not_in_this_app)")
    end

    it "lists the files with nothing opened in the Files tab, choosing none" do
      notes = open_file("notes.txt")
      board.select(tab: "tab-1", generation: 1, item_id: nil)
      listed = JSON.parse(look.run(caller_for(attention: "files")).to_s)
      expect(listed).to include("nothing_opened" => true)
      expect(listed["files"].map { |file| file["id"] }).to eq([notes["id"]])
      expect(held).to be_nil
      expect(Monadic::Workbench::Look::Ledger.find(chat, request_id)).to be_nil
    end

    it "lists the files of the desk's places, none that is put away" do
      put_away(open_file("old.txt"))
      earlier = open_file("earlier.txt")
      board.begin_reply(request_id)
      board.end_reply(request_id)
      now = open_file("now.txt")
      board.select(tab: "tab-1", generation: 1, item_id: nil)
      listed = JSON.parse(look.run(caller_for(attention: "files")).to_s)
      expect(listed["files"].map { |file| [file["id"], file["place"]] })
        .to contain_exactly([earlier["id"], "latest"], [now["id"], "current"])
    end
  end

  describe "the drawers by tab" do
    it "are searched one at a time, and the answer names the drawer" do
      notes = open_file("notes.txt")
      put_away(notes)
      found = JSON.parse(tools.find_on_workbench(name: "notes", workbench: caller_for))
      expect(found).to include("area" => "files", "matches" => 1)
      whiteboard = JSON.parse(tools.find_on_workbench(name: "notes", area: "whiteboard", workbench: caller_for))
      expect(whiteboard).to include("area" => "whiteboard", "matches" => 0)
      expect(tools.find_on_workbench(name: "notes", area: "library", workbench: caller_for)).to start_with("❌")
    end

    it "take only files put away: the whiteboard stays in its tab" do
      board_item = open_whiteboard
      notes = open_file("notes.txt")
      board.begin_reply(request_id)
      expect(tools.put_away_on_workbench(item: board_item["id"], workbench: caller_for)).to include(MonadicSharedTools::WorkbenchTools::FILES_ONLY)
      expect(board.item(board_item["id"])["place"]).to eq("current")
      expect(JSON.parse(tools.put_away_on_workbench(item: notes["id"], workbench: caller_for))["status"]).to eq("put_away")
    end

    it "bring a whiteboard state back as itself, never writing it over the live whiteboard" do
      apps(browser: :look, whiteboard: :look, files: true)
      live = open_whiteboard
      state = board.keep_whiteboard_state!(live["id"], version: live.dig("file", "sha256"), origin: user, epoch: epoch)
      before = File.binread(File.join(@data, live.dig("file", "path")))
      board.begin_reply(request_id)
      tools.show_on_workbench(item: state, workbench: caller_for)
      expect(File.binread(File.join(@data, live.dig("file", "path")))).to eq(before)
      expect(board.item(live["id"]).dig("file", "sha256")).to eq(live.dig("file", "sha256"))
    end
  end

  describe "the tab of a page" do
    it "is kept from its selection message, one of the three words only" do
      open_file("notes.txt")
      Monadic::Workbench::Channel.select({ "item_id" => nil, "area" => "browser" }, session, tab: "tab-1", generation: 1,
                                                                                            live: ->(_t) { 1 })
      expect(board.shown_area(tab: "tab-1", generation: 1)).to eq("browser")
      Monadic::Workbench::Channel.select({ "item_id" => nil, "area" => "library" }, session, tab: "tab-1", generation: 1,
                                                                                            live: ->(_t) { 1 })
      expect(board.shown_area(tab: "tab-1", generation: 1)).to eq("browser")
      expect(board.shown_area(tab: "tab-1", generation: 2)).to be_nil
    end
  end

  describe "in a Live Conversation" do
    let(:ws_session) { { Monadic::Workspace::Chats::SESSION_KEY => chat, _ws_generation: 1, parameters: { "app_name" => "DeskApp" }, messages: [] } }
    let(:host) do
      sess = ws_session
      Class.new do
        include WebSocketHelper

        define_method(:session) { sess }
        def send_or_broadcast(_payload, _id); end
      end.new
    end

    it "fixes the tab in front as the user begins to speak, for the tools of that utterance" do
      board.show_area!(tab: "tab-1", generation: 1, area: "whiteboard")
      state = {}
      turn = Sync { host.send(:sts_start_new_turn, state, "t-1", "tab-1").tap { |t| t[:gate_timer]&.stop } }
      board.show_area!(tab: "tab-1", generation: 1, area: "files")
      expect(turn[:attention]).to eq("whiteboard")

      queued = []
      queue = Object.new.tap { |q| q.define_singleton_method(:enqueue) { |cmd| queued << cmd } }
      state[:tools_enabled] = false
      state[:cmd_queue] = queue
      host.send(:sts_handle_tool_call_detected, state, { "response_id" => "r1", "call_id" => "c1", "name" => "look_at_workbench",
                                                         "arguments" => "{}" }, "tab-1")
      expect(queued.last.last[:attention]).to eq("whiteboard")
    end

    it "reads no tab the desk turns off" do
      apps(browser: :off, whiteboard: :draw, files: true)
      board.show_area!(tab: "tab-1", generation: 1, area: "browser")
      expect(WebSocketHelper.sts_attention(ws_session, tab: "tab-1")).to be_nil
    end

    it "looks at the tab the turn fixed" do
      asked = []
      allow(Monadic::Workbench::Look).to receive(:run) do |caller, **|
        asked << caller
        "❌ Nothing was looked at in the work screen (no_selection): none."
      end
      WebSocketHelper.sts_look_at_workbench({}, ws_session, tab: "tab-1", provider: "openai", attention: "browser")
      expect(asked.last.attention).to eq("browser")
      expect(asked.last.voice).to be(true)
    end
  end
end

# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/workbench/turn_records"
require_relative "../../../lib/monadic/workbench/observation"
require_relative "../../../lib/monadic/utils/websocket"

# An earlier turn's desk is shown by the work screen's tabs: each item of
# its record with its tab (Area), and the tab shown first, the turn's
# attention when its record keeps one, else the first tab that held
# something. Records kept before items had an area or turns an attention
# read the same way.
RSpec.describe "An earlier turn's desk by tabs" do
  around do |example|
    Dir.mktmpdir("workbench-turn-tabs-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:records) { Monadic::Workbench::TurnRecords }
  let(:channel) { Monadic::Workbench::Channel }
  let(:live) { ->(t) { t == "tab-1" ? 1 : nil } }
  let(:request) { Monadic::Workspace::Ids.generate(:request) }
  let(:user) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
  let(:messages) do
    [{ "mid" => "m_user", "role" => "user", "text" => "hi", "request_id" => request },
     { "mid" => "m_reply", "role" => "assistant", "text" => "yes", "reply_to" => request }]
  end

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = live
    Monadic::Workbench::ViewTokens.reset!
    Monadic::Workbench::Approvals.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
  end

  after { Monadic::Workspace::Ledger.clear_unsettled! }

  def view(mid = "m_user")
    channel.turn_view({ chat_id: chat, _ws_generation: 1, messages: messages }, mid: mid, tab: "tab-1", generation: 1,
                                                                                 live: live)
  end

  def item(id, place, fields)
    { "id" => id, "place" => place, "by" => "user", "version" => "v_#{id}" }.merge(fields)
  end

  # Items as a record kept them before they had an area.
  def old_items
    [
      item("i_notes", "current", "kind" => "file", "preview" => "text", "name" => "whiteboard-notes.txt",
                                 "path" => "conversations/c1/whiteboard-notes.txt"),
      item("i_board", "current", "kind" => "file", "render" => "whiteboard", "preview" => "text",
                                 "name" => "sketch.wb.json", "path" => "conversations/c1/whiteboards/sketch.wb.json"),
      item("i_browser", "latest", "kind" => "browser", "name" => "Tides", "url" => "https://example.com/tides")
    ]
  end

  it "reads a record kept before items had an area or the turn an attention: each item in its tab, Files first" do
    records.write(chat, request, "user", { "at" => "2026-01-01T00:00:00Z", "items" => old_items, "put_away" => 1 },
                  store: store)
    shown = view
    expect(shown).to include("status" => "ok", "front" => "files", "put_away" => 1)
    expect(shown).not_to have_key("attention")
    # A name that says whiteboard does not make a text file one.
    expect(shown["items"].to_h { |i| [i["id"], i["area"]] })
      .to eq("i_notes" => "files", "i_board" => "whiteboard", "i_browser" => "browser")
  end

  it "shows first the first tab that held something, in the tabs' order" do
    records.write(chat, request, "agent", { "items" => old_items.drop(1), "put_away" => 0 }, store: store)
    expect(view("m_reply")).to include("front" => "whiteboard")
    records.write(chat, request, "agent", { "items" => old_items.last(1), "put_away" => 0 }, store: store)
    expect(view("m_reply")).to include("front" => "browser")
    records.write(chat, request, "agent", { "items" => [], "put_away" => 0 }, store: store)
    expect(view("m_reply")).to include("front" => "files")
  end

  def open_notes
    File.write(File.join(@data, "notes.txt"), "one")
    board = Monadic::Workbench::Board.for(chat, store: store)
    board.add_file(path: "notes.txt", origin: user, epoch: Monadic::Workspace::Chats.epoch(chat))
    board
  end

  it "shows first the tab the user had in front as they sent, kept with their turn" do
    open_notes
    Monadic::Workbench::Board.begin_reply(chat, request, attention: "browser")
    expect(records.read(chat, request, "user", store: store)).to include("attention" => "browser")
    expect(view).to include("attention" => "browser", "front" => "browser")
    expect(view["items"].map { |i| i["area"] }).to eq(["files"])
  end

  it "keeps no word but a tab's name as the attention, and reads none from a record that has another" do
    Monadic::Workbench::Board.begin_reply(chat, request, attention: "desk")
    expect(records.read(chat, request, "user", store: store)).not_to have_key("attention")

    records.write(chat, request, "user", { "items" => old_items.last(1), "attention" => "../files" }, store: store)
    expect(records.read(chat, request, "user", store: store)).not_to have_key("attention")
    expect(view).to include("front" => "browser")
    expect(view).not_to have_key("attention")
  end

  it "keeps the tab the page sent, checked, whatever the app's desk tells the model, and tells the model nothing of it" do
    open_notes
    handler = Class.new { include WebSocketHelper }.new
    handler.send(:desk_turn_begins, chat, request, nil, attention: { "area" => "whiteboard", "item_id" => nil })
    expect(records.read(chat, request, "user", store: store)).to include("attention" => "whiteboard")
    # The app's desk keeps the whiteboard from the model: it is not told.
    desk = Monadic::Workbench::Desk::DEFAULTS.merge(whiteboard: :off)
    observation = Monadic::Workbench::Observation.for_request(
      chat_id: chat, tab: "tab-1", generation: 1, request_id: request, desk: desk,
      attention: { "area" => "whiteboard" }, attention_sent: true
    )
    expect(observation).not_to be_nil
    expect(observation.attention).to be_nil
    expect(observation.data.dig("work_screen", "attention")).to be_nil

    other = Monadic::Workspace::Ids.generate(:request)
    handler.send(:desk_turn_begins, chat, other, nil, attention: { "area" => "everything" })
    expect(records.read(chat, other, "user", store: store)).not_to have_key("attention")
  end

  describe "how an item goes back to the present work screen" do
    let(:board) { Monadic::Workbench::Board.for(chat) }
    let(:epoch) { Monadic::Workspace::Chats.epoch(chat) }

    def place(name, text = name)
      File.write(File.join(@data, name), text)
      board.add_file(path: name, origin: user, epoch: epoch).first
    end

    def turn_with(name, id = Monadic::Workspace::Ids.generate(:request))
      placed = place(name)
      board.begin_reply(id)
      board.end_reply(id)
      placed
    end

    it "is brought into Now once it was put away, not while it is on the desk" do
      placed = turn_with("old.txt", request)
      back = -> { view["items"].find { |shown| shown["id"] == placed["id"] }["way_back"] }
      expect(board.item(placed["id"])["place"]).to eq("latest")
      expect(back.call).to be_nil

      turn_with("newer.txt")
      expect(board.item(placed["id"])["place"]).to eq("stash")
      expect(back.call).to eq("action" => "bring", "item_id" => placed["id"])

      board.bring(item_id: placed["id"], origin: user, epoch: epoch)
      expect(board.item(placed["id"])["place"]).to eq("current")
      expect(back.call).to be_nil
    end

    it "is not said of an item the board no longer has" do
      records.write(chat, request, "user", { "at" => "2026-01-01T00:00:00Z", "items" => old_items, "put_away" => 0 }, store: store)
      place("other.txt")
      expect(view["items"].map { |shown| shown["way_back"] }).to all(be_nil)
    end
  end

  describe "the pictures of the browser the user's message was sent with" do
    def png = "\x89PNG\r\n\x1A\n".b + [13].pack("N") + "IHDR".b + [4, 3].pack("NN") + "\x08\x02\x00\x00\x00".b

    def picture_id = "p_#{SecureRandom.hex(10)}"

    # A picture kept with the chat's work screen, as a message keeps it.
    def kept(id)
      dir = File.join(store.chat_dir(chat, make: true), Monadic::Workbench::Picture::DIRNAME)
      FileUtils.mkdir_p(dir)
      File.binwrite(File.join(dir, "#{id}.png"), png)
      id
    end

    it "shows each in the Browser tab as a picture of its own, and a file's only on its item" do
      browser = kept(picture_id)
      marked = kept(picture_id)
      file = kept(picture_id)
      messages.first["workbench_pictures"] = [
        { "id" => browser, "item_id" => "i_browser", "version" => "v_i_browser", "kind" => "image", "unmarked" => true },
        { "id" => marked, "item_id" => "i_gone", "version" => "browser:3", "kind" => "browser", "mark" => { "shape" => "rect" } },
        { "id" => file, "item_id" => "i_notes", "version" => "v_i_notes", "kind" => "image", "unmarked" => true }
      ]
      records.write(chat, request, "user", { "items" => old_items, "put_away" => 0, "attention" => "browser" }, store: store)
      shown = view
      sent = shown["items"].select { |i| i["sent"] }
      expect(sent.map { |i| i["id"] }).to eq(["sent_#{browser}", "sent_#{marked}"])
      expect(sent).to all(include("area" => "browser", "kind" => "image", "preview" => "image", "now" => "same", "by" => "user"))
      expect(sent.map { |i| i["way_back"] }).to all(be_nil)
      sent.each { |i| expect(shown["assets"][i["id"]]).to eq("data:image/png;base64,#{Base64.strict_encode64(png)}") }
      expect(shown).to include("front" => "browser")
      # The reply's turn shows them too: they are what it answered.
      records.write(chat, request, "agent", { "items" => old_items, "put_away" => 0 }, store: store)
      expect(view("m_reply")["items"].select { |i| i["sent"] }.map { |i| i["id"] }).to eq(["sent_#{browser}", "sent_#{marked}"])
    end

    it "lists one that can no longer be read as sent, without a picture, on the question's and the reply's turn" do
      browser = kept(picture_id)
      lost = picture_id
      messages.first["workbench_pictures"] = [
        { "id" => browser, "item_id" => "i_live", "version" => "browser:1", "kind" => "browser" },
        { "id" => lost, "item_id" => "i_live", "version" => "browser:2", "kind" => "browser", "mark" => { "shape" => "rect" } }
      ]
      records.write(chat, request, "user", { "items" => [], "put_away" => 0 }, store: store)
      records.write(chat, request, "agent", { "items" => [], "put_away" => 0 }, store: store)
      [view, view("m_reply")].each do |shown|
        expect(shown["items"].map { |i| i["id"] }).to eq(["sent_#{browser}", "sent_#{lost}"])
        expect(shown["items"].last).to include("sent" => true, "area" => "browser", "now" => "gone", "by" => "user")
        expect(shown["items"].last).not_to have_key("preview")
        expect(shown["assets"]).not_to have_key("sent_#{lost}")
        expect(shown).to include("front" => "browser")
      end
    end

    it "shows the reply's turn first in the tab its question had in front, when the AI brought none forward" do
      browser = kept(picture_id)
      messages.first["workbench_pictures"] = [{ "id" => browser, "item_id" => "i_live", "version" => "browser:1", "kind" => "browser" }]
      board = [item("i_board", "current", "kind" => "file", "area" => "whiteboard")]
      records.write(chat, request, "user", { "items" => board, "put_away" => 0, "attention" => "browser" }, store: store)
      records.write(chat, request, "agent", { "items" => board, "put_away" => 0 }, store: store)
      reply = view("m_reply")
      expect(reply).to include("front" => "browser")
      expect(reply).not_to have_key("attention")
      expect(reply["items"]).to include(include("id" => "sent_#{browser}", "area" => "browser"))

      # With no tab kept for the question, the pictures sent bring the Browser tab first.
      records.write(chat, request, "user", { "items" => board, "put_away" => 0 }, store: store)
      expect(view("m_reply")).to include("front" => "browser")
      # The AI's own tab comes first.
      records.write(chat, request, "agent", { "items" => board, "put_away" => 0, "attention" => "whiteboard" }, store: store)
      expect(view("m_reply")).to include("front" => "whiteboard")
    end

    it "shows one in the Browser tab when the turn's record has no browser, and that tab first without an attention" do
      browser = kept(picture_id)
      messages.first["workbench_pictures"] = [{ "id" => browser, "item_id" => "i_live", "version" => "browser:1", "kind" => "browser" }]
      records.write(chat, request, "user", { "items" => [], "put_away" => 0 }, store: store)
      expect(view["items"]).to contain_exactly(include("id" => "sent_#{browser}", "area" => "browser"))
      expect(view).to include("front" => "browser")
    end
  end

  it "keeps on the reply's turn the tab the AI's work brought forward last, and none when it brought none" do
    board = open_notes
    Monadic::Workbench::Board.begin_reply(chat, request, attention: "files")
    expect(board.focus!(tab: "tab-1", generation: 1, area: "whiteboard", request_id: request)).to be(true)
    expect(board.focus!(tab: "tab-1", generation: 1, area: "browser", request_id: request)).to be(true)
    Monadic::Workbench::Board.end_reply(request)
    expect(records.read(chat, request, "agent", store: store)).to include("attention" => "browser")
    expect(view("m_reply")).to include("attention" => "browser", "front" => "browser")

    second = Monadic::Workspace::Ids.generate(:request)
    Monadic::Workbench::Board.begin_reply(chat, second)
    Monadic::Workbench::Board.end_reply(second)
    expect(records.read(chat, second, "agent", store: store)).not_to have_key("attention")

    # A reply that never ended leaves nothing to the next one.
    third = Monadic::Workspace::Ids.generate(:request)
    fourth = Monadic::Workspace::Ids.generate(:request)
    Monadic::Workbench::Board.begin_reply(chat, third)
    board.focus!(tab: "tab-1", generation: 1, area: "whiteboard", request_id: third)
    Monadic::Workbench::Board.begin_reply(chat, fourth)
    Monadic::Workbench::Board.end_reply(fourth)
    expect(records.read(chat, fourth, "agent", store: store)).not_to have_key("attention")
  end
end

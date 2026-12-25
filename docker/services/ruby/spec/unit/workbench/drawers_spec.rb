# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require "json"
require "set"
require "zlib"
require_relative "../../support/board_on_image"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/whiteboard"
require_relative "../../../lib/monadic/workbench/look"
require_relative "../../../lib/monadic/workbench/observation"
require_relative "../../../lib/monadic/workbench/retention"
require_relative "../../../lib/monadic/shared_tools/browser_owner"
require_relative "../../../lib/monadic/work_screen/snapshot"
require_relative "../../../lib/monadic/work_screen"

# The whiteboard's and the browser's drawers: the states a whiteboard was
# left in, restored to the open board; the pages the browser was left on,
# opened again; what each keeps at most, and the files of what left them.
RSpec.describe "The work screen's drawers" do
  include BoardOnImage

  around do |example|
    Dir.mktmpdir("workbench-drawers-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:whiteboard) { Monadic::Workbench::Whiteboard }
  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:origin) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
  let(:epoch) { Monadic::Workspace::Chats.epoch(chat) }
  let(:board) { Monadic::Workbench::Board.for(chat) }
  let(:logged) { [] }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    Monadic::Workbench::Board.sweeper = ->(&work) { work.call }
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |message = nil, &block| logged << (block ? block.call : message).to_s }
  end

  after do
    Monadic::Workbench::Board.sweeper = nil
    Monadic::Workspace::Ledger.clear_unsettled!
  end

  def rect(x) = { "id" => "r#{x}", "type" => "rect", "x" => x, "y" => 1, "w" => 9, "h" => 9 }

  def open_board = whiteboard.create(chat, app_name: "ChatOpenAI", origin: origin, epoch: epoch)

  def live = board.item(board.open_whiteboard_item[:id])

  # The user draws shapes on the open board (a save, as the page sends it).
  def draw(*xs, version: nil)
    item = live
    whiteboard.save(chat, item_id: item["id"], version: item.dig("file", "sha256"), app_name: "ChatOpenAI", origin: origin,
                          epoch: epoch, data: { "version" => version || kept(item)["version"], "shapes" => xs.map { |x| rect(x) } })
  end

  def kept(item) = JSON.parse(File.read(File.join(@data, item.dig("file", "path"))))

  def xs_of(item) = kept(item)["shapes"].map { |shape| shape["x"].to_i }

  def next_turn!
    request = Monadic::Workspace::Ids.generate(:request)
    board.begin_reply(request)
    board.end_reply(request)
    request
  end

  # What is kept of an area for the turns' cards, the newest first.
  def drawer(area)
    data["items"].values.reverse.select do |item|
      item["place"] == "stash" && !item["retired"] && Monadic::Workbench::Area.of(item).to_s == area
    end
  end

  def states
    drawer("whiteboard").map { |item| { "id" => item["id"], "name" => item.dig("file", "name"), "state_version" => item.dig("state", "sha256") } }
  end

  def restore(state, item: live, version: item.dig("file", "sha256"), state_version: state["state_version"])
    whiteboard.restore(chat, item_id: item["id"], version: version, state_id: state["id"], state_version: state_version,
                             app_name: "ChatOpenAI", origin: origin, epoch: epoch)
  end

  # How the item of area goes back from the view of the user's turn request.
  def back_from(request, area)
    session = { chat_id: chat, _ws_generation: 1, messages: [{ "mid" => "m_user", "role" => "user", "request_id" => request }] }
    view = Monadic::Workbench::Channel.turn_view(session, mid: "m_user", tab: "tab-1", generation: 1, live: ->(_t) { 1 })
    shown = view["items"].select { |item| item["area"] == area }
    expect(shown.size).to eq(1)
    shown.first["way_back"]
  end

  def refused(reason)
    raise_error(whiteboard::Refused) { |e| expect(e.message).to eq(reason) }
  end

  def data = board.instance_variable_get(:@data)

  def folder = Monadic::Workspace::Ledger.default.workspace_for_chat(chat)[:relative_dir]

  describe "the whiteboard's states" do
    it "keeps a state for a turn that changed the board, none for one that only looked, whose card names the state it is in" do
      open_board
      draw(1)
      next_turn!
      expect(states.size).to eq(1)
      request = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(request)
      board.looked_at!(live["id"])
      board.end_reply(request)
      expect(states.size).to eq(1)
      record = Monadic::Workbench::TurnRecords.read(chat, request, "agent")
      expect(record["items"]).to include(include("id" => live["id"], "picture" => states.first["id"]))
    end

    it "goes back from each turn to the state that turn left, and not from the turn whose state the board is in" do
      open_board
      left = [1, 2, 3].map do |x|
        draw(x)
        [next_turn!, states.first]
      end
      ways = left.map { |request, _| back_from(request, "whiteboard") }
      expect(ways.first(2)).to eq(left.first(2).map do |_, state|
        { "action" => "restore", "item_id" => state["id"], "version" => state["state_version"] }
      end)
      expect(ways.last).to be_nil
    end

    it "does not go back to a board a turn left with nothing on it" do
      open_board
      draw(1)
      next_turn!
      draw
      blank = next_turn!
      expect(data["items"].values.count { |item| item["blank"] }).to eq(1)
      draw(2)
      next_turn!
      expect(back_from(blank, "whiteboard")).to be_nil
    end

    it "restores the open board to a state, keeping the board as it was as a state first, as a change at a new version" do
      open_board
      draw(1)
      next_turn!
      first = states.first
      draw(1, 2, 3)
      before = live
      restored = restore(first)

      expect(xs_of(restored)).to eq([1])
      expect(restored.dig("file", "sha256")).to eq(first["state_version"])
      expect(restored.dig("file", "sha256")).not_to eq(before.dig("file", "sha256"))
      # The board as it was before the restore is the newest state.
      expect(states.size).to eq(2)
      expect(states.first["state_version"]).to eq(before.dig("file", "sha256"))
      expect(data["events"].last).to include("kind" => "restored", "item_id" => before["id"], "by" => "user")
      expect(Monadic::Workbench::Channel).to have_received(:changed).with(chat).at_least(:once)
      # The restored board is its state's: the turn makes no copy of it again.
      next_turn!
      expect(states.size).to eq(2)
    end

    it "restores a state drawn on a picture with the picture under it, and keeps the board when that picture is gone" do
      chunk = ->(type, body) { [body.bytesize].pack("N") + type.b + body + [Zlib.crc32(type.b + body)].pack("N") }
      bytes = "\x89PNG\r\n\x1A\n".b + chunk.call("IHDR", [40, 30, 8, 2, 0, 0, 0].pack("NNCCCCC")) +
              chunk.call("IDAT", Zlib::Deflate.deflate(("\x00".b + ("\x10".b * 120)) * 30)) + chunk.call("IEND", "".b)
      record = Monadic::Workbench::WhiteboardBackground.record_for(bytes)
      board_on_image(chat, record, bytes: bytes, origin: origin, epoch: epoch)
      draw(1, version: 2)
      next_turn!
      draw(1, 2, version: 2)
      restored = restore(states.first)
      expect(kept(restored)).to include("version" => 2, "background" => record)
      expect(xs_of(restored)).to eq([1])

      draw(1, 2, 3, version: 2)
      asset = File.join(@data, File.dirname(live.dig("file", "path")), "assets", Monadic::Workbench::WhiteboardBackground.name_of(record))
      File.delete(asset)
      before = live
      expect { restore(states.last) }.to refused("background_missing")
      expect(live.dig("file", "sha256")).to eq(before.dig("file", "sha256"))
      expect(xs_of(live)).to eq([1, 2, 3])
    end

    it "refuses another version of the board or of the state, or a state that keeps no copy, and keeps the board" do
      open_board
      draw(1)
      next_turn!
      state = states.first
      draw(1, 2)
      before = live
      expect { restore(state, version: "0" * 64) }.to refused("changed")
      expect { restore(state, state_version: "0" * 64) }.to refused("stale")
      data["items"][state["id"]].delete("state")
      expect { restore(state) }.to refused("not_kept")
      expect(live.dig("file", "sha256")).to eq(before.dig("file", "sha256"))
      expect(states.size).to eq(1)
    end

    it "keeps the board as it is when it cannot be kept as a state first" do
      open_board
      draw(1)
      next_turn!
      state = states.first
      draw(1, 2)
      before = live
      allow(board).to receive(:board_copy_of!).and_return(nil)
      expect { restore(state) }.to refused("not_saved")
      expect(live.dig("file", "sha256")).to eq(before.dig("file", "sha256"))
      expect(xs_of(live)).to eq([1, 2])
      expect(data["events"].map { |e| e["kind"] }).not_to include("restored")
    end

    it "refuses the user's restore while a reply runs" do
      open_board
      draw(1)
      next_turn!
      draw(1, 2)
      board.begin_reply(Monadic::Workspace::Ids.generate(:request))
      expect { restore(states.first) }.to refused(Monadic::Workbench::Board::BUSY)
    end

    it "reads a state's copy only as written (device, inode and bytes, no link), and takes it only as a fresh write" do
      open_board
      draw(1)
      next_turn!
      state = states.first
      path = File.join(@data, board.item(state["id"]).dig("state", "path"))
      original = File.binread(path)
      draw(1, 2)

      File.binwrite(path, original.sub('"x":1.0', '"x":5.0'))
      expect { restore(state) }.to refused("state_changed")
      # The same bytes in another file put in its place (the one before
      # kept aside, so the new file cannot take its inode again).
      aside = "#{path}.aside"
      File.rename(path, aside)
      File.binwrite(path, original)
      expect { restore(state) }.to refused("state_changed")
      File.delete(path)
      File.delete(aside)
      elsewhere = File.join(@data, "elsewhere.wb.json")
      File.binwrite(elsewhere, original)
      File.symlink(elsewhere, path)
      expect { restore(state) }.to refused("state_changed")
      expect(xs_of(live)).to eq([1, 2])

      # A copy that is the file recorded is still taken only as a save
      # takes a board.
      File.delete(path)
      File.binwrite(path, JSON.generate("version" => 1, "width" => 1600, "height" => 1000,
                                        "shapes" => [{ "id" => "x", "type" => "script" }]))
      stat = File.stat(path)
      data["items"][state["id"]]["state"].merge!("sha256" => Digest::SHA256.file(path).hexdigest, "dev" => stat.dev,
                                                  "ino" => stat.ino)
      expect { restore(state, state_version: Digest::SHA256.file(path).hexdigest) }.to refused("a shape of an unknown type")
      expect(xs_of(live)).to eq([1, 2])
    end

    it "does not show again on the restored board what was marked on that version before" do
      open_board
      draw(1)
      item = live
      version = item.dig("file", "sha256")
      origin_key = "file:#{item.dig('file', 'path')}"
      data["marks"] = { origin_key => { version => [{ "kind" => "add", "id" => "m_abcdef", "rev" => 1, "shape" => "rect",
                                                      "color" => "red", "page" => nil, "rect" => [0, 0, 1, 1],
                                                      "request_id" => "r_1" }] } }
      expect(board.snapshot[:items].find { |i| i[:id] == item["id"] }[:marks]).not_to be_nil
      next_turn!
      draw(1, 2)
      restored = restore(states.first)
      expect(restored.dig("file", "sha256")).to eq(version)
      expect(board.snapshot[:items].find { |i| i[:id] == item["id"] }[:marks]).to be_nil
    end

    it "takes copy numbers again from the first past the last, never one an item or a file still has" do
      open_board
      draw(1)
      next_turn!
      expect(states.first["name"]).to eq("whiteboard-1-t1.wb.json")
      data["items"][live["id"]]["copies"] = Monadic::Workbench::Board::BOARD_COPIES
      draw(2)
      next_turn!
      expect(board.item(states.first["id"]).dig("state", "path")).to end_with("/whiteboard-1-t2.wb.json")
      File.binwrite(File.join(@data, File.dirname(live.dig("file", "path")), "whiteboard-1-t3.png"), "the user's own")
      data["items"][live["id"]]["copies"] = Monadic::Workbench::Board::BOARD_COPIES
      draw(3)
      next_turn!
      expect(board.item(states.first["id"]).dig("state", "path")).to end_with("/whiteboard-1-t4.wb.json")
    end
  end

  describe "the drawers' limit" do
    it "lists at most 50 states; what left the drawer goes to the chat's trash once no card names it, and no path is logged" do
      open_board
      requests = Array.new(Monadic::Workbench::Board::DRAWER_LIMIT + 2) do |k|
        draw(k + 1)
        next_turn!
      end
      expect(states.size).to eq(Monadic::Workbench::Board::DRAWER_LIMIT)
      retired = data["items"].values.select { |item| item["retired"] }
      expect(retired.size).to eq(2)
      # Both are on cards: nothing moves.
      expect(board.sweep_retired!).to eq(0)
      paths = retired.map { |item| item.dig("state", "path") }
      expect(paths.map { |path| File.exist?(File.join(@data, path)) }).to eq([true, true])

      # The first turn's messages were deleted: its state goes, the second's stays.
      Monadic::Workbench::TurnRecords.delete(chat, requests.first, "user")
      Monadic::Workbench::TurnRecords.delete(chat, requests.first, "agent")
      logged.clear
      expect(board.sweep_retired!).to eq(1)
      expect(File.exist?(File.join(@data, paths.first))).to be(false)
      expect(Dir.glob(File.join(@data, folder, "trash", "*", "whiteboards", File.basename(paths.first))).size).to eq(1)
      expect(File.exist?(File.join(@data, paths.last))).to be(true)
      expect(board.item(retired.first["id"])).to be_nil
      expect(board.item(retired.last["id"])).not_to be_nil
      expect(logged.join("\n")).to include("drawer: 1 moved to the trash")
      expect(logged.join("\n")).not_to include(File.basename(paths.first), folder)
    end

    # Fills the whiteboard's drawer past its limit: the two oldest leave it.
    def overfill!
      open_board
      requests = Array.new(Monadic::Workbench::Board::DRAWER_LIMIT + 2) do |k|
        draw(k + 1)
        next_turn!
      end
      [requests, data["items"].values.select { |item| item["retired"] }]
    end

    it "offers no way back to a state that left the drawer, from the turn that still shows it" do
      requests, retired = overfill!
      expect(retired.size).to eq(2)
      ways = requests.first(3).map { |request| back_from(request, "whiteboard") }
      expect(ways).to match([nil, nil, include("action" => "restore", "item_id" => states.last["id"])])
      # Nor one that a view names itself.
      named = [retired.first["id"], states.last["id"]].map { |id| board.way_back({ "id" => id }, requests.first, "user") }
      expect(named).to eq([nil, { "action" => "bring", "item_id" => states.last["id"] }])
    end

    it "keeps what a look's line names when what left the drawer is swept" do
      requests, retired = overfill!
      requests.first(2).each { |request| %w[user agent].each { |by| Monadic::Workbench::TurnRecords.delete(chat, request, by) } }
      board.looked_at!(retired.first["id"])
      expect(board.sweep_retired!).to eq(1)
      expect(board.item(retired.first["id"])).not_to be_nil
      expect(File.exist?(File.join(@data, retired.first.dig("state", "path")))).to be(true)
      expect(board.item(retired.last["id"])).to be_nil
    end

    it "brings back by its id nothing that left the drawer, for the AI or the user, and opens its file as an item of its own" do
      _, retired = overfill!
      item = retired.first
      agent = { actor: :agent, request_id: Monadic::Workspace::Ids.generate(:request) }
      left = raise_error(Monadic::Workbench::Board::Refused, Monadic::Workbench::Board::LEFT_DRAWER)
      expect { board.bring(item_id: item["id"], origin: agent, epoch: epoch) }.to left
      expect { board.move(item_id: item["id"], to: "current", origin: agent, epoch: epoch) }.to left
      expect do
        board.accept(item_id: item["id"], action: "bring", operation_id: "op-left-0001", epoch: epoch, sha256: item.dig("file", "sha256"))
      end.to left
      expect(board.item(item["id"])).to include("place" => "stash", "retired" => true)
      expect(drawer("whiteboard").map { |e| e["id"] }).not_to include(item["id"])

      opened, added = board.add_file(path: item.dig("file", "path"), origin: origin, epoch: epoch, wait: 0)
      expect(added).to be(true)
      expect(opened["id"]).not_to eq(item["id"])
      expect(board.item(item["id"])).to include("place" => "stash", "retired" => true)
    end

    it "keeps a file that is no longer the one written in its place" do
      open_board
      draw(1)
      next_turn!
      state = board.item(states.first["id"])
      path = File.join(@data, state.dig("state", "path"))
      File.binwrite(path, "the user's own")
      moved = Monadic::Workbench::DrawerTrash.move(chat, [state["state"]])
      expect(moved).to eq(0)
      expect(File.binread(path)).to eq("the user's own")
    end
  end

  describe "the files' layers" do
    def put_file(name, actor: :user, request_id: nil)
      dir = File.join(@data, folder, "work")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, name), "text #{name}")
      board.add_file(path: File.join(folder, "work", name), origin: { actor: actor, source: :panel, tab: "tab-1", generation: 1,
                                                                     request_id: request_id }.compact,
                     epoch: epoch, wait: 0).first
    end

    it "stay where they are in a turn that only drew on the whiteboard or only looked at it" do
      open_board
      file = put_file("notes.txt")
      next_turn!
      expect(board.item(file["id"])["place"]).to eq("latest")
      draw(1)
      next_turn!
      expect(board.item(file["id"])["place"]).to eq("latest")
      request = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(request)
      board.looked_at!(live["id"])
      board.end_reply(request)
      expect(board.item(file["id"])["place"]).to eq("latest")
      expect(data.dig("layers", "latest", "by")).to eq("user")
    end

    it "move alone when a job places a file after its reply ended" do
      open_board
      file = put_file("notes.txt")
      FileUtils.mkdir_p(File.join(@data, folder, "whiteboards"))
      old = File.join(folder, "whiteboards", "old.wb.json")
      File.write(File.join(@data, old), JSON.generate(whiteboard.clean({ "shapes" => [] })))
      kept_board, = board.add_file(path: old, origin: origin, epoch: epoch, wait: 0)
      request = next_turn!
      expect([board.item(file["id"])["place"], board.item(kept_board["id"])["place"]]).to eq(%w[latest latest])
      put_file("late.txt", actor: :agent, request_id: Monadic::Workspace::Ids.generate(:request))
      expect([board.item(file["id"])["place"], board.item(kept_board["id"])["place"]]).to eq(%w[stash latest])
      expect(request).not_to be_nil
    end
  end

  describe "retention" do
    it "discards the states' copies with the chat, leaving a file that is not the one written" do
      open_board
      draw(1)
      next_turn!
      draw(2)
      next_turn!
      paths = states.map { |state| File.join(@data, board.item(state["id"]).dig("state", "path")) }
      bytes = File.binread(paths.last)
      aside = File.join(@data, "aside.wb.json")
      File.rename(paths.last, aside)
      File.binwrite(paths.last, bytes)
      Monadic::Workbench::Retention.discard(chat, store: store)
      expect(paths.map { |path| File.exist?(path) }).to eq([false, true])
    end
  end

  describe "the browser's pages" do
    let(:owner) { MonadicSharedTools::BrowserOwner }
    let(:shots) { [] }
    let(:pictures) { Monadic::Workbench::PagePictures }

    def png(width = 1280, height = 800)
      "\x89PNG\r\n\x1A\n".b + [13].pack("N") + "IHDR".b + [width, height].pack("NN") + "\x08\x02\x00\x00\x00".b + "\x00" * 4
    end

    before do
      pictures.reset!
      allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
      allow(owner).to receive(:view) { |c| c == chat ? MonadicSharedTools::BrowserOwner::View.new(chat, epoch, 1, "s-1", "w-1") : nil }
      @spawn = pictures.spawn
      pictures.spawn = ->(&work) { work.call }
      allow(Monadic::WorkScreen::Snapshot).to receive(:take) do |_binding, **|
        shot = shots.shift
        raise Monadic::WorkScreen::Snapshot::Failed.new("browser_unavailable", "gone") unless shot

        shot
      end
      allow(MonadicSharedTools::BrowserGuard).to receive(:local_page?).and_return(false)
      board.add_browser(instance: 1, origin: origin, epoch: epoch)
    end

    after { pictures.spawn = @spawn }

    def visit!(url, title)
      pictures.note(chat, { success: true, page_info: { url: url, title: title } })
    end

    def pages
      drawer("browser").map do |item|
        { "id" => item["id"], "title" => item.dig("page", "title"), "url" => item.dig("page", "url"),
          "picture" => item["kind"] == "file", "revisit" => !board.bookmark_href(item["id"]).nil? }
      end
    end

    def told
      Monadic::Workbench::Observation.for_request(chat_id: chat, tab: "tab-1", generation: 1, request_id: "r_1").render
    end

    it "keeps the address to open a page again with it, never in a view, a card or what the AI is told" do
      shots << { png: png, url: "https://user:pw@example.com/a?q=secret#frag", title: "Results\nof\tthe search" }
      visit!("https://user:pw@example.com/a?q=secret#frag", "Results\nof\tthe search")
      request = next_turn!
      page = pages.first
      expect(page).to include("title" => "Results of the search", "url" => "https://example.com/a", "picture" => true,
                              "revisit" => true)
      expect(board.bookmark_href(page["id"])).to eq("https://example.com/a?q=secret#frag")
      shown = [JSON.generate(board.snapshot), told.to_s,
               JSON.generate(Monadic::Workbench::TurnRecords.read(chat, request, "user")),
               JSON.generate(Monadic::Workbench::TurnRecords.read(chat, request, "agent"))]
      shown.each { |text| expect(text).not_to include("secret", "frag", "user:pw") }
      expect(told).to include('"bookmarks":1')
    end

    it "goes back from each turn to the page that turn left, with a picture or without" do
      left = %w[a b c].map do |name|
        shots << { png: png(1280, 800 + name.ord), url: "https://example.com/#{name}", title: name } unless name == "b"
        visit!("https://example.com/#{name}", name)
        [next_turn!, pages.first]
      end
      expect(left.map { |_, page| [page["title"], page["picture"]] }).to eq([["a", true], ["b", false], ["c", true]])
      expect(left.map { |request, _| back_from(request, "browser") })
        .to eq(left.map { |_, page| { "action" => "page", "item_id" => page["id"] } })
    end

    it "goes back to the one page kept for turns that left it looking the same" do
      requests = Array.new(2) do
        shots << { png: png, url: "https://example.com/a", title: "A" }
        visit!("https://example.com/a", "A")
        next_turn!
      end
      expect(pages.size).to eq(1)
      expect(requests.map { |request| back_from(request, "browser") })
        .to all(eq("action" => "page", "item_id" => pages.first["id"]))
    end

    it "offers no way back to a page with no address kept" do
      visit!("https://example.com/a", "A")
      request = next_turn!
      expect(back_from(request, "browser")).to include("action" => "page")
      data["items"][pages.first["id"]].delete("href")
      expect(back_from(request, "browser")).to be_nil
    end

    it "goes back to the page of the turn when its record names no page" do
      requests = %w[a b].map do |name|
        visit!("https://example.com/#{name}", name)
        next_turn!
      end
      page = pages.last
      record = Monadic::Workbench::TurnRecords.read(chat, requests.first, "user")
      bare = record["items"].map { |item| item.except("picture") }
      Monadic::Workbench::TurnRecords.write(chat, requests.first, "user", record.merge("items" => bare))
      expect(back_from(requests.first, "browser")).to eq("action" => "page", "item_id" => page["id"])
    end

    it "opens a page again when no picture of it was kept" do
      visit!("https://example.com/b?x=1", "B")
      next_turn!
      expect(pages.first).to include("picture" => false, "revisit" => true)
      expect(board.bookmark_href(pages.first["id"])).to eq("https://example.com/b?x=1")
      expect(board.bookmark_href(board.open_whiteboard_item&.dig(:id) || "i_none")).to be_nil
    end

    it "does not name a page on an address that is not public to the AI" do
      visit!("http://192.168.1.10/admin?pw=1", "Router admin")
      next_turn!
      expect(pages.size).to eq(1)
      expect(board.find_put_away("")[:items]).to be_empty
      expect(told).to include('"bookmarks":1')
      expect(told).not_to include("Router", "192.168")
    end

    it "keeps a page at another address that shows the same picture as a page of its own, sharing that picture" do
      shots << { png: png, url: "https://example.com/a", title: "A" } << { png: png, url: "https://example.com/b", title: "B" }
      visit!("https://example.com/a", "A")
      request = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(request)
      visit!("https://example.com/b", "B")
      board.end_reply(request)
      expect(pages.map { |page| page["title"] }).to eq(%w[B A])
      paths = pages.map { |page| board.item(page["id"]).dig("file", "path") }
      expect(paths.uniq.size).to eq(1)
      expect(pages.map { |page| board.bookmark_href(page["id"]) }).to eq(%w[https://example.com/b https://example.com/a])
    end

    it "counts the drawers to the AI only for the areas the app's desk lets it see" do
      open_board
      draw(1)
      visit!("https://example.com/d", "D")
      next_turn!
      shown = ->(desk) do
        JSON.parse(Monadic::Workbench::Observation.for_request(chat_id: chat, tab: "tab-1", generation: 1, request_id: "r_2",
                                                               desk: desk).render[/^\{.*\}$/])["work_screen"]
      end
      expect(shown.call(Monadic::Workbench::Desk::DEFAULTS)).to include("whiteboard_states" => 1, "bookmarks" => 1)
      off = shown.call(browser: :look, whiteboard: :off, files: true)
      expect(off).to include("bookmarks" => 1)
      expect(off).not_to have_key("whiteboard_states")
    end
  end
end

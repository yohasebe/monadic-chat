# frozen_string_literal: true

require_relative "../../spec_helper"
require "base64"
require "digest"
require "tmpdir"
require "zlib"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/board"
require_relative "../../../lib/monadic/workbench/whiteboard"
require_relative "../../../lib/monadic/workbench/look"
require_relative "../../../lib/monadic/workbench/observation"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/library/entry_text"
require_relative "../../../lib/monadic/shared_tools/browser_owner"
require_relative "../../../lib/monadic/work_screen/snapshot"
require_relative "../../../lib/monadic/work_screen"

# Each item of the work screen belongs to one area (files, whiteboard,
# browser) by where it came from and what it is for, whatever it has become
# since; the board's views, what the AI is told and what the app's desk lets
# it use all read the same area.
RSpec.describe Monadic::Workbench::Area do
  around do |example|
    Dir.mktmpdir("workbench-area-spec") do |dir|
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
  let(:whiteboard) { Monadic::Workbench::Whiteboard }
  let(:pictures) { Monadic::Workbench::PagePictures }
  let(:desk) { Monadic::Workbench::Desk }
  let(:user) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
  let(:open_instance) { [1] }
  let(:shots) { [] }

  before do
    Monadic::Workbench::Board.reset!
    pictures.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
    allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
    allow(MonadicSharedTools::BrowserOwner).to receive(:view) do |c|
      next nil unless c == chat && open_instance.first

      MonadicSharedTools::BrowserOwner::View.new(chat, epoch, open_instance.first, "s-1", "w-1")
    end
    @spawn = pictures.spawn
    pictures.spawn = ->(&work) { work.call }
    allow(Monadic::WorkScreen::Snapshot).to receive(:take) do |_binding, **|
      shots.shift or raise Monadic::WorkScreen::Snapshot::Failed.new("browser_unavailable", "gone")
    end
  end

  after do
    pictures.spawn = @spawn
    Monadic::Workbench::Board.live = nil
    Monadic::Workspace::Ledger.clear_unsettled!
  end

  # A whole PNG of width × height (one color, salt in its pixels).
  def png(width = 1600, height = 1000, salt: 0)
    chunk = ->(type, body) { [body.bytesize].pack("N") + type.b + body + [Zlib.crc32(type.b + body)].pack("N") }
    rows = ("\x00".b + ([salt % 256] * 3 * width).pack("C*")) * height
    "\x89PNG\r\n\x1A\n".b + chunk.call("IHDR", [width, height, 8, 2, 0, 0, 0].pack("NNCCCCC")) +
      chunk.call("IDAT", Zlib::Deflate.deflate(rows)) + chunk.call("IEND", "".b)
  end

  def turn!
    request = Monadic::Workspace::Ids.generate(:request)
    board.begin_reply(request)
    board.end_reply(request)
    request
  end

  def area(id) = board.snapshot[:items].find { |item| item[:id] == id }&.dig(:area)

  def kept_area(id) = board.item(id)&.dig("area")

  def write(name, content)
    path = File.join(@data, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, content)
    name
  end

  def draw(item)
    whiteboard.save(chat, item_id: item["id"], version: item.dig("file", "sha256"), app_name: "ChatOpenAI",
                          origin: user, epoch: epoch,
                          data: { "version" => 1, "shapes" => [{ "id" => "a", "type" => "rect", "x" => 1, "y" => 1,
                                                                 "w" => 9, "h" => 9 }] })
  end

  def touch_browser!(url = "https://example.com/a", title = "A")
    pictures.note(chat, { success: true, page_info: { url: url, title: title } })
  end

  describe "files" do
    it "holds files, images and Library entries" do
      text, = board.add_file(path: write("notes.txt", "one\n"), origin: user, epoch: epoch)
      image, = board.add_file(path: write("photo.png", png(64, 48)), origin: user, epoch: epoch)
      entry = { id: "conv-1", title: "Tides", text: "x", version: Digest::SHA256.hexdigest("x"), original: nil }
      allow(Monadic::Library::EntryText).to receive(:shown).and_call_original
      library, = board.add_library(entry: entry, origin: user, epoch: epoch)

      [text, image, library].each do |item|
        expect(area(item["id"])).to eq("files")
        expect(kept_area(item["id"])).to eq("files")
      end
    end
  end

  describe "the whiteboard" do
    it "holds the open board, a board kept as it was, a turn's copy, and that copy once painted" do
      open = whiteboard.create(chat, app_name: "ChatOpenAI", origin: user, epoch: epoch)
      expect(area(open["id"])).to eq("whiteboard")

      draw(open)
      turn!
      copy = board.snapshot[:items].find { |item| item[:frozen] && item[:id] != open["id"] }
      expect(area(copy[:id])).to eq("whiteboard")

      painted = whiteboard.take_image(chat, item_id: copy[:id], version: copy[:sha256],
                                            image: Base64.strict_encode64(png), app_name: "ChatOpenAI", epoch: epoch)
      expect(painted.dig("file", "preview")).to eq("image")
      expect(area(copy[:id])).to eq("whiteboard")
      expect(kept_area(copy[:id])).to eq("whiteboard")

      # A board file opened from the shared folder is kept as it was.
      frozen, = board.add_file(path: write("old.wb.json", JSON.generate({ "shapes" => [] })), origin: user, epoch: epoch)
      expect(frozen["frozen"]).to be(true)
      expect(area(frozen["id"])).to eq("whiteboard")

      # Opening the painted copy's picture from the shared folder brings the
      # same item: it stays the whiteboard's.
      again, added = board.add_file(path: painted.dig("file", "path"), origin: user, epoch: epoch)
      expect([again["id"], added]).to eq([copy[:id], false])
      expect(area(copy[:id])).to eq("whiteboard")

      areas = board.areas["whiteboard"]
      expect(areas["open"]).to eq(open["id"])
      expect(areas["items"]).to contain_exactly(copy[:id], frozen["id"])
      expect(board.areas["files"]["items"]).to be_empty
    end

    it "keeps the boards the user closed in this chat as the whiteboard's" do
      first = whiteboard.create(chat, app_name: "ChatOpenAI", origin: user, epoch: epoch)
      board.accept(item_id: first["id"], action: "remove", operation_id: "op-close-0001", epoch: epoch,
                   sha256: first.dig("file", "sha256"))
      # Its file gone, the next board is a new one; the closed one is still
      # kept by its path.
      File.delete(File.join(@data, first.dig("file", "path")))
      second = whiteboard.create(chat, app_name: "ChatOpenAI", origin: user, epoch: epoch)
      board.accept(item_id: second["id"], action: "stash", operation_id: "op-close-0002", epoch: epoch,
                   sha256: second.dig("file", "sha256"))

      expect(board.areas["whiteboard"]).to eq("open" => nil, "items" => [],
                                               "closed" => [first.dig("file", "path"), second.dig("file", "path")])
      removed = board.observe(tab: "tab-1", generation: 1)[:events].select { |e| e["kind"] == "removed" }
      expect(removed.map { |e| e["area"] }).to eq(%w[whiteboard whiteboard])
    end
  end

  describe "the browser" do
    def open_browser = board.add_browser(instance: open_instance.first, origin: user, epoch: epoch)

    it "holds the browser and the page a turn left of it: waiting, pictured, or a link" do
      browser = open_browser
      expect(area(browser["id"])).to eq("browser")

      pictures.spawn = ->(&_work) {}
      touch_browser!
      turn!
      pending = board.snapshot[:items].find { |item| item[:kind] == "page" }
      expect(pending[:status]).to eq("pending")
      expect(area(pending[:id])).to eq("browser")

      pictures.spawn = ->(&work) { work.call }
      shots << { png: png(1280, 800), url: "https://example.com/b", title: "B" }
      touch_browser!("https://example.com/b", "B")
      turn!
      pictured = board.snapshot[:items].find { |item| item[:kind] == "file" && item[:page] }
      expect(pictured[:preview]).to eq("image")
      expect(area(pictured[:id])).to eq("browser")
      expect(kept_area(pictured[:id])).to eq("browser")

      touch_browser!("https://example.com/c", "C")
      turn!
      link = board.snapshot[:items].find { |item| item[:kind] == "page" && item[:status] == "link" }
      expect(area(link[:id])).to eq("browser")

      expect(board.areas["browser"]).to include("open" => browser["id"], "last_page" => false)
      expect(board.areas["browser"]["items"]).to include(pending[:id], pictured[:id], link[:id])
      expect(board.areas["files"]["items"]).to be_empty
    end

    it "keeps a picture another turn repeated, and the picture opened from the shared folder, as the browser's" do
      open_browser
      shots << { png: png(1280, 800), url: "https://example.com/a", title: "A" } <<
        { png: png(1280, 800), url: "https://example.com/a", title: "A" }
      touch_browser!
      request = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(request)
      touch_browser!
      board.end_reply(request)

      pages = board.snapshot[:items].select { |item| item[:page] }
      expect(pages.size).to eq(1)
      picture = pages.first
      record = Monadic::Workbench::TurnRecords.read(chat, request, "agent")
      repeated = record["items"].find { |item| item["kind"] == "browser" }["picture"]
      expect(board.repeated(repeated)).to eq(picture[:id])
      expect(area(picture[:id])).to eq("browser")

      again, added = board.add_file(path: picture[:path], origin: user, epoch: epoch)
      expect([again["id"], added]).to eq([picture[:id], false])
      expect(area(picture[:id])).to eq("browser")
    end

    it "tells a page taken off as the browser's" do
      open_browser
      shots << { png: png(1280, 800), url: "https://example.com/a", title: "A" }
      touch_browser!
      turn!
      picture = board.snapshot[:items].find { |item| item[:page] }
      board.drop_files([picture[:path]])

      removed = board.observe(tab: "tab-1", generation: 1)[:events].find { |e| e["kind"] == "removed" }
      expect(removed).to include("item_id" => picture[:id], "area" => "browser")
    end
  end

  describe "the app's desk" do
    def open_browser = board.add_browser(instance: open_instance.first, origin: user, epoch: epoch)

    it "reads the area, so a page made a picture is the browser's and a painted copy the whiteboard's" do
      open_browser
      shots << { png: png(1280, 800), url: "https://example.com/a", title: "A" }
      touch_browser!
      open = whiteboard.create(chat, app_name: "ChatOpenAI", origin: user, epoch: epoch)
      draw(open)
      turn!
      picture = board.snapshot[:items].find { |item| item[:page] }
      copy = board.snapshot[:items].find { |item| item[:frozen] && item[:id] != open["id"] }
      whiteboard.take_image(chat, item_id: copy[:id], version: copy[:sha256], image: Base64.strict_encode64(png),
                                  app_name: "ChatOpenAI", epoch: epoch)
      text, = board.add_file(path: write("notes.txt", "one\n"), origin: user, epoch: epoch)

      no_browser = desk::DEFAULTS.merge(browser: :off)
      no_whiteboard = desk::DEFAULTS.merge(whiteboard: :off)
      no_files = desk::DEFAULTS.merge(files: false)
      views = board.snapshot[:items].to_h { |item| [item[:id], item] }
      [board.item(picture[:id]), views[picture[:id]]].each do |item|
        expect(desk.area_of(item)).to eq(:browser)
        expect([desk.allows?(no_browser, item), desk.allows?(no_files, item)]).to eq([false, true])
      end
      [board.item(copy[:id]), views[copy[:id]]].each do |item|
        expect(desk.area_of(item)).to eq(:whiteboard)
        expect([desk.allows?(no_whiteboard, item), desk.allows?(no_files, item)]).to eq([false, true])
      end
      [board.item(text["id"]), views[text["id"]]].each do |item|
        expect(desk.area_of(item)).to eq(:files)
        expect([desk.allows?(no_files, item), desk.allows?(no_browser, item)]).to eq([false, true])
      end
    end

    it "gives every area to the default desk" do
      open_browser
      board.add_file(path: write("notes.txt", "one\n"), origin: user, epoch: epoch)
      whiteboard.create(chat, app_name: "ChatOpenAI", origin: user, epoch: epoch)
      items = board.snapshot[:items]
      expect(items.map { |item| item[:area] }).to contain_exactly("browser", "files", "whiteboard")
      expect(items.all? { |item| desk.allows?(desk::DEFAULTS, item) }).to be(true)
    end
  end

  describe ".of" do
    it "reads an area kept with the item before anything else, and ignores one that is not an area" do
      page = { "kind" => "page", "page" => { "status" => "link" } }
      expect(described_class.of(page.merge("area" => "files"))).to eq("files")
      expect(described_class.of(page.merge("area" => "elsewhere"))).to eq("browser")
      expect(described_class.of({ kind: "browser" })).to eq("browser")
    end

    it "does not read a turn or a copy from a file's name" do
      copy_named = { "kind" => "file", "file" => { "path" => "c/whiteboards/whiteboard-1-t3.png" } }
      expect(described_class.of(copy_named)).to eq("files")
      expect(described_class.of(copy_named.merge("origin" => { "source" => "whiteboard" }))).to eq("whiteboard")
      [
        { "kind" => "file", "name" => "notes-t3.txt", "file" => { "path" => "c/notes-t3.txt" } },
        { "kind" => "file", "name" => "sketch-t12.png", "path" => "c/sketch-t12.png" },
        { "kind" => "image", "name" => "board-t1.png", "artifact" => { "path" => "c/board-t1.png" } }
      ].each { |item| expect(described_class.of(item)).to eq("files") }
    end

    it "fills only the items that have no area, and the same again gives the same" do
      items = { "a" => { "kind" => "browser" }, "b" => { "kind" => "file", "area" => "whiteboard" } }
      described_class.fill!(items)
      once = Marshal.load(Marshal.dump(items))
      described_class.fill!(items)
      expect(items).to eq(once)
      expect(items.transform_values { |item| item["area"] }).to eq("a" => "browser", "b" => "whiteboard")
    end
  end
end

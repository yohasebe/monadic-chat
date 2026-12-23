# frozen_string_literal: true

require_relative "../../spec_helper"
require "json"
require "tmpdir"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/board"
require_relative "../../../lib/monadic/workbench/whiteboard"
require_relative "../../../lib/monadic/shared_tools/browser_owner"

# A manifest and turn records kept before items had an area are read with
# each item's area, and nothing else of them changes: the same ids, order,
# places and references, no file moved, and reading them again gives the
# same.
RSpec.describe "Reading a work screen kept before items had an area" do
  around do |example|
    Dir.mktmpdir("workbench-area-migration-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:request) { Monadic::Workspace::Ids.generate(:request) }
  let(:folder) { "conversations/c1" }
  let(:sha) { ->(n) { n.to_s * 64 } }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::PagePictures.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
    # No browser outlives the server: the session a record names is gone.
    allow(MonadicSharedTools::BrowserOwner).to receive(:view).and_return(nil)
  end

  after do
    Monadic::Workbench::Board.live = nil
    Monadic::Workspace::Ledger.clear_unsettled!
  end

  def file(path, preview: "text", sha256: sha.call(1))
    { "path" => path, "name" => File.basename(path), "preview" => preview, "sha256" => sha256, "size" => 1 }
  end

  def item(id, place, fields)
    { "id" => id, "mid" => nil, "place" => place, "by" => "user", "origin" => { "actor" => "user", "source" => "panel" } }
      .merge(fields)
  end

  # Every kind of item a board kept, none with an area.
  def old_items
    wb = "#{folder}/whiteboards"
    [
      item("i_library", "stash", "kind" => "library",
                                 "library" => { "id" => "conv-1", "title" => "Tides", "version" => sha.call(2) }),
      item("i_image", "previous", "kind" => "image",
                                  "artifact" => { "id" => "a_1", "name" => "cat.png", "path" => "#{folder}/cat.png",
                                                  "sha256" => sha.call(3) }),
      # Its file is gone from the shared folder.
      item("i_missing", "latest", "kind" => "file", "file" => file("#{folder}/notes.txt")),
      item("i_board", "current", "kind" => "file", "file" => file("#{wb}/whiteboard-3.wb.json"), "touched" => true),
      item("i_frozen", "stash", "kind" => "file", "file" => file("#{wb}/old.wb.json"), "frozen" => true),
      # A turn's copy of the form before copies were marked.
      item("i_old_copy", "previous", "kind" => "file", "file" => file("#{wb}/whiteboard-3-t1.wb.json"), "frozen" => true,
                                     "origin" => { "actor" => "user", "source" => "whiteboard" }),
      # A copy painted, under a name that says nothing of a whiteboard.
      item("i_painted", "latest", "kind" => "file", "file" => file("#{wb}/sketch.png", preview: "image"),
                                  "frozen" => true, "turn_copy" => sha.call(4),
                                  "board_source" => { "path" => "#{wb}/whiteboard-3-t2.wb.json", "sha256" => sha.call(4) },
                                  "origin" => { "actor" => "user", "source" => "whiteboard" }),
      item("i_pending", "latest", "kind" => "page", "turn_copy" => true,
                                  "page" => { "status" => "pending", "instance" => 7, "url" => "https://example.com/a",
                                              "title" => "A" },
                                  "origin" => { "actor" => "user", "source" => "browser" }),
      item("i_pictured", "previous", "kind" => "file", "file" => file("#{folder}/work/page-1.png", preview: "image"),
                                     "page" => { "url" => "https://example.com/b", "title" => "B" }, "turn_copy" => true,
                                     "repeats" => ["i_gone"], "origin" => { "actor" => "user", "source" => "browser" }),
      item("i_link", "stash", "kind" => "page", "page" => { "status" => "link", "url" => "https://example.com/c" },
                              "origin" => { "actor" => "user", "source" => "browser" }),
      # A record of a browser whose session is gone.
      item("i_browser", "current", "kind" => "browser", "browser" => { "instance" => 7, "url" => "https://example.com/a" })
    ]
  end

  def areas_expected
    { "i_library" => "files", "i_image" => "files", "i_missing" => "files", "i_board" => "whiteboard",
      "i_frozen" => "whiteboard", "i_old_copy" => "whiteboard", "i_painted" => "whiteboard", "i_pending" => "browser",
      "i_pictured" => "browser", "i_link" => "browser", "i_browser" => "browser" }
  end

  def manifest(schema: 3, **extra)
    { "schema" => schema, "chat_id" => chat, "board_id" => "b0", "revision" => 7, "operations" => {}, "removed" => {},
      "items" => old_items.to_h { |i| [i["id"], i] },
      "closed_boards" => ["#{folder}/whiteboards/whiteboard-1.wb.json", "#{folder}/whiteboards/whiteboard-2.wb.json"],
      "last_page" => { "url" => "https://example.com/a", "title" => "A" } }.merge(extra.transform_keys(&:to_s))
  end

  def keep(data)
    dir = store.chat_dir(chat, make: true)
    File.write(File.join(dir, "manifest.json"), JSON.generate(data))
  end

  def shared_files = Dir.glob(File.join(@data, "**", "*")).sort

  # An item kept in the place under Latest is read as put away.
  def placed(item) = item["place"] == "previous" ? item.merge("place" => "stash") : item

  def without_areas(items) = items.transform_values { |i| i.except("area") }

  # What a board shows of its items: ids in order, with place, kind and area.
  def shown(board) = board.snapshot[:items].map { |i| i.slice(:id, :place, :kind, :area, :status) }

  before do
    FileUtils.mkdir_p(File.join(@data, folder, "whiteboards"))
    File.write(File.join(@data, folder, "whiteboards", "whiteboard-3.wb.json"), JSON.generate({ "shapes" => [] }))
  end

  it "gives each item its area when read, changing nothing else, and reads the same again" do
    kept = manifest
    keep(kept)
    files = shared_files

    first = store.load(chat)
    second = store.load(chat)
    expect(second).to eq(first)
    expect(first["items"].transform_values { |i| i["area"] }).to eq(areas_expected)
    expect(first["items"].keys).to eq(kept["items"].keys)
    expect(without_areas(first["items"])).to eq(kept["items"].transform_values { |i| placed(i) })
    expect(first.except("items")).to eq(kept.except("items"))
    expect(shared_files).to eq(files)

    # Saved as read, it reads the same.
    store.save(chat, first)
    expect(store.load(chat)).to eq(first)
  end

  it "keeps every item of a board with a layer under Latest, and only Latest's speaker" do
    keep(manifest(layers: { "latest" => { "by" => "agent", "request_id" => request }, "previous" => { "by" => "user", "request_id" => "q" } }))

    first = store.load(chat)
    expect(first["layers"]).to eq("latest" => { "by" => "agent", "request_id" => request })
    expect(first["items"].keys).to eq(old_items.map { |i| i["id"] })
    expect(first["items"].values.map { |i| i["place"] }).not_to include("previous")
  end

  it "reads a manifest of the form before places with every item put away and given its area" do
    keep(manifest(schema: 2, items: old_items.to_h { |i| [i["id"], i.except("place", "by")] }))

    first = store.load(chat)
    expect(store.load(chat)).to eq(first)
    expect(first["schema"]).to eq(Monadic::Workbench::Store::SCHEMA)
    expect(first["items"].values.map { |i| i["place"] }.uniq).to eq(["stash"])
    expect(first["items"].transform_values { |i| i["area"] }).to eq(areas_expected)
  end

  it "loads the board with the same items, order, places and references as before, and again the same" do
    keep(manifest)
    files = shared_files

    board = Monadic::Workbench::Board.for(chat, store: store)
    once = shown(board)
    expect(once.map { |i| i[:id] }).to eq(old_items.map { |i| i["id"] })
    expect(once.to_h { |i| [i[:id], i[:place]] }).to eq(old_items.to_h { |i| [i["id"], placed(i)["place"]] })
    expect(once.to_h { |i| [i[:id], i[:area]] }).to eq(areas_expected)
    # A page a restart left waiting is a link, as before.
    expect(once.find { |i| i[:id] == "i_pending" }).to include(kind: "page", status: "link")
    expect(once.find { |i| i[:id] == "i_browser" }).to include(status: "closed")
    expect(board.repeated("i_gone")).to eq("i_pictured")
    expect(board.closed_boards).to eq(manifest["closed_boards"])
    expect(board.last_page).to eq(manifest["last_page"])
    expect(board.areas).to eq(
      "files" => { "items" => %w[i_library i_image i_missing] },
      "whiteboard" => { "open" => "i_board", "items" => %w[i_frozen i_old_copy i_painted],
                        "closed" => manifest["closed_boards"] },
      "browser" => { "open" => nil, "items" => %w[i_pending i_pictured i_link i_browser], "last_page" => true }
    )

    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    again = Monadic::Workbench::Board.for(chat, store: store)
    expect(shown(again)).to eq(once)
    expect(again.areas).to eq(board.areas)
    expect(shared_files).to eq(files)
  end

  it "ends a reply a restart stopped as before, and the board read again after that is the same" do
    keep(manifest(reply_request: request))
    kept = old_items.to_h { |i| [i["id"], placed(i)] }

    board = Monadic::Workbench::Board.for(chat, store: store)
    once = shown(board)
    # The turn ended: the open board stayed, the board drawn on in it left a
    # copy in the whiteboard's drawer, the others in Now (the gone browser)
    # moved their layers down, the files (none in Now) stayed, and the
    # turns' copies left on the desk went to their drawers.
    down = { "current" => "latest", "latest" => "stash", "stash" => "stash" }
    expected = kept.to_h do |id, i|
      place = if id == "i_board" then "current"
              elsif i["turn_copy"] then "stash"
              elsif areas_expected[id] == "files" then i["place"]
              else down[i["place"]]
              end
      [id, place]
    end
    copy = once.find { |i| !kept.key?(i[:id]) }
    expect(copy).to include(place: "stash", area: "whiteboard")
    expect(once.reject { |i| i == copy }.to_h { |i| [i[:id], i[:place]] }).to eq(expected)
    expect(once.reject { |i| i == copy }.to_h { |i| [i[:id], i[:area]] }).to eq(areas_expected)
    expect(store.load(chat)).not_to have_key("reply_request")
    record = Monadic::Workbench::TurnRecords.read(chat, request, "agent")
    expect(record["items"].to_h { |i| [i["id"], i["area"]] }).to eq(
      areas_expected.slice(*kept.reject { |_, i| i["place"] == "stash" }.keys)
    )

    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    again = Monadic::Workbench::Board.for(chat, store: store)
    # A board saved keeps no browser (none outlives the server): the record
    # of the gone one is not read again.
    expect(shown(again)).to eq(once.reject { |i| i[:id] == "i_browser" })
    expect(Monadic::Workbench::TurnRecords.read(chat, request, "agent")).to eq(record)
  end

  it "reads a turn record kept before items had an area with each item's area from how it was drawn" do
    views = [
      { "id" => "i_browser", "kind" => "browser", "place" => "current", "picture" => "i_pictured" },
      { "id" => "i_pending", "kind" => "page", "status" => "pending", "turn_copy" => true, "place" => "latest" },
      { "id" => "i_pictured", "kind" => "file", "path" => "#{folder}/work/page-1.png", "preview" => "image",
        "page" => { "url" => "https://example.com/b" }, "turn_copy" => true, "place" => "latest" },
      { "id" => "i_board", "kind" => "file", "path" => "#{folder}/whiteboards/whiteboard-3.wb.json",
        "render" => "whiteboard", "place" => "current", "picture" => "i_painted" },
      { "id" => "i_painted", "kind" => "file", "path" => "#{folder}/whiteboards/sketch.png", "preview" => "image",
        "turn_copy" => true, "place" => "latest" },
      { "id" => "i_missing", "kind" => "file", "path" => "#{folder}/notes.txt", "preview" => "text", "status" => "missing",
        "place" => "previous" },
      { "id" => "i_library", "kind" => "library", "place" => "previous" },
      { "id" => "i_image", "kind" => "image", "path" => "#{folder}/cat.png", "place" => "previous" }
    ]
    path = Monadic::Workbench::TurnRecords.path_of(chat, request, "user", store: store, make: true)
    File.write(path, JSON.generate({ "request_id" => request, "by" => "user", "at" => "t", "items" => views, "put_away" => 2 }))

    first = Monadic::Workbench::TurnRecords.read(chat, request, "user", store: store)
    expect(Monadic::Workbench::TurnRecords.read(chat, request, "user", store: store)).to eq(first)
    expect(first["items"].map { |i| i["id"] }).to eq(views.map { |i| i["id"] })
    expect(first["items"].map { |i| i.except("area") }).to eq(views)
    expect(first["items"].to_h { |i| [i["id"], i["area"]] }).to eq(
      "i_browser" => "browser", "i_pending" => "browser", "i_pictured" => "browser", "i_board" => "whiteboard",
      "i_painted" => "whiteboard", "i_missing" => "files", "i_library" => "files", "i_image" => "files"
    )
    expect(first["put_away"]).to eq(2)
  end
end

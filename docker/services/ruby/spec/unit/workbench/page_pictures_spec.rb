# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/board"
require_relative "../../../lib/monadic/workbench/look"
require_relative "../../../lib/monadic/workbench/observation"
require_relative "../../../lib/monadic/shared_tools/browser_owner"
require_relative "../../../lib/monadic/work_screen/snapshot"
require_relative "../../../lib/monadic/work_screen"

# The chat's open browser stays in Now when a turn ends; the page as that
# turn left it goes down with the turn, as a picture in the chat's folder,
# or as a link when no picture can be taken.
RSpec.describe Monadic::Workbench::PagePictures do
  def png(width = 1280, height = 800)
    "\x89PNG\r\n\x1A\n".b + [13].pack("N") + "IHDR".b + [width, height].pack("NN") + "\x08\x02\x00\x00\x00".b + "\x00" * 4
  end

  around do |example|
    Dir.mktmpdir("workbench-page-pictures-spec") do |dir|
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
  let(:owner) { MonadicSharedTools::BrowserOwner }
  let(:open_instance) { [1] }
  let(:shots) { [] }
  let(:user) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }

  before do
    Monadic::Workbench::Board.reset!
    described_class.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
    allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
    allow(owner).to receive(:view) do |c|
      next nil unless c == chat && open_instance.first

      MonadicSharedTools::BrowserOwner::View.new(chat, epoch, open_instance.first, "s-1", "w-1")
    end
    # The pictures are taken in place, in the order the turns end.
    @spawn = described_class.spawn
    described_class.spawn = ->(&work) { work.call }
    allow(Monadic::WorkScreen::Snapshot).to receive(:take) do |binding, **|
      shot = shots.shift
      raise Monadic::WorkScreen::Snapshot::Failed.new("browser_unavailable", "gone") unless shot

      expect(binding.broken).to be_nil
      shot
    end
  end

  after do
    described_class.spawn = @spawn
    Monadic::Workbench::Board.live = nil
    Monadic::Workspace::Ledger.clear_unsettled!
  end

  def open_browser = board.add_browser(instance: open_instance.first, origin: user, epoch: epoch)

  def items = board.snapshot[:items]

  # A tool acted on the browser in this turn: it is a topic of the turn.
  def touch!(url = "https://example.com/t") = described_class.note(chat, { success: true, page_info: { url: url, title: "T" } })

  def user_turn!(request = Monadic::Workspace::Ids.generate(:request))
    board.begin_reply(request)
    request
  end

  it "keeps the open browser in Now and puts the page the turn left in its drawer, as a picture in the chat's folder" do
    browser = open_browser
    shots << { png: png, url: "https://user:pw@example.com/search?q=secret#top", title: "Results\nof the search" }
    touch!
    user_turn!

    expect(items.find { |item| item[:id] == browser["id"] }).to include(kind: "browser", place: "current", status: "open")
    page = items.find { |item| item[:kind] == "file" }
    expect(page).to include(place: "stash", by: "user", preview: "image", page: { "url" => "https://example.com/search",
                                                                                 "title" => "Results of the search" })
    expect(page[:path]).to match(%r{/pages/page-1\.png\z})
    expect(File.binread(File.join(@data, page[:path]))).to eq(png)
    expect(described_class.taking?(chat)).to be(false)
  end

  it "shows the picture a turn left in that turn's Browser tab, once, whether or not its record names the browser" do
    open_browser
    shots << { png: png, url: "https://example.com/a", title: "A" }
    touch!
    request = user_turn!
    page = items.find { |item| item[:kind] == "file" }
    expect(board.turn_pictures(request, "user")).to eq([page[:id]])
    expect(board.turn_pictures(request, "agent")).to eq([])
    session = { chat_id: chat, _ws_generation: 1, messages: [{ "mid" => "m_user", "role" => "user", "request_id" => request }] }
    view = -> { Monadic::Workbench::Channel.turn_view(session, mid: "m_user", tab: "tab-1", generation: 1, live: ->(_t) { 1 }) }
    shown = view.call["items"].select { |item| item["area"] == "browser" }
    expect(shown.size).to eq(1)
    expect(shown.first).to include("kind" => "browser", "preview" => "image", "now" => "same")
    expect(view.call["assets"][shown.first["id"]]).to be_a(String)
    # The page of the turn opens again, at the address a tool told of it.
    expect(shown.first["way_back"]).to eq("action" => "page", "item_id" => page[:id])
    expect(board.bookmark_href(page[:id])).to eq("https://example.com/t")

    # A record that does not name the browser (it was not on the desk).
    record = Monadic::Workbench::TurnRecords.read(chat, request, "user")
    Monadic::Workbench::TurnRecords.write(chat, request, "user", record.merge("items" => []))
    shown = view.call["items"]
    expect(shown).to contain_exactly(include("id" => page[:id], "kind" => "browser", "area" => "browser",
                                             "preview" => "image", "now" => "same", "name" => page[:name]))
    expect(view.call["assets"][page[:id]]).to be_a(String)
    expect(view.call["front"]).to eq("browser")
    expect(shown.first["way_back"]).to eq("action" => "page", "item_id" => page[:id])
  end

  it "leaves nothing for a turn the open browser was not a topic of, and does not move the layers for it" do
    browser = open_browser
    shots << { png: png, url: "https://example.com/a", title: "A" }
    touch!
    request = user_turn!
    board.end_reply(request)
    user_turn!

    expect(items.map { |item| [item[:kind], item[:place]] }).to eq([%w[browser current], %w[file stash]])
    expect(items.find { |item| item[:id] == browser["id"] }).to include(status: "open")
    expect(Monadic::WorkScreen::Snapshot).to have_received(:take).once
  end

  it "keeps a picture of a turn in which the AI looked at the open browser" do
    browser = open_browser
    shots << { png: png, url: "https://example.com/a", title: "A" }
    board.looked_at!(browser["id"])
    user_turn!

    expect(items.map { |item| item[:kind] }).to eq(%w[browser file])
  end

  it "counts a successful action that tells no page (a screenshot) as use, and a failed one as none" do
    open_browser
    shots << { png: png, url: "https://example.com/a", title: "A" }
    described_class.note(chat, { success: false, error: "x" })
    user_turn!
    expect(items.map { |item| item[:kind] }).to eq(%w[browser])

    described_class.note(chat, { success: true, screenshot: "shot.png" })
    user_turn!
    expect(items.map { |item| item[:kind] }).to eq(%w[browser file])
  end

  it "tells the AI of a page the user moved the browser to, not of one a reply moved it to" do
    open_browser
    begin
      Thread.current[:workbench_opener] = { tab: "tab-1", generation: 1 }
      touch!("https://example.com/user")
    ensure
      Thread.current[:workbench_opener] = nil
    end
    request = user_turn!
    touch!("https://example.com/reply")
    board.end_reply(request)

    opened = board.instance_variable_get(:@data)["events"].select { |e| e["kind"] == "page_opened" }
    expect(opened.size).to eq(1)
  end

  it "keeps no address of an earlier page once the page shows one that cannot be kept" do
    browser = open_browser
    touch!("https://example.com/a")
    described_class.note(chat, { success: true, page_info: { url: "data:text/html,x", title: "Local" } })
    expect(items.find { |item| item[:id] == browser["id"] }).not_to have_key(:url)
  end

  it "keeps no repeat of the last picture when the browser is put away while the turn's picture waits" do
    open_browser
    shots << { png: png, url: "https://example.com/a", title: "A" }
    touch!
    request = user_turn!
    later = []
    described_class.spawn = ->(&work) { later << work }
    touch!
    board.end_reply(request)
    described_class.before_close(chat)
    shots << { png: png, url: "https://example.com/a", title: "A" }
    later.each(&:call)

    expect(items.map { |item| [item[:kind], item.dig(:page, "title")] }).to eq([["file", "A"]])
  end

  it "does not let the AI put an open browser away (the user closes it)" do
    browser = open_browser
    expect { board.move(item_id: browser["id"], to: "stash", origin: { actor: :agent, request_id: "r_1" }, epoch: epoch) }
      .to raise_error(Monadic::Workbench::Board::Refused, /the user closes it/)
  end

  it "names the picture a turn left of the browser in that turn's record, and shows it on the turn's card" do
    browser = open_browser
    shots << { png: png, url: "https://example.com/a", title: "A" }
    touch!
    request = user_turn!
    picture = items.find { |item| item[:kind] == "file" }

    kept = Monadic::Workbench::TurnRecords.read(chat, request, "user")
    expect(kept["items"]).to contain_exactly(include("id" => browser["id"], "picture" => picture[:id]))
    session = { chat_id: chat, _ws_generation: 1, messages: [{ "mid" => "m_u", "role" => "user", "request_id" => request }] }
    view = Monadic::Workbench::Channel.turn_view(session, mid: "m_u", tab: "tab-1", generation: 1, live: ->(_t) { 1 })
    expect(view["items"]).to contain_exactly(include("id" => browser["id"], "now" => "same", "preview" => "image"))
    expect(view["assets"]).to have_key(browser["id"])
  end

  it "shows a turn whose picture repeated the last one that earlier picture on its card" do
    browser = open_browser
    shots << { png: png, url: "https://example.com/a", title: "A" }
    touch!
    request = user_turn!
    picture = items.find { |item| item[:kind] == "file" }
    shots << { png: png, url: "https://example.com/a", title: "A" }
    touch!
    board.end_reply(request)
    expect(items.count { |item| item[:kind] == "file" }).to eq(1)
    expect(items.find { |item| item[:id] == picture[:id] }).to include(place: "stash")

    session = { chat_id: chat, _ws_generation: 1, messages: [{ "mid" => "m_a", "role" => "assistant", "reply_to" => request }] }
    view = Monadic::Workbench::Channel.turn_view(session, mid: "m_a", tab: "tab-1", generation: 1, live: ->(_t) { 1 })
    expect(view["items"]).to include(include("id" => browser["id"], "now" => "same", "preview" => "image"))
    expect(board.repeated(Monadic::Workbench::TurnRecords.read(chat, request, "agent")["items"]
      .find { |i| i["id"] == browser["id"] }["picture"])).to eq(picture[:id])
  end

  describe "a turn's picture on the work screen" do
    def turn_view(mid, messages)
      Monadic::Workbench::Channel.turn_view({ chat_id: chat, _ws_generation: 1, messages: messages }, mid: mid, tab: "tab-1",
                                                                                                    generation: 1, live: ->(_t) { 1 })
    end

    def pictures = items.select { |item| item[:turn_copy] }

    it "is not shown on the desk, is counted to the AI as a bookmark, and shows the browser on its own turn's card only" do
      browser = open_browser
      shots << { png: png, url: "https://example.com/a", title: "A" } << { png: png(1280, 801), url: "https://example.com/b", title: "B" }
      touch!
      first = user_turn!
      touch!
      board.end_reply(first)
      expect(pictures.map { |item| [item[:kind], item.dig(:page, "title"), item[:place]] })
        .to eq([%w[file A stash], %w[file B stash]])
      expect(items.find { |item| item[:id] == browser["id"] }).to include(place: "current").and(satisfy { |item| !item.key?(:turn_copy) })

      told = Monadic::Workbench::Observation.for_request(chat_id: chat, tab: "tab-1", generation: 1, request_id: "r_1").render
      expect(told).to include('"bookmarks":2')
      screen = JSON.parse(told[/^\{.*\}$/])["work_screen"]
      # Only the open browser is on the desk; the pages are not put-away files.
      expect(screen["items"].map { |item| item["kind"] }).to eq(["browser"])
      expect(screen).not_to have_key("put_away")

      # The reply's card: the browser as the reply left it, not the picture
      # the user's turn left (on the desk then).
      view = turn_view("m_a", [{ "mid" => "m_a", "role" => "assistant", "reply_to" => first }])
      expect(view["items"]).to contain_exactly(include("id" => browser["id"], "now" => "same", "preview" => "image"))
      expect(view["assets"].keys).to eq([browser["id"]])
    end

    it "is not shown on the desk while it waits, nor as a link when none could be taken" do
      open_browser
      later = []
      described_class.spawn = ->(&work) { later << work }
      shots << nil
      touch!
      user_turn!
      expect(items.last).to include(kind: "page", status: "pending", turn_copy: true)
      later.each(&:call)
      expect(items.last).to include(kind: "page", status: "link", turn_copy: true)
    end

    it "is shown on the desk once it is opened itself, or brought before the user by its id" do
      open_browser
      shots << { png: png, url: "https://example.com/a", title: "A" } << { png: png(1280, 801), url: "https://example.com/b", title: "B" }
      touch!
      board.end_reply(user_turn!)
      opened = pictures.first
      board.add_file(path: opened[:path], origin: user, epoch: epoch, wait: 0)
      expect(items.find { |item| item[:id] == opened[:id] }).to include(turn_copy: nil, place: "current")

      touch!
      board.end_reply(user_turn!)
      second = pictures.first
      expect(second.dig(:page, "title")).to eq("B")
      board.bring(item_id: second[:id], origin: user, epoch: epoch)
      expect(items.find { |item| item[:id] == second[:id] }).to include(turn_copy: nil, place: "current")
    end
  end

  it "makes the page a link when no picture can be taken, and keeps the browser in Now" do
    open_browser
    touch!
    user_turn!

    expect(items.map { |item| [item[:kind], item[:place]] }).to eq([%w[browser current], %w[page stash]])
    expect(items.last).to include(kind: "page", status: "link", version: "page:link")
  end

  it "keeps the address and title a tool last reported for a page kept without a picture" do
    open_browser
    described_class.note(chat, { success: true, page_info: { url: "https://u:p@example.com/a?token=x#f", title: "Page A" } })
    user_turn!

    expect(items.last).to include(kind: "page", status: "link", name: "Page A", url: "https://example.com/a")
  end

  it "records the browser in a turn as open then, with the page it showed last" do
    browser = open_browser
    described_class.note(chat, { success: true, page_info: { url: "https://example.com/a?x=1", title: "Page A" } })
    request = user_turn!

    expect(items.find { |item| item[:id] == browser["id"] }).to include(name: "Page A", url: "https://example.com/a")
    kept = Monadic::Workbench::TurnRecords.read(chat, request, "user")
    expect(kept["items"]).to contain_exactly(include("id" => browser["id"], "kind" => "browser", "name" => "Page A",
                                                     "url" => "https://example.com/a"))
  end

  it "leaves a picture of each turn in the browser's drawer, each placed by whoever placed the browser" do
    open_browser
    shots << { png: png, url: "https://example.com/a", title: "A" } << { png: png(1280, 801), url: "https://example.com/b", title: "B" }
    touch!
    request = user_turn!
    touch!
    board.end_reply(request)

    pages = items.select { |item| item[:kind] == "file" }
    expect(pages.map { |item| [item.dig(:page, "title"), item[:place], item[:by]] })
      .to eq([["A", "stash", "user"], ["B", "stash", "user"]])
    expect(pages.map { |item| File.basename(item[:path]) }).to eq(%w[page-1.png page-2.png])
    expect(items.count { |item| item[:kind] == "browser" && item[:place] == "current" }).to eq(1)
  end

  it "keeps no second picture of a turn that left the browser showing what the turn before left, at the same address" do
    open_browser
    shots << { png: png, url: "https://example.com/a", title: "A" } << { png: png, url: "https://example.com/a", title: "A" }
    touch!
    request = user_turn!
    touch!
    board.end_reply(request)

    pages = items.select { |item| %w[file page].include?(item[:kind]) }
    expect(pages.map { |item| [item.dig(:page, "title"), item[:place]] }).to eq([%w[A stash]])
    expect(Dir.children(File.join(@data, File.dirname(pages.first[:path])))).to eq(%w[page-1.png])
    expect(described_class.taking?(chat)).to be(false)
  end

  it "keeps a picture again once the page changed, even back to one pictured before" do
    open_browser
    shots << { png: png, url: "https://example.com/a", title: "A" } << { png: png(1280, 801), url: "https://example.com/b", title: "B" }
    shots << { png: png, url: "https://example.com/a", title: "A" }
    touch!
    request = user_turn!
    touch!
    board.end_reply(request)
    touch!
    user_turn!

    expect(items.select { |item| item[:kind] == "file" }.map { |item| item.dig(:page, "title") }).to eq(%w[A B A])
  end

  it "makes the page of a browser the AI opened the AI's, also when the user's turn ends" do
    request = user_turn!
    board.add_browser(instance: open_instance.first, origin: { actor: :agent, request_id: request }, epoch: epoch)
    shots << { png: png, url: "https://example.com/a", title: "A" } << { png: png(1280, 801), url: "https://example.com/b", title: "B" }
    touch!
    board.end_reply(request)
    touch!
    user_turn!

    expect(items.select { |item| item[:kind] == "file" }.map { |item| [item.dig(:page, "title"), item[:by]] })
      .to eq([%w[A agent], %w[B agent]])
  end

  it "makes the page a link at once, taking no picture, where the browser cannot be reached from here" do
    allow(Monadic::WorkScreen).to receive(:available?).and_return(false)
    open_browser
    touch!
    user_turn!

    expect(items.last).to include(kind: "page", status: "link")
    expect(Monadic::WorkScreen::Snapshot).not_to have_received(:take)
  end

  it "moves a closed browser down as any item, with no page" do
    open_browser
    open_instance[0] = nil
    user_turn!

    expect(items.map { |item| [item[:kind], item[:place]] }).to eq([%w[browser latest]])
    expect(Monadic::WorkScreen::Snapshot).not_to have_received(:take)
  end

  it "makes a page a restart left waiting a link to it" do
    open_browser
    described_class.spawn = ->(&_work) {}
    touch!
    user_turn!
    expect(items.last).to include(kind: "page", status: "pending")

    Monadic::Workbench::Board.reset!
    described_class.reset!
    expect(Monadic::Workbench::Board.for(chat).snapshot[:items].map { |item| [item[:kind], item[:status]] })
      .to eq([%w[page link]])
  end

  it "holds the browser's tools until the turn's pictures are taken" do
    open_browser
    taken = []
    described_class.spawn = ->(&work) { Thread.new { sleep 0.2; work.call } }
    allow(Monadic::WorkScreen::Snapshot).to receive(:take) { taken << :picture; { png: png, url: "https://example.com", title: "x" } }
    touch!
    user_turn!

    owner.acting(chat) { taken << :tool }
    expect(taken).to eq(%i[picture tool])
  end

  it "takes the browser off the work screen when a tool closes it, with no picture" do
    open_browser
    touch!
    shots << { png: png, url: "https://example.com/last", title: "Last" }
    described_class.before_close(chat)

    expect(items).to eq([])
    expect(Monadic::WorkScreen::Snapshot).not_to have_received(:take)
  end

  it "takes the item of a browser that closed some other way off the work screen" do
    open_browser
    open_instance[0] = nil
    owner.closed(chat)

    expect(items).to eq([])
  end

  it "keeps the pictures of the turns a browser was a topic of when it closes" do
    open_browser
    shots << { png: png, url: "https://example.com/a", title: "A" }
    touch!
    user_turn!
    described_class.before_close(chat)

    expect(items.map { |item| [item[:kind], item.dig(:page, "title")] }).to eq([["file", "A"]])
  end

  it "leaves the item of the browser open now when an earlier one is told closed" do
    open_browser
    owner.closed(chat)

    expect(items).to contain_exactly(include(kind: "browser", status: "open"))
  end

  it "puts a browser the user opened from the work screen on it as the user's" do
    Thread.current[:workbench_opener] = { tab: "tab-1", generation: 1 }
    view = MonadicSharedTools::BrowserOwner::View.new(chat, epoch, 1, "s-1", "w-1")
    Monadic::WorkScreen.put_on_workbench(chat, view)

    expect(items).to contain_exactly(include(kind: "browser", by: "user"))
    expect(board.selected(tab: "tab-1", generation: 1)).to eq(items.first[:id])
  ensure
    Thread.current[:workbench_opener] = nil
  end

  it "says a page with no picture cannot be looked at, and tells its title and address" do
    open_browser
    shots << nil
    touch!
    user_turn!
    page = items.last
    expect(page).to include(kind: "page", status: "link")

    shown = Monadic::Workbench::Observation.send(:shown_item, page.merge(name: "Results", url: "https://example.com/a"))
    expect(shown).to include("kind" => "page", "name" => "Results", "url" => "https://example.com/a")
    expect(Monadic::Workbench::Look::REASONS).to include("no_picture")
  end

  describe "a page on a local or private address the user opened" do
    it "is neither pictured nor named when the turn ends" do
      open_browser
      allow(MonadicSharedTools::BrowserGuard).to receive(:local_page?).with(chat, any_args).and_return(true)
      shots << { png: png, url: "http://192.168.1.10/admin", title: "Router admin" }
      touch!
      user_turn!

      page = items.find { |item| item[:kind] == "page" }
      expect(page).to include(status: "link")
      expect(page.to_s).not_to include("Router admin", "192.168.1.10")
      expect(Monadic::WorkScreen::Snapshot).not_to have_received(:take)
    end

    it "is not kept when the picture shows one" do
      open_browser
      shots << { png: png, url: "http://192.168.1.10/admin", title: "Router admin" }
      touch!
      user_turn!

      expect(items.find { |item| item[:kind] == "file" }).to be_nil
      expect(items.to_s).not_to include("Router admin")
    end
  end
end

# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require "json"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/whiteboard"
require_relative "../../../lib/monadic/workbench/retention"
require_relative "../../../lib/monadic/work_screen/page_info"

# The chat's whiteboard and browser are its tools: closed, whoever opened
# them, they leave the desk; the board's file and the browser's page are
# kept to open again, as long as the chat's workbench is.
RSpec.describe "The chat's whiteboard and browser, closed and opened again" do
  around do |example|
    Dir.mktmpdir("workbench-closed-tools-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:origin) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
  let(:epoch) { Monadic::Workspace::Chats.epoch(chat) }
  let(:whiteboard) { Monadic::Workbench::Whiteboard }
  let(:board) { Monadic::Workbench::Board.for(chat) }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
  end

  after { Monadic::Workspace::Ledger.clear_unsettled! }

  def create(by: origin) = whiteboard.create(chat, app_name: "ChatOpenAI", origin: by, epoch: epoch)
  def file_of(item) = File.join(@data, item.dig("file", "path"))

  def act(item, action)
    board.accept(item_id: item["id"], action: action, operation_id: "op-#{SecureRandom.hex(6)}", epoch: epoch,
                 sha256: board.item(item["id"]) && (board.item(item["id"]).dig("file", "sha256") || "browser:1"))
  end

  def shapes = [{ "id" => "a1", "type" => "rect", "x" => 5, "y" => 5, "w" => 200, "h" => 100 }]

  def draw(item)
    whiteboard.save(chat, item_id: item["id"], version: board.item(item["id"]).dig("file", "sha256"),
                          data: { "shapes" => shapes }, app_name: "ChatOpenAI", origin: origin, epoch: epoch)
  end

  describe "the whiteboard" do
    it "is closed by the user's × whoever opened it, its file kept, and opened again as it was" do
      %w[remove stash].each do |action|
        item = create
        draw(item)
        status, operation = act(item, action)
        expect([status, operation["state"]]).to eq([:accepted, "removed"])
        expect(board.item(item["id"])).to be_nil
        expect(File.file?(file_of(item))).to be(true)
        expect(board.closed_boards).to eq([item.dig("file", "path")])
        # Not on the desk: what the AI is shown and what a tool may choose.
        expect(board.snapshot[:items]).to eq([])
        expect(board.open_whiteboard_item).to be_nil
        expect(board.editable_whiteboard).to be_nil

        again = create
        expect(again.dig("file", "path")).to eq(item.dig("file", "path"))
        expect(again["place"]).to eq("current")
        expect(again["frozen"]).to be_nil
        expect(board.open_whiteboard_item[:id]).to eq(again["id"])
        expect(JSON.parse(File.read(file_of(again)))["shapes"].size).to eq(1)
        expect(board.closed_boards).to eq([])
        act(again, "remove")
        expect(board.closed_boards).to eq([item.dig("file", "path")])
        board.instance_variable_get(:@data).delete("closed_boards")
        File.unlink(file_of(item))
      end
    end

    it "is closed the same when the AI opened it" do
      request = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(request)
      item = create(by: { actor: :agent, request_id: request })
      board.end_reply(request)
      _, operation = act(item, "stash")
      expect(operation["state"]).to eq("removed")
      expect(board.closed_boards).to eq([item.dig("file", "path")])
    end

    it "opens a new blank one when the kept file is gone" do
      item = create
      act(item, "remove")
      File.unlink(file_of(item))
      expect(create.dig("file", "path")).to end_with("whiteboard-2.wb.json")
    end

    # The board's texts meet no word a chat hides: a chat that hides words
    # has no work screen, so no board is opened again in it, by the user
    # or for the AI.
    it "is not opened again in a chat that hides words" do
      item = create
      act(item, "remove")
      allow(Monadic::Utils::Privacy::Taint).to receive(:allows?).and_call_original
      allow(Monadic::Utils::Privacy::Taint).to receive(:allows?).with(chat, anything).and_return(false)
      Monadic::Workbench::Board.forget(chat)
      expect { create }.to raise_error(StandardError)
      expect(Monadic::Workbench::Board.existing(chat)).to be_nil
    end

    # Decision: the closed board stays a file of the chat's folder, which
    # the AI's file tools can read as any file there; it is not on the desk.
    it "stays a file of the chat's folder while closed" do
      item = create
      act(item, "remove")
      folder = Monadic::Workspace::Ledger.default.workspace_for_chat(chat)[:relative_dir]
      expect(item.dig("file", "path")).to start_with("#{folder}/whiteboards/")
      expect(File.file?(file_of(item))).to be(true)
    end
  end

  describe "the browser" do
    let(:owner) { MonadicSharedTools::BrowserOwner }
    let(:held) { [1] }

    before do
      allow(owner).to receive(:view) do |c|
        c == chat && held.first ? owner::View.new(chat, epoch, held.first, "s-1", "w-1") : nil
      end
    end

    def open_browser(href: "https://example.com/a?q=1#top")
      board.add_browser(instance: 1, origin: origin, epoch: epoch).tap do
        board.note_page(1, url: "https://example.com/a", title: "A page", by: "user", href: href)
      end
    end

    it "keeps the page it showed, in full but for the user information, however it closes" do
      href = Monadic::WorkScreen::PageInfo.href("https://user:secret@example.com/a?q=1#top")
      expect(href).to eq("https://example.com/a?q=1#top")
      expect(Monadic::WorkScreen::PageInfo.href("file:///etc/passwd")).to be_nil

      open_browser(href: href)
      board.close_browser!(1)
      expect(board.last_page).to eq("url" => href, "title" => "A page")

      open_browser(href: "https://example.com/b")
      held[0] = nil
      board.closed_browsers!
      expect(board.last_page).to eq("url" => "https://example.com/b", "title" => "A page")

      held[0] = 1
      item = open_browser(href: "https://example.com/c")
      board.note_href(1, "https://example.com/d")
      _, operation = act(item, "stash")
      expect(operation["state"]).to eq("removed")
      expect(board.last_page["url"]).to eq("https://example.com/d")
    end

    it "keeps the full address on the board's record only: not in what the desk or a turn shows" do
      open_browser
      shown = JSON.generate(board.snapshot)
      expect(shown).not_to include("q=1")
      expect(shown).to include("https://example.com/a")
    end
  end

  it "goes with the chat's workbench: the closed board's file and the kept page" do
    allow(owner = MonadicSharedTools::BrowserOwner).to receive(:view) { |c| c == chat ? owner::View.new(chat, epoch, 1, "s", "w") : nil }
    item = create
    act(item, "remove")
    board.add_browser(instance: 1, origin: origin, epoch: epoch)
    board.note_page(1, url: "https://example.com/a", title: "A", by: "user", href: "https://example.com/a")
    board.close_browser!(1)
    expect(board.last_page).not_to be_nil
    expect(Monadic::Workbench::Retention.discard(chat, store: store)).to be(true)
    expect(File.exist?(file_of(item))).to be(false)
    expect(Monadic::Workbench::Board.existing(chat, store: store)).to be_nil
  end
end

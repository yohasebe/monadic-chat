# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require "json"
require "timeout"
require_relative "../../../lib/monadic/utils/websocket"

# Each chat keeps the page its own browser showed when it closed: leaving a
# chat closes its browser and keeps that page for it, and the Browser button
# of a chat opens that chat's page, never another's.
RSpec.describe "The browser's page, kept by each chat" do
  around do |example|
    Dir.mktmpdir("workbench-browser-chats-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:owner) { MonadicSharedTools::BrowserOwner }
  let(:chat_x) { Monadic::Workspace::Ids.generate(:chat) }
  let(:chat_y) { Monadic::Workspace::Ids.generate(:chat) }
  let(:origin) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    owner.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
    allow(owner).to receive(:observe).and_return({ sessions: [], max: 3 })
    allow(owner).to receive(:start_worker)
    allow(owner).to receive(:close_later)
    # The history keeps both chats.
    allow(Monadic::Workbench::Retention).to receive(:kept?).and_return(true)
  end

  after { owner.reset! }

  # The chat's browser opens on url (as start_on_page leaves it).
  def open_in(chat, url, session_id)
    epoch = owner.epoch(chat)
    owner.begin_start(chat, epoch)
    owner.finish_start(chat, session_id, epoch, window: "w-#{session_id}")
    board = Monadic::Workbench::Board.for(chat)
    board.add_browser(instance: owner.view(chat).instance, origin: origin, epoch: epoch)
    board.note_page(owner.view(chat).instance, url: url, title: url, by: "user", href: url)
  end

  def leave(chat) = Monadic::Workspace::Chats.replacing!({ Monadic::Workspace::Chats::SESSION_KEY => chat })

  it "keeps each chat's own page when the user moves between them, and the Browser button opens that one" do
    open_in(chat_x, "https://example.com/a", "wd-x")
    leave(chat_x)
    open_in(chat_y, "https://example.com/b", "wd-y")
    leave(chat_y)

    x = Monadic::Workbench::Board.existing(chat_x)
    expect(x.last_page).to eq("url" => "https://example.com/a", "title" => "https://example.com/a")
    expect(x.snapshot[:items]).to eq([])
    expect(Monadic::Workbench::Board.existing(chat_y).last_page["url"]).to eq("https://example.com/b")

    host = Class.new do
      include WebSocketHelper
      def sent = (@sent ||= Queue.new)
      def send_to_client(_connection, payload) = sent << payload
      def send_or_broadcast(json, _tab) = sent << JSON.parse(json)
    end.new
    opener = double("page browser host")
    opened = Queue.new
    allow(opener).to receive(:start_on_page) { |url:| opened << url; { success: true } }
    allow(WebSocketHelper).to receive(:page_browser_host).and_return(double(new: opener))
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    allow(Monadic::Workbench::UrlFile).to receive(:put).and_return(nil)
    allow(WebSocketHelper::WORKBENCH_LIVE).to receive(:call).and_return(1)
    Thread.current[:websocket_session_id] = "tab-1"
    host.send(:handle_ws_workbench_browser, nil, { chat_id: chat_x, _ws_generation: 1 })
    Timeout.timeout(5) { host.sent.pop }
    expect(Timeout.timeout(5) { opened.pop }).to eq("https://example.com/a")
  ensure
    Thread.current[:websocket_session_id] = nil
  end

  it "leaves no browser item over a restart, and keeps the page the browser showed when it closed" do
    open_in(chat_x, "https://example.com/a", "wd-x")
    Monadic::Workbench::Board.for(chat_x).close_browser!(owner.view(chat_x).instance)
    Monadic::Workbench::Board.for(chat_x).add_browser(instance: 99, origin: origin, epoch: owner.epoch(chat_x))
    Monadic::Workbench::Board.forget(chat_x)
    reloaded = Monadic::Workbench::Board.existing(chat_x)
    expect(reloaded.snapshot[:items].map { |i| i[:kind] }).not_to include("browser")
    expect(reloaded.last_page["url"]).to eq("https://example.com/a")
  end

  # A live conversation opens no reply on the work screen.
  it "puts a browser the assistant opened in a voice turn in Now, and leaves the files where they are" do
    File.write(File.join(@data, "notes.md"), "notes")
    epoch = owner.epoch(chat_x)
    board = Monadic::Workbench::Board.for(chat_x)
    spoken = { actor: :agent, source: :tool, tab: "tab-1", generation: 1 }
    file, = board.add_file(path: "notes.md", origin: spoken.merge(request_id: Monadic::Workspace::Ids.generate(:request)), epoch: epoch)
    place = board.item(file["id"])["place"]
    browser = board.add_browser(instance: 7, origin: spoken.merge(request_id: Monadic::Workspace::Ids.generate(:request)), epoch: epoch)
    expect(browser["place"]).to eq("current")
    expect(board.item(file["id"])["place"]).to eq(place)
  end
end

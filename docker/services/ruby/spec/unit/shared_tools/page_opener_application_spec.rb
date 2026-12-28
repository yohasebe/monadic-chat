# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/shared_tools/browser_tools"
require_relative "../../../lib/monadic/work_screen/page_text"

# A web application of the chat's project run in the chat's browser, in
# front of the page it shows.
RSpec.describe "An application of the chat run in its browser" do
  let(:owner) { MonadicSharedTools::BrowserOwner }
  let(:board_class) { Monadic::Workbench::Board }
  let(:root) { File.realpath(Dir.mktmpdir) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { chat_id: chat } }
  let(:board) { board_class.for(chat) }
  let(:runs) { [] }
  let(:answers) { {} }
  let(:opened) { [] }
  let(:host) do
    Class.new do
      include MonadicSharedTools::PageOpener

      def check_selenium_or_error = nil
    end.new
  end
  let(:app_class) do
    Struct.new(:window, :name, :path, :html, :loads, :fails) do
      attr_writer :in_front

      def alive? = !@closed
      def on_end(&block) = @on_end = block

      def close
        @closed = true
        @on_end&.call
      end
      def stop = @closed = true

      def shows?(text) = html == text

      def show(text)
        close if fails == :ended
        raise Monadic::WorkScreen::AppPage::Failed, "not loaded" if fails

        self.html = text
        self.loads += 1
      end
    end
  end

  before do
    board_class.reset!
    owner.reset!
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(FileUtils.mkdir_p(File.join(root, "data")).first)
    allow(Monadic::Utils::Environment).to receive(:shared_volume).and_return(File.join(root, "data"))
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(FileUtils.mkdir_p(File.join(root, "state")).first)
    store = Monadic::Workbench::Store.new(File.join(root, "state", "workbench"))
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Workspace::Ledger).to receive(:default)
      .and_return(Monadic::Workspace::Ledger.new(File.join(root, "state", "ledger.db")))
    allow(owner).to receive(:current_work).and_return([chat, Monadic::Workspace::Chats.epoch(chat)])
    allow(owner).to receive(:observe).and_return({ sessions: [], max: 3 })
    allow(owner).to receive(:start_worker)
    allow(MonadicSharedTools::BrowserGuard).to receive(:required?).and_return(false)
    owner.runner = lambda do |args, _|
      action = args[args.index("--action") + 1]
      runs << action
      JSON.generate(answers[action] || { success: true, session_id: "session", window: "page-window" })
    end
    allow(Monadic::WorkScreen::AppPage).to receive(:open) do |_, html, name:, path:|
      raise Monadic::WorkScreen::AppPage::Failed, "not loaded" if html == "never"

      opened << app_class.new("window-#{opened.size}", name, path, html, 1)
      opened.last
    end
  end

  after do
    owner.reset!
    board_class.reset!
    FileUtils.remove_entry(root)
  end

  def file(project, html, name: "index.html")
    folder = Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: "AutoForge")[:relative_dir]
    path = File.join(folder, "auto_forge", project, name)
    full = File.join(root, "data", path)
    FileUtils.mkdir_p(File.dirname(full))
    File.binwrite(full, html)
    path
  end

  def page(path) = Monadic::WorkScreen::ProjectPage.read(path, session)
  def run(path, **options) = host.open_application(page(path), **options)
  def item = board.snapshot[:items].find { |entry| entry[:kind] == "browser" }

  describe Monadic::WorkScreen::ProjectPage do
    def refused(path)
      described_class.read(path, session)
      nil
    rescue described_class::Refused => e
      e.reason
    end

    it "is a project's page of the session's chat, by the project's name without its time" do
      path = file("Timer_20260102_030405", "<p>timer</p>")
      expect(page(path).to_h).to eq(name: "Timer", path: path, html: "<p>timer</p>")
    end

    it "is no other file, no other chat's and none reached another way" do
      path = file("Timer_20260102_030405", "x")
      folder = path.split("/")[0..1].join("/")
      other = Monadic::Workspace::Folders.ensure_for_chat!(Monadic::Workspace::Ids.generate(:chat), app_name: "AutoForge")
      theirs = File.join(other[:relative_dir], "auto_forge", "Timer", "index.html")
      [file("Timer_20260102_030405", "x", name: "app.html"), File.join(folder, "index.html"), theirs,
       path.sub("auto_forge", "work/../auto_forge"), File.join(folder, "auto_forge", "..", "index.html"), nil, 1].each do |wrong|
        expect(refused(wrong)).to eq("not_app"), wrong.to_s
      end
    end

    it "is not read through a link, once it is gone, or when it is too large" do
      path = file("Timer", "x")
      full = File.join(root, "data", path)
      File.binwrite(full, "x" * (Monadic::WorkScreen::AppPage::HTML_LIMIT + 1))
      expect(refused(path)).to eq("too_large")
      File.delete(full)
      expect(refused(path)).to eq("gone")
      File.write(File.join(root, "outside.html"), "secret")
      File.symlink(File.join(root, "outside.html"), full)
      expect(refused(path)).to eq("gone")
    end
  end

  it "starts the browser on a blank page when none is open, and is what the work screen shows and tells" do
    path = file("Timer_20260102_030405", "<p>timer</p>")
    expect(run(path)).to include(success: true)
    expect(runs).to include("start")
    expect(runs).not_to include("navigate")
    expect(owner.view(chat).window).to eq("window-0")
    expect(item).to include(name: "Timer", app: path)
    expect(item).not_to have_key(:url)
  end

  it "runs in the browser that is open; the same one is brought back as it was, and loaded again when asked or changed" do
    host.start_on_page(url: "https://example.com/")
    path = file("Timer", "one")
    run(path)
    expect(runs.count("start")).to eq(1)

    owner.bring_app(chat, false)
    run(path)
    expect([owner.view(chat).window, opened.first.loads]).to eq(["window-0", 1])
    run(path, reload: true)
    expect(opened.first.loads).to eq(2)
    file("Timer", "two")
    run(path)
    expect([opened.size, opened.first.loads, opened.first.html]).to eq([1, 3, "two"])

    run(file("Clock", "clock"))
    expect([opened.first.alive?, owner.view(chat).app.name]).to eq([false, "Clock"])
  end

  it "that does not load leaves the page that was shown, and no browser started for it" do
    expect(run(file("Broken", "never"))).to include(success: false, error_code: "application_failed")
    expect(owner.view(chat)).to be_nil

    host.start_on_page(url: "https://example.com/")
    path = file("Timer", "one")
    run(path)
    opened.first.fails = :ended
    expect(run(path, reload: true)).to include(success: false, error_code: "application_failed")
    expect([owner.view(chat).window, owner.app_of(chat)]).to eq(["page-window", nil])
  end

  it "that does not load again stays, with what it stored, while it runs" do
    path = file("Timer", "one")
    run(path)
    opened.first.fails = true
    expect(run(path, reload: true)).to include(success: false, error_code: "application_not_reloaded")
    expect([owner.view(chat).app, opened.first.alive?]).to eq([opened.first, true])
  end

  it "runs in the one browser of the chat when two ask for one at once" do
    paths = [file("Timer", "one"), file("Clock", "two")]
    paths.map { |path| Thread.new { run(path) } }.each(&:join)
    expect(runs.count("start")).to eq(1)
    expect(opened.count(&:alive?)).to eq(1)
  end

  it "is not started again when it waits for room on the work screen" do
    allow_any_instance_of(board_class).to receive(:add_browser).and_raise(board_class::Refused, "full")
    path = file("Timer", "one")
    2.times { run(path) }
    expect([runs.count("start"), opened.size, opened.first.alive?]).to eq([1, 1, true])
  end

  it "is not shown when a reply began while it loaded" do
    host.start_on_page(url: "https://example.com/")
    replying = false
    allow(MonadicSharedTools::BrowserOperator).to receive(:replying?) { replying }
    allow(Monadic::WorkScreen::AppPage).to receive(:open) do
      replying = true
      app_class.new("late", "Timer", "p", "one", 1).tap { |app| opened << app }
    end
    expect(run(file("Timer", "one"))).to include(success: false, error_code: "replying")
    expect([owner.view(chat).window, opened.last.alive?]).to eq(["page-window", false])
  end

  it "loaded again behind the page stays there when a reply began meanwhile" do
    path = file("Timer", "one")
    run(path)
    owner.bring_app(chat, false)
    replying = false
    allow(MonadicSharedTools::BrowserOperator).to receive(:replying?) { replying }
    allow(opened.first).to receive(:show) { replying = true }
    file("Timer", "two")
    expect(run(path)).to include(success: false, error_code: "replying")
    expect([owner.view(chat).app, opened.first.alive?]).to eq([nil, true])
  end

  it "is neither the page before nor the one after while it is loaded again, whatever comes of it" do
    path = file("Timer", "one")
    run(path)
    [false, true].each do |fails|
      numbers = [owner.view(chat).shown]
      allow(opened.first).to receive(:show) do
        numbers << owner.view(chat).shown
        raise Monadic::WorkScreen::AppPage::Failed, "not loaded" if fails
      end
      run(path, reload: true)
      expect((numbers << owner.view(chat).shown).uniq.size).to eq(3)
    end
  end

  it "loaded again is another page than the one frozen or looked at before" do
    path = file("Timer", "one")
    run(path)
    before = owner.view(chat)
    binding = Monadic::Workbench::PagePictures::Binding.new(chat, before.epoch, before.instance, before.session,
                                                             before.window, before.shown, before.app)
    expect(binding.broken).to be_nil
    run(path, reload: true)
    expect(owner.view(chat).window).to eq(before.window)
    expect(binding.broken).to eq(:window)
  end

  it "keeps its own name in the turn's picture when another application looks the same" do
    paths = [file("Timer", "one"), file("Clock", "one")]
    allow(Monadic::Workbench::PagePictures).to receive(:binding_for).and_return(double)
    allow(Monadic::Workbench::PagePictures).to receive(:take_later)
    folder = Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: "AutoForge")[:relative_dir]
    picture = File.join(folder, "page.png")
    File.binwrite(File.join(root, "data", picture), "png")
    pages = paths.each_with_index.map do |path, n|
      run(path)
      board.begin_reply("r#{n}")
      waiting = board.instance_variable_get(:@data)["items"].values.find { |entry| entry["kind"] == "page" }
      board.page_repeats!(waiting["id"], "same") ||
        board.page_pictured(waiting["id"], path: picture, url: nil, title: waiting.dig("page", "title"), digest: "same")
      board.end_reply("r#{n}") if board.respond_to?(:end_reply)
      board.instance_variable_get(:@data)["items"][waiting["id"]]&.fetch("page")
    end
    expect(pages.map { |entry| entry&.slice("title", "app") })
      .to eq([{ "title" => "Timer", "app" => paths[0] }, { "title" => "Clock", "app" => paths[1] }])
  end

  it "goes behind the page when an address is opened" do
    host.start_on_page(url: "https://example.com/")
    run(file("Timer", "one"))
    expect(host.go_to_page(url: "https://example.com/next")).to include(success: true)
    expect(owner.view(chat).window).to eq("page-window")
    expect(owner.app_of(chat)).to be(opened.first)
  end

  it "is not acted on by the AI's tools, nor is the page behind it, whose text is not taken either" do
    run(file("Timer", "one"))
    caller = double(chat_id: chat, epoch: Monadic::Workspace::Chats.epoch(chat), tab: "t1", generation: 1)
    expect(Monadic::WorkScreen::PageControls).not_to receive(:with_page)
    expect(MonadicSharedTools::BrowserTools.on_page(caller) { raise "acted" }).to include(error_code: "application_shown")

    allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
    expect(Monadic::WorkScreen::PageText.read(chat)).to eq(error: "unavailable")
  end

  it "is no local page, whatever the page behind it is" do
    host.start_on_page(url: "https://example.com/")
    run(file("Timer", "one"))
    guard = MonadicSharedTools::BrowserGuard
    allow(guard).to receive(:watcher).with(chat).and_return(double(local_page?: true))
    expect(guard.local_page?(chat, window: "window-0")).to be(false)
    expect(guard.local_page?(chat, window: "page-window")).to be(true)
    expect(guard.local_page?(chat)).to be(true)
  end

  it "has an address that is told to nobody" do
    address = "https://0123.app.invalid/"
    info = Monadic::WorkScreen::PageInfo
    expect([info.address(address), info.href(address), info.origin(address)]).to eq(["", nil, ""])
    expect(info.href("https://app.invalid.example.com/")).to eq("https://app.invalid.example.com/")
  end

  it "leaves the turn a picture named after it, with no address of the page behind" do
    host.start_on_page(url: "https://example.com/")
    board.note_page(owner.view(chat).instance, url: "https://example.com/", title: "Example", href: "https://example.com/")
    run(file("Timer", "one"))
    allow(Monadic::Workbench::PagePictures).to receive(:take_later)
    board.begin_reply("r1")
    kept = board.instance_variable_get(:@data)["items"].values.find { |entry| entry["kind"] == "page" }
    expect(kept["page"]).to include("title" => "Timer")
    expect([kept["page"]["url"], kept["href"]]).to eq([nil, nil])
  end

  describe "asked for by the page" do
    let(:socket) do
      Class.new do
        include WebSocketHelper
        def sent = @sent ||= Queue.new
        def send_to_client(_connection, payload) = sent << payload
      end.new
    end

    before do
      allow(socket).to receive(:workbench_connection).and_return(tab: "t1", generation: 1)
      allow(WebSocketHelper).to receive(:send_to_connection) do |tab, generation, json, chat_id:|
        socket.sent << JSON.parse(json) if [tab, generation, chat_id] == ["t1", 1, chat]
      end
      stub_const("WebSocketHelper::WORKBENCH_LIVE", ->(_) { 1 })
      allow(WebSocketHelper).to receive(:page_browser_host).and_return(double(new: host))
      allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
      allow(Monadic::Workbench::Channel).to receive(:changed)
    end

    def shown = owner.view(chat)&.shown

    def ask(**message)
      socket.send(:handle_ws_workbench_app, nil, message.transform_keys(&:to_s), session)
      Timeout.timeout(5) { socket.sent.pop }
    end

    it "opens it, shows the page and the application by turns, and closes it" do
      path = file("Timer", "one")
      expect(ask(action: "open", path: path)).to include("success" => true, "item_id" => item[:id])
      expect(ask(action: "page", shown: shown, request: 7)).to include("success" => true, "request" => 7)
      expect(owner.view(chat).app).to be_nil
      expect(ask(action: "front", shown: shown)).to include("success" => true)
      expect(owner.view(chat).app).to be(opened.first)
      expect(ask(action: "close", shown: shown)).to include("success" => true)
      expect(opened.first.alive?).to be(false)
      expect(ask(action: "front", shown: shown)).to include("success" => false)
    end

    it "does nothing to another than the one the page shows" do
      path = file("Timer", "one")
      ask(action: "open", path: path)
      before = shown
      ask(action: "open", path: file("Clock", "two"))
      %w[close page front].each { |action| expect(ask(action: action, shown: before)).to include("error" => "changed") }
      expect(ask(action: "reload", path: path, shown: before)).to include("error" => "changed")
      expect([owner.view(chat).app.name, opened.size]).to eq(["Clock", 2])
      expect(ask(action: "close")).to include("error" => "not_allowed")

      # Nor does a late one start a browser again.
      current = shown
      ask(action: "close", shown: current)
      owner.release(chat, owner.epoch(chat))
      expect(ask(action: "reload", path: path, shown: current)).to include("error" => "changed")
      expect(runs.count("start")).to eq(1)
    end

    it "runs the newest one asked for, however late the file of an earlier one is read" do
      early, late = file("Timer", "one"), file("Clock", "two")
      held = Thread::Queue.new
      allow(Monadic::WorkScreen::ProjectPage).to receive(:read).and_wrap_original do |read, path, *rest|
        held.pop if path == early
        read.call(path, *rest)
      end
      socket.send(:handle_ws_workbench_app, nil, { "action" => "open", "path" => early, "request" => 1 }, session)
      expect(ask(action: "open", path: late, request: 2)).to include("success" => true, "request" => 2)
      held << true
      expect(Timeout.timeout(5) { socket.sent.pop }).to include("request" => 1, "error" => "changed")
      expect([owner.view(chat).app.name, opened.map(&:name)]).to eq(["Clock", ["Clock"]])
    end

    it "does not run it for a connection of the tab that was replaced" do
      path = file("Timer", "one")
      live = [1, 2]
      stub_const("WebSocketHelper::WORKBENCH_LIVE", ->(_) { live.size > 1 ? live.shift : live.first })
      expect(ask(action: "open", path: path)).to include("error" => "changed")
      expect(opened).to be_empty
    end

    it "loads again only the one shown, and opens none in place of one that is gone" do
      timer, clock = file("Timer", "one"), file("Clock", "two")
      ask(action: "open", path: timer)
      expect(ask(action: "reload", path: clock, shown: shown)).to include("error" => "changed")
      expect([owner.view(chat).app.name, opened.size]).to eq(["Timer", 1])

      asked = owner.method(:app_refusal)
      allow(owner).to receive(:app_refusal) { |*args| asked.call(*args).tap { opened.first.close } }
      expect(ask(action: "reload", path: timer, shown: shown)).to include("error" => "changed")
      expect(opened.size).to eq(1)
    end

    it "makes the browser a topic of the turn when only the page and the application were switched" do
      ask(action: "open", path: file("Timer", "one"))
      board.instance_variable_get(:@data)["items"].each_value { |entry| entry.delete("touched") }
      ask(action: "page", shown: shown)
      expect(board.instance_variable_get(:@data)["items"].values.last["touched"]).to be(true)
    end

    it "says why it is not run" do
      path = file("Timer", "one")
      expect(ask(action: "open", path: "index.html")).to include("success" => false, "error" => "not_app")
      expect(ask(action: "open", path: file("Broken", "never"))).to include("error" => "app_failed")
      expect(ask(action: "press")).to include("error" => "not_allowed")
      allow(MonadicSharedTools::BrowserOperator).to receive(:replying?).with(chat).and_return(true)
      expect(ask(action: "open", path: path)).to include("error" => "replying")
      expect(opened).to be_empty
    end
  end
end

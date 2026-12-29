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
      attr_accessor :newer

      def used! = @used = true
      def used? = !!@used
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
        @used = @newer = false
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

  describe "after a reply or a deletion" do
    let(:versions) { Monadic::WorkScreen::AppVersions }
    let(:generation) { [1] }
    let(:host_available) { [true] }
    let(:live) { { chat_id: chat } }

    before do
      spawn = versions.spawn
      @restore = -> { versions.spawn = spawn }
      versions.spawn = ->(&work) { Thread.new(&work).join(10) }
      allow(WebSocketHelper).to receive(:live_generation) { |tab| generation.first if tab == "t1" }
      allow(WebSocketHelper).to receive(:while_live) do |tab, number, id|
        [tab, number, id] == ["t1", generation.first, live[:chat_id]]
      end
      allow(WebSocketHelper).to receive(:page_browser_host).and_return(double(new: host))
      allow(MonadicSharedTools::PageOpener).to receive(:available?) { host_available.first }
      allow(MonadicSharedTools::BrowserGuard).to receive(:local_page?).and_return(false)
      allow(board_class).to receive(:live).and_return(->(tab) { WebSocketHelper.live_generation(tab) })
      allow(Monadic::Workbench::Channel).to receive(:changed)
    end

    after do
      @restore.call
      MonadicSharedTools::BrowserOperator.reset!
    end

    def follow(made: [], request_id: "r1", done: !request_id.nil?)
      versions.follow(session, tab: "t1", generation: 1, request_id: request_id, done: done, made: made)
    end

    def next_reply
      MonadicSharedTools::BrowserOperator.reply_begins(chat, "r2")
      board.begin_reply("r2")
    end

    def focus = board.focus_for(tab: "t1", generation: 1)&.fetch("area")

    it "follows the end of a reply with what its message made, and with nothing for one that was stopped or left none" do
      socket = Class.new { include WebSocketHelper }.new
      given = []
      allow(socket).to receive(:send_or_broadcast) { |json, _| given << :told if json.include?('"finished"') }
      allow(versions).to receive(:follow) { |rack, **options| given << [rack, options] }
      handle = Struct.new(:chat_id, :tab, :generation, :stopped) do
        def cancelled? = stopped
        def keep? = stopped
        def end! = nil
      end
      session[:messages] = %w[done stopped none].map { |id| { "role" => "assistant", "reply_to" => "end-#{id}", "workbench_made" => [id] } }
      session[:messages] << { "role" => "assistant", "reply_to" => "another", "workbench_made" => ["another"] }
      [["done", "done", false], ["stopped", "done", true], ["none", "no_reply", false]].each do |id, outcome, stopped|
        socket.send(:finish_reply, "end-#{id}", outcome, "t1", handle: handle.new(chat, "t1", 3, stopped), rack: session)
      end
      socket.send(:finish_reply, "end-left", "done", "t1", handle: handle.new("another chat", "t1", 1, false), rack: session)
      # The page is told after, so that what the user asks then is later.
      expect(given.map { |entry| entry == :told }).to eq([false, true, false, true, false, true, true])
      expect(given.grep(Array).map { |rack, options| [rack.equal?(session), options.values_at(:request_id, :tab, :generation, :done, :made)] })
        .to eq([[true, ["end-done", "t1", 3, true, ["done"]]], [true, ["end-stopped", "t1", 3, false, nil]],
                [true, ["end-none", "t1", 3, false, nil]]])
    end

    it "opens the web application the reply made last and brings the browser forward" do
      first = file("Timer", "one")
      file("Tool", "print", name: "tool.py")
      last = file("Clock", "two")
      follow(made: [first, last].map { |path| File.dirname(path) } + [File.dirname(first).sub("Timer", "Tool"), "conversations/x/a.png"])
      expect(owner.view(chat).app).to have_attributes(path: last, html: "two")
      expect(item).to include(kind: "browser", place: "current")
      expect(focus).to eq("browser")
    end

    it "opens none when the reply made none, the services do not run, or the user put the browser away" do
      path = file("Timer", "one")
      follow(made: ["conversations/x/a.png"])
      host_available[0] = false
      follow(made: [File.dirname(path)])
      expect(opened).to be_empty

      host_available[0] = true
      run(path)
      owner.close_app(chat)
      allow_any_instance_of(board_class).to receive(:browser_put_away?).and_return(true)
      follow(made: [File.dirname(path)])
      expect(opened.size).to eq(1)
    end

    it "loads one the user has not acted on again, once its file changed" do
      path = file("Timer", "one")
      run(path)
      follow
      expect(opened.first).to have_attributes(loads: 1, newer: false)
      expect(focus).to be_nil

      file("Timer", "two")
      follow
      expect(opened.size).to eq(1)
      expect(opened.first).to have_attributes(html: "two", loads: 2, newer: false)
      expect(focus).to eq("browser")
    end

    describe "whose browser was closed for being unused" do
      let(:path) { file("Timer", "one") }

      def unused = owner.reap(now: owner.clock + owner::IDLE_LIMIT + 1)

      before { run(path) }

      # A reply from its beginning to its end; the block is what it does.
      def reply(done: true, id: "r1")
        versions.begins(session, chat, id)
        yield if block_given?
        follow(request_id: id, done: done)
      end

      it "is opened again by the reply that changed it" do
        unused
        reply
        expect(owner.view(chat)).to be_nil
        reply { file("Timer", "two") }
        expect(owner.view(chat).app).to have_attributes(path: path, html: "two")
        expect(focus).to eq("browser")
      end

      it "is not by a reply after that change, when it came with a deletion or a reply that was stopped" do
        unused
        file("Timer", "deleted")
        follow(request_id: nil)
        reply
        reply(done: false) { file("Timer", "stopped") }
        reply
        expect(owner.view(chat)).to be_nil
      end

      it "is not by a reply that changed nothing, when a newer version was offered before" do
        owner.view(chat).app.used!
        reply { file("Timer", "two") }
        expect(opened.first.newer).to be(true)
        unused
        reply
        expect(owner.view(chat)).to be_nil
      end

      it "is not by a reply that changed nothing, when its file could not be read once" do
        unused
        [0, 1].each do |failing|
          reads = 0
          allow(Monadic::WorkScreen::ProjectPage).to(receive(:read).and_wrap_original do |reader, *args|
            raise Monadic::WorkScreen::ProjectPage::Refused, "gone" if (reads += 1) == failing + 1

            reader.call(*args)
          end)
          reply
          expect(reads).to eq(failing + 1)
          expect(owner.view(chat)).to be_nil
        end
      end

      it "is by the reply that changed it alone, however late the works before it run" do
        unused
        works = []
        versions.spawn = ->(&work) { works << work }
        file("Timer", "deleted")
        follow(request_id: nil)
        reply(id: "r2")
        Thread.new(&works.shift).join(10) while works.any?
        expect(owner.view(chat)).to be_nil

        file("Timer", "deleted again")
        follow(request_id: nil)
        reply(id: "r3") { file("Timer", "three") }
        Thread.new(&works.shift).join(10) while works.any?
        expect(owner.view(chat).app.html).to eq("three")
        expect(opened.size).to eq(2)
      end

      it "is when its browser is closed during the reply that changed it, or as that is followed" do
        reply { unused; file("Timer", "two") }
        expect(owner.view(chat).app.html).to eq("two")

        owner.view(chat).app.used!
        app = owner.view(chat).app
        allow(owner).to(receive(:view).and_wrap_original do |view, *args|
          unused if app.alive?
          view.call(*args)
        end)
        versions.begins(session, chat, "r1")
        file("Timer", "three")
        follow
        expect(owner.view(chat).app.html).to eq("three")
      end

      it "is not once the user asked for something else or put the browser away" do
        unused
        allow_any_instance_of(board_class).to receive(:browser_put_away?).and_return(true)
        reply { file("Timer", "two") }
        expect(owner.view(chat)).to be_nil
        allow_any_instance_of(board_class).to receive(:browser_put_away?).and_return(false)
        reply do
          owner.app_asked(chat)
          file("Timer", "three")
        end
        expect(owner.view(chat)).to be_nil
      end
    end

    it "opens nothing after the user closed the application, however the browser was closed then" do
      run(file("Timer", "one"))
      owner.close_app(chat)
      owner.reap(now: owner.clock + owner::IDLE_LIMIT + 1)
      versions.begins(session, chat, "r1")
      file("Timer", "two")
      follow
      expect(owner.view(chat)).to be_nil
    end

    it "leaves one the user acted on as it is, says there is a newer one, and stops saying so when it is as it was" do
      path = file("Timer", "one")
      run(path)
      opened.first.used!
      file("Timer", "two")
      follow
      expect(opened.first).to have_attributes(html: "one", loads: 1, newer: true)
      expect(focus).to eq("browser")

      file("Timer", "one")
      follow(request_id: nil)
      expect(opened.first).to have_attributes(html: "one", loads: 1, newer: false)
    end

    it "does not bring the browser forward after a deletion" do
      run(file("Timer", "one"))
      file("Timer", "two")
      follow(request_id: nil)
      expect(opened.first).to have_attributes(html: "two", loads: 2)
      expect(focus).to be_nil
    end

    it "does not replace one the user acted on by another the reply made" do
      run(file("Timer", "one"))
      opened.first.used!
      file("Timer", "changed too")
      follow(made: [File.dirname(file("Clock", "two"))])
      expect(owner.view(chat).app).to be(opened.first)
      expect(opened.size).to eq(1)
      expect(opened.first).to have_attributes(html: "one", newer: true)
    end

    it "does not replace one the user acts on while the browser is waited for" do
      run(file("Timer", "one"))
      file("Timer", "two")
      acting = owner.method(:acting)
      allow(owner).to receive(:acting) do |*args, **options, &block|
        opened.first.used!
        acting.call(*args, **options, &block)
      end
      follow
      expect(opened.first).to have_attributes(html: "one", loads: 1, newer: true)
    end

    it "waits for the user where it could not be loaded, is behind the page, or is operated" do
      path = file("Timer", "one")
      run(path)
      file("Timer", "two")
      owner.bring_app(chat, false)
      follow
      expect(focus).to be_nil
      expect(opened.first).to have_attributes(loads: 1, newer: true)

      owner.bring_app(chat, true)
      operator = MonadicSharedTools::BrowserOperator
      allow(operator).to receive(:enabled?).and_return(true)
      operation = operator.claim(chat, owner.view(chat).instance, Object.new)
      expect(operation).to be_an(Integer)
      follow
      expect(opened.first).to have_attributes(loads: 1, newer: true)
      expect(operator.accept?(chat, operation)).to be(true)

      operator.reset!
      opened.first.fails = true
      follow
      expect(opened.first).to have_attributes(loads: 1, newer: true)
      opened.first.fails = nil
      follow
      expect(opened.first).to have_attributes(loads: 2, newer: false)
    end

    it "leaves the browser as it is while a page on a local address is open in it" do
      path = file("Timer", "one")
      run(path)
      allow(MonadicSharedTools::BrowserGuard).to receive(:local_page?).and_return(true)
      file("Timer", "two")
      follow(made: [File.dirname(file("Clock", "three"))])
      expect(opened.size).to eq(1)
      expect(opened.first).to have_attributes(loads: 1, newer: true)
    end

    it "closes one whose file is gone, and leaves one that cannot be read whole" do
      path = file("Timer", "one")
      run(path)
      opened.first.used!
      file("Timer", "x" * (Monadic::WorkScreen::AppPage::HTML_LIMIT + 1))
      follow(request_id: nil)
      expect(owner.app_of(chat)).to be(opened.first)
      allow(Monadic::Utils::SharedPathGuard).to receive(:read_bytes!).and_raise(Errno::EIO)
      follow(request_id: nil)
      expect(owner.app_of(chat)).to be(opened.first)

      operator = MonadicSharedTools::BrowserOperator
      operation = operator.claim(chat, owner.view(chat).instance, Object.new)
      allow(operator).to receive(:await_released) { operator.released(chat, operation, ok: true) && :released }
      FileUtils.rm(File.join(root, "data", path))
      follow(request_id: nil)
      expect(owner.app_of(chat)).to be_nil
      expect(owner.view(chat)).not_to be_nil
    end

    it "is not run at all when a reply began while the browser started" do
      allow(runs).to receive(:<<).and_wrap_original do |add, action|
        next_reply if action == "start"
        add.call(action)
      end
      follow(made: [File.dirname(file("Timer", "one"))])
      expect(runs).to include("start")
      expect(opened).to be_empty
    end

    it "says there is a newer version, and loads nothing, for a tab with no connection" do
      run(file("Timer", "one"))
      file("Timer", "two")
      generation[0] = nil
      follow(made: [File.dirname(file("Clock", "three"))])
      expect(opened.size).to eq(1)
      expect(opened.first).to have_attributes(html: "one", newer: true)
    end

    it "brings the browser forward once for a newer version, not after each reply that follows" do
      run(file("Timer", "one"))
      opened.first.used!
      file("Timer", "two")
      follow
      serial = board.focus_for(tab: "t1", generation: 1)["serial"]
      follow(request_id: "r2")
      expect(opened.first.newer).to be(true)
      expect(board.focus_for(tab: "t1", generation: 1)["serial"]).to eq(serial)
    end

    it "opens none over a page on a local address, with no application running either" do
      path = file("Timer", "one")
      run(path)
      owner.close_app(chat)
      allow(MonadicSharedTools::BrowserGuard).to receive(:local_page?).and_return(true)
      follow(made: [File.dirname(path)])
      expect(opened.size).to eq(1)
      expect(owner.app_of(chat)).to be_nil
    end

    it "has nothing to do after a deletion once its works are done and no application runs" do
      follow(made: [File.dirname(file("Timer", "one"))])
      owner.close_app(chat)
      expect(versions).not_to receive(:spawn)
      follow(request_id: nil)
    end

    it "closes only the application meant" do
      run(file("Timer", "one"))
      first = opened.first
      run(file("Clock", "two"))
      expect(owner.close_app(chat, only: first)).to eq("changed")
      expect(owner.app_of(chat)).to be(opened.last)
    end

    it "has no newer version when it was loaded but not brought to the front" do
      path = file("Timer", "one")
      run(path)
      file("Timer", "two")
      loading = opened.first.method(:show)
      allow(opened.first).to receive(:show) do |html|
        loading.call(html)
        next_reply
      end
      follow
      expect(opened.first).to have_attributes(html: "two", loads: 2, newer: false)
      expect(focus).to be_nil
    end

    describe "with one work after another" do
      let(:held) { [] }
      let(:socket) { Class.new { include WebSocketHelper }.new }

      # Each work waits until it is let go, in any order.
      before do
        versions.spawn = lambda do |&work|
          gate = Thread::Queue.new
          held << [gate, Thread.new { gate.pop && work.call }]
        end
      end

      after do
        held.each { |gate, thread| gate << true && thread.join(10) }
      end

      def let_go(index)
        held[index].first << true
        held[index].last.join(10)
      end

      it "does what the newest is for, and nothing of one before it that comes later" do
        run(file("Timer", "one"))
        clock = file("Clock", "two")
        follow(made: [File.dirname(clock)])
        file("Timer", "three")
        follow(request_id: "r2")
        let_go(1)
        expect(opened.first).to have_attributes(html: "three", loads: 2)
        opened.first.used!
        let_go(0)
        expect(opened.size).to eq(1)
        expect(owner.app_of(chat)).to be(opened.first)
      end

      it "closes what is opened while the message that made it is deleted" do
        path = file("Timer", "one")
        opening = Thread::Queue.new
        allow(host).to receive(:open_application).and_wrap_original do |open, *args, **options|
          opening << true
          sleep 0.01 until held[1]
          open.call(*args, **options)
        end
        follow(made: [File.dirname(path)])
        held[0].first << true
        opening.pop
        FileUtils.rm(File.join(root, "data", path))
        follow(request_id: nil)
        held[1].first << true
        held.each { |_, thread| thread.join(10) }
        expect(opened).to be_empty
        expect(owner.app_of(chat)).to be_nil
      end

      it "leaves the band as the newest saw the files" do
        run(file("Timer", "one"))
        opened.first.used!
        reading = Thread::Queue.new
        go_on = Thread::Queue.new
        reads = 0
        allow(Monadic::WorkScreen::ProjectPage).to receive(:read).and_wrap_original do |read, *args|
          page = read.call(*args)
          if (reads += 1) == 1
            reading << true
            go_on.pop(timeout: 10)
          end
          page
        end
        follow
        held[0].first << true
        reading.pop(timeout: 10)
        file("Timer", "two")
        follow(request_id: "r2")
        held[1].first << true
        # The second waits for the first, which has read what was before.
        held[1].last.join(0.3)
        go_on << true
        held.each { |_, thread| thread.join(10) }
        expect(reads).to eq(2)
        expect(opened.first).to have_attributes(html: "one", newer: true)
      end

      it "reads and takes nothing for one that is not the newest any more" do
        path = file("Timer", "one")
        run(path)
        FileUtils.rm(File.join(root, "data", path))
        follow(request_id: nil)
        follow(request_id: nil)
        read = 0
        allow(Monadic::WorkScreen::ProjectPage).to receive(:read).and_wrap_original { |reader, *args| (read += 1) && reader.call(*args) }
        let_go(0)
        expect(read).to eq(0)
        expect(owner.app_of(chat)).not_to be_nil
        let_go(1)
        expect(owner.app_of(chat)).to be_nil
      end

      it "still closes what a deletion took away when the user asked for it again in between" do
        path = file("Timer", "one")
        run(path)
        FileUtils.rm(File.join(root, "data", path))
        follow(request_id: nil)
        answer = socket.send(:workbench_app, { "action" => "reload", "path" => path }, chat, session, owner::Request.new(nil, -> { true }))
        expect(answer).to eq("success" => false, "error" => "gone")
        let_go(0)
        expect(owner.app_of(chat)).to be_nil
      end

      it "runs the user's newest request, in whatever order the requests come to read" do
        first = file("Timer", "one")
        last = file("Clock", "two")
        numbers = [first, last].map { owner.app_asked(chat) }
        ask = lambda do |index, path|
          request = owner::Request.new(nil, -> { owner.newest_ask?(chat, numbers[index]) })
          socket.send(:workbench_app, { "action" => "open", "path" => path }, chat, session, request)
        end
        early = nil
        allow(Monadic::WorkScreen::ProjectPage).to receive(:read).and_wrap_original do |reader, path, *rest|
          early ||= ask.call(0, first) if path == last
          reader.call(path, *rest)
        end
        expect(ask.call(1, last)["success"]).to be(true)
        expect(early).to eq("success" => false, "error" => "changed")
        expect(opened.map(&:html)).to eq(["two"])
      end

      # The user's own request has read the page; the message that changed or
      # made it is deleted before it runs.
      { "loads a version again" => "reload", "runs an application" => "open" }.each do |what, action|
        it "never #{what} that a deletion took back meanwhile" do
          path = file("Timer", "one")
          if action == "reload"
            run(path)
            opened.first.used!
            file("Timer", "two")
          end
          allow(Monadic::WorkScreen::ProjectPage).to receive(:read).and_wrap_original do |read, *args|
            read.call(*args).tap do
              if held.empty?
                action == "reload" ? file("Timer", "one") : FileUtils.rm(File.join(root, "data", path))
                follow(request_id: nil)
                held[0].first << true
              end
            end
          end
          answer = socket.send(:workbench_app, { "action" => action, "path" => path }, chat, session,
                                owner::Request.new(nil, -> { true }))
          held[0].last.join(10)
          expect(answer).to eq("success" => false, "error" => "changed")
          expect(opened.map { |app| [app.html, app.loads, !!app.newer] }).to eq(action == "reload" ? [["one", 1, false]] : [])
        end
      end
    end

    it "loads and opens nothing on a connection that came after the one of the reply" do
      run(file("Timer", "one"))
      file("Timer", "two")
      made = [File.dirname(file("Clock", "three"))]
      { generation: -> { generation[0] = 2 }, chat: -> { live.replace(chat_id: Monadic::Workspace::Ids.generate(:chat)) } }.each_value do |change|
        change.call
        owner.app_asked(chat)
        follow(made: made)
        expect(opened.size).to eq(1)
        expect(opened.first).to have_attributes(html: "one", newer: true)
        expect(focus).to be_nil
        generation[0] = 1
      end
    end

    it "gives way to what the user asked for since, to the next reply, and to another connection or chat" do
      run(file("Timer", "one"))
      file("Timer", "two")
      made = [File.dirname(file("Clock", "three"))]
      runs_now = versions.spawn
      { asked: -> { owner.app_asked(chat) },
        reply: -> { next_reply },
        connection: -> { generation[0] = 2 }, gone: -> { generation[0] = nil },
        chat: -> { session[:chat_id] = Monadic::Workspace::Ids.generate(:chat) } }.each do |name, change|
        versions.spawn = lambda do |&work|
          change.call
          runs_now.call(&work)
        end
        follow(made: made)
        expect(opened.map(&:html)).to eq(["one"]), name.to_s
        expect(!!opened.first.newer).to be(name != :chat), name.to_s
        expect(focus).to be_nil
        opened.first.newer = false
        board.end_reply("r2")
        MonadicSharedTools::BrowserOperator.reset!
        generation[0] = 1
        session[:chat_id] = chat
      end
    end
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

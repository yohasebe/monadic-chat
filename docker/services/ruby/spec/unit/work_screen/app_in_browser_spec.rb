# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/work_screen"
require_relative "../../../lib/monadic/work_screen/app_page"

RSpec.describe "An application beside the page of a chat's browser" do
  let(:owner) { MonadicSharedTools::BrowserOwner }
  let(:chat) { "chat-of-this-spec" }
  let(:app_class) do
    Struct.new(:window, :closed) do
      attr_accessor :in_front, :path

      def alive? = !closed
      def on_end(&block) = @on_end = block

      def close
        self.closed = true
        @on_end&.call
      end
      def stop = self.closed = true
    end
  end
  let(:app) { app_class.new("app-window", false) }

  before do
    owner.reset!
    owner.runner = lambda do |args, _|
      JSON.generate(args.include?("status") ? { success: true, sessions: [], max_sessions: 3 } : { success: true })
    end
    epoch = owner.epoch(chat)
    expect(owner.begin_start(chat, epoch)).to eq(:ok)
    owner.finish_start(chat, "session", epoch, window: "page-window")
  end

  after { owner.reset! }

  it "is what the work screen shows, in the same browser, until the page is brought back" do
    before = owner.view(chat)
    expect(owner.show_app(chat, "session", app)).to be(true)
    shown = owner.view(chat)
    expect([shown.window, shown.app, shown.instance]).to eq(["app-window", app, before.instance])

    expect(app.in_front).to be(true)

    owner.bring_app(chat, false)
    expect(app.in_front).to be(false)
    expect([owner.view(chat).window, owner.view(chat).app]).to eq(["page-window", nil])
    expect(owner.app_of(chat)).to be(app)
    owner.bring_app(chat, true)
    expect(owner.view(chat).window).to eq("app-window")
  end

  it "stays in front when a tool reports the page's window" do
    owner.show_app(chat, "session", app)
    owner.note_window(chat, "session", "another-page")
    expect(owner.view(chat).window).to eq("app-window")
    owner.close_app(chat)
    expect(app.closed).to be(true)
    expect(owner.view(chat).window).to eq("another-page")
  end

  it "closes the application it takes the place of, and none for a browser the chat does not hold" do
    second = app_class.new("second", false)
    owner.show_app(chat, "session", app)
    owner.show_app(chat, "session", second)
    expect([app.closed, second.closed]).to eq([true, false])
    expect(owner.show_app(chat, "other", app_class.new("third", false))).to be(false)
    expect(owner.view(chat).window).to eq("second")
  end

  it "is let go when it ended by itself, in front or behind, and the pages are told; not the one after it" do
    told = []
    owner.on_shown { |of| told << of }
    [true, false].each do |front|
      ending = app_class.new("app-window", false)
      owner.show_app(chat, "session", ending)
      owner.bring_app(chat, front)
      before = owner.view(chat).shown
      told.clear
      ending.close
      expect([owner.app_of(chat), owner.view(chat).window, told]).to eq([nil, "page-window", [chat]])
      expect(owner.view(chat).shown).not_to eq(before)
      expect(owner.bring_app(chat, true)).to be(false)
    end

    second = app_class.new("second", false)
    owner.show_app(chat, "session", app)
    owner.show_app(chat, "session", second)
    app.instance_variable_get(:@on_end).call
    expect(owner.view(chat).app).to be(second)
  end

  it "is let go with its number as soon as it is seen to have ended, before it says so" do
    owner.show_app(chat, "session", app)
    before = owner.view(chat).shown
    app.closed = true
    seen = owner.view(chat)
    expect([seen.window, seen.app, seen.shown == before]).to eq(["page-window", nil, false])
    expect(owner.bring_app(chat, false, owner::Request.new(before))).to eq("changed")
  end

  it "takes the place of none when it ended before it was shown" do
    owner.show_app(chat, "session", app)
    before = owner.view(chat).to_a
    expect(owner.show_app(chat, "session", app_class.new("ended", true))).to be(false)
    expect([owner.view(chat).to_a, app.closed]).to eq([before, false])
  end

  it "is seen with its own number, or the page with the next, when it ends as it is looked at" do
    owner.show_app(chat, "session", app)
    before = owner.view(chat).shown
    answers = [true, false]
    allow(app).to receive(:alive?) { answers.size > 1 ? answers.shift : answers.first }
    expect([owner.view(chat).app, owner.view(chat).shown == before]).to eq([app, false])
  end

  it "is not said to be shown when it ended while the one before it was closing" do
    slow = app_class.new("slow", false)
    owner.show_app(chat, "session", slow)
    allow(slow).to receive(:close) { app.close }
    expect(owner.show_app(chat, "session", app)).to be(false)
    expect(owner.app_of(chat)).to be_nil
  end

  it "comes to the front, goes behind or ends only while the request for it holds" do
    owner.show_app(chat, "session", app)
    shown = owner.view(chat).shown
    late = owner::Request.new(shown - 1)
    dropped = owner::Request.new(nil, -> { false })
    [late, dropped].each do |request|
      expect([owner.bring_app(chat, false, request), owner.close_app(chat, request),
              owner.show_app(chat, "session", app_class.new("second", false), dropped)]).to eq(%w[changed changed changed])
    end
    MonadicSharedTools::BrowserOperator.reply_begins(chat, "reply")
    expect(owner.bring_app(chat, false, owner::Request.new(shown))).to eq("replying")
    expect([owner.view(chat).shown, app.closed]).to eq([shown, false])
  ensure
    MonadicSharedTools::BrowserOperator.reset!
  end

  it "has a number for each showing that never comes back" do
    owner.show_app(chat, "session", app)
    numbers = [owner.view(chat).shown]
    [false, true].each { |front| owner.bring_app(chat, front); numbers << owner.view(chat).shown }
    owner.app_reloads(chat, app)
    numbers << owner.view(chat).shown
    expect(numbers.uniq.size).to eq(4)
    owner.bring_app(chat, true)
    owner.note_window(chat, "session", "another-page")
    expect(owner.view(chat).shown).to eq(numbers.last)
  end

  it "ends with the browser, however that is let go" do
    [-> { owner.release(chat, owner.epoch(chat)) }, -> { owner.chat_replaced(chat) },
     -> { owner.reap(now: owner.clock + owner::IDLE_LIMIT + 1) },
     -> { allow(owner).to receive(:observe).and_return({ sessions: [], max: 3 }); owner.confirm_gone(chat, "session") }].each do |ends|
      owner.begin_start(chat, owner.epoch(chat)) unless owner.view(chat)
      owner.finish_start(chat, "session", owner.epoch(chat), window: "page-window")
      running = app_class.new("app-window", false)
      expect(owner.show_app(chat, "session", running)).to be(true)
      ends.call
      expect(running.closed).to be(true)
    end
  end

  it "keeps the browser from the idle close while it is watched, and only then" do
    now = 0
    allow(owner).to receive(:clock) { now }
    owner.show_app(chat, "session", app)
    now = owner::IDLE_LIMIT
    owner.app_seen(chat)
    owner.reap(now: now + 1)
    expect(owner.view(chat)).not_to be_nil
    owner.bring_app(chat, false)
    now += owner::IDLE_LIMIT
    owner.app_seen(chat)
    owner.reap(now: now)
    expect(owner.view(chat)).to be_nil
  end

  # What the browser is told, by a connection that answers as Chrome does.
  describe Monadic::WorkScreen::AppPage do
    let(:cdp) do
      Class.new do
        attr_reader :sent
        attr_accessor :failing, :around, :outcome
        attr_writer :switches

        def initialize = (@sent = []; @events = Thread::Queue.new; @closed = false)
        def closed? = @closed
        def switches = @switches || [Monadic::WorkScreen::AppPage::WEBRTC_POLICY]
        def close = @closed = true
        def push(method, params, session = "page") = @events << { "method" => method, "params" => params, "sessionId" => session }
        def next_event(limit) = @events.pop(timeout: limit)

        def command(method, params = {}, session_id: nil, timeout: 10)
          raise Monadic::WorkScreen::Cdp::Error, "refused" if method == failing

          @sent << [method, params, session_id]
          given if method == "Fetch.fulfillRequest"
          { "Target.createBrowserContext" => { "browserContextId" => "context" }, "Target.createTarget" => { "targetId" => "window" },
            "Target.attachToTarget" => { "sessionId" => "page" },
            "Browser.getBrowserCommandLine" => { "arguments" => switches } }.fetch(method, {})
        end

        def notify(method, params = {}, session_id: nil)
          @sent << [method, params, session_id]
          if method == "Page.navigate"
            push("Fetch.requestPaused", document("https://example.com/", "before")) if around
            push("Fetch.requestPaused", document(params[:url]))
            push("Fetch.requestPaused", document(params[:url], "after")) if around
          end
        end

        # What comes of the document given: outcome, :error_page, :silent or
        # (nil) the page.
        def given
          return if outcome == :silent

          frame = { "id" => "window", "url" => @sent.reverse.find { |sent| sent.first == "Page.navigate" }[1][:url] }
          frame["unreachableUrl"] = frame["url"] if outcome == :error_page
          push("Page.loadEventFired", {}) if outcome == :early
          push("Page.frameNavigated", { "frame" => frame }) unless outcome == :early
          push("Page.loadEventFired", {}) unless outcome == :early
        end

        def document(url, id = "1", **other)
          { "requestId" => id, "resourceType" => "Document", "frameId" => "window",
            "request" => { "method" => "GET", "url" => url } }.merge(other)
        end

        def named(method) = @sent.select { |sent| sent.first == method }.map { |sent| sent[1] }
      end.new
    end
    let(:page) do
      connection = cdp
      described_class.open("session", "<p>one</p>", connector: ->(_) { connection })
    end

    after { cdp.close }

    it "is not opened in a browser that lets WebRTC past the proxy" do
      cdp.switches = ["--headless=new"]
      expect { page }.to raise_error(described_class::Failed)
      expect(cdp.named("Target.createTarget")).to be_empty
    end

    def settle(expected)
      50.times { break if yield.size >= expected; sleep 0.02 }
      yield
    end

    it "opens in a context without a network that ends with the connection" do
      expect(page).to be_alive
      expect(cdp.named("Target.createBrowserContext"))
        .to eq([{ disposeOnDetach: true, proxyServer: "http://127.0.0.1:9", proxyBypassList: "<-loopback>" }])
      expect(cdp.named("Browser.setDownloadBehavior")).to eq([{ behavior: "deny", browserContextId: "context" }])
      page.close
      expect(cdp).to be_closed
    end

    def given = cdp.named("Fetch.fulfillRequest")
    def refused = cdp.named("Fetch.failRequest").map { |sent| sent[:requestId] }

    it "gives the document for each load it begins, under the policy that keeps it apart, and nothing else" do
      page
      [cdp.document("https://example.com/", "away"), cdp.document(page.address, "frame", "frameId" => "inner"),
       cdp.document(page.address, "fetch", "resourceType" => "Fetch"),
       cdp.document(page.address, "post", "request" => { "method" => "POST", "url" => page.address })].each do |request|
        cdp.push("Fetch.requestPaused", request)
      end
      expect(settle(4) { refused }).to eq(%w[away frame fetch post])
      page.show("<p>two</p>")
      expect(given.map { |sent| Base64.decode64(sent[:body]) }).to eq(["<p>one</p>", "<p>two</p>"])
      expect(given.map { |sent| sent[:responseHeaders].to_h { |h| h.values_at(:name, :value) }["Content-Security-Policy"] })
        .to all(eq(described_class::POLICY))
      expect(described_class::POLICY).to include("default-src 'none'", "sandbox ", "form-action 'none'")
      expect(described_class::POLICY).not_to include("allow-popups", "allow-downloads", "allow-top-navigation")
    end

    it "gives the page that loads itself again what it was given, not over and over, until it is loaded from here" do
      page
      (1..described_class::AGAIN_LIMIT + 1).each { |n| cdp.push("Fetch.requestPaused", cdp.document(page.address, "again#{n}")) }
      expect(settle(1) { refused }).to eq(["again#{described_class::AGAIN_LIMIT + 1}"])
      expect(given.map { |sent| Base64.decode64(sent[:body]) }.uniq).to eq(["<p>one</p>"])
      page.show("<p>two</p>")
      cdp.push("Fetch.requestPaused", cdp.document(page.address, "later"))
      expect(settle(described_class::AGAIN_LIMIT + 3) { given }.last).to include(requestId: "later")
      expect(Base64.decode64(given.last[:body])).to eq("<p>two</p>")
    end

    it "is acted on, and behind the saved version, until it is loaded again; not when that fails" do
      expect([page.used?, !!page.newer]).to eq([false, false])
      page.used!
      page.newer = true
      expect { page.show("x" * (described_class::HTML_LIMIT + 1)) }.to raise_error(described_class::Failed)
      expect([page.used?, page.newer]).to eq([true, true])
      page.show("<p>two</p>")
      expect([page.used?, page.newer]).to eq([false, false])
    end

    it "closes the dialogs of a page that loads or is behind, and leaves those of the one shown" do
      closed = -> { cdp.named("Page.handleJavaScriptDialog") }
      page
      cdp.push("Page.javascriptDialogOpening", {})
      expect(settle(1, &closed)).to eq([{ accept: false }])
      page.in_front = true
      cdp.push("Page.javascriptDialogOpening", {})
      sleep 0.15
      expect(closed.call.size).to eq(1)
      page.in_front = false
      expect(settle(2, &closed).size).to eq(2)
    end

    it "leaves a page that asks whether to be left, for a load begun here only" do
      page.in_front = true
      cdp.push("Page.javascriptDialogOpening", { "type" => "beforeunload" })
      sleep 0.15
      expect(cdp.named("Page.handleJavaScriptDialog")).to be_empty
      stub_const("#{described_class}::LOAD_LIMIT", 0.3)
      cdp.outcome = :silent
      Thread.new { page.show("<p>two</p>") rescue nil }
      expect(settle(1) { cdp.named("Page.handleJavaScriptDialog") }).to eq([{ accept: true }])
    end

    it "does not take a page that became an error page for what it was given" do
      page
      expect(page.shows?("<p>one</p>")).to be(true)
      cdp.push("Page.frameNavigated", { "frame" => { "id" => "window", "url" => page.address, "unreachableUrl" => page.address } })
      50.times { break unless page.shows?("<p>one</p>"); sleep 0.02 }
      expect(page.shows?("<p>one</p>")).to be(false)
    end

    it "gives the document to no other request while it loads" do
      cdp.around = true
      page
      expect(settle(2) { cdp.named("Fetch.failRequest") }.map { |sent| sent[:requestId] }).to eq(%w[before after])
      expect(cdp.named("Fetch.fulfillRequest").map { |sent| sent[:requestId] }).to eq(["1"])
    end

    %i[error_page early silent].each do |outcome|
      it "stays as it is when loading it again comes to nothing (#{outcome}), and can be loaded after that" do
        page
        stub_const("#{described_class}::LOAD_LIMIT", 0.3)
        cdp.outcome = outcome
        expect { page.show("<p>two</p>") }.to raise_error(described_class::Failed)
        # What it shows is not known: it is loaded again whatever is asked for.
        expect([page.alive?, page.shows?("<p>one</p>"), page.shows?("<p>two</p>")]).to eq([true, false, false])
        expect(settle(1) { cdp.named("Page.stopLoading") }.size).to eq(outcome == :error_page ? 0 : 1)
        cdp.outcome = nil
        page.show("<p>three</p>")
        expect(page.shows?("<p>three</p>")).to be(true)
      end
    end

    it "is not shown when the browser does not take its document" do
      cdp.failing = "Fetch.fulfillRequest"
      expect { page }.to raise_error(described_class::Failed)
    end

    it "says once that it ended, also to one who asks after that" do
      told = []
      page.on_end { told << :closed }
      cdp.push("Target.targetDestroyed", { "targetId" => "window" }, nil)
      expect(settle(1) { told }).to eq([:closed])
      page.on_end { told << :late }
      page.close
      expect(told).to eq(%i[closed late])
    end

    it "closes another window the application opens" do
      page
      cdp.push("Target.targetCreated", { "targetInfo" => { "type" => "page", "targetId" => "other", "browserContextId" => "context" } }, nil)
      cdp.push("Target.targetCreated", { "targetInfo" => { "type" => "page", "targetId" => "ordinary", "browserContextId" => "first" } }, nil)
      expect(settle(1) { cdp.named("Target.closeTarget") }).to eq([{ targetId: "other" }])
    end

    %w[Target.createBrowserContext Browser.setDownloadBehavior Fetch.enable Page.addScriptToEvaluateOnNewDocument].each do |step|
      it "does not open when #{step} is refused" do
        cdp.failing = step
        expect { page }.to raise_error(described_class::Failed)
        expect(cdp.named("Page.navigate")).to eq([])
        expect(cdp).to be_closed
      end
    end
  end
end

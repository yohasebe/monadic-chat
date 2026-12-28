# frozen_string_literal: true

require_relative "../../spec_helper"
require_relative "../../../lib/monadic/shared_tools/browser_guard"

RSpec.describe MonadicSharedTools::BrowserGuard::Watcher do
  # What the watcher sends the browser.
  let(:cdp) do
    Class.new do
      def sent
        @sent ||= []
      end

      def notify(method, params = {}, session_id: nil)
        sent << [method, params, session_id]
      end

      def command(method, params = {}, session_id: nil, timeout: nil)
        notify(method, params, session_id: session_id)
        {}
      end
    end.new
  end
  let(:actor) { [nil] }
  let(:watcher) { described_class.new("chat", "wd", connector: nil, actor: ->(_) { actor.first }).use(cdp) }

  def event(method, params, session = nil)
    watcher.handle({ "method" => method, "params" => params, "sessionId" => session })
  end

  def attach_page(session = "P", target = "T")
    event("Target.attachedToTarget", { "sessionId" => session, "targetInfo" => { "targetId" => target, "type" => "page" } })
  end

  def attach_frame(session = "I", target = "IF", parent = "P")
    event("Target.attachedToTarget",
          { "sessionId" => session, "targetInfo" => { "targetId" => target, "type" => "iframe" } }, parent)
  end

  def request(url, type: "Document", frame: "T", session: "P")
    id = "r#{cdp.sent.size}"
    event("Fetch.requestPaused",
          { "requestId" => id, "resourceType" => type, "frameId" => frame, "request" => { "url" => url } }, session)
    cdp.sent.reverse.find { |m, params, _| m.start_with?("Fetch.") && params[:requestId] == id }&.first
  end

  def answer(address, type: "Document", frame: "T", session: "P")
    event("Network.responseReceived",
          { "type" => type, "frameId" => frame, "response" => { "remoteIPAddress" => address } }, session)
  end

  def navigated(url, session: "P", frame: "T")
    event("Page.frameNavigated", { "frame" => { "id" => frame, "url" => url } }, session)
  end

  # The page goes to url as actor (nil: by itself).
  def go(url, as: :agent, address: "93.184.216.34")
    actor[0] = as
    result = request(url)
    answer(address) if result == "Fetch.continueRequest"
    navigated(url) if result == "Fetch.continueRequest"
    actor[0] = nil
    result
  end

  def stopped?(session = "P")
    cdp.sent.any? { |m, params, s| m == "Page.navigate" && params[:url] == "about:blank" && s == session }
  end

  before { attach_page }

  it "watches each page before it runs: every request paused at the request stage, then the page let go" do
    methods = cdp.sent.select { |_, _, s| s == "P" }.map(&:first)
    expect(methods.first).to eq("Fetch.enable")
    expect(methods.last).to eq("Runtime.runIfWaitingForDebugger")
    expect(methods).to include("Network.enable", "Page.enable", "Target.setAutoAttach")
    patterns = cdp.sent.find { |m, _, _| m == "Fetch.enable" }[1][:patterns]
    expect(patterns).to eq([{ urlPattern: "*", requestStage: "Request" }])
  end

  it "takes what an application beside the page loads as saying nothing of who acts on the page" do
    page = { "targetId" => "T", "type" => "page", "browserContextId" => "first" }
    app = { "targetId" => "A", "type" => "page", "browserContextId" => "made" }
    allow(cdp).to receive(:command) do |method, *|
      { "Target.getTargets" => { "targetInfos" => [app, page] }, "Target.getBrowserContexts" => { "browserContextIds" => ["made"] },
        "Target.attachToTarget" => { "sessionId" => "P" } }.fetch(method, {})
    end
    allow(cdp).to receive(:pending_event)
    guarded = described_class.new("chat", "wd", connector: nil, actor: ->(_) { actor.first }).use(cdp)
    open = lambda do |session, info|
      guarded.handle("method" => "Target.attachedToTarget", "params" => { "sessionId" => session, "targetInfo" => info }, "sessionId" => nil)
    end
    open.call("P", page)
    guarded.send(:setup)
    shown = ->(session, frame, url) { guarded.handle("method" => "Page.frameNavigated", "params" => { "frame" => { "id" => frame, "url" => url } }, "sessionId" => session) }
    shown.call("P", "T", "https://example.com/")
    owner = guarded.instance_variable_get(:@owner)
    actor[0] = :user
    open.call("A", app)
    shown.call("A", "A", "https://0123.app.invalid/")
    actor[0] = nil
    expect(guarded.instance_variable_get(:@owner)).to eq(owner)
  end

  describe "the AI's page" do
    it "does not go to a local or private address, nor to one written as the browser also takes it" do
      %w[http://192.168.1.1/ http://10.0.0.8/ http://localhost:8080/ http://app.localhost/ http://2130706433/
         http://0x7f.1/ http://127.1/ http://host.docker.internal/ http://[fd00::1]/ http://169.254.169.254/].each do |url|
        expect(go(url)).to eq("Fetch.failRequest"), url
      end
      expect(watcher.blocks).to be > 0
    end

    it "goes to a public address" do
      expect(go("https://example.com/")).to eq("Fetch.continueRequest")
      expect(watcher.blocks).to eq(0)
      expect(stopped?).to be(false)
    end

    it "is stopped at once when its document came from an address that is not public (the name resolved there)" do
      actor[0] = :agent
      expect(request("https://rebind.example/")).to eq("Fetch.continueRequest")
      answer("192.168.0.2")
      expect(stopped?).to be(true)
      expect(watcher.blocks).to eq(1)
    end

    it "is stopped when it goes to a local address by itself, or comes back to one from history" do
      go("https://example.com/")
      expect(request("http://192.168.0.9/")).to eq("Fetch.failRequest")
      navigated("http://10.0.0.1/")
      expect(stopped?).to be(true)
    end

    it "has its frames judged as the page is: a frame's document from a local address fails and stops the page" do
      go("https://example.com/")
      actor[0] = :agent
      expect(request("http://192.168.1.1/", frame: "F2")).to eq("Fetch.failRequest")
      expect(stopped?).to be(true)
    end

    it "has the frames in another process judged as the page is" do
      go("https://example.com/")
      attach_frame
      expect(cdp.sent.select { |_, _, s| s == "I" }.map(&:first)).to include("Fetch.enable", "Network.enable")
      actor[0] = :agent
      expect(request("http://10.1.1.1/", frame: "IF", session: "I")).to eq("Fetch.failRequest")
      expect(stopped?("P")).to be(true)
    end

    it "is stopped when a frame's document came from an address that is not public" do
      go("https://example.com/")
      attach_frame
      actor[0] = :agent
      expect(request("https://frame.example/", frame: "IF", session: "I")).to eq("Fetch.continueRequest")
      answer("10.0.0.3", frame: "IF", session: "I")
      expect(stopped?("P")).to be(true)
    end
  end

  describe "a public page, whoever operates it" do
    %i[agent user].each do |who|
      it "does not reach a private address or a name under localhost (#{who})" do
        go("https://example.com/", as: who)
        actor[0] = who
        expect(request("http://192.168.1.10/api", type: "Fetch")).to eq("Fetch.failRequest")
        expect(request("http://router.localhost/", type: "XHR")).to eq("Fetch.failRequest")
        expect(request("http://[::1]:8080/x.png", type: "Image")).to eq("Fetch.failRequest")
        expect(request("https://cdn.example/app.js", type: "Script")).to eq("Fetch.continueRequest")
      end
    end

    it "is stopped when an answer to it came from an address that is not public" do
      go("https://example.com/", as: :user)
      answer("192.168.1.10", type: "XHR")
      expect(stopped?).to be(true)
    end
  end

  describe "the user's page" do
    it "may be on a private address the user opened, and load from it" do
      expect(go("http://192.168.1.10/", as: :user, address: "192.168.1.10")).to eq("Fetch.continueRequest")
      expect(stopped?).to be(false)
      expect(watcher.local_page?).to be(true)
      expect(request("http://192.168.1.10/app.js", type: "Script")).to eq("Fetch.continueRequest")
    end

    it "stays the user's when it goes to a local address by itself" do
      go("https://example.com/", as: :user)
      expect(request("http://192.168.1.10/")).to eq("Fetch.continueRequest")
      answer("192.168.1.10")
      navigated("http://192.168.1.10/")
      expect(stopped?).to be(false)
      expect(watcher.local_page?).to be(true)
    end

    it "never reaches Monadic Chat's own services" do
      %w[http://selenium_service:4444/ http://monadic-chat-ruby-container:4567/ http://localhost:7900/
         http://127.0.0.1:4444/].each do |url|
        expect(go(url, as: :user)).to eq("Fetch.failRequest"), url
      end
    end

    it "is stopped when its document came from the browser's own loopback" do
      actor[0] = :user
      expect(request("https://loop.example/")).to eq("Fetch.continueRequest")
      answer("127.0.0.1")
      expect(stopped?).to be(true)
    end
  end

  describe "held for a chat's browser" do
    let(:guard) { MonadicSharedTools::BrowserGuard }
    let(:browser) do
      Class.new do
        attr_reader :sent, :closed

        def initialize
          @sent = []
        end

        def command(method, params = {}, session_id: nil, timeout: nil)
          @sent << [method, params, session_id]
          case method
          when "Target.getTargets" then { "targetInfos" => [{ "targetId" => "T", "type" => "page" }] }
          when "Target.attachToTarget" then { "sessionId" => "P" }
          else {}
          end
        end

        def notify(method, params = {}, session_id: nil)
          @sent << [method, params, session_id]
        end

        def next_event(timeout)
          sleep(timeout)
          nil
        end

        def pending_event = nil

        def closed? = !!@closed

        def close(*) = @closed = true
      end.new
    end

    before do
      require_relative "../../../lib/monadic/work_screen"
      @connector = guard.connector
      connection = browser
      guard.connector = ->(_url) { connection }
    end

    after do
      guard.reset!
      guard.connector = @connector
    end

    it "watches the pages there are, settles, and lets the browser go when the chat stops holding it" do
      expect(guard.attach("chat", "wd")).to be(true)
      expect(guard.ready?("chat", "wd")).to be(true)
      expect(browser.sent).to include(["Fetch.enable", { patterns: [{ urlPattern: "*", requestStage: "Request" }] }, "P"])
      expect(guard.settle("chat")).to be(true)
      expect(guard.local_page?("chat")).to be(false)

      guard.detach("chat")
      expect(guard.ready?("chat", "wd")).to be(false)
      expect(browser.closed).to be(true)
    end

    it "says a page is local by the address a picture of it was taken at, too" do
      expect(guard.local_page?("chat", "http://192.168.1.10/admin")).to be(true)
      expect(guard.local_page?("chat", "http://printer.localhost/")).to be(true)
      expect(guard.local_page?("chat", "https://example.com/a")).to be(false)
      # An address that names no host on the network names no local one.
      expect(guard.local_page?("chat", "")).to be(false)
      expect(guard.local_page?("chat", "about:blank")).to be(false)
      expect(guard.local_page?("chat")).to be(false)
    end

    it "holds the browser for whoever acts, and for the user while operating it" do
      expect(guard.actor("chat")).to be_nil
      guard.acting("chat", :agent) do
        expect(guard.actor("chat")).to eq(:agent)
        guard.acting("chat", :user) { expect(guard.actor("chat")).to eq(:user) }
      end
      allow(MonadicSharedTools::BrowserOperator).to receive(:operating?).with("chat").and_return(true)
      expect(guard.actor("chat")).to eq(:user)
    end
  end
end

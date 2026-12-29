# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/work_screen"
require_relative "../../../lib/monadic/work_screen/app_check"

RSpec.describe Monadic::WorkScreen::CheckFindings do
  subject(:found) { described_class.new(address) }

  let(:address) { "https://abc.app.invalid/" }

  def event(method, params) = found.take({ "method" => method, "params" => params })
  def log(source, level, text) = event("Log.entryAdded", "entry" => { "source" => source, "level" => level, "text" => text })
  def console(type, *args) = event("Runtime.consoleAPICalled", "type" => type, "args" => args)
  def violation(url, type: "kURLViolation", directive: "img-src", report: false)
    details = { "isReportOnly" => report, "violatedDirective" => directive, "blockedURL" => url, "contentSecurityPolicyViolationType" => type }
    event("Audits.issueAdded", "issue" => { "code" => "ContentSecurityPolicyIssue", "details" => { "contentSecurityPolicyIssueDetails" => details } })
  end

  it "keeps a script's errors with their place, and what the page wrote as an error or a warning" do
    event("Runtime.exceptionThrown", "exceptionDetails" => { "text" => "Uncaught", "lineNumber" => 2, "columnNumber" => 4,
                                                             "exception" => { "description" => "Error: x\n    at #{address}:3:5" } })
    console("error", { "value" => "bad" }, { "type" => "object", "description" => "Object" })
    console("warning", { "value" => "careful" })
    console("log", { "value" => "no matter" })
    expect(found.errors).to eq([{ "message" => "line 3, column 5: Error: x at the page:3:5" }, { "message" => "bad Object" }])
    expect(found.warnings).to eq([{ "message" => "careful" }])
    expect(found.requests).to eq([])
  end

  it "takes a refused request once, from where it is told whole, and never for an error" do
    violation("http://example.com/a.png?key=1#part")
    log("security", "error", "Loading the image violates the following Content Security Policy directive")
    log("javascript", "error", "Fetch API cannot load http://example.com/a.png")
    expect(found.requests).to eq([{ "message" => "img-src: http://example.com/a.png" }])
    expect(found.errors + found.warnings).to eq([])
  end

  it "says nothing of the policy given with the page, nor of one that only reports" do
    log("security", "warning", "An iframe which has both allow-scripts and allow-same-origin can escape its sandboxing")
    violation("http://example.com/", report: true)
    expect(found.errors + found.warnings + found.requests).to eq([])
  end

  it "says that the page's own policy keeps a script from running" do
    violation("inline", type: "kInlineViolation", directive: "script-src-elem")
    expect(found.warnings).to eq([{ "message" => "The page's own policy refused a part of it (script-src-elem)" }])
    expect(found.errors + found.requests).to eq([])
  end

  it "shows a value written to the console as it is" do
    console("error", { "type" => "boolean", "value" => false }, { "type" => "object", "subtype" => "null", "value" => nil },
            { "type" => "number", "value" => 0 }, { "type" => "undefined" })
    expect(found.errors).to eq([{ "message" => "false null 0 undefined" }])
  end

  it "takes a worker's errors and requests from the log, and the browser's own refusals" do
    log("worker", "error", "Uncaught ReferenceError: missing")
    log("worker", "error", "Refused to connect to 'http://example.com/w' because of the Content Security Policy.")
    log("worker", "error", "violates the Content Security Policy: http://example.com/w.")
    log("security", "error", "Not allowed to load local resource: file:///etc/hosts")
    expect(found.errors.map { |entry| entry["message"] })
      .to eq(["Uncaught ReferenceError: missing", "Not allowed to load local resource: file:///etc/hosts"])
    expect(found.requests).to eq([{ "message" => "worker: http://example.com/w", "times" => 2 }])
  end

  it "keeps no name, query or contents of an address, and not the page's own" do
    found.refused("resourceType" => "Document", "request" => { "url" => "https://user:pass@example.com/a?b=c" })
    found.refused("resourceType" => "Document", "request" => { "url" => "data:text/html,contents" })
    found.refused("resourceType" => "Document", "request" => { "url" => address })
    violation("", directive: "frame-src")
    violation("#{address}images/a.png")
    expect(found.requests).to eq([{ "message" => "document: https://example.com/a" }, { "message" => "document: data:" },
                                  { "message" => "img-src: ./images/a.png" }])
    expect(found.warnings).to eq([{ "message" => "An address of this page's own is not allowed here (frame-src)" }])
  end

  it "keeps so many of a kind, each so long and on one line, and says that there are more" do
    (described_class::LIMIT + 3).times { |n| console("error", { "value" => "e#{n}\n\u2028\u0000#{'x' * 2000}" }) }
    expect(found.errors.size).to eq(described_class::LIMIT)
    expect(found.errors.map { |entry| entry["message"] }).to all(match(/\Ae\d+ x+\z/).and(have_attributes(size: be <= described_class::TEXT_CHARS)))
    expect(found.warnings).to eq([{ "message" => "3 more errors are not listed" }])
  end
end

# The browser is a connection that answers as Chrome does.
RSpec.describe Monadic::WorkScreen::AppCheck do
  let(:cdp) do
    Class.new do
      attr_reader :sent
      attr_accessor :failing, :silent, :outcome, :on, :counts
      attr_writer :switches

      def initialize = (@sent = []; @events = Thread::Queue.new; @closed = false; @on = {})
      def closed? = @closed
      def close = @closed = true
      def mark(name) = @events << name
      def next_event(limit) = @events.pop(timeout: limit).tap { |event| on[event]&.call if event.is_a?(Symbol) }
      def push(method, params = {}, session = "page") = @events << { "method" => method, "params" => params, "sessionId" => session }
      def switches = @switches || [Monadic::WorkScreen::SealedPage::WEBRTC_POLICY]
      def named(method) = @sent.select { |sent| sent.first == method }.map(&:last)

      def command(method, params = {}, session_id: nil, timeout: 10)
        @sent << [method, params]
        on[method]&.call
        raise Monadic::WorkScreen::Cdp::Error, "closed" if closed? || method == failing
        raise Monadic::WorkScreen::Cdp::Timeout, "timed out" if method == silent

        shown if method == "Fetch.fulfillRequest"
        { "Target.createBrowserContext" => { "browserContextId" => "context" }, "Target.createTarget" => { "targetId" => "window" },
          "Target.attachToTarget" => { "sessionId" => "page" }, "Browser.getBrowserCommandLine" => { "arguments" => switches },
          "Page.createIsolatedWorld" => { "executionContextId" => 7 },
          "Runtime.evaluate" => counts || { "result" => { "value" => { "form(s)" => 0, "button(s)" => 2 } } },
          "Page.captureScreenshot" => { "data" => Base64.strict_encode64("PNG") } }.fetch(method, {})
      end

      def notify(method, params = {}, session_id: nil)
        @sent << [method, params]
        ask(params[:url]) if method == "Page.navigate"
      end

      def ask(url = address)
        push("Fetch.requestPaused", "requestId" => "1", "resourceType" => "Document", "frameId" => "window",
                                    "request" => { "method" => "GET", "url" => url })
      end

      def address = named("Page.navigate").last[:url]

      def shown
        push("Page.frameNavigated", "frame" => { "id" => "window", "url" => address })
        push("Page.loadEventFired") unless outcome == :endless
      end
    end.new
  end
  let(:check) do
    connection = cdp
    described_class.run("session", "<p>one</p>", connector: ->(_) { connection })
  end

  before do
    stub_const("#{described_class}::WATCH", 0.2)
    stub_const("#{described_class}::LOAD_LIMIT", 0.4)
    stub_const("#{described_class}::SETTLE_LIMIT", 0.6)
  end

  def thrown(text) = cdp.push("Runtime.exceptionThrown", "exceptionDetails" => { "text" => text })

  it "says what the page did, what is on it and how it looks, and presses nothing" do
    cdp.on["Fetch.fulfillRequest"] = -> { thrown("first") }
    expect(check).to include(loaded: true, errors: [], load_ms: be_an(Integer), javascript_errors: [{ "message" => "first" }],
                             requests_outside: [], warnings: [], picture: "PNG",
                             elements: [{ "test" => "Found 2 button(s)", "passed" => true, "count" => 2 }])
    expect(cdp).to be_closed
    expect(cdp.sent.map(&:first).grep(/\AInput\./)).to eq([])
  end

  it "gives the page as the work screen runs it, heard and sized before its first script" do
    check
    order = cdp.sent.map(&:first)
    expect(%w[Fetch.enable Page.addScriptToEvaluateOnNewDocument Emulation.setDeviceMetricsOverride Inspector.enable Runtime.enable Log.enable
              Audits.enable].map { |method| order.index(method) }).to all(be < order.index("Page.navigate"))
    expect(cdp.named("Emulation.setDeviceMetricsOverride")).to eq([{ width: 1280, height: 900, deviceScaleFactor: 1, mobile: false }])
    given = cdp.named("Fetch.fulfillRequest").first
    expect(Base64.decode64(given[:body])).to eq("<p>one</p>")
    expect(given[:responseHeaders]).to include(name: "Content-Security-Policy", value: Monadic::WorkScreen::AppPage::POLICY)
  end

  it "counts in a world the page has no part in" do
    check
    expect(cdp.named("Runtime.evaluate")).to eq([{ expression: described_class::COUNTS, returnByValue: true, silent: true, contextId: 7 }])
  end

  it "closes a dialog also while it waits for an answer" do
    cdp.on["Page.captureScreenshot"] = lambda do
      cdp.push("Page.javascriptDialogOpening", "type" => "alert")
      100.times { cdp.named("Page.handleJavaScriptDialog").any? ? break : sleep(0.01) }
      expect(cdp.named("Page.handleJavaScriptDialog")).to eq([{ accept: false }])
    end
    expect(check).to include(picture: "PNG", warnings: [{ "message" => "The page opened a dialog (alert), which was closed" }])
  end

  it "says that a page did not finish loading" do
    cdp.outcome = :endless
    expect(check).to include(loaded: false, errors: [include("did not finish loading")], javascript_errors: [])
    expect(check.keys & %i[elements picture load_ms]).to eq([])
  end

  it "says that a page stopped answering, with what was heard until then" do
    cdp.silent = "Runtime.evaluate"
    cdp.on["Fetch.fulfillRequest"] = -> { thrown("before") }
    expect(check).to include(loaded: true, errors: [include("stopped answering")], javascript_errors: [{ "message" => "before" }])
    expect(check.keys & %i[elements picture]).to eq([])
  end

  it "looks at a page that loaded itself again once it has been still" do
    again = false
    cdp.on["Fetch.fulfillRequest"] = -> { Thread.new { sleep 0.1; cdp.ask } unless again.tap { again = true } }
    expect(check).to include(errors: [], picture: "PNG")
    expect(cdp.named("Fetch.fulfillRequest").size).to eq(2)
  end

  it "does not look at a page that loads itself again and does not finish" do
    cdp.on["Fetch.fulfillRequest"] = lambda do
      Thread.new { sleep 0.1; cdp.outcome = :endless; cdp.ask } unless cdp.outcome
    end
    expect(check).to include(loaded: true, errors: [described_class::LEFT])
    expect(check.keys & %i[elements picture]).to eq([])
  end

  it "takes nothing it sees for the application's once the page left it" do
    cdp.on["Fetch.fulfillRequest"] = lambda do
      Thread.new { sleep 0.1; cdp.push("Page.frameNavigated", "frame" => { "id" => "window", "url" => cdp.address, "unreachableUrl" => "x" }) }
    end
    expect(check).to include(loaded: true, errors: [described_class::LEFT])
    expect(check.keys & %i[elements picture]).to eq([])
  end

  it "gives no picture of a page that became another while it was taken" do
    cdp.on["Page.captureScreenshot"] = -> { cdp.push("Page.frameNavigated", "frame" => { "id" => "window", "url" => cdp.address }) }
    expect(check).to include(errors: [described_class::LEFT])
    expect(check.keys & %i[elements picture]).to eq([])
  end

  it "does not take the page for the application again once it left it, whatever loads then" do
    cdp.on["Page.captureScreenshot"] = lambda do
      thrown("before")
      cdp.push("Page.frameNavigated", "frame" => { "id" => "window", "url" => "about:blank" })
      thrown("after")
      cdp.push("Page.javascriptDialogOpening", "type" => "alert")
      cdp.push("Fetch.requestPaused", "requestId" => "2", "resourceType" => "Document", "frameId" => "window",
                                      "request" => { "method" => "GET", "url" => "http://example.com/after" })
      cdp.push("Page.loadEventFired")
      cdp.push("Page.frameNavigated", "frame" => { "id" => "window", "url" => cdp.address })
      cdp.push("Page.loadEventFired")
    end
    expect(check).to include(errors: [described_class::LEFT], javascript_errors: [{ "message" => "before" }], requests_outside: [], warnings: [])
    expect(check.keys & %i[elements picture]).to eq([])
    expect(cdp.named("Page.handleJavaScriptDialog").size).to eq(1)
    expect(cdp.named("Fetch.failRequest").size).to eq(1)
  end

  it "tells what it found when only the picture or the count failed" do
    cdp.on["Fetch.fulfillRequest"] = -> { thrown("first") }
    cdp.failing = "Page.captureScreenshot"
    expect(check).to include(loaded: true, errors: [described_class::NO_PICTURE], javascript_errors: [{ "message" => "first" }],
                             elements: [include("count" => 2)])
    expect(check).not_to have_key(:picture)
  end

  [{ "result" => { "type" => "object" }, "exceptionDetails" => {} }, { "result" => { "value" => 3 } }].each do |answer|
    it "does not say that nothing is on a page that was not counted (#{answer.keys.join(", ")})" do
      cdp.counts = answer
      expect(check).to include(errors: [described_class::NOT_COUNTED], picture: "PNG")
      expect(check).not_to have_key(:elements)
    end
  end

  it "says that the page crashed, with what was heard until then" do
    cdp.on["Page.captureScreenshot"] = lambda do
      thrown("before")
      cdp.push("Inspector.targetCrashed")
    end
    expect(check).to include(loaded: true, errors: [described_class::CRASHED], javascript_errors: [{ "message" => "before" }])
    expect(check.keys & %i[elements picture]).to eq([])
  end

  it "says that the page crashed when it stopped answering for that" do
    cdp.on["Page.captureScreenshot"] = lambda do
      cdp.push("Inspector.targetCrashed")
      sleep 0.2
    end
    cdp.silent = "Page.captureScreenshot"
    expect(check).to include(errors: [described_class::CRASHED])
  end

  it "does not wait for a page that crashed before it loaded" do
    cdp.outcome = :endless
    cdp.on["Fetch.fulfillRequest"] = -> { cdp.push("Inspector.targetCrashed") }
    expect(check).to include(loaded: false, errors: [described_class::CRASHED])
  end

  it "does not say that there was nothing when it could not read what the page said" do
    allow_any_instance_of(Monadic::WorkScreen::CheckFindings).to receive(:take).and_raise(ArgumentError)
    expect(check).to eq(errors: [described_class::CUT])
  end

  it "does not say that there was nothing when the browser went away" do
    cdp.on["Page.captureScreenshot"] = -> { cdp.close }
    expect(check).to eq(loaded: true, load_ms: check[:load_ms], errors: [described_class::CUT])
  end

  it "does not say that there was nothing when the browser went away at the end" do
    cdp.on[:collected] = -> { cdp.close }
    expect(check).to include(picture: "PNG", errors: [described_class::CUT])
    expect(check.keys & %i[javascript_errors requests_outside warnings]).to eq([])
  end

  it "does not say whether a page loads when the browser went away before" do
    cdp.on["Fetch.fulfillRequest"] = -> { cdp.close }
    expect(check).to eq(errors: [described_class::CUT])
  end

  %w[Target.createBrowserContext Fetch.enable Page.addScriptToEvaluateOnNewDocument Audits.enable].each do |step|
    it "does not run when #{step} is refused" do
      cdp.failing = step
      expect { check }.to raise_error(described_class::Unavailable)
      expect(cdp.named("Page.navigate")).to eq([])
      expect(cdp).to be_closed
    end
  end

  it "does not wait for a browser that takes too long to be made ready" do
    stub_const("#{described_class}::SETUP_LIMIT", 0.2)
    cdp.on["Fetch.enable"] = -> { sleep 5 }
    begun = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expect { check }.to raise_error(described_class::Unavailable)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - begun).to be < 3
    expect(cdp).to be_closed
  end

  it "does not run in a browser that lets WebRTC past the proxy, or for a page too large" do
    cdp.switches = []
    expect { check }.to raise_error(described_class::Unavailable)
    large = "x" * (Monadic::WorkScreen::SealedPage::HTML_LIMIT + 1)
    expect { described_class.run("session", large, connector: ->(_) { raise "connected" }) }.to raise_error(described_class::Unavailable, /too large/)
  end
end

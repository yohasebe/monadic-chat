# frozen_string_literal: true

require_relative "../../spec_helper"
require "json"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/shared_tools/browser_tools"
require_relative "../../support/tool_offer_connection"

# The AI's steps on the chat's browser: what each refuses, what it sends to
# the browser (a CDP connection the test answers for), and what the model
# is told.
RSpec.describe MonadicSharedTools::BrowserTools do
  let(:tools) { described_class }
  let(:pc) { Monadic::WorkScreen::PageControls }
  let(:guard) { MonadicSharedTools::BrowserGuard }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:epoch) { Monadic::Workspace::Chats.epoch(chat) }
  let(:request_id) { Monadic::Workspace::Ids.generate(:request) }
  let(:session) { { chat_id: chat, messages: [], parameters: { "app_name" => "SpecApp" } } }
  let(:caller) { caller_for(request_id) }
  let(:view) { MonadicSharedTools::BrowserOwner::View.new(chat, epoch, 4, "sess-1", "W1") }
  let(:page_url) { "https://shop.example.com/cart?id=42#top" }
  let(:readings) { [] }
  let(:events_after_press) { [] }
  let(:cdps) { [] }
  let(:connector) { ->(_url, _limit, _close_by) { FakePageCdp.new(self).tap { |c| cdps << c } } }

  def caller_for(request, voice: nil)
    Monadic::Workbench::Caller.new(chat_id: chat, epoch: epoch, request_id: request, session: session, tab: "tab-1",
                                   generation: 1, voice: voice)
  end

  # A CDP connection that answers as the browser would.
  class FakePageCdp
    attr_reader :commands

    def initialize(spec)
      @spec = spec
      @commands = []
      @events = []
    end

    def command(method, params = {}, session_id: nil, timeout: 10)
      @commands << [method, params, session_id]
      case method
      when "Target.attachToTarget" then { "sessionId" => "S1" }
      when "Page.getFrameTree" then { "frameTree" => { "frame" => { "id" => "F1", "loaderId" => @spec.document_id }.compact } }
      when "Page.createIsolatedWorld" then { "executionContextId" => 77 }
      when "Runtime.evaluate" then { "result" => { "value" => @spec.next_reading } }
      when "Target.getTargetInfo" then { "targetInfo" => { "url" => @spec.page_url, "title" => "Cart\nExample" } }
      when "Page.getLayoutMetrics" then @spec.metrics
      when "Page.getNavigationHistory" then @spec.history
      when "Input.dispatchMouseEvent"
        @events.concat(@spec.events_after_press.map { |e| e.merge("sessionId" => "S1") }) if params[:type] == "mouseReleased"
        {}
      else {}
      end
    end

    def next_event(_timeout)
      @events.shift
    end

    def closed?
      false
    end

    def close(limit:); end

    def methods_sent
      @commands.map(&:first)
    end

    def mouse(type)
      @commands.select { |m, p, _| m == "Input.dispatchMouseEvent" && p[:type] == type }.map { |_, p, _| p }
    end
  end

  # The document the browser's window holds (another after a reload).
  def document_id
    defined?(@document_id) ? @document_id : "L1"
  end

  def next_reading
    readings.size > 1 ? readings.shift : readings.first
  end

  def metrics
    { "cssVisualViewport" => { "pageX" => 0, "pageY" => 0, "clientWidth" => 1000, "clientHeight" => 600 },
      "cssContentSize" => { "width" => 1000, "height" => 3000 }, "contentSize" => { "width" => 1000 } }
  end

  def history
    { "currentIndex" => 1, "entries" => [{ "id" => 1, "url" => "http://192.168.1.10/admin" },
                                         { "id" => 2, "url" => "https://example.com/" },
                                         { "id" => 3, "url" => "https://example.com/next" }] }
  end

  def view_of(*entries)
    { "view" => { "w" => 1000, "h" => 600 }, "controls" => entries }
  end

  def link(text, href: "https://example.com/next", x: 100, y: 100, **rest)
    { "text" => text, "kind" => "link", "x" => x, "y" => y, "w" => 80, "h" => 20, "href" => href }
      .merge(rest.transform_keys(&:to_s))
  end

  def button(text, x: 300, y: 200)
    { "text" => text, "kind" => "button", "x" => x, "y" => y, "w" => 60, "h" => 30 }
  end

  def press(text, kind: nil, occurrence: nil, by: caller)
    tools.press(text, kind, occurrence, by, connector: connector)
  end

  include ToolOfferConnection

  # The user's next message after the reply, sent with the chip's offer id.
  def accept(offer_id, message_text = "Press it.")
    reply = { "mid" => "reply1", "role" => "assistant" }
    chip = Monadic::BrowserPress.reply_kept(chat_id: chat, request_id: request_id, reply: reply)
    session[:messages] << reply
    next_request = Monadic::Workspace::Ids.generate(:request)
    Monadic::BrowserPress.receive(session, chat_id: chat, offer_id: offer_id || chip["offer_id"], request_id: next_request,
                                           message: { "mid" => "user2", "text" => message_text }, offered: true,
                                           tab: ToolOfferConnection::TAB, generation: @offer_generation)
    [chip, next_request]
  end

  def all_params(cdp)
    JSON.generate(cdp.commands.map { |m, p, _| [m, p] })
  end

  before do
    stub_const("Monadic::WorkScreen::PageControls::QUIET", 0.01)
    stub_const("MonadicSharedTools::BrowserTools::SCROLL_PAUSE", 0) if defined?(MonadicSharedTools::BrowserTools::SCROLL_PAUSE)
    stub_const("Monadic::WorkScreen::PageControls::SCROLL_PAUSE", 0)
    allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
    allow(WebSocketHelper).to receive(:live_generation).with("tab-1").and_return(1)
    allow(WebSocketHelper).to receive(:live_session).with("tab-1").and_return({ chat_id: chat })
    allow(WebSocketHelper).to receive(:live_tabs_for_chat).and_return([])
    allow(MonadicSharedTools::BrowserOwner).to receive(:view).with(chat).and_return(view)
    allow(guard).to receive(:required?).and_return(true)
    allow(guard).to receive(:attach).and_return(true)
    allow(guard).to receive(:local_page?).and_return(false)
    allow(guard).to receive(:settle).and_return(true)
    allow(guard).to receive(:mark).and_return(0)
    tools.reset!
    Monadic::BrowserPress.clear!
    Monadic::BrowserPress::Live.clear!
    MonadicSharedTools::BrowserOperator.forget(chat)
  end

  after { tools.host = nil }

  describe "a link" do
    it "is pressed at its centre with three mouse events and no keys, as the AI, from a constant script" do
      readings.replace([view_of(link("Next page"))])
      actors = []
      allow(guard).to receive(:attach) { actors << guard.actor(chat); true }
      result = press("next  PAGE")

      cdp = cdps.first
      expect(result).to include(success: true, address: "https://shop.example.com/cart", title: "Cart Example",
                                pressed: { kind: "link", text: "Next page" })
      expect(actors).to eq([:agent])
      expect(cdp.mouse("mouseMoved").size + cdp.mouse("mousePressed").size + cdp.mouse("mouseReleased").size).to eq(3)
      expect(cdp.mouse("mousePressed").first.values_at(:x, :y)).to eq([140, 110])
      allowed = pc::METHODS + Monadic::WorkScreen::History::METHODS
      expect(cdp.methods_sent - allowed).to be_empty
      expect(cdp.methods_sent).not_to include("Input.dispatchKeyEvent", "Input.insertText", "Runtime.callFunctionOn")
      evaluations = cdp.commands.select { |m, _, _| m == "Runtime.evaluate" }.map { |_, p, _| p }
      expect(evaluations.map { |p| p[:expression] }.uniq).to eq([pc::EXPRESSION])
      expect(evaluations.map { |p| p[:contextId] }.uniq).to eq([77])
      expect(all_params(cdp)).not_to include("next  PAGE")
    end

    it "denies downloads and closes the file chooser before the press" do
      readings.replace([view_of(link("Next"))])
      press("Next")
      sent = cdps.first.methods_sent
      first_press = sent.index("Input.dispatchMouseEvent")
      expect(sent.index("Browser.setDownloadBehavior")).to be < first_press
      expect(sent.index("Page.setInterceptFileChooserDialog")).to be < first_press
      expect(cdps.first.commands.find { |m, _, _| m == "Browser.setDownloadBehavior" }[1]).to eq({ behavior: "deny" })
    end

    it "accepts an alert and dismisses a confirm, a prompt and a leave-page dialog that the press opens" do
      readings.replace([view_of(link("Next"))])
      events_after_press.replace(%w[alert confirm prompt beforeunload].map do |type|
        { "method" => "Page.javascriptDialogOpening", "params" => { "type" => type } }
      end)
      result = press("Next")
      answers = cdps.first.commands.select { |m, _, _| m == "Page.handleJavaScriptDialog" }.map { |_, p, _| p[:accept] }
      expect(answers).to eq([true, false, false, false])
      expect(result[:dialog]).to eq("closed")
    end

    it "is not pressed when its address is local, private or Monadic Chat's own, nor when it is not a web page" do
      ["http://192.168.1.10/admin", "http://localhost:4567/", "http://selenium_service:4444/", "http://10.0.0.1/"].each do |href|
        cdps.clear
        readings.replace([view_of(link("Admin", href: href))])
        expect(press("Admin")[:error_code]).to eq("blocked_address"), href
        expect(cdps.first.mouse("mousePressed")).to be_empty
      end
      readings.replace([view_of(link("Mail us", href: "mailto:a@example.com"))])
      expect(press("Mail us")[:error_code]).to eq("not_pressable")
    end

    it "answers blocked_address when the watch stopped the page the press led to" do
      readings.replace([view_of(link("Next"))])
      marks = [0, 1]
      allow(guard).to receive(:mark) { marks.shift || 1 }
      result = press("Next")
      expect(cdps.first.mouse("mousePressed").size).to eq(1)
      expect(result).to include(success: false, error_code: "blocked_address")
    end

    it "is opened through open_in_browser's path when it opens a new window" do
      readings.replace([view_of(link("Docs", href: "https://docs.example.com/x", newWindow: true))])
      opener = double(open_page: { success: true, page_info: { url: "https://docs.example.com/x?a=1", title: "Docs" } })
      tools.host = opener
      allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
      result = press("Docs")
      expect(opener).to have_received(:open_page).with("https://docs.example.com/x")
      expect(cdps.first.mouse("mousePressed")).to be_empty
      expect(result).to include(success: true, address: "https://docs.example.com/x", navigated: true)
    end

    it "is pressed only when it is in the same place when read again (8 pixels)" do
      readings.replace([view_of(link("Next", x: 100)), view_of(link("Next", x: 109))])
      expect(press("Next")[:error_code]).to eq("page_changed")
      expect(cdps.first.mouse("mousePressed")).to be_empty

      readings.replace([view_of(link("Next", x: 100)), view_of(link("Next", x: 108))])
      expect(press("Next")[:success]).to be(true)
    end

    it "is matched exactly: a longer text is not pressed, and candidates come back as data" do
      readings.replace([view_of(link("Sign up now"), button("Sign in"))])
      result = press("Sign up")
      expect(result).to include(success: false, error_code: "not_found")
      expect(result[:candidates].first).to eq({ text: "Sign up now", kind: "link", occurrence: 1, position: "top" })
      expect(result[:candidates_note]).to eq(described_class::DATA_NOTE)
      expect(result.to_s).not_to include("example.com/next")
      expect(cdps.first.mouse("mousePressed")).to be_empty
    end
  end

  describe "a button" do
    it "is offered, not pressed, without the user's agreement" do
      readings.replace([view_of(button("Delete account"))])
      result = press("Delete account")
      expect(result).to include(status: "press_offered", offered: { kind: "button", text: "Delete account" })
      expect(cdps.first.mouse("mousePressed")).to be_empty
      expect(Monadic::Workbench::Focus.succeeded?(result)).to be(false)
      chip = Monadic::BrowserPress.reply_kept(chat_id: chat, request_id: request_id, reply: { "mid" => "r1" })
      expect(chip).to include("type" => "browser_press_offer", "text" => "Delete account", "kind" => "button")
      expect(chip["offer_id"]).to match(Monadic::BrowserPress::ID)
    end

    it "is pressed once in the turn of the message that accepted it, after it is found again" do
      readings.replace([view_of(button("Subscribe"))])
      press("Subscribe")
      _chip, next_request = accept(nil)
      by = caller_for(next_request)

      result = press("subscribe", by: by)
      expect(result).to include(success: true, pressed: { kind: "button", text: "Subscribe" })
      expect(cdps.last.mouse("mousePressed").size).to eq(1)

      again = press("Subscribe", by: by)
      expect(again[:status]).to eq("press_offered")
      expect(cdps.last.mouse("mousePressed")).to be_empty
    end

    it "is not pressed when the page changed after the user agreed" do
      readings.replace([view_of(button("Subscribe"))])
      press("Subscribe")
      _chip, next_request = accept(nil)
      allow(self).to receive(:page_url).and_return("https://shop.example.com/other")
      expect(press("Subscribe", by: caller_for(next_request))[:error_code]).to eq("page_changed")
      expect(cdps.last.mouse("mousePressed")).to be_empty
    end

    it "is not pressed with an acceptance the page did not send for that reply" do
      readings.replace([view_of(button("Subscribe"))])
      press("Subscribe")
      _chip, next_request = accept("bp_#{'0' * 32}")
      expect(press("Subscribe", by: caller_for(next_request))[:status]).to eq("press_offered")
      expect(cdps.last.mouse("mousePressed")).to be_empty
    end

    it "is not pressed in the turn that offered it, nor another button in the accepted turn" do
      readings.replace([view_of(button("Subscribe"), button("Buy now", y: 400))])
      press("Subscribe")
      expect(press("Subscribe")[:status]).to eq("press_offered")
      _chip, next_request = accept(nil)
      expect(press("Buy now", by: caller_for(next_request))[:error_code]).to eq("other_press_agreed")
      expect(cdps.map { |c| c.mouse("mousePressed").size }.sum).to eq(0)
    end

    it "is refused in a live conversation whose page cannot be asked" do
      readings.replace([view_of(button("Subscribe"))])
      expect(press("Subscribe", by: caller_for(request_id, voice: true))[:error_code]).to eq("button_in_voice")
      expect(Monadic::BrowserPress::STORE.find(chat)).to be_nil
      expect(Monadic::BrowserPress::Live.find(chat)).to be_nil
    end
  end

  describe "a button in a live conversation" do
    let(:live) { Monadic::BrowserPress::Live }
    let(:bridge) { { turn: { n: 3 } } }
    let(:voice) { caller_for(request_id, voice: true) }
    let(:told) { [] }

    before do
      allow(WebSocketHelper).to receive(:send_to_live_connection) do |tab, json, chat_id:|
        told << [tab, JSON.parse(json), chat_id]
        true
      end
      readings.replace([view_of(button("Subscribe"), button("Buy now", y: 400))])
    end

    def offer_it(text = "Subscribe")
      tools.press(text, nil, nil, voice, connector: connector, live: bridge)
    end

    def agreed(offer, still: nil)
      tools.press_agreed(offer, caller_for(Monadic::Workspace::Ids.generate(:request), voice: true), still: still,
                                                                                                    connector: connector)
    end

    it "is asked about on the page of the conversation, and nothing is pressed" do
      result = offer_it
      expect(result).to include(status: "press_offered", offered: { kind: "button", text: "Subscribe" })
      expect(cdps.last.mouse("mousePressed")).to be_empty
      offer = live.find(chat)
      expect(offer.target.to_h).to eq(text: "Subscribe", kind: "button", occurrence: 1, address: page_url)
      expect([offer.tab, offer.generation, offer.browser, offer.window, offer.document, offer.turn])
        .to eq(["tab-1", 1, 4, "W1", "L1", 3])
      expect(offer.bridge).to equal(bridge)
      expect(told).to eq([["tab-1", { "type" => "work_screen", "event" => "press_offer", "browser" => 4,
                                      "offer_id" => offer.id, "text" => "Subscribe", "host" => "shop.example.com",
                                      "seconds" => 60 }, chat]])
      expect(Monadic::BrowserPress::STORE.find(chat)).to be_nil
    end

    it "is not offered when the page could not be told, or the document has no name" do
      allow(WebSocketHelper).to receive(:send_to_live_connection).and_return(false)
      expect(offer_it[:error_code]).to eq("page_not_connected")
      expect(live.find(chat)).to be_nil

      @document_id = nil
      expect(offer_it[:error_code]).to eq("button_in_voice")
      expect(live.find(chat)).to be_nil
    end

    it "is not offered on a connection that is not the tab's now" do
      reconnect!
      expect(offer_it[:error_code]).to eq("page_not_connected")
      expect(told).to be_empty
    end

    it "is pressed once for the offer claimed, where the page shows it now" do
      offer_it
      offer = live.claim(chat, live.find(chat).id, tab: "tab-1", generation: 1)
      readings.replace([view_of(button("Subscribe", x: 320, y: 240), button("Buy now", y: 400))])
      result = agreed(offer)
      expect(result).to include(success: true, pressed: { kind: "button", text: "Subscribe" })
      expect(cdps.last.mouse("mousePressed").map { |p| [p[:x], p[:y]] }).to eq([[350, 255]])
      expect(live.claim(chat, offer.id, tab: "tab-1", generation: 1)).to be_nil
    end

    it "is not pressed when the window holds another document, page or browser, or the button is gone" do
      offer_it
      offer = live.claim(chat, live.find(chat).id, tab: "tab-1", generation: 1)

      @document_id = "L2"
      expect(agreed(offer)[:error_code]).to eq("page_changed")
      @document_id = "L1"

      offer.target.address = "https://shop.example.com/other"
      expect(agreed(offer)[:error_code]).to eq("page_changed")
      offer.target.address = page_url

      offer.browser = 5
      expect(agreed(offer)[:error_code]).to eq("page_changed")
      offer.browser = 4

      offer.window = "W2"
      expect(agreed(offer)[:error_code]).to eq("page_changed")
      offer.window = "W1"

      readings.replace([view_of(link("Subscribe"), button("Buy now", y: 400))])
      expect(agreed(offer)[:error_code]).to eq("page_changed")
      expect(cdps.map { |c| c.mouse("mousePressed").size }.sum).to eq(0)
    end

    it "is not pressed when the conversation ended while the browser was waited for" do
      offer_it
      offer = live.claim(chat, live.find(chat).id, tab: "tab-1", generation: 1)
      expect(agreed(offer, still: -> { false })[:error_code]).to eq("press_stopped")
      expect(cdps.last.mouse("mousePressed")).to be_empty
    end

    it "is not offered again after the user set it aside, until they have spoken" do
      live.set_aside!(bridge, Monadic::BrowserPress::Target.new(text: " subscribe ", kind: "button", occurrence: 1,
                                                                address: page_url))
      expect(offer_it[:error_code]).to eq("press_set_aside")
      expect(offer_it("Buy now")[:status]).to eq("press_offered")
      bridge[:turn] = { n: 4 }
      expect(offer_it[:error_code]).to eq("press_set_aside")
      bridge[:spoken_n] = 4
      expect(offer_it[:status]).to eq("press_offered")
    end

    it "is offered no more once the session has asked OFFERS times" do
      live::OFFERS.times { expect(offer_it[:status]).to eq("press_offered") }
      expect(bridge[:press_offers]).to eq(live::OFFERS)
      told.clear
      expect(offer_it("Buy now")[:error_code]).to eq("press_offer_limit")
      expect(told).to be_empty
    end

    it "presses the one of several with the same text that was offered" do
      readings.replace([view_of(button("Delete", y: 100), button("Delete", y: 300))])
      tools.press("Delete", "button", 2, voice, connector: connector, live: bridge)
      offer = live.claim(chat, live.find(chat).id, tab: "tab-1", generation: 1)
      expect(offer.target.occurrence).to eq(2)
      agreed(offer)
      expect(cdps.last.mouse("mousePressed").map { |p| p[:y] }).to eq([315])
    end
  end

  describe "every step" do
    it "is refused while the user operates the browser, without reserving it" do
      allow(MonadicSharedTools::BrowserOperator).to receive(:operating?).with(chat).and_return(true)
      expect(MonadicSharedTools::BrowserOperator).not_to receive(:reserve)
      %i[press scroll history].each do |step|
        result = step == :press ? press("Next") : tools.public_send(step, step == :scroll ? "down" : "back", *([nil] if step == :scroll), caller, connector: connector)
        expect(result[:error_code]).to eq("user_operating")
      end
      expect(tools.open("https://example.com/", caller)[:error_code]).to eq("user_operating")
      expect(cdps).to be_empty
    end

    it "is refused on a page the user opened on a local address, before anything is sent" do
      allow(guard).to receive(:local_page?).with(chat).and_return(true)
      readings.replace([view_of(link("Next"))])
      expect(press("Next")[:error_code]).to eq("local_page")
      expect(tools.scroll("down", nil, caller, connector: connector)[:error_code]).to eq("local_page")
      expect(cdps).to be_empty
    end

    it "is refused past #{described_class::STEP_LIMIT} in one reply" do
      readings.replace([view_of(link("Next"))])
      described_class::STEP_LIMIT.times { expect(tools.scroll("down", nil, caller, connector: connector)[:success]).to be(true) }
      expect(tools.scroll("down", nil, caller, connector: connector)[:error_code]).to eq("step_limit")
      expect(tools.scroll("down", nil, caller_for(Monadic::Workspace::Ids.generate(:request)), connector: connector)[:success]).to be(true)
    end

    it "is refused where there is no work screen" do
      allow(Monadic::WorkScreen).to receive(:available?).and_return(false)
      expect(press("Next")[:error_code]).to eq("browser_unavailable")
      expect(cdps).to be_empty
    end

    it "tells the model only the address without its query or fragment, the title and fixed words" do
      readings.replace([view_of(link("Next"))])
      result = press("Next")
      expect(result.keys).to contain_exactly(:success, :address, :title, :pressed, :navigated, :note)
      expect(result[:address]).to eq("https://shop.example.com/cart")
      expect(result.to_s).not_to include("id=42", "#top", "example.com/next")
    end

    it "logs nothing of the page" do
      readings.replace([view_of(link("Secret plans"))])
      logged = []
      allow(Monadic::Utils::ExtraLogger).to receive(:log) { |*args, &block| logged << (block ? block.call : args.join) }
      press("Secret plans")
      press("Missing")
      expect(logged.join).not_to include("Secret", "shop.example.com", "example.com/next")
    end

    it "fails with a fixed code and fixed words, never the browser's" do
      allow(connector).to receive(:call).and_raise(Monadic::WorkScreen::Cdp::Error, "net::ERR_FAILED at https://x.example/")
      result = press("Next")
      expect(result).to eq(success: false, error_code: "browser_unavailable",
                           error: described_class::FAILURES.fetch("browser_unavailable"))
    end
  end

  describe "scrolling" do
    it "turns the wheel at the centre and says where the view is" do
      result = tools.scroll("down", "half", caller, connector: connector)
      wheel = cdps.first.mouse("mouseWheel")
      expect(wheel.map { |p| p.values_at(:x, :y, :deltaY) }).to eq([[500, 300, 300.0]])
      expect(result[:scroll]).to eq({ top: 0, height: 3000, view: 600 })
      expect(tools.scroll("sideways", nil, caller, connector: connector)[:error_code]).to eq("invalid_argument")
    end
  end

  describe "the history" do
    it "goes to a public entry and not to one on a local address" do
      result = tools.history("forward", caller, connector: connector)
      expect(result[:success]).to be(true)
      expect(cdps.first.commands.find { |m, _, _| m == "Page.navigateToHistoryEntry" }[1]).to eq({ entryId: 3 })

      result = tools.history("back", caller, connector: connector)
      expect(result[:error_code]).to eq("history_blocked")
      expect(cdps.last.methods_sent).not_to include("Page.navigateToHistoryEntry")
    end
  end

  describe "opening an address" do
    it "refuses what is not a web address and starts the browser's services when they are not running" do
      expect(tools.open("javascript:alert(1)", caller)[:error_code]).to eq("invalid_address")
      allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(false)
      allow(Monadic::Utils::ContainerDependencies).to receive(:start_service_async)
      expect(tools.open("https://example.com/", caller)[:error_code]).to eq("browser_starting")
    end

    it "opens through the address bar's path and says only the address and title" do
      allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
      tools.host = double(open_page: { success: true, page_info: { url: "https://example.com/p?token=abc", title: "P" } })
      expect(tools.open("https://example.com/p?token=abc", caller))
        .to eq(success: true, address: "https://example.com/p", title: "P", note: described_class::LOOK_NOTE)
      tools.host = double(open_page: { success: false, error_code: "blocked_address", error: "no" })
      expect(tools.open("http://10.0.0.1/", caller)[:error_code]).to eq("blocked_address")
    end
  end

  describe "the tab brought forward" do
    it "is the Browser tab after each step that succeeded, and none after a refusal" do
      board = instance_double(Monadic::Workbench::Board)
      allow(Monadic::Workbench::Board).to receive(:existing).with(chat).and_return(board)
      allow(Monadic::Workbench::Desk).to receive(:for_session).and_return(Monadic::Workbench::Desk::DEFAULTS)
      allow(Monadic::Workbench::Channel).to receive(:changed)
      allow(board).to receive(:focus!).and_return(true)
      described_class::NAMES.each do |name|
        expect(Monadic::Workbench::Focus.after_tool(caller, name, {}, { success: true, address: "https://e.com/" })).to be(true)
        expect(Monadic::Workbench::Focus.after_tool(caller, name, {}, tools.failure("not_found"))).to be(false)
      end
      expect(Monadic::Workbench::Focus.after_tool(caller, "press_in_browser", {}, { status: "press_offered" })).to be(false)
      expect(board).to have_received(:focus!).with(hash_including(area: Monadic::Workbench::Area::BROWSER)).exactly(4).times
    end
  end
end

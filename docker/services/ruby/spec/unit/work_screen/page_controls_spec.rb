# frozen_string_literal: true

require_relative "../../spec_helper"
require_relative "../../../lib/monadic/work_screen/page_controls"

# What the AI's browser steps may send, how the page's links and buttons
# are read, and how the text the model gives is matched.
RSpec.describe Monadic::WorkScreen::PageControls do
  let(:pc) { described_class }
  let(:matching) { described_class::Matching }

  def evaluate_params(expression: pc::EXPRESSION, context: 7)
    { expression: expression, contextId: context, returnByValue: true, awaitPromise: false, silent: true,
      timeout: pc::EVALUATE_LIMIT }
  end

  def refused?(method, params, world: 7)
    pc.checked!(method, params, world: world)
    false
  rescue described_class::Refused
    true
  end

  def control(text, kind: "link", x: 10, y: 10, w: 100, h: 20, href: "https://example.com/a", **rest)
    entry = { "text" => text, "kind" => kind, "x" => x, "y" => y, "w" => w, "h" => h }
    entry["href"] = href if kind == "link"
    entry.merge(rest.transform_keys(&:to_s))
  end

  def reading(*entries, width: 1000, height: 600)
    matching.reading({ "result" => { "value" => { "view" => { "w" => width, "h" => height }, "controls" => entries } } })
  end

  describe "the script" do
    it "is one constant, run with no arguments" do
      expect(pc::EXPRESSION).to be_frozen
      expect(pc::EXPRESSION).to eq("#{pc::CONTROLS}()")
      expect(pc::CONTROLS).to start_with("(function () {").and end_with("})")
      expect(refused?(pc::EVALUATE, evaluate_params)).to be(false)
    end

    it "refuses an expression built with anything else" do
      with_text = "#{pc::CONTROLS}(\"Sign up\")"
      [with_text, "#{pc::EXPRESSION} + 'x'", "#{pc::EXPRESSION};document.forms[0].submit()", "Sign up", ""].each do |expression|
        expect(refused?(pc::EVALUATE, evaluate_params(expression: expression))).to be(true), expression
      end
    end

    it "runs only in the isolated world made on this connection" do
      expect(refused?(pc::EVALUATE, evaluate_params(context: 8))).to be(true)
      expect(refused?(pc::EVALUATE, evaluate_params.except(:contextId))).to be(true)
      expect(refused?(pc::EVALUATE, evaluate_params, world: nil)).to be(true)
      expect(refused?(pc::EVALUATE, evaluate_params.merge(returnByValue: false))).to be(true)
    end

    it "makes its world with fixed values, without universal access" do
      world = { frameId: "F1", worldName: pc::WORLD_NAME, grantUniveralAccess: false }
      expect(refused?(pc::WORLD, world)).to be(false)
      expect(refused?(pc::WORLD, world.merge(grantUniveralAccess: true))).to be(true)
      expect(refused?(pc::WORLD, world.merge(worldName: "main"))).to be(true)
    end

    it "sends no call on an object and nothing by object id" do
      %w[Runtime.callFunctionOn Runtime.compileScript Runtime.runScript DOM.resolveNode Page.addScriptToEvaluateOnNewDocument
         Page.navigate Input.dispatchKeyEvent Input.insertText Input.imeSetComposition].each do |method|
        expect(pc::METHODS).not_to include(method)
        expect(refused?(method, {})).to be(true), method
      end
    end
  end

  describe "the commands" do
    it "has no keyboard input among them" do
      key = { type: "keyDown", key: "Enter", code: "Enter", windowsVirtualKeyCode: 13, modifiers: 0, text: "\r" }
      expect(refused?("Input.dispatchKeyEvent", key)).to be(true)
      expect(refused?("Input.insertText", { text: "hello" })).to be(true)
      expect(pc::METHODS & [Monadic::WorkScreen::Input::KEY, Monadic::WorkScreen::Input::TEXT]).to be_empty
    end

    it "takes only a left click's three events and wheel turns of the mouse" do
      base = { x: 10, y: 20, modifiers: 0, button: "left", clickCount: 1 }
      expect(refused?(pc::MOUSE, base.merge(type: "mousePressed", buttons: 1))).to be(false)
      expect(refused?(pc::MOUSE, base.merge(type: "mousePressed", buttons: 1, button: "right"))).to be(true)
      expect(refused?(pc::MOUSE, base.merge(type: "mousePressed", buttons: 1, clickCount: 2))).to be(true)
      expect(refused?(pc::MOUSE, base.merge(type: "mousePressed", buttons: 1, deltaY: 3))).to be(true)
      expect(refused?(pc::MOUSE, { type: "mouseWheel", x: 1, y: 1, modifiers: 0, deltaX: 0, deltaY: 400 })).to be(false)
      expect(refused?(pc::MOUSE, { type: "mouseWheel", x: 1, y: 1, modifiers: 0, deltaX: 0, deltaY: 99_999 })).to be(true)
    end

    it "denies downloads, closes the file chooser and answers dialogs only with fixed values" do
      expect(refused?(pc::DOWNLOADS, { behavior: "deny" })).to be(false)
      expect(refused?(pc::DOWNLOADS, { behavior: "allow" })).to be(true)
      expect(refused?(pc::DOWNLOADS, { behavior: "deny", downloadPath: "downloads" })).to be(true)
      expect(refused?(pc::CHOOSER, { enabled: true, cancel: true })).to be(false)
      expect(refused?(pc::CHOOSER, { enabled: false, cancel: true })).to be(true)
      expect(refused?(pc::DIALOG, { accept: false })).to be(false)
      expect(refused?(pc::DIALOG, { accept: true, promptText: "yes" })).to be(true)
    end

    it "takes exactly each method's parameters" do
      expect(refused?(pc::INFO, { targetId: "W1" })).to be(false)
      expect(refused?(pc::INFO, { targetId: "W1", extra: 1 })).to be(true)
      expect(refused?(pc::ATTACH, { targetId: "W1", flatten: false })).to be(true)
    end
  end

  describe "the controls read" do
    it "takes only the shape the script gives" do
      expect(reading(control("Next")).controls.map(&:text)).to eq(["Next"])
      expect(reading(control("Next", "onclick" => "x")).controls).to be_empty
      expect(reading(control("x" * 201)).controls).to be_empty
      expect(reading(control("Next", href: "h" * 2001)).controls).to be_empty
      expect(reading(control("Next", kind: "script")).controls).to be_empty
      expect(matching.reading({ "exceptionDetails" => {}, "result" => {} }).controls).to be_empty
      expect(matching.reading("nonsense").controls).to be_empty
    end

    it "takes a link to a web page as a link, and anything else as a button or as not pressable" do
      kinds = reading(control("A"), control("B", href: "javascript:void(0)"), control("C", href: "mailto:a@example.com"),
                      control("D", download: true), control("E", kind: "button")).controls.map(&:kind)
      expect(kinds).to eq(%w[link button other button button])
    end
  end

  describe "matching" do
    it "compares after NFKC, collapsed white space and case folding" do
      expect(matching.normalize("  ＳＩＧＮ　\n up ")).to eq("sign up")
      expect(matching.normalize("STRASSE")).to eq(matching.normalize("Straße"))
    end

    it "matches exactly, never a part of the text" do
      controls = reading(control("Sign up now"), control("Sign"), control("Sign up for news", kind: "button")).controls
      expect { matching.resolve(controls, "Sign up") }.to raise_error(described_class::Failed) { |e| expect(e.code).to eq("not_found") }
      expect(matching.resolve(controls, "sign UP now").first.text).to eq("Sign up now")
    end

    it "presses the n-th of several, and refuses several without occurrence" do
      controls = reading(control("More", href: "https://example.com/1"), control("More", href: "https://example.com/2")).controls
      expect { matching.resolve(controls, "More") }.to raise_error(described_class::Failed) { |e| expect(e.code).to eq("ambiguous") }
      found, nth = matching.resolve(controls, "More", occurrence: 2)
      expect([found.href, nth]).to eq(["https://example.com/2", 2])
      expect { matching.resolve(controls, "More", occurrence: 3) }.to raise_error(described_class::Failed)
    end

    it "takes several links to the same address as one" do
      controls = reading(control("Home"), control("Home", y: 300)).controls
      expect(matching.resolve(controls, "Home")).to eq([controls.first, 1])
    end

    it "narrows by kind when it is given" do
      controls = reading(control("Search"), control("Search", kind: "button")).controls
      expect(matching.resolve(controls, "Search", kind: "button").first.kind).to eq("button")
    end

    it "shows at most ten candidates as data: text, kind, occurrence and place, no address or box" do
      entries = Array.new(15) { |i| control("Item #{i}", y: i * 30) } + [control("y" * 200, kind: "button", y: 500)]
      candidates = matching.candidates(reading(*entries), "Item 1")
      expect(candidates.size).to eq(pc::CANDIDATES)
      candidates.each do |c|
        expect(c.keys).to contain_exactly(:text, :kind, :occurrence, :position)
        expect(c[:text].length).to be <= pc::TEXT_CHARS
      end
      expect(candidates.first[:text]).to eq("Item 1")
      expect(candidates.to_s).not_to include("example.com")
    end

    it "finds the same control again only within 8 pixels" do
      before = reading(control("Go", x: 100, y: 100, w: 40, h: 20)).controls.first
      expect(matching.again(reading(control("Go", x: 108, y: 92, w: 40, h: 20)), before, 1).x).to eq(108)
      expect { matching.again(reading(control("Go", x: 109, y: 100, w: 40, h: 20)), before, 1) }
        .to raise_error(described_class::Failed) { |e| expect(e.code).to eq("page_changed") }
      expect { matching.again(reading(control("Stop", x: 100, y: 100, w: 40, h: 20)), before, 1) }
        .to raise_error(described_class::Failed)
    end
  end
end

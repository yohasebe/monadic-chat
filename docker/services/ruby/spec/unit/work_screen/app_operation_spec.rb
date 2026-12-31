# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/work_screen"
require_relative "../../../lib/monadic/work_screen/app_check"

# The page's side (AppHand) answers as app_hand.js does; that script itself
# is tried in a browser (test/frontend/app-hand-browser.test.js).
RSpec.describe Monadic::WorkScreen::AppOperation do
  let(:cdp) { Monadic::WorkScreen::Cdp }
  let(:hand) do
    Class.new do
      attr_reader :done
      attr_accessor :parts, :answers, :more, :on

      def initialize = (@done = []; @answers = {}; @parts = []; @on = {})

      def ask(name, *given)
        @done << [name, *given]
        on[name]&.call
        answer = answers[name]
        return answer.is_a?(Array) && answer.first == :each ? (answer.size > 2 ? answer.delete_at(1) : answer.last) : answer if answers.key?(name)

        { "list" => { "parts" => parts, "more" => more }, "spot" => { "x" => 1, "y" => 2 }, "at" => {}, "holds" => true, "focus" => true, "selected" => true,
          "typed" => { "same" => true }, "choose" => { "found" => 1 }, "put" => true, "kept" => true,
          "changed" => { "appeared" => [], "gone" => [], "whole" => true, "sign" => 0 }, "state" => {} }[name]
      end

      def point_at(*at) = did(:point_at, *at)
      def press(*at) = did(:press, *at)
      def key(name) = did(:key, name)
      def type(text) = did(:type, text)

      def did(name, *given)
        @done << [name, *given]
        on[name]&.call
      end

      def sent = @done.select { |name, *| name.is_a?(Symbol) && name != :point_at }
    end.new
  end
  let(:check) do
    Class.new do
      attr_accessor :unread, :shown, :moving, :loading, :left, :errors, :opened, :remaining

      def initialize = (@shown = 1; @errors = []; @opened = []; @remaining = 60)
      def moving? = moving
      def loading? = loading
      def left? = left
      def read_events = unread&.call
      def said_until_now = errors.size
      def said_since(said) = errors.drop(said)

      def answering(_, dialogs)
        yield
      ensure
        dialogs.concat(opened)
      end
    end.new
  end
  let(:told) { [] }

  before do
    allow(Monadic::WorkScreen::AppHand).to receive(:new).and_return(hand)
    stub_const("#{described_class}::LEAST", 0)
    stub_const("#{described_class}::STILL", 0)
    stub_const("#{described_class}::TICK", 0.001)
    stub_const("#{described_class}::MOVE_LIMIT", 0.02)
    hand.parts = [part("Add"), part("Item", "fill", "text field"), part("Kind", "choose", "select"), part("Size", "set", "range field")]
  end

  def part(name, does = "press", kind = "button", near: "", id: "", disabled: false, secret: false, transparent: false)
    { "names" => [name], "shown" => name, "does" => does, "kind" => kind, "near" => near, "id" => id, "disabled" => disabled, "secret" => secret, "transparent" => transparent }
  end

  def run(*steps)
    described_class.new(:page, check, Monadic::WorkScreen::AppSteps.read(steps), told).run
    told
  end

  def press(name, **others) = { action: "press", target: name, **others }
  def changed(*appeared, gone: [], **others)
    hand.answers["changed"] = { "appeared" => appeared, "gone" => gone, "whole" => true, "sign" => 1, **others.transform_keys(&:to_s) }
  end

  it "does the steps in order and says what each changed" do
    changed("Total 3", gone: ["Total 0"])
    hand.answers["state"] = { "value" => "milk" }
    expect(run({ action: "fill", target: "item", value: "milk" }, press("Add"), { action: "key", value: "Enter" }))
      .to eq([{ step: 1, action: "fill", target: "item", value: "milk", result: "done", now: { "value" => "milk" }, appeared: ["Total 3"], gone: ["Total 0"] },
              { step: 2, action: "press", target: "Add", result: "done", now: { "value" => "milk" }, appeared: ["Total 3"], gone: ["Total 0"] },
              { step: 3, action: "key", value: "Enter", result: "done", appeared: ["Total 3"], gone: ["Total 0"] }])
    expect(hand.sent).to eq([[:press, 1, 2], [:type, "milk"], [:press, 1, 2], [:key, "Enter"]])
  end

  it "says that nothing changed, only the order did, or that not all of it was compared" do
    expect(run(press("Add"))).to eq([{ step: 1, action: "press", target: "Add", result: "done", changed: "nothing that can be told from the text" }])
    { { moved: true } => /only the order/, { partial: true } => /part of the page that was compared/ }.each do |found, said|
      told.clear
      changed(**found)
      expect(run(press("Add")).first).to include(changed: said)
    end
  end

  it "does not say that nothing changed when more did than is told" do
    changed(whole: false)
    expect(run(press("Add"))).to eq([{ step: 1, action: "press", target: "Add", result: "done", more_changed: true }])
  end

  it "guesses no name, says what there is, and does none of the others" do
    hand.parts = [part("Total"), part("Paid"), part("Add item", near: "Item list")]
    expect(run(press("Add"), press("Paid"), press("Total")))
      .to eq([{ step: 1, action: "press", target: "Add", result: "not_done", why: "No part of the page has that name.",
                parts: [{ name: "Add item", kind: "button", in: "Item list" }, { name: "Total", kind: "button" }, { name: "Paid", kind: "button" }] },
              { steps: [2, 3], result: "not_done", why: described_class::EARLIER }])
    expect(hand.sent).to eq([])
  end

  it "asks which one when several have the name, and takes the one said" do
    hand.parts = [part("Go", near: "One"), part("Go", near: "Two", disabled: true)]
    expect(run(press("Go")).first).to include(result: "not_done", why: /nth/, parts: [{ name: "Go", kind: "button", in: "One" },
                                                                                      { name: "Go", kind: "button", in: "Two", disabled: true }])
    told.clear
    run(press("Go", nth: 2))
    expect(hand.done).to include(["spot", 1])
    told.clear
    expect(run(press("Go", nth: 3)).first).to include(result: "not_done", why: "Parts of that name: 2.")
    expect(hand.sent.size).to eq(1)
  end

  it "does not take a name for the only one when there are parts it did not see" do
    hand.more = true
    expect(run(press("Add")).first).to include(result: "not_done", why: /too many parts/)
    hand.parts << part("Go", id: "go")
    told.clear
    expect(run(press("#go")).first).to include(result: "done")
  end

  it "takes #id to the letter, and for a name when nothing has that id" do
    hand.parts = [part("Save", id: "Save"), part("Other", id: "x"), part("Another", id: "x"), part("#1")]
    results = ["#Save", "#save", "#x", "#1"].map { |target| told.clear; run(press(target)).first[:result] }
    expect(results).to eq(%w[done not_done not_done done])
  end

  it "gives each part only what it is for" do
    expect(run(press("Kind")).first).to include(result: "not_done", why: "It cannot be given to press: choose is for a select.")
    hand.parts << part("Photo", "", "file field")
    told.clear
    expect(run(press("Photo")).first).to include(result: "not_done", why: "It cannot be given to press: a file field is not operated.")
  end

  it "presses nothing that is gone, another, disabled or covered by then" do
    { { "problem" => "gone" } => /no longer/, { "problem" => "changed" } => /another part/, { "problem" => "disabled" } => /disabled/,
      { "problem" => "covered", "by" => "Menu" } => /covers it: Menu\./, { "problem" => "covered", "by" => "" } => /covers it\./ }.each do |found, why|
      told.clear
      hand.answers["spot"] = found
      expect(run(press("Add")).first).to include(result: "not_done", why: why)
    end
    expect(hand.sent).to eq([])
  end

  it "looks once more with the pointer on the part, and presses nothing that is another then" do
    hand.on[:point_at] = -> { hand.answers["at"] = { "problem" => "changed" } }
    expect(run(press("Add")).first).to include(result: "not_done", why: /another part/)
    expect(hand.done.last(3)).to include([:point_at, 1, 2], ["at", 0, 1, 2])
    expect(hand.sent).to eq([])
  end

  it "presses nothing that does not come to rest" do
    stub_const("#{described_class}::REST", 0.01)
    x = 0
    allow(hand).to receive(:ask).and_call_original
    allow(hand).to receive(:ask).with("spot", 0) { { "x" => x += 10, "y" => 0 } }
    expect(run(press("Add")).first).to include(result: "not_done", why: /come to rest/)
    expect(hand.sent).to eq([])
  end

  it "presses once the part has come to rest" do
    hand.answers["spot"] = [:each, { "x" => 9, "y" => 9 }, { "x" => 5, "y" => 5 }, { "x" => 5, "y" => 5 }]
    run(press("Add"))
    expect(hand.sent).to eq([[:press, 5, 5]])
  end

  it "tells a field that writes it another way from one that does not take it" do
    fill = { action: "fill", target: "Item", value: "1200" }
    hand.answers["typed"] = { "refused" => false, "has" => "1,200" }
    expect(run(fill, press("Add"))).to match([include(result: "done", note: described_class::OTHERWISE), include(result: "done")])
    told.clear
    hand.answers["typed"] = { "refused" => true, "has" => "7" }
    expect(run(fill, press("Add"))).to match([include(result: "not_taken", has: "7"), include(steps: [2])])
  end

  it "does not type where another part has the focus, or where all it has is not selected" do
    fill = { action: "fill", target: "Item", value: "x" }
    hand.answers.merge!("holds" => false, "focus" => false)
    expect(run(fill).first).to include(result: "not_done", why: /focus/)
    told.clear
    hand.answers.merge!("holds" => true, "selected" => false)
    expect(run(fill).first).to include(result: "not_done", why: described_class::RESELECTED)
    expect(hand.sent).to eq([[:press, 1, 2], [:press, 1, 2]])
  end

  it "does not tell again what a password field was given" do
    hand.parts = [part("PIN", "fill", "text field", secret: true)]
    [{ "same" => true }, { "refused" => true }, { "refused" => false }].each do |typed|
      told.clear
      hand.answers["typed"] = typed
      expect(JSON.generate(run({ action: "fill", target: "PIN", value: "given-1" }))).not_to include("given-1")
    end
  end

  it "does not tell what was to be typed where the field is not known" do
    hand.parts = [part("PIN", "fill", "text field", secret: true), part("PIN", "fill", "text field", secret: true)]
    expect(JSON.generate(run({ action: "fill", target: "PIN", value: "given-1" }))).not_to include("given-1")
  end

  it "says that a part pressed was transparent" do
    hand.parts = [part("Add", transparent: true)]
    expect(run(press("Add")).first).to include(result: "done", note: described_class::TRANSPARENT)
  end

  it "goes on only with a value, a choice and a text the application keeps" do
    { { action: "fill", target: "Item", value: "new" } => "typed", { action: "set", target: "Size", value: "11" } => "put", { action: "choose", target: "Kind", value: "Food" } => "choose" }.each do |step, name|
      told.clear
      hand.answers["kept"] = false
      hand.answers["state"] = { "value" => "10" }
      expect(run(step, press("Add"))).to match([include(result: "not_taken", now: { "value" => "10" }), include(steps: [2])])
      expect(hand.done.map(&:first)).to include(name)
      told.clear
      hand.answers["kept"] = nil
      expect(run(step).first).to include(result: "done")
    end
  end

  it "chooses nothing that is not there or there twice" do
    choose = { action: "choose", target: "Kind", value: "Car" }
    hand.answers["choose"] = { "found" => 0, "options" => %w[Food Rent] }
    expect(run(choose).first).to include(result: "not_done", why: "It has no such choice.", choices: %w[Food Rent])
    told.clear
    hand.answers["choose"] = { "found" => 2, "options" => %w[Car Car] }
    expect(run(choose).first).to include(result: "not_done", why: /more than once/)
  end

  it "tells what was sent and not answered from what was not sent, and repeats neither" do
    hand.on[:press] = -> { raise cdp::Timeout, "timed out" }
    expect(run(press("Add"), press("Add"))).to eq([{ step: 1, action: "press", target: "Add", result: "sent", why: described_class::NO_ANSWER },
                                                   { steps: [2], result: "not_done", why: described_class::NO_ANSWER }])
    expect(hand.sent.size).to eq(1)
    told.clear
    hand.on = { "list" => -> { raise cdp::Timeout, "timed out" } }
    expect(run(press("Add")).first).to include(result: "not_done", why: described_class::NO_ANSWER_BEFORE)
    expect(hand.sent.size).to eq(1)
  end

  it "says that a field was not given its text when the page stopped answering before" do
    hand.on[:press] = -> { raise cdp::Timeout, "timed out" }
    expect(run({ action: "fill", target: "Item", value: "x" }).first).to include(result: "not_done", why: described_class::NO_ANSWER_BEFORE)
  end

  it "ends when the page loads itself again or goes elsewhere, and says which" do
    hand.on[:press] = -> { check.shown = 2 }
    expect(run(press("Add"), press("Add"))).to match([include(result: "done", page: described_class::ANOTHER), include(steps: [2], why: described_class::ANOTHER)])
    told.clear
    check.shown = 1
    hand.on[:press] = -> { check.left = true; raise cdp::Error, "no context" }
    expect(run(press("Add")).first).to include(result: "done", page: described_class::LEFT)
  end

  it "waits for a page that is loading before it says what became of it" do
    stub_const("#{described_class}::MOVE_LIMIT", 2)
    hand.on[:press] = lambda do
      check.shown = 2
      check.loading = true
      Thread.new { sleep 0.05; check.loading = false }
    end
    expect(run(press("Add")).first).to include(result: "done", page: described_class::ANOTHER)
  end

  it "does not go on with a page that began to load something and did not finish" do
    hand.on[:press] = -> { check.moving = true }
    stub_const("#{described_class}::MOST", 0.01)
    expect(run(press("Add"), press("Add"))).to match([include(result: "sent", page: described_class::UNSURE), include(steps: [2], result: "not_done")])
    expect(hand.sent.size).to eq(1)
  end

  it "tells of every step before it passes on that the browser was lost" do
    asked = { type: "alert", message: "Hi", answer: "closed" }
    lost = -> { raise cdp::Error, "closed" }
    hand.on[:press] = -> { check.opened = [asked]; check.unread = lost; lost.call }
    expect { run(press("Add"), press("Add")) }.to raise_error(cdp::Error)
    expect(told).to match([include(result: "sent", why: described_class::LOST, dialogs: [asked]), include(steps: [2], result: "not_done")])
    told.clear
    hand.on = { "spot" => lost }
    expect { run(press("Add")) }.to raise_error(cdp::Error)
    expect(told).to match([include(result: "not_done", why: described_class::LOST_BEFORE)])
  end

  it "keeps what came of a step when the browser is lost right after" do
    hand.on["state"] = -> { check.unread = -> { raise cdp::Error, "closed" } if hand.sent.any? }
    expect { run(press("Add"), press("Add")) }.to raise_error(cdp::Error)
    expect(told.first).to include(result: "done")
    expect(hand.sent.size).to eq(1)
  end

  it "says when what the page said was not all read afterwards" do
    hand.on[:press] = -> { check.unread = -> { raise cdp::Timeout, "events" } }
    expect(run(press("Add"), press("Add"))).to match([include(result: "done", unread: described_class::UNREAD), include(result: "not_done")])
    expect(hand.sent.size).to eq(1)
  end

  it "gives the page nothing while what the browser said is not read" do
    check.unread = -> { raise cdp::Timeout, "events" }
    expect(run(press("Add"), press("Add"))).to match([include(result: "not_done"), include(steps: [2], result: "not_done")])
    expect(hand.sent).to eq([])
  end

  it "tells the errors and the dialogs with the step they came of, however it ended" do
    check.errors = ["before"]
    asked = { type: "confirm", message: "Sure?", answer: "closed" }
    hand.on[:press] = -> { check.errors << "after"; check.opened = [asked] }
    expect(run(press("Add"))).to eq([{ step: 1, action: "press", target: "Add", result: "done", javascript_errors: ["after"], dialogs: [asked] }])
    told.clear
    hand.answers["kept"] = false
    hand.on["put"] = -> { check.errors << "then" }
    expect(run({ action: "set", target: "Size", value: "1" }).first).to include(result: "not_taken", javascript_errors: ["then"], dialogs: [asked])
  end

  it "begins no step there is no time for" do
    check.remaining = described_class::NEEDED + 1
    expect(run({ action: "wait", seconds: 2 }, press("Add"))).to match([include(result: "not_done", why: described_class::TIME), include(steps: [2])])
  end

  it "gives the page nothing once the time ran out during a step" do
    hand.on["mark"] = -> { check.remaining = described_class::KEPT }
    allow(Monadic::WorkScreen::AppHand).to receive(:new) do |_, limit|
      hand.on["spot"] = limit
      hand
    end
    expect(run(press("Add")).first).to include(result: "not_done", why: described_class::TIME)
    expect(hand.sent).to eq([])
  end

  it "does not say that the page was given what there was no time left to give" do
    hand.on["at"] = -> { check.remaining = described_class::KEPT }
    expect(run(press("Add")).first).to include(result: "not_done", why: described_class::TIME)
    expect(hand.sent).to eq([])
  end

  it "takes the errors and the dialogs from the same room" do
    stub_const("#{described_class}::ALL_CHARS", 10)
    hand.on[:press] = lambda do
      check.errors << "e" * 8
      check.opened = [{ type: "alert", message: "m" * 8, answer: "closed" }]
    end
    expect(run(press("Add")).first).to include(javascript_errors: ["e" * 8], dialogs: [include(message: "mm…")])
  end

  it "tells no more of what changed than there is room for" do
    stub_const("#{described_class}::ALL_CHARS", 10)
    changed("1234567")
    run(press("Add"), press("Add"), press("Add"))
    expect(hand.done.select { |name, _, chars| name == "changed" && chars.positive? }.map(&:last)).to eq([10, 3])
  end
end

RSpec.describe Monadic::WorkScreen::AppHand do
  let(:page) do
    Monadic::WorkScreen::SealedPage.allocate.tap do |sealed|
      sent = commands
      allow(sealed).to receive_messages(window: "window", notify: nil)
      allow(sealed).to receive(:command) do |method, **params|
        sent << [method, params]
        { "Page.createIsolatedWorld" => { "executionContextId" => 7 }, "Runtime.evaluate" => { "result" => { "objectId" => "script" } },
          "Runtime.callFunctionOn" => { "result" => { "value" => "answer" } } }.fetch(method, {})
      end
    end
  end
  let(:commands) { [] }
  let(:hand) { described_class.new(page, -> { 3 }) }

  it "operates a sealed page only" do
    [Monadic::WorkScreen::AppPage.allocate, Object.new, nil].each do |other|
      expect { described_class.new(other, -> { 3 }) }.to raise_error(ArgumentError)
    end
  end

  it "runs one script in a world of its own, and gives it what the model wrote as arguments only" do
    said = "');alert(1)//"
    expect(hand.ask("choose", 0, said)).to eq("answer")
    expect(commands[1]).to eq(["Runtime.evaluate", { within: 3, expression: described_class::SCRIPT, contextId: 7, silent: true }])
    method, params = commands.last
    expect(method).to eq("Runtime.callFunctionOn")
    expect(params).to include(functionDeclaration: described_class::CALL, arguments: [{ value: "choose" }, { value: 0 }, { value: said }],
                              userGesture: false, awaitPromise: false, objectId: "script")
    expect { hand.ask("constructor") }.to raise_error(ArgumentError)
  end

  it "lets go of what it put down, also when the page does not answer" do
    hand.point_at(3, 4)
    hand.press(3, 4)
    expect(commands.last(3).map { |_, params| params[:type] }).to eq(%w[mouseMoved mousePressed mouseReleased])
    allow(page).to receive(:command).and_raise(Monadic::WorkScreen::Cdp::Timeout)
    expect { hand.key("a") }.to raise_error(Monadic::WorkScreen::Cdp::Timeout)
    expect(page).to have_received(:notify).with("Input.dispatchKeyEvent", include(type: "keyUp", key: "a"))
  end

  it "sends a key as a keyboard does" do
    { "Space" => [" ", "Space", 32, " ", 0], "A" => ["A", "KeyA", 65, "A", 8], "7" => ["7", "Digit7", 55, "7", 0], "Escape" => ["Escape", "Escape", 27, nil, 0] }
      .each do |name, wanted|
      hand.key(name)
      expect(commands[-2].last.values_at(:key, :code, :windowsVirtualKeyCode, :text, :modifiers)).to eq(wanted)
    end
  end

  it "empties a field with a key, since no text is no input" do
    hand.type("")
    expect(commands.last.last).to include(type: "keyUp", key: "Delete")
  end
end

# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/work_screen"
require_relative "../../../lib/monadic/work_screen/app_steps"

RSpec.describe Monadic::WorkScreen::AppSteps do
  def read(*steps) = described_class.read(steps)
  def refused(*steps, with: nil) = expect { read(*steps) }.to raise_error(described_class::Invalid, with)

  it "reads the steps with what each action takes, as a list or as its JSON" do
    given = [{ "action" => "press", "target" => "Add", "nth" => "2", "dialog" => "accept", "answer_text" => "x" },
             { action: "fill", target: "Item", value: "" }, { "action" => "set", "target" => "Size", "value" => 7 },
             { "action" => "key", "value" => "Escape" }, { "action" => "wait", "seconds" => 0.5, "target" => nil }]
    [given, JSON.generate(given)].each do |form|
      steps = described_class.read(form)
      expect(steps.map(&:action)).to eq(%w[press fill set key wait])
      expect(steps[0]).to have_attributes(target: "Add", nth: 2, dialog: "accept", answer_text: "x")
      expect(steps.map(&:value)).to eq([nil, "", "7", "Escape", nil])
      expect(steps.last).to have_attributes(seconds: 0.5, target: nil)
    end
  end

  it "takes no steps for none" do
    expect([nil, [], "", " ", "[]"].map { |given| described_class.read(given) }).to all(be_nil)
  end

  it "says which step is wrong, whichever it is" do
    refused({ action: "press", target: "Add" }, { action: "drag", target: "Add" }, with: /\AStep 2: action is one of press, fill/)
    refused({ action: "fill", target: "Item" }, with: "Step 1 (fill) needs value.")
    refused({ action: "wait", seconds: 1, value: "x" }, with: "Step 1 (wait) does not take value.")
    refused("press", with: "Step 1 is not an object.")
    expect { described_class.read("press Add") }.to raise_error(described_class::Invalid, "steps is a list.")
    expect { described_class.read({ action: "press" }) }.to raise_error(described_class::Invalid, "steps is a list.")
  end

  it "refuses values that are not what the field is for" do
    press = { action: "press", target: "Add" }
    refused(press.merge(nth: 0))
    refused({ action: "key", value: "Enter", nth: 2 }, with: /nth is for a target/)
    refused(press.merge(answer_text: "x"), with: /for dialog accept/)
    refused(press.merge(nth: 1.5))
    refused(press.merge(dialog: "yes"))
    refused(press.merge(target: " "))
    refused(press.merge(target: "a" * 201))
    refused(press.merge(target: "a\u0000"))
    refused({ action: "fill", target: "Item", value: "a" * 2001 })
    refused({ action: "fill", target: "Item", value: { a: 1 } })
    refused({ action: "choose", target: "Kind", value: "" })
    refused({ action: "wait", seconds: Float::NAN })
    refused({ action: "wait", seconds: 0 })
  end

  it "takes the keys an application listens to, and no shortcut of the browser" do
    expect(%w[Enter Escape Space Tab ArrowUp a Z 7].map { |key| read({ action: "key", value: key }).first.value.size }).to all(be > 0)
    ["Ctrl+W", "F5", "ab", "あ", "+"].each { |key| refused({ action: "key", value: key }) }
  end

  it "keeps to a number of steps and a time of waiting in all" do
    expect(read(*Array.new(20) { { action: "wait", seconds: 0.5 } }).size).to eq(20)
    refused(*Array.new(21) { { action: "key", value: "a" } })
    refused(*Array.new(3) { { action: "wait", seconds: 4 } }, with: /12.0 seconds: 10 at most/)
  end
end

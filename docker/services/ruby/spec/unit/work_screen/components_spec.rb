# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/work_screen/components"

# The components of an application under the user's marks: read twice around
# a still, kept when both reads agree, and told as data within limits.
RSpec.describe Monadic::WorkScreen::Components do
  def entry(text = "Start", kind: "button", x: 100, y: 100, w: 100, h: 50, **more)
    { "kind" => kind, "text" => text, "disabled" => false, "x" => x, "y" => y, "w" => w, "h" => h }.merge(more.transform_keys(&:to_s))
  end

  def answer(*entries, **view)
    { "result" => { "value" => { "view" => { "w" => 1000, "h" => 500, "x" => 0, "y" => 0, "scale" => 1 }.merge(view.transform_keys(&:to_s)),
                                 "components" => entries } } }
  end

  # A connection that gives answers to the reads in turn.
  def connection(*answers)
    sent = []
    cdp = Object.new
    cdp.define_singleton_method(:sent) { sent }
    cdp.define_singleton_method(:command) do |method, params, **|
      sent << [method, params]
      next { "executionContextId" => 7 } if method == "Page.createIsolatedWorld"

      answers.shift.then { |given| given == :fails ? raise(Monadic::WorkScreen::Cdp::Error, "closed") : given }
    end
    cdp
  end

  def around(*answers, size: [1000, 500])
    described_class.around(connection(*answers), "page", "frame") { ["STILL", *size] }
  end

  def components(*entries) = around(answer(*entries), answer(*entries)).last
  def mark(x, y, w, h, shape: "rect") = { "shape" => shape, "x" => x, "y" => y, "w" => w, "h" => h }
  def told(list, *marks) = described_class.under(list, marks)
  def texts(told) = told.marks.map { |list| list.map(&:text) }

  describe "reading them" do
    it "sends the one script, in a world of its own, and nothing else" do
      cdp = connection(answer(entry), answer(entry))
      described_class.around(cdp, "page", "frame") { ["STILL", 1000, 500] }
      expect(cdp.sent.map(&:first)).to eq(%w[Page.createIsolatedWorld Runtime.evaluate Runtime.evaluate])
      expect(cdp.sent[1][1]).to include(expression: described_class::EXPRESSION, contextId: 7)
      good = cdp.sent[1][1]
      [["Runtime.evaluate", good.merge(expression: "1")], ["Runtime.evaluate", good.merge(contextId: 8)],
       ["Runtime.evaluate", good.merge(userGesture: true)], ["Page.navigate", { url: "x" }]].each do |method, params|
        expect { described_class.checked!(method, params, world: 7) }.to raise_error(described_class::Refused)
      end
    end

    it "keeps those that are the same before and after the still, on a page as large as it shows" do
      moved = [answer(entry("A"), entry("B"), entry("12")), answer(entry("A"), entry("B", x: 140), entry("13"))]
      expect(around(*moved).then { |still, list| [still, list.map(&:text)] }).to eq(["STILL", ["A"]])
      expect(around(answer(entry), answer(entry), size: [900, 500]).last).to eq([])
      expect(around(answer(entry, scale: 2), answer(entry)).last).to eq([])
    end

    it "gives the still without any when a read fails, and none without a still" do
      expect(around(:fails)).to eq(["STILL", []])
      expect(around(answer(entry), :fails)).to eq(["STILL", []])
      expect(around(answer(entry), { "exceptionDetails" => {} })).to eq(["STILL", []])
      expect(described_class.around(connection(answer(entry)), "page", "frame") { nil }).to eq([nil, []])
    end

    it "takes only what has the form of a component, its text on one line without what cannot be seen" do
      list = components(entry("a\n b\u202E\u200B\u0007c"), entry("x", kind: "script"), entry("x", w: 0), entry("x", x: "1"),
                        entry(nil), "text", entry("y" * 200))
      expect(list.map(&:text)).to eq(["a bc", "y" * described_class::TEXT_CHARS])
    end
  end

  describe "under the marks" do
    let(:row) { %w[Start Pause Reset].each_with_index.map { |text, i| entry(text, x: 100 + (i * 200)) } }

    it "are those a mark covers, in the page's order; with none, the smallest its middle is on" do
      list = components(entry("panel", kind: "canvas", x: 0, y: 0, w: 1000, h: 500), *row)
      expect(texts(told(list, mark(0.05, 0.15, 0.7, 0.2)))).to eq([%w[Start Pause Reset]])
      expect(texts(told(list, mark(0.14, 0.24, 0.02, 0.02)))).to eq([["Start"]])
      expect(texts(told(list, mark(0.5, 0.8, 0.1, 0.1)))).to eq([["panel"]])
      expect(told(components(*row), mark(0.8, 0.8, 0.1, 0.1))).to be_empty
    end

    it "have the control the mark's middle is on, beside what the mark covers, unless it is far larger" do
      list = components(entry("Time", kind: "text", x: 410, y: 200, w: 60, h: 15), entry("Start", x: 280, y: 220, w: 360, h: 60))
      expect(texts(told(list, mark(0.4, 0.4, 0.2, 0.2)))).to eq([%w[Time Start]])
      expect(described_class.of(list, mark(0.4, 0.4, 0.2, 0.2)).first.text).to eq("Start")
      around = [entry("card", kind: "link", x: 0, y: 0, w: 900, h: 450), entry("panel", kind: "canvas", x: 300, y: 150, w: 400, h: 200)]
      expect(texts(told(components(*around, entry("Time", kind: "text", x: 410, y: 210, w: 60, h: 15)), mark(0.4, 0.4, 0.2, 0.2)))).to eq([["Time"]])
    end

    it "are not those in the corners of an ellipse" do
      list = components(entry("middle", x: 450, y: 225), entry("corner", x: 0, y: 0))
      expect(texts(told(list, mark(0, 0, 1, 1, shape: "ellipse")))).to eq([["middle"]])
    end

    it "keep one for each mark, tell no more than the limit, and count the others" do
      many = (0...12).map { |i| entry("b#{i}", x: i * 50, y: 0, w: 40, h: 40) }
      found = told(components(*many, entry("last", x: 900, y: 400)), mark(0, 0, 0.65, 0.1), mark(0.85, 0.75, 0.15, 0.2))
      expect(found.marks.map(&:size)).to eq([described_class::TOLD_LIMIT - 1, 1])
      expect(found.more).to eq([5, 0])
      expect(texts(found).last).to eq(["last"])
    end

    it "are told as JSON within its limit, a long text as it is shown" do
      many = (0...8).map { |i| entry("\"\\" * 40, x: i * 100, y: 0, w: 90, h: 40) }
      found = told(components(*many), mark(0, 0, 1, 0.2))
      expect(found.json.length).to be <= described_class::JSON_LIMIT
      expect(found.marks.first.size + found.more.first).to eq(8)
      sent = JSON.parse(found.json).first["components"]
      expect(found.for_page.first[:items].map { |c| c[:text] }).to eq(sent.map { |c| c["text"] })
    end

    it "say their kind, text, state and place in percent" do
      list = components(entry("Pause", disabled: true))
      expect(JSON.parse(told(list, mark(0.1, 0.2, 0.1, 0.1)).json))
        .to eq([{ "mark" => 1, "components" => [{ "kind" => "button", "text" => "Pause", "disabled" => true,
                                                  "left" => 10, "top" => 20, "width" => 10, "height" => 10 }] }])
    end
  end
end

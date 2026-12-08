# frozen_string_literal: true

require_relative "../../spec_helper"
require_relative "../../../lib/monadic/workbench/whiteboard"

# A path's outline: SVG path data taken to segments at their places (M, L,
# Q, C, Z), and the segments the board keeps checked.
RSpec.describe Monadic::Workbench::WhiteboardPath do
  let(:whiteboard) { Monadic::Workbench::Whiteboard }

  it "takes relative commands, H and V, and repeated numbers to moves and lines at their places" do
    expect(described_class.parse("M10 10 h20 v20 h-20 z")).to eq(
      [["M", 10.0, 10.0], ["L", 30.0, 10.0], ["L", 30.0, 30.0], ["L", 10.0, 30.0], ["Z"]]
    )
    expect(described_class.parse("m5,5 10,0 0,10")).to eq([["M", 5.0, 5.0], ["L", 15.0, 5.0], ["L", 15.0, 15.0]])
    expect(described_class.parse("M0 0L1e1-5.5.5 2")).to eq([["M", 0.0, 0.0], ["L", 10.0, -5.5], ["L", 0.5, 2.0]])
  end

  it "begins a new part where the last one closed" do
    expect(described_class.parse("M10 10 l10 0 z l0 10")).to eq(
      [["M", 10.0, 10.0], ["L", 20.0, 10.0], ["Z"], ["L", 10.0, 20.0]]
    )
  end

  it "takes smooth curves to curves, the first control point mirrored from the curve before" do
    expect(described_class.parse("M0 0 C10 0 20 10 20 20 S30 40 40 40")).to eq(
      [["M", 0.0, 0.0], ["C", 10.0, 0.0, 20.0, 10.0, 20.0, 20.0], ["C", 20.0, 30.0, 30.0, 40.0, 40.0, 40.0]]
    )
    expect(described_class.parse("M0 0 Q10 10 20 0 T40 0")).to eq(
      [["M", 0.0, 0.0], ["Q", 10.0, 10.0, 20.0, 0.0], ["Q", 30.0, -10.0, 40.0, 0.0]]
    )
    # With no curve of its kind before it, the control point is the place itself.
    expect(described_class.parse("M0 0 L5 5 T9 9")[2]).to eq(["Q", 5.0, 5.0, 9.0, 9.0])
  end

  it "takes an arc to curves that end where it ends and stay on its side" do
    half = described_class.parse("M0 50 A50 50 0 0 1 100 50")
    expect(half.map(&:first)).to eq(%w[M C C])
    expect(half.last[5..]).to eq([100.0, 50.0])
    # Through the top of the circle (y grows downward), never below its ends.
    expect(half[1][5..].map { |v| v.round(6) }).to eq([50.0, 0.0])
    expect(described_class.points(half).map(&:last)).to all(be <= 50.0)
    expect(described_class.parse("M0 50 A50 50 0 0 0 100 50")[1][5..].map { |v| v.round(6) }).to eq([50.0, 100.0])
    # Radii too short to reach are grown; one that is nothing gives a line.
    expect(described_class.parse("M0 0 A1 1 0 0 1 100 0").last[5..]).to eq([100.0, 0.0])
    expect(described_class.parse("M0 0 A0 5 0 0 1 10 10")).to eq([["M", 0.0, 0.0], ["L", 10.0, 10.0]])
    # A radius too small to work the arc out with gives a line too.
    ["M0 0 A1e-300 1e-300 0 0 1 10 10", "M0 0 A1e-200 5 0 0 1 10 10", "M0 0 A5 1e-200 0 0 1 10 10"].each do |d|
      expect(described_class.parse(d)).to eq([["M", 0.0, 0.0], ["L", 10.0, 10.0]])
    end
  end

  it "refuses what is not path data" do
    ["", "L1 1", "M0 0", "M0 0 L1", "M0 0 Lx", "M0 0 L1 1 <script>", "M0 0 L1e400 0", "M0 0 Z 5"].each do |d|
      expect { described_class.parse(d) }.to raise_error(described_class::Refused)
    end
    expect { described_class.parse("M0 0 #{'L1 1 ' * (described_class::SEGMENTS + 1)}") }
      .to raise_error(described_class::Refused, /too many/)
  end

  it "keeps a path on a board with its outline, its line and its inside, and refuses one that is not an outline" do
    outline = [["M", 10, 10], ["C", 20, 0, 30, 0, 40.04, 10], ["Q", 50, 20, 40, 30], ["L", 10, 30], ["Z"]]
    shape = { "id" => "p", "type" => "path", "outline" => outline, "color" => "none", "fill_color" => "orange", "stroke" => 5 }
    kept = whiteboard.clean({ "shapes" => [shape] })["shapes"][0]
    expect(kept).to include("type" => "path", "color" => "none", "fill_color" => "orange", "stroke" => 6)
    expect(kept["outline"][1]).to eq(["C", 20.0, 0.0, 30.0, 0.0, 40.0, 10.0])
    expect(whiteboard.clean({ "shapes" => [shape.merge("color" => "teal", "fill_color" => "#fff")] })["shapes"][0])
      .to include("color" => "teal").and(satisfy { |s| !s.key?("fill_color") })

    [shape.merge("fill_color" => nil), shape.merge("outline" => [["L", 1, 1], ["L", 2, 2]]),
     shape.merge("outline" => [["M", 1, 1], ["L", 2]]), shape.merge("outline" => [["M", 1, 1], ["X", 2, 2]]),
     shape.merge("outline" => [["M", 1, 1], ["C", 1, 2]]), shape.merge("outline" => [["M", 1, 1], ["L", 2, 2], ["Z", 3, 4]]),
     shape.merge("outline" => [["M", 1, 1], ["L", 2, 2, 3, 3]]),
     shape.merge("outline" => [["M", 1, 1], ["L", 99_999, 2]]), shape.merge("outline" => [["M", 1, 1], ["L", "2", 2]]),
     shape.merge("outline" => "M0 0 L1 1"), shape.merge("outline" => [["M", 1, 1]])].each do |bad|
      expect { whiteboard.clean({ "shapes" => [bad] }) }.to raise_error(whiteboard::Refused)
    end
  end

  it "counts the segments of the outlines among the points a board may hold" do
    long = [["M", 0, 0]] + Array.new(described_class::SEGMENTS - 1) { ["L", 1, 1] }
    paths = ->(n) { Array.new(n) { |i| { "id" => "p#{i}", "type" => "path", "outline" => long } } }
    full = whiteboard::POINTS_LIMIT / described_class::SEGMENTS
    expect(whiteboard.clean({ "shapes" => paths.call(full) })["shapes"].size).to eq(full)
    expect { whiteboard.clean({ "shapes" => paths.call(full + 1) }) }.to raise_error(whiteboard::Refused, /too many points/)
  end
end

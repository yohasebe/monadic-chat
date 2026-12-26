# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/workbench/whiteboard_layout"

RSpec.describe Monadic::Workbench::WhiteboardArrange do
  it "ranks by the arrows, a first node just before what it leads to" do
    expect(described_class.ranks(%w[a b c d], [%w[a b], %w[b c], %w[d c]], [])).to eq([%w[a], %w[b d], %w[c]])
  end

  it "ranks a loop from its first node, without the step that closes it" do
    expect(described_class.ranks(%w[a b c], [%w[a b], %w[b c], %w[c a]], [])).to eq([%w[a], %w[b], %w[c]])
  end

  it "keeps what a plain line joins in one rank, and follows the lines when there is no arrow" do
    expect(described_class.ranks(%w[a b c d], [%w[a c], %w[b d]], [%w[a b]])).to eq([%w[a b], %w[c d]])
    expect(described_class.ranks(%w[a b c], [], [%w[a b], %w[a c]])).to eq([%w[a], %w[b c]])
  end

  it "orders a rank so that its lines do not cross" do
    links = [%w[a z], %w[b y], %w[c x]]
    ranks = described_class.ranks(%w[a b c x y z], links, [])
    expect(described_class.crossings(ranks, links)).to eq(0)
    expect(described_class.crossings([%w[a b c], %w[x y z]], links)).to eq(3)
  end

  it "sets a node level with the middle of those it joins, and keeps the gap" do
    size = { "a" => 60, "b" => 60, "c" => 60 }
    at = described_class.middles([%w[a], %w[b c]], [%w[a b], %w[a c]], size, 40)
    expect(at["a"]).to be_within(0.5).of((at["b"] + at["c"]) / 2)
    expect(at["c"] - at["b"]).to be >= 100
  end
end

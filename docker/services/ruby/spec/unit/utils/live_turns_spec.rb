# frozen_string_literal: true

require 'spec_helper'
require 'monadic/utils/live_turns'

RSpec.describe Monadic::LiveTurns do
  subject(:turns) { described_class.new(wait: 5) }

  def told(list) = list.map { |said| [said.speaker, said.text] }

  it "gives turns in the order they began, though the user's text comes after the reply's" do
    turns.begin(:user, 0)
    turns.begin(:assistant, 1)
    turns.add(:assistant, "Fern", 1)
    turns.settle(:assistant, nil, 2)
    expect(turns.take(2)).to eq([])
    turns.settle(:user, "What grows here?", 3)
    expect(told(turns.take(3))).to eq([[:user, "What grows here?"], [:assistant, "Fern"]])
    expect(turns.so_far).to eq([["user", "What grows here?"], ["assistant", "Fern"]])
  end

  it "passes over a noise once it has waited for its text" do
    turns.begin(:user, 0)
    turns.begin(:assistant, 1)
    turns.settle(:assistant, "Moss", 1)
    expect(turns.take(4)).to eq([])
    expect(told(turns.take(5))).to eq([[:assistant, "Moss"]])
  end

  it "puts the whole text in place of its pieces, and goes on with a turn that has none" do
    turns.begin(:user, 0)
    turns.begin(:user, 1)
    turns.add(:user, "wat gro", 1)
    expect(turns.saying(:user)).to eq("wat gro")
    turns.settle(:user, "What grows", 2)
    expect(turns.waiting?(:user)).to be(false)
    expect(told(turns.finish)).to eq([[:user, "What grows"]])
  end
end

# frozen_string_literal: true

require 'spec_helper'
require 'monadic/utils/live_transcript'

RSpec.describe Monadic::LiveTranscript do
  subject(:transcript) { described_class.new }

  def said(list)
    list.map { |one| [one.speaker, one.text] }
  end

  it "keeps what the user says across the assistant's short reply, and puts it first" do
    transcript.add(:user, "Tomorrow's ", 1000, 1400, 0.0)
    transcript.add(:assistant, "Yes", 1500, 1700, 0.2)
    transcript.add(:user, "plans?", 1800, 2200, 0.4)
    expect(transcript.take(1.0)).to eq([])
    expect(said(transcript.take(3.0))).to eq([[:user, "Tomorrow's plans?"], [:assistant, "Yes"]])
    expect(transcript).to be_empty
  end

  it "puts the user's words first when they arrive after the assistant's that began later" do
    transcript.add(:assistant, "It is sunny.", 3000, 4000, 0.0)
    transcript.add(:user, "How is the weather?", 2000, 2800, 0.3)
    expect(said(transcript.take(3.0))).to eq([[:user, "How is the weather?"], [:assistant, "It is sunny."]])
  end

  it "holds what the assistant said for a moment after it ends, then gives it alone" do
    transcript.add(:assistant, "Hello.", 0, 500, 0.0)
    expect(transcript.take(1.6)).to eq([])
    expect(said(transcript.take(2.1))).to eq([[:assistant, "Hello."]])
  end

  it "gives what the user said as soon as they pause, with no reply" do
    transcript.add(:user, "Anyone there?", 0, 900, 0.0)
    expect(transcript.take(1.4)).to eq([])
    expect(said(transcript.take(1.5))).to eq([[:user, "Anyone there?"]])
  end

  it "ends what a speaker was saying at a gap in the times of their fragments" do
    transcript.add(:user, "First.", 0, 500, 0.0)
    transcript.add(:user, "Second.", 2100, 2600, 0.1)
    expect(said(transcript.finish)).to eq([[:user, "First."], [:user, "Second."]])
  end

  it "keeps fragments together when the gap is short" do
    transcript.add(:user, "One ", 0, 500, 0.0)
    transcript.add(:user, "two", 1900, 2400, 0.1)
    expect(said(transcript.finish)).to eq([[:user, "One two"]])
  end

  it "keeps what one said back while the other is still saying what began before it" do
    transcript.add(:assistant, "A long answer ", 1000, 1500, 0.0)
    transcript.add(:user, "Mm.", 1200, 1400, 0.1)
    transcript.add(:assistant, "that goes on.", 1600, 2100, 1.4)
    expect(transcript.take(2.0)).to eq([])
    expect(said(transcript.take(3.5))).to eq([[:assistant, "A long answer that goes on."], [:user, "Mm."]])
  end

  it "gives the same words twice when they were said twice" do
    transcript.add(:user, "Yes.", 0, 300, 0.0)
    transcript.add(:user, "Yes.", 5000, 5300, 0.1)
    expect(said(transcript.finish)).to eq([[:user, "Yes."], [:user, "Yes."]])
  end

  it "gives everything at the end, each once" do
    transcript.add(:user, "Stop now", 0, 400, 0.0)
    transcript.add(:assistant, "Sure", 500, 800, 0.1)
    expect(said(transcript.finish)).to eq([[:user, "Stop now"], [:assistant, "Sure"]])
    expect(transcript.finish).to eq([])
    expect(transcript.take(100.0)).to eq([])
  end

  it "makes nothing of fragments that are only spaces, or of an unknown speaker" do
    transcript.add(:user, "   ", 0, 100, 0.0)
    transcript.add(:someone, "words", 0, 100, 0.0)
    transcript.add(:assistant, "", 0, 100, 0.0)
    expect(transcript.finish).to eq([])
  end

  it "ends what a speaker is saying at the limit of its length" do
    short = described_class.new(limit: 10)
    short.add(:assistant, "0123456789", 0, 100, 0.0)
    short.add(:assistant, "more", 150, 200, 0.1)
    expect(said(short.finish)).to eq([[:assistant, "0123456789"], [:assistant, "more"]])
  end

  it "keeps fragments without times in the order they came" do
    transcript.add(:user, "Question", nil, nil, 0.0)
    transcript.add(:assistant, "Answer", nil, nil, 0.1)
    expect(said(transcript.finish)).to eq([[:user, "Question"], [:assistant, "Answer"]])
  end
  it "divides what the assistant said where the user began to speak, though the user's words come later" do
    transcript.add(:assistant, "The clock on this side ", 1000, 1800, 0.0)
    transcript.add(:assistant, "Sure, I will wait.", 2600, 3200, 0.2)
    transcript.add(:user, "Wait a moment", 2000, 2500, 0.3)
    list = transcript.finish
    expect(said(list)).to eq(
      [[:assistant, "The clock on this side"], [:user, "Wait a moment"], [:assistant, "Sure, I will wait."]]
    )
    expect(list.map(&:start_ms)).to eq([1000, 2000, 2600])
  end

  it "divides it the same when the user's words come first" do
    transcript.add(:assistant, "The clock on this side ", 1000, 1800, 0.0)
    transcript.add(:user, "Wait a moment", 2000, 2500, 0.1)
    transcript.add(:assistant, "Sure, I will wait.", 2600, 3200, 0.2)
    expect(transcript.finish.map(&:text)).to eq(["The clock on this side", "Wait a moment", "Sure, I will wait."])
  end

  it "divides what the assistant said and has ended, where it is not given yet" do
    transcript.add(:assistant, "One ", 1000, 1500, 0.0)
    transcript.add(:assistant, "two", 2600, 3000, 0.1)
    expect(transcript.take(1.7)).to eq([])
    transcript.add(:user, "Stop", 2000, 2400, 1.8)
    expect(transcript.finish.map(&:text)).to eq(%w[One Stop two])
  end

  it "keeps together what the assistant said when the user began before it or after it" do
    transcript.add(:user, "Before", 0, 400, 0.0)
    transcript.add(:assistant, "One ", 1000, 1500, 0.1)
    transcript.add(:assistant, "two", 1900, 2300, 0.2)
    transcript.add(:user, "After", 3000, 3400, 0.3)
    expect(transcript.finish.map(&:text)).to eq(["Before", "One two", "After"])
  end

  it "divides nothing where the user spoke a word while the assistant went on without a stop" do
    transcript.add(:assistant, "The answer is ", 1000, 1500, 0.0)
    transcript.add(:assistant, "forty-two.", 1500, 2000, 0.1)
    transcript.add(:user, "Uh-huh", 1400, 1600, 0.2)
    expect(said(transcript.finish)).to eq([[:assistant, "The answer is forty-two."], [:user, "Uh-huh"]])
  end

  it "divides nothing where the user, who began before, goes on speaking in the assistant's stop" do
    transcript.add(:user, "A ", 0, 400, 0.0)
    transcript.add(:assistant, "x ", 100, 300, 0.1)
    transcript.add(:user, "B", 450, 800, 0.2)
    transcript.add(:assistant, "y", 700, 900, 0.3)
    expect(transcript.finish.map(&:text)).to eq(["A B", "x y"])
  end
end

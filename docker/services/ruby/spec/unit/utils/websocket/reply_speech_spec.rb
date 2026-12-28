# frozen_string_literal: true

require "spec_helper"
require_relative "../../../../lib/monadic/utils/websocket/reply_speech"
require_relative "../../../../lib/monadic/shared_tools/registry"

RSpec.describe WebSocketHelper::ReplySpeech do
  subject(:reading) { described_class.new }

  it "is for the shared tools that make an image, a video or music, whose calls carry a sentence for the user" do
    says = MonadicSharedTools::SayFirst
    groups = MonadicSharedTools::Registry::TOOL_GROUPS.values.flat_map { |group| group[:tools] }
    tools = groups.select { |tool| tool[:name].match?(/\A(create|edit)_(image|video|music)\z/) }
    expect(tools.map { |tool| tool[:name] }.uniq).to match_array(says::TOOLS & groups.map { |tool| tool[:name] })
    expect(groups.select { |tool| tool[:parameters].to_a.include?(says::PARAMETER) }).to eq(tools)
  end

  describe "the sentence a tool's call carries" do
    it "is added when the model wrote nothing since the tool before, and is part of the answer" do
      expect(reading.say("", "I will make a cat.")).to eq("I will make a cat.\n\n")
      expect(reading.with_said("Here it is.")).to eq("I will make a cat.\n\nHere it is.")
      expect(reading.with_said("")).to eq("I will make a cat.\n\n")
    end

    it "is left out when the model wrote it itself, or gave none" do
      expect(reading.say("I will make a cat.", "I am making a cat.")).to be_nil
      expect(reading.say("I will make a cat.", " ")).to be_nil
      expect(reading.with_said("I will make a cat. Here.")).to eq("I will make a cat. Here.")
    end

    it "stands where it was shown, each of several" do
      streamed = "One."
      expect(reading.say(streamed, "unused")).to be_nil
      streamed += (second = reading.say(streamed, "A dog next."))
      expect(second).to eq("\n\nA dog next.\n\n")
      streamed += "Two."
      expect(reading.say(streamed, "unused")).to be_nil
      streamed += reading.say(streamed, "A bird last.")
      expect(reading.with_said("One.Two.Three.")).to eq("#{streamed}Three.")
      expect(reading.with_said("One.\n\nTwo.\n\nThree.")).to eq("#{streamed}Three.")
      expect(reading.with_said("Another text.")).to eq("One.\n\nA dog next.\n\nTwo.\n\nA bird last.\n\nAnother text.")
    end

    it "is added for each of two calls in a row, and stands after a text with spaces" do
      streamed = "I will look."
      expect(reading.say(streamed, "unused")).to be_nil
      streamed += reading.say(streamed, "A dog.")
      streamed += reading.say(streamed, "A bird.")
      expect(reading.with_said("I will look. Done.")).to eq("I will look.\n\nA dog.\n\nA bird.\n\nDone.")
    end

    it "keeps what the model wrote before the tool when the answer lacks it" do
      reading.say("I will make a cat.", "unused")
      expect(reading.with_said("Here it is.")).to eq("I will make a cat.\n\nHere it is.")
      expect(reading.with_said("I will make a cat.\n\nHere it is.")).to eq("I will make a cat.\n\nHere it is.")
    end

    it "has no directive" do
      expect(reading.say("", "<<TTS:warm>>I will.")).to eq("I will.\n\n")
    end

    it "is gone with a text that was cleared" do
      reading.say("", "I will.")
      reading.restart
      expect(reading.with_said("Done.")).to eq("Done.")
    end

    it "does not put back what the model wrote before the text was cleared" do
      reading.say("I will look.", "")
      reading.restart
      expect(reading.with_said("Done.")).to eq("Done.")
    end
  end

  it "gives each part of the text once" do
    expect(reading.take_early("One.", limit: 100)).to eq("One.")
    expect(reading.take_early("One.", limit: 100)).to be_nil
    expect(reading.take_early("One. Two.", limit: 100)).to eq("Two.")
    expect(reading.take_rest("One. Two. Three.")).to eq("Three.")
    expect(reading.early_bytes).to eq("One.Two.".bytesize)
  end

  it "leaves text that does not fit in the limit, counted for the whole answer, for the end" do
    expect(reading.take_early("12345", limit: 8)).to eq("12345")
    expect(reading.take_early("1234567890", limit: 8)).to be_nil
    expect(reading.take_rest("1234567890")).to eq("67890")
  end

  it "takes the directive off the text and keeps it for the rest" do
    expect(reading.take_early("<<TTS:warm>>One.", limit: 100)).to eq("One.")
    expect(reading.style).to eq("warm")
    expect(reading.take_rest("<<TTS:warm>>One. Two.")).to eq("Two.")
    expect(reading.style).to eq("warm")
  end

  it "starts over with a text that was cleared" do
    reading.take_early("One.", limit: 100)
    reading.restart
    expect(reading.take_rest("Two.")).to eq("Two.")
  end
end

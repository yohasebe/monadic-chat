# frozen_string_literal: true

require_relative "../../spec_helper"
require_relative "../../../lib/monadic/utils/speech_parts"

# A text to read aloud cut into parts: slices of the text, within the
# limit, cut where a reader pauses, never inside an address, a number or an
# abbreviation, nor inside a character.
RSpec.describe Monadic::Utils::SpeechParts do
  def split(text, limit = 40) = described_class.split(text, limit: limit)

  it "keeps a text within the limit whole, and gives nothing for spaces" do
    expect(split("Hello there.", 500)).to eq(["Hello there."])
    expect(split(" \n\t ")).to eq([])
  end

  it "cuts at paragraphs first, then at the ends of sentences, then at clauses" do
    text = "First paragraph here.\n\nSecond one is a little longer. It has two sentences in it, both short."
    expect(split(text)).to eq(["First paragraph here.", "Second one is a little longer.",
                               "It has two sentences in it, both short."])
    expect(split("a fairly long clause without a stop, then another long clause, and more of it", 40))
      .to eq(["a fairly long clause without a stop,", "then another long clause, and more of it"])
  end

  it "ends a Japanese sentence after its closing marks, with no spaces needed" do
    expect(split("春の終わりに、彼は「行こう。」と言った。次の文はここから始まって少し長く続きます！", 30))
      .to eq(["春の終わりに、彼は「行こう。」と言った。", "次の文はここから始まって少し長く続きます！"])
  end

  it "does not cut inside an address, a number or an abbreviation" do
    text = "See https://example.com/a.b?x=1, then go. Pi is 3.14 and Mr. Smith paid 1,000 dollars today."
    parts = split(text, 45)
    expect(parts).to all(satisfy { |part| part.length <= 45 })
    expect(parts.join(" ")).to include("https://example.com/a.b?x=1", "3.14", "Mr. Smith", "1,000")
    expect(parts).not_to include(end_with("Mr."))
  end

  it "cuts a stretch with no pause at the limit, between whole characters" do
    family = "👨‍👩‍👧"
    parts = split("#{'あ' * 9}#{family}#{'い' * 9}", 10)
    expect(parts.first).to eq("あ" * 9)
    expect(parts[1]).to start_with(family)
    expect(parts.join).to eq("#{'あ' * 9}#{family}#{'い' * 9}")
  end

  it "keeps the first part short when asked, so that a speech starts soon" do
    text = "Hello there, and welcome back. #{'This sentence goes on for a while with more words. ' * 12}"
    parts = described_class.split(text, limit: 500, first: 40)
    expect(parts.first).to eq("Hello there, and welcome back.")
    expect(parts.drop(1)).to all(satisfy { |part| part.length <= 500 })
    expect(parts.drop(1).first.length).to be > 40
  end

  it "keeps the first part shorter still for a text mostly in Chinese, Japanese or Korean" do
    ja = "春の終わりに、私たちは古い駅の近くで待ち合わせをした。窓の外では雨が静かに降り続き、店の中には珈琲の香りが満ちていた。"
    parts = described_class.split(ja, first: described_class::FIRST)
    expect(parts.first).to eq("春の終わりに、私たちは古い駅の近くで待ち合わせをした。")
    expect(parts.first.length).to be <= described_class::FIRST_CJK
    en = "Sure, here is a short overview of the three options, with what each one costs and how long it takes."
    expect(described_class.split(en, first: described_class::FIRST).first.length).to be > described_class::FIRST_CJK
  end

  it "gives slices of the text in order, with only the spaces at their edges left out" do
    text = "One. Two, three; four.\n\nFive six seven eight nine ten. Eleven twelve."
    expect(split(text, 20).join(" ").gsub(/\s+/, " ")).to eq(text.gsub(/\s+/, " "))
  end
end

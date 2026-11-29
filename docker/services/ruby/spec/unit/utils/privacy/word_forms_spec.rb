# frozen_string_literal: true

require "spec_helper"
require_relative "../../../../lib/monadic/utils/privacy/word_forms"

# A hidden word is the same word in other case or width, with characters
# that show nothing in it, and with its parts joined by any separator or
# none; written otherwise, it is not taken from inside a longer Latin word.
RSpec.describe Monadic::Utils::Privacy::WordForms do
  def found(text, words) = described_class.spans(text, words).sort.map { |first, last, _| text[first...last] }

  let(:words) { ["Ada Lovelace"] }

  {
    "as written" => "Ada Lovelace",
    "in other case" => "ADA lovelace",
    "in full width" => "Ａｄａ　Ｌｏｖｅｌａｃｅ",
    "with a no-break space" => "Ada Lovelace",
    "across a line break and an indent" => "Ada\n    Lovelace",
    "with an underscore" => "ada_lovelace",
    "with a hyphen" => "Ada-Lovelace",
    "with a dash" => "Ada–Lovelace",
    "with a middle dot" => "Ada・Lovelace",
    "with no separator" => "AdaLovelace",
    "with a zero-width space inside a part" => "Ada Love​lace",
    "with a soft hyphen inside a part" => "Ada Love­lace"
  }.each do |kind, form|
    it "finds the word #{kind}, as the place it is written" do
      text = "met #{form}, today"
      expect(found(text, words)).to eq([form])
      expect(described_class.holds?(text, words)).to be(true)
    end
  end

  it "finds the word as written also inside a longer word, and written otherwise only apart from Latin letters" do
    expect(found("Annette, annette, ann, annual, Ann2", ["Ann"])).to eq(%w[Ann ann Ann])
  end

  it "finds a word in text without spaces, and in half-width kana" do
    expect(found("担当は江戸川今太郎さん", ["江戸川今太郎"])).to eq(["江戸川今太郎"])
    expect(found("ｶﾞﾝﾀﾞﾑと", ["ガンダム"])).to eq(["ｶﾞﾝﾀﾞﾑ"])
  end

  it "gives places in the text as it is when a form is longer or shorter folded" do
    text = "ﬁle ㍿ file"
    expect(found(text, ["file"])).to eq(["ﬁle", "file"])
  end

  it "does not find a word whose parts are apart in another way, or not there" do
    expect(described_class.holds?("Ada wrote; Lovelace read", words)).to be(false)
    expect(described_class.holds?("Ada Love lace", words)).to be(false)
    expect(described_class.holds?("", words)).to be(false)
    expect(described_class.holds?("anything", [])).to be(false)
  end

  it "gives a place written both ways once" do
    expect(described_class.spans("Ada Lovelace", words).size).to eq(1)
  end
end

# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/text_edits"

RSpec.describe Monadic::Utils::TextEdits do
  refused = described_class::Refused

  it "replaces each part named, whatever the order of the edits, and nothing else" do
    text = "one\r\ntwo\n\nthree"
    expect(described_class.apply(text, [["three", "3"], ["one", "1"]])).to eq("1\r\ntwo\n\n3")
    expect(described_class.apply(text, [["two\n", ""]])).to eq("one\r\n\nthree")
    expect(text).to eq("one\r\ntwo\n\nthree")
  end

  it "takes both texts as they are written, never as a pattern" do
    expect(described_class.apply("a.c abc", [["a.c", "\\0 \\1 $&"]])).to eq("\\0 \\1 $& abc")
  end

  it "finds every edit in the text as given, not in what another edit made" do
    expect(described_class.apply("a b", [%w[a b], %w[b c]])).to eq("b c")
    expect { described_class.apply("a", [%w[a b], %w[b c]]) }.to raise_error(refused, /edit 2 was not found/)
  end

  it "refuses what is not there, is there twice (overlapping too), is empty, or overlaps another edit" do
    expect { described_class.apply("one", [%w[two 2]]) }.to raise_error(refused, /not found/)
    expect { described_class.apply("one one", [%w[one 1]]) }.to raise_error(refused, /more than once/)
    expect { described_class.apply("aaa", [%w[aa b]]) }.to raise_error(refused, /more than once/)
    expect { described_class.apply("one", [["", "x"]]) }.to raise_error(refused, /does not say/)
    expect { described_class.apply("abc", [%w[bc x], %w[ab y]]) }.to raise_error(refused, /Edits 1 and 2/)
    expect { described_class.apply("one", []) }.to raise_error(refused, /No edits/)
    expect { described_class.apply("one", [%w[one 1]] * (described_class::LIMIT + 1)) }.to raise_error(refused, /At most/)
  end

  it "changes parts that touch each other" do
    expect(described_class.apply("abcd", [%w[ab 1], %w[cd 2]])).to eq("12")
  end

  describe ".blocks" do
    it "reads the form it shows, one or more, with text around them" do
      expect(described_class.blocks(described_class::BLOCK_FORM))
        .to eq([["the lines to change, copied exactly as they are now", "the lines that take their place"]])
      reply = "Here:\n<<<<<<< SEARCH\n  a\n\n  b\n=======\n>>>>>>> REPLACE\nand\n<<<<<<< SEARCH\nc\n=======\nd\ne\n>>>>>>> REPLACE\n"
      expect(described_class.blocks(reply)).to eq([["  a\n\n  b", ""], ["c", "d\ne"]])
    end

    it "is nil for a reply without blocks" do
      expect(described_class.blocks("<p>\n- a\n+ b\n=======\n</p>")).to be_nil
      expect(described_class.blocks(nil)).to be_nil
    end
  end

  it "refuses blocks of which one is not whole" do
    whole = "<<<<<<< SEARCH\na\n=======\nb\n>>>>>>> REPLACE\n"
    ["<<<<<<< SEARCH\nc", "<<<<<<< SEARCH\nc\n=======\nd", ">>>>>>> REPLACE"].each do |rest|
      expect { described_class.blocks(whole + rest) }.to raise_error(described_class::Refused)
    end
  end
end

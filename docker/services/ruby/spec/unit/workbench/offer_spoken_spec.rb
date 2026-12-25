# frozen_string_literal: true

require_relative "../../spec_helper"
require_relative "../../../lib/monadic/workbench/offer"

# The line a reply that made an image ends with, as it is read aloud.
RSpec.describe "Monadic::Workbench::Offer.spoken" do
  let(:offer) { Monadic::Workbench::Offer }
  let(:line) { offer.reply_text(Struct.new(:path, :notice).new("a/b.jpg", nil)) }

  it "is what the page shows, in each language of the page" do
    source = File.read(File.expand_path("../../../public/js/i18n/translations.js", __dir__))
    languages = source.scan(/^  ([a-z]{2}): \{$/).flatten
    expect(offer::SPOKEN.keys).to eq(languages)
    expect(offer::SPOKEN.values).to eq(source.scan(/offerLine: "([^"]*)"/).flatten)
  end

  it "takes the place of the line, without the path, and leaves the rest" do
    expect(offer.spoken("A note.\n\n#{line}", "ja")).to eq("A note.\n\n#{offer::SPOKEN['ja']}")
    expect(offer.spoken(line, nil)).to eq(offer::SPOKEN["en"])
    expect(offer.spoken("Another text: `a.jpg`", "ja")).to eq("Another text: `a.jpg`")
    expect(offer.spoken(nil, "ja")).to be_nil
  end
end

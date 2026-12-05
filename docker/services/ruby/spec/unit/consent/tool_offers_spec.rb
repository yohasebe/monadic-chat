# frozen_string_literal: true

require "spec_helper"
require "set"
require_relative "../../../lib/monadic/consent/tool_offers"

# An offer of a tool that costs: made by the tool, tied to the reply, agreed
# to by the user's next message, and taken once by the same tool for the
# same thing.
RSpec.describe Monadic::Consent::ToolOffers do
  let(:offers) { described_class }
  let(:chat) { "c_1" }
  let(:session) { { chat_id: chat, messages: [{ "mid" => "u1", "role" => "user" }] } }
  let(:target) do
    offers::Target.new(kind: "music_critique", subject: "take.mp3", to: "Gemini", model: "gemini-audio",
                       about: "the piano solo", match: { "sha256" => "a" * 64, "focus" => "the piano solo" })
  end
  let(:shown) do
    { "kind" => "music_critique", "subject" => "take.mp3", "to" => "Gemini", "model" => "gemini-audio",
      "about" => "the piano solo" }
  end
  let(:reply) { { "mid" => "r1", "role" => "assistant", "text" => "Shall I?" } }

  before { offers.clear! }
  after { offers.clear! }

  def offered
    made = offers.offer(chat_id: chat, request_id: "q1", target: target)
    @sent = offers.reply_kept(chat_id: chat, request_id: "q1", reply: reply)
    session[:messages] << reply
    made
  end

  def agree(id, request_id: "q2", has: Set["critique_music"])
    message = { "mid" => "u2", "role" => "user" }
    offers.receive(session, chat_id: chat, offer_id: id, request_id: request_id, message: message,
                            available: ->(tool) { has.include?(tool) })
  end

  def start_over
    offers.clear!
    reply.delete("tool_offer")
    session[:chat_id] = chat
    session[:messages].replace([{ "mid" => "u1", "role" => "user" }])
    offered
  end

  it "ties the offer to its reply, which keeps it without the id, and tells the page what the button says" do
    offer = offered

    expect(@sent).to eq({ "type" => "tool_offer", "mid" => "r1", "offer_id" => offer.id }.merge(shown))
    expect(offer.id).to match(offers::ID)
    expect(reply["tool_offer"]).to eq(shown.merge("state" => "offered"))
    expect(reply.to_s).not_to include(offer.id)
    expect(@sent.to_s).not_to include("sha256")
  end

  it "is agreed to by the next message that carries its id, and taken once by a call for the same thing" do
    offer = offered
    expect(agree(offer.id)&.id).to eq(offer.id)
    expect(reply["tool_offer"]["state"]).to eq("accepted")
    expect(offers.accepted(chat, "q2")&.id).to eq(offer.id)

    other = offers::Target.new(kind: "music_critique", subject: "take.mp3", to: "Gemini",
                               match: { "sha256" => "b" * 64, "focus" => "" })
    expect(offers.take(chat, "q2", other)).to be_nil
    expect(offers.take(chat, "q3", target)).to be_nil
    expect(offers.take(chat, "q2", target)&.id).to eq(offer.id)
    expect(offers.take(chat, "q2", target)).to be_nil
    expect(offers.accepted(chat, "q2")).to be_nil
    expect(offers.answered?(chat, "q2")).to be true
  end

  it "gives the offer to one of several calls made together" do
    offer = offered
    agree(offer.id)
    taken = Array.new(8) { Thread.new { offers.take(chat, "q2", target) } }.map { |thread| thread.join(5)&.value }.compact

    expect(taken.size).to eq(1)
  end

  it "is taken away by a message without its id or with another id" do
    [nil, "to_#{'0' * 32}", 42, "so_#{'a' * 32}"].each do |given|
      start_over
      expect(agree(given)).to be_nil
      expect(reply["tool_offer"]["state"]).to eq("declined")
      expect(offers.take(chat, "q2", target)).to be_nil
    end
  end

  it "is not agreed to in the turn it was made, once another message came after its reply, or in another chat" do
    offer = start_over
    expect(agree(offer.id, request_id: "q1")).to be_nil

    offer = start_over
    session[:messages] << { "mid" => "u2", "role" => "user" }
    expect(agree(offer.id)).to be_nil

    offer = start_over
    session[:chat_id] = "c_other"
    expect(agree(offer.id)).to be_nil
  end

  it "is not agreed to while the chat may not run its tool" do
    offer = offered
    expect(agree(offer.id, has: Set["another_tool"])).to be_nil
    expect(reply["tool_offer"]["state"]).to eq("declined")
  end

  it "keeps a reply's offer as accepted once the user agreed, whatever takes the offer away after" do
    offer = offered
    agree(offer.id)
    offers.decline(chat, session[:messages])
    expect(reply["tool_offer"]["state"]).to eq("accepted")

    offer = start_over
    agree(offer.id)
    offers.take(chat, "q2", target)
    offers.decline(chat, session[:messages])
    expect(reply["tool_offer"]["state"]).to eq("accepted")
  end

  it "is neither agreed to nor used once its chat was taken up again from the history" do
    offer = offered
    Monadic::Workspace::Chats.renew_epoch!(chat)
    expect(agree(offer.id)).to be_nil
    expect(reply["tool_offer"]["state"]).to eq("declined")

    offer = start_over
    agree(offer.id)
    Monadic::Workspace::Chats.renew_epoch!(chat)
    expect(offers.take(chat, "q2", target)).to be_nil
  end

  it "leaves out a part the offer does not have" do
    plain = offers::Target.new(kind: "music_critique", subject: "take.mp3", to: "Gemini", match: {})
    expect(plain.chip).to eq("kind" => "music_critique", "subject" => "take.mp3", "to" => "Gemini")
  end

  it "is not shown for a reply of another turn, and a new offer replaces the one before" do
    offers.offer(chat_id: chat, request_id: "q1", target: target)
    expect(offers.reply_kept(chat_id: chat, request_id: "q9", reply: reply)).to be_nil
    expect(reply).not_to have_key("tool_offer")

    first = offers.offer(chat_id: chat, request_id: "q1", target: target)
    second = offers.offer(chat_id: chat, request_id: "q1", target: target)
    expect(offers.reply_kept(chat_id: chat, request_id: "q1", reply: reply)["offer_id"]).to eq(second.id)
    expect(first.id).not_to eq(second.id)
  end

  it "is taken away by a Reset or a Load, and its reply keeps that" do
    offered
    expect(offers.decline(chat, session[:messages])).not_to be_nil
    expect(reply["tool_offer"]["state"]).to eq("declined")
    expect(offers.decline(chat)).to be_nil
  end

  it "takes only a known kind" do
    unknown = offers::Target.new(kind: "format_disk", subject: "x", to: "y", match: {})
    expect { offers.offer(chat_id: chat, request_id: "q1", target: unknown) }.to raise_error(ArgumentError)
  end

  it "keeps from a file or the history only a state it can show" do
    good = { "kind" => "music_critique", "subject" => "take.mp3", "to" => "Gemini", "state" => "accepted" }
    full = shown.merge("state" => "declined")
    expect(offers.clean_state(good.merge("offer_id" => "to_#{'a' * 32}", "match" => { "x" => 1 }))).to eq(good)
    expect(offers.clean_state(full)).to eq(full)
    [
      good.merge("kind" => "format_disk"), good.merge("state" => "used"), good.merge("subject" => ""),
      good.merge("subject" => "x" * 201), good.merge("to" => 7), good.merge("to" => "x" * 81),
      good.merge("model" => ""), good.merge("about" => "x" * 1001), good.merge("model" => ["m"]), "text", nil
    ].each { |value| expect(offers.clean_state(value)).to be_nil }
  end

  it "cuts what the button names" do
    long = offers::Target.new(kind: "music_critique", subject: "s" * 500, to: "t" * 500, model: "m" * 500,
                              about: "a" * 1500, match: {})
    expect(long.chip.values_at("subject", "to", "model", "about").map(&:length)).to eq([200, 80, 80, 1000])
  end
end

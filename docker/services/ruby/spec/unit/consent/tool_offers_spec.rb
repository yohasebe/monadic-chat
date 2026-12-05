# frozen_string_literal: true

require "spec_helper"
require "set"
require_relative "../../../lib/monadic/consent/tool_offers"
require_relative "../../support/tool_offer_connection"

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

  include ToolOfferConnection

  before { offers.clear! }

  def take(request_id, of = target, generation: @offer_generation)
    offers.take(chat, request_id, of, tab: ToolOfferConnection::TAB, generation: generation)
  end
  after { offers.clear! }

  def offered
    made = offers.offer(chat_id: chat, request_id: "q1", target: target, tab: ToolOfferConnection::TAB, generation: @offer_generation)
    @sent = offers.reply_kept(chat_id: chat, request_id: "q1", reply: reply)
    session[:messages] << reply
    made
  end

  def agree(id, request_id: "q2", has: Set["critique_music"], generation: @offer_generation)
    message = { "mid" => "u2", "role" => "user" }
    offers.receive(session, chat_id: chat, offer_id: id, request_id: request_id, message: message,
                            available: ->(tool) { has.include?(tool) }, tab: ToolOfferConnection::TAB,
                            generation: generation)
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
    expect(take("q2", other)).to be_nil
    expect(take("q3")).to be_nil
    expect(take("q2")&.id).to eq(offer.id)
    expect(take("q2")).to be_nil
    expect(offers.accepted(chat, "q2")).to be_nil
    expect(offers.answered?(chat, "q2")).to be true
  end

  it "gives the offer to one of several calls made together" do
    offer = offered
    agree(offer.id)
    taken = Array.new(8) { Thread.new { take("q2") } }.map { |thread| thread.join(5)&.value }.compact

    expect(taken.size).to eq(1)
  end

  it "is taken away by a message without its id or with another id" do
    [nil, "to_#{'0' * 32}", 42, "so_#{'a' * 32}"].each do |given|
      start_over
      expect(agree(given)).to be_nil
      expect(reply["tool_offer"]["state"]).to eq("declined")
      expect(take("q2")).to be_nil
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
    take("q2")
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
    expect(take("q2")).to be_nil
  end

  describe "the connection it was made on" do
    it "is not made on a connection that is no longer the tab's, and leaves the tab's offer as it is" do
      kept = offered
      reconnect!
      expect(offers.offer(chat_id: chat, request_id: "q9", target: target, tab: ToolOfferConnection::TAB, generation: 1)).to be_nil
      expect(offers::STORE.find(chat)).to equal(kept)
    end

    it "is not changed by a message, a Load or a chat left through a connection that was replaced" do
      old = offered
      reconnect!
      offers.clear!
      reply.delete("tool_offer")
      session[:messages].replace([{ "mid" => "u1", "role" => "user" }])
      newer = offered

      expect(agree(old.id, generation: 1)).to be_nil
      expect(agree(nil, generation: 1)).to be_nil
      expect(offers.decline(chat, session[:messages], by: [ToolOfferConnection::TAB, 1])).to be_nil
      expect(offers.decline(chat, of: [ToolOfferConnection::TAB, 1])).to be_nil
      expect(offers::STORE.find(chat)).to equal(newer)
      expect(reply["tool_offer"]["state"]).to eq("offered")
      expect(agree(newer.id)&.id).to eq(newer.id)
    end

    it "is not agreed to through the connection that replaced its own" do
      offer = offered
      reconnect!

      expect(agree(offer.id)).to be_nil
      expect(reply["tool_offer"]["state"]).to eq("declined")
    end

    it "is not used once the tab connected again after the agreement, by the old call or a new one" do
      offer = offered
      agree(offer.id)
      offer_reply("q2")
      reconnect!

      expect(take("q2", generation: 1)).to be_nil
      expect(take("q2")).to be_nil
      expect(offers.accepted(chat, "q2")&.id).to eq(offer.id)
    end

    it "asks whether the connection is the tab's under the store's lock, in the step that changes the store" do
      held = []
      inner = Monadic::Consent::Connections.live
      lock = offers::STORE.instance_variable_get(:@lock)
      Monadic::Consent::Connections.live = lambda do |*given, &run|
        held << lock.owned?
        inner.call(*given, &run)
      end
      offer = offered
      agree(offer.id)
      take("q2")
      offers.decline(chat, session[:messages], by: [ToolOfferConnection::TAB, 1])

      expect(held.size).to eq(4)
      expect(held).to all(be true)
    end

    it "stays agreed to when the user agreed while its button was being written, though the write failed" do
      offer = offered
      written = offers.deliver(chat, @sent, session[:messages]) do
        agree(offer.id)
        false
      end

      expect(written).to be false
      expect(offers.accepted(chat, "q2")&.id).to eq(offer.id)
      expect(reply["tool_offer"]["state"]).to eq("accepted")
    end

    it "tells the page of its connection only, and is taken away when that could not be written" do
      offer = offered
      seen = []
      expect(offers.deliver(chat, @sent, session[:messages]) { |tab, generation| seen << [tab, generation] }).to be true
      expect(seen).to eq([[ToolOfferConnection::TAB, 1]])
      expect(offers::STORE.find(chat)).to equal(offer)

      expect(offers.deliver(chat, @sent, session[:messages]) { false }).to be false
      expect(offers::STORE.find(chat)).to be_nil
      expect(reply["tool_offer"]["state"]).to eq("declined")
      expect(offers.deliver(chat, @sent, session[:messages]) { raise "not asked" }).to be false
    end
  end

  describe "the reply of the turn that uses it" do
    it "is not used once that reply was cancelled, and stays unused" do
      offer = offered
      agree(offer.id)
      cancel_reply!("q2")

      expect(take("q2")).to be_nil
      expect(offers.accepted(chat, "q2")&.id).to eq(offer.id)
    end

    it "is used when the Cancel comes after it was taken" do
      offer = offered
      agree(offer.id)
      expect(take("q2")&.id).to eq(offer.id)
      cancel_reply!("q2")
      expect(take("q2")).to be_nil
    end

    it "is not used without a reply being written for the turn, or with one of another turn, chat or connection" do
      offer = offered
      agree(offer.id)
      [nil, ToolOfferConnection::Reply.new("q3", chat, ToolOfferConnection::TAB, 1, true),
       ToolOfferConnection::Reply.new("q2", "c_other", ToolOfferConnection::TAB, 1, true),
       ToolOfferConnection::Reply.new("q2", chat, "tab-2", 1, true),
       ToolOfferConnection::Reply.new("q2", chat, ToolOfferConnection::TAB, 2, true)].each do |other|
        @offer_replies["q2"] = other
        Monadic::Consent::Connections.reply = ->(request_id) { @offer_replies[request_id] }
        expect(take("q2")).to be_nil
      end
      expect(offers.accepted(chat, "q2")&.id).to eq(offer.id)
    end

    it "tells what became of the offer when a message closes it" do
      offer = offered
      told = []
      offers.receive(session, chat_id: chat, offer_id: offer.id, request_id: "q2", message: { "mid" => "u2" },
                              available: ->(_tool) { true }, tab: ToolOfferConnection::TAB, generation: 1) do |closed, state|
        told << [closed.mid, state]
      end
      expect(told).to eq([["r1", "accepted"]])
    end
  end

  it "leaves out a part the offer does not have" do
    plain = offers::Target.new(kind: "music_critique", subject: "take.mp3", to: "Gemini", match: {})
    expect(plain.chip).to eq("kind" => "music_critique", "subject" => "take.mp3", "to" => "Gemini")
  end

  it "is not shown for a reply of another turn, and a new offer replaces the one before" do
    offers.offer(chat_id: chat, request_id: "q1", target: target, tab: ToolOfferConnection::TAB, generation: @offer_generation)
    expect(offers.reply_kept(chat_id: chat, request_id: "q9", reply: reply)).to be_nil
    expect(reply).not_to have_key("tool_offer")

    first = offers.offer(chat_id: chat, request_id: "q1", target: target, tab: ToolOfferConnection::TAB, generation: @offer_generation)
    second = offers.offer(chat_id: chat, request_id: "q1", target: target, tab: ToolOfferConnection::TAB, generation: @offer_generation)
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
    expect { offers.offer(chat_id: chat, request_id: "q1", target: unknown, tab: ToolOfferConnection::TAB, generation: @offer_generation) }.to raise_error(ArgumentError)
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

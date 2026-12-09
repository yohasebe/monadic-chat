# frozen_string_literal: true

require_relative "../../spec_helper"
require_relative "../../../lib/monadic/browser_press"
require_relative "../../support/tool_offer_connection"

# The question about a button in a live voice conversation: who may answer
# it, how often, and until when.
RSpec.describe Monadic::BrowserPress::Live do
  include ToolOfferConnection

  let(:live) { described_class }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:bridge) { {} }
  let(:target) { Monadic::BrowserPress::Target.new(text: "English", kind: "button", occurrence: 1, address: "https://example.com/") }
  let(:now) { [100.0] }

  before do
    live.clear!
    allow(live).to receive(:clock) { now.first }
  end

  def offer(turn: 2)
    live.offer(chat_id: chat, target: target, tab: "tab-1", generation: 1, browser: 4, window: "W1", document: "L1",
               bridge: bridge, turn: turn)
  end

  def claim(id, tab: "tab-1", generation: 1, &block)
    live.claim(chat, id, tab: tab, generation: generation, &block)
  end

  it "gives the offer once, to the id it was made with" do
    made = offer
    expect(made.id).to match(live::ID)
    expect(claim(made.id)).to equal(made)
    expect(claim(made.id)).to be_nil
    expect(live.close(chat)).to be_nil
  end

  it "changes nothing for another id of the same form, or one of another form" do
    made = offer
    expect(claim("bpl_#{'0' * 32}")).to be_nil
    expect(claim("bp_#{'0' * 32}")).to be_nil
    expect(claim(nil)).to be_nil
    expect(live.close(chat, id: "bpl_#{'0' * 32}")).to be_nil
    expect(live.find(chat)).to equal(made)
    expect(claim(made.id)).to equal(made)
  end

  it "is not given for its id in another chat" do
    made = offer
    other = Monadic::Workspace::Ids.generate(:chat)
    expect(live.claim(other, made.id, tab: "tab-1", generation: 1)).to be_nil
    expect(live.close(other, id: made.id)).to be_nil
    expect(live.find(chat)).to equal(made)
  end

  it "does not ask again about a button set aside until the user has spoken, nor more than OFFERS times" do
    session = { turn: { n: 4 } }
    expect(live.refusal(session, target)).to be_nil
    live.set_aside!(session, target)
    expect(live.refusal(session, target)).to eq(:set_aside)
    other = Monadic::BrowserPress::Target.new(text: "Next", kind: "button", occurrence: 1, address: target.address)
    expect(live.refusal(session, other)).to be_nil
    # A turn opened by a sound, or by the app for its own reply.
    session[:turn] = { n: 6 }
    expect(live.refusal(session, target)).to eq(:set_aside)
    # Words of a turn before it was set aside, confirmed late.
    session[:spoken_n] = 4
    expect(live.refusal(session, target)).to eq(:set_aside)
    session[:spoken_n] = 5
    expect(live.refusal(session, target)).to be_nil

    live::OFFERS.times { live.asked!(session) }
    expect(live.refusal(session, other)).to eq(:limit)
  end

  it "is not given to another tab or an earlier connection, and stays for its own" do
    made = offer
    expect(claim(made.id, tab: "tab-2")).to be_nil
    expect(claim(made.id, generation: 0)).to be_nil
    expect(claim(made.id)).to equal(made)
  end

  it "is not given once the tab has a newer connection" do
    made = offer
    reconnect!
    expect(claim(made.id)).to be_nil
    expect(claim(made.id, generation: 2)).to be_nil
  end

  it "is not made on a connection that is not the tab's now" do
    reconnect!
    expect(offer).to be_nil
    expect(live.find(chat)).to be_nil
  end

  it "runs out after SECONDS and is then gone" do
    made = offer
    now[0] += live::SECONDS
    expect(live.find(chat).expired?).to be(false)
    now[0] += 0.5
    expect(claim(made.id)).to be_nil
    expect(live.find(chat)).to be_nil
  end

  it "is taken away when the block refuses it" do
    made = offer
    expect(claim(made.id) { |kept| !kept.bridge.equal?(bridge) }).to be_nil
    expect(live.find(chat)).to be_nil
  end

  it "is replaced by the chat's next offer" do
    first = offer
    second = offer
    expect(claim(first.id)).to be_nil
    expect(claim(second.id)).to equal(second)
  end

  it "closes only a waiting offer, and only when the block agrees" do
    made = offer(turn: 5)
    expect(live.close(chat) { |kept| kept.turn < 5 }).to be_nil
    expect(live.close(chat, id: made.id)).to equal(made)
    expect(live.find(chat)).to be_nil

    taken = claim(offer.id)
    expect(live.close(chat)).to be_nil
    live.finish(taken)
    expect(live.find(chat)).to be_nil
  end
end

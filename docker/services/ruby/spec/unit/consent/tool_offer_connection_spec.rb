# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/consent/tool_offers"

# The connection a tool's offer belongs to, as the WebSocket side knows it
# (WebSocketHelper.while_live), and the reply whose Cancel it heeds: what
# Consent::Connections.live and .reply are set to.
RSpec.describe "The connection and the reply a tool's offer is checked against" do
  let(:offers) { Monadic::Consent::ToolOffers }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:tab) { "tab-#{SecureRandom.hex(4)}" }
  let(:session) { { Monadic::Workspace::Chats::SESSION_KEY => chat } }
  let(:target) { offers::Target.new(kind: "music_critique", subject: "take.mp3", to: "Gemini", match: { "sha256" => "a" * 64 }) }

  before do
    offers.clear!
    WebSocketHelper.register_live_session(tab, session, 1, connection: Object.new)
  end

  after do
    offers.clear!
    [1, 2].each { |generation| WebSocketHelper.unregister_live_session(tab, generation) }
    WebSocketHelper::Replies.reset!
  end

  it "is the tab's connection of that generation, in that chat" do
    expect(WebSocketHelper.while_live(tab, 1, chat)).to be true
    expect(WebSocketHelper.while_live(tab, 1, chat) { :ran }).to eq(:ran)
    expect(WebSocketHelper.while_live(tab, 2, chat) { raise "not run" }).to be false
    expect(WebSocketHelper.while_live(tab, nil, chat)).to be false
    expect(WebSocketHelper.while_live("tab-other", 1, chat)).to be false
    expect(WebSocketHelper.while_live(tab, 1, "c_other")).to be false

    WebSocketHelper.register_live_session(tab, session, 2, connection: Object.new)
    expect(WebSocketHelper.while_live(tab, 1, chat)).to be false
    expect(WebSocketHelper.while_live(tab, 2, chat)).to be true
  end

  it "is not a connection that registered after the one that replaced it, nor one a newer connection claimed the tab from" do
    WebSocketHelper.register_live_session(tab, session, 2, connection: Object.new)
    expect(WebSocketHelper.register_live_session(tab, session, 1, connection: Object.new)).to be false
    expect(WebSocketHelper.while_live(tab, 1, chat)).to be false
    expect(WebSocketHelper.while_live(tab, 2, chat)).to be true

    other = "tab-#{SecureRandom.hex(4)}"
    first = WebSocketHelper.claim_session_state(other)
    WebSocketHelper.register_live_session(other, session, first, connection: Object.new)
    expect(WebSocketHelper.while_live(other, first, chat)).to be true
    second = WebSocketHelper.claim_session_state(other)
    expect(WebSocketHelper.while_live(other, first, chat)).to be false
    WebSocketHelper.register_live_session(other, session, second, connection: Object.new)
    expect(WebSocketHelper.while_live(other, second, chat)).to be true
    WebSocketHelper.unregister_live_session(other, second)
  end

  # An offer agreed to for the turn of request_id, whose reply is open.
  def agreed(request_id)
    made = offers.offer(chat_id: chat, request_id: "q1", target: target, tab: tab, generation: 1)
    reply = { "mid" => "r1", "role" => "assistant" }
    offers.reply_kept(chat_id: chat, request_id: "q1", reply: reply)
    session[:messages] = [reply]
    offers.receive(session, chat_id: chat, offer_id: made.id, request_id: request_id, message: { "mid" => "u2" },
                            available: ->(_tool) { true }, tab: tab, generation: 1)
    WebSocketHelper::Replies.open(request_id: request_id, chat_id: chat, tab: tab, generation: 1).first
  end

  def running(handle)
    handle.attach(Thread.current)
    handle.begin!
  end

  it "gives the offer to a call of a reply that is running on the tab's connection" do
    running(agreed("q2"))
    expect(offers.take(chat, "q2", target, tab: tab, generation: 1)).not_to be_nil
  end

  it "gives nothing for a reply that was cancelled, that has not begun, or that is not there" do
    handle = agreed("q2")
    expect(offers.take(chat, "q2", target, tab: tab, generation: 1)).to be_nil
    running(handle)
    handle.cancel!
    expect(offers.take(chat, "q2", target, tab: tab, generation: 1)).to be_nil
    WebSocketHelper::Replies.forget(handle)
    expect(offers.take(chat, "q2", target, tab: tab, generation: 1)).to be_nil
    expect(offers.accepted(chat, "q2")).not_to be_nil
  end

  it "lets the call that took the offer send again while its reply runs on the tab's connection" do
    handle = agreed("q2")
    running(handle)
    taken = offers.take(chat, "q2", target, tab: tab, generation: 1)

    expect(offers.going?(taken, "q2", tab: tab, generation: 1)).to be true
    expect(offers.going?(taken, "q3", tab: tab, generation: 1)).to be false
    expect(offers.going?(taken, "q2", tab: tab, generation: 2)).to be false
    handle.cancel!
    expect(offers.going?(taken, "q2", tab: tab, generation: 1)).to be false
  end

  it "does not let it send again once another connection took the tab's place or the chat was taken up again" do
    running(agreed("q2"))
    taken = offers.take(chat, "q2", target, tab: tab, generation: 1)
    allow(Monadic::Workspace::Chats).to receive(:epoch).with(chat).and_return(taken.epoch.to_i + 1)
    expect(offers.going?(taken, "q2", tab: tab, generation: 1)).to be false
    allow(Monadic::Workspace::Chats).to receive(:epoch).and_call_original
    expect(offers.going?(taken, "q2", tab: tab, generation: 1)).to be true

    WebSocketHelper.register_live_session(tab, session, 2, connection: Object.new)
    expect(offers.going?(taken, "q2", tab: tab, generation: 1)).to be false
  end

  it "gives nothing once another connection took the tab's place" do
    running(agreed("q2"))
    WebSocketHelper.register_live_session(tab, session, 2, connection: Object.new)

    expect(offers.take(chat, "q2", target, tab: tab, generation: 1)).to be_nil
    expect(offers.offer(chat_id: chat, request_id: "q3", target: target, tab: tab, generation: 1)).to be_nil
  end
end

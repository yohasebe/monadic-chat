# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/consent/connections"

# The connection a call is made through, as the WebSocket side knows it
# (WebSocketHelper.while_live), and the reply whose Cancel it heeds: what
# Consent::Connections.live and .reply are set to.
RSpec.describe "The connection and the reply a call is checked against" do
  let(:connections) { Monadic::Consent::Connections }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:tab) { "tab-#{SecureRandom.hex(4)}" }
  let(:session) { { Monadic::Workspace::Chats::SESSION_KEY => chat } }

  before do
    WebSocketHelper.register_live_session(tab, session, 1, connection: Object.new)
  end

  after do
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

  # The reply of the turn of request_id, open on the tab's connection.
  def reply_of(request_id)
    WebSocketHelper::Replies.open(request_id: request_id, chat_id: chat, tab: tab, generation: 1).first
  end

  def running(handle)
    handle.attach(Thread.current)
    handle.begin!
  end

  def going?(request_id, generation: 1)
    connections.going?(connections.of(tab, generation), chat, request_id)
  end

  it "lets a call send while its reply runs on the tab's connection" do
    handle = reply_of("q2")
    expect(going?("q2")).to be false
    running(handle)

    expect(going?("q2")).to be true
    expect(going?("q3")).to be false
    expect(going?("q2", generation: 2)).to be false
    handle.cancel!
    expect(going?("q2")).to be false
  end

  it "does not let it send once the reply is not there, or another connection took the tab's place" do
    handle = reply_of("q2")
    running(handle)
    WebSocketHelper.register_live_session(tab, session, 2, connection: Object.new)
    expect(going?("q2")).to be false

    WebSocketHelper::Replies.forget(handle)
    expect(going?("q2", generation: 2)).to be false
  end
end

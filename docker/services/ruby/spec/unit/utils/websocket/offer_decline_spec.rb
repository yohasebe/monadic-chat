# frozen_string_literal: true

require "spec_helper"
require_relative "../../../../lib/monadic/utils/websocket"
require_relative "../../../../lib/monadic/workspace"
require_relative "../../../support/tool_offer_connection"

# OFFER_DECLINE: the user set an offer aside on its reply. The offer of
# that kind is taken away by its own id, through the connection it was
# made on, and nothing else is changed.
RSpec.describe "An offer the user set aside on its reply" do
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:press) { Monadic::BrowserPress }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { chat_id: chat, messages: [], parameters: {}, _ws_generation: 1 } }
  let(:target) { press::Target.new(text: "Subscribe", kind: "button", occurrence: 1, address: "https://e.com/") }

  include ToolOfferConnection

  before do
    press::STORE.decline(chat)
    allow(host).to receive(:sync_session_state!)
  end

  after { press::STORE.decline(chat) }

  def set_aside(obj, generation: 1)
    host.send(:handle_ws_offer_decline, obj, session.merge(_ws_generation: generation), ToolOfferConnection::TAB)
  end

  # A press offered on the tab's connection and shown on its reply.
  def offered
    press.offer(chat_id: chat, request_id: "req_1", target: target, tab: ToolOfferConnection::TAB, generation: 1)
    reply = { "mid" => "r1", "role" => "assistant" }
    chip = press.reply_kept(chat_id: chat, request_id: "req_1", reply: reply)
    session[:messages] << reply
    chip["offer_id"]
  end

  it "takes the offer of that kind away by its id, and keeps what became of it" do
    id = offered

    expect(set_aside({ "kind" => "browser_press", "offer_id" => id })).not_to be_nil
    expect(press::STORE.find(chat)).to be_nil
    expect(session[:messages].last["browser_press"]["state"]).to eq("declined")
    expect(host).to have_received(:sync_session_state!).once
  end

  it "changes nothing for another id, no id, another kind or a kind it does not know" do
    id = offered

    [{ "kind" => "browser_press", "offer_id" => "bp_#{'0' * 32}" }, { "kind" => "browser_press" },
     { "kind" => "second_opinion", "offer_id" => id }, { "kind" => "image_creation", "offer_id" => id },
     { "offer_id" => id }].each do |obj|
      expect(set_aside(obj)).to be_nil
    end
    expect(press::STORE.find(chat)).not_to be_nil
    expect(session[:messages].last["browser_press"]["state"]).to eq("offered")
    expect(host).not_to have_received(:sync_session_state!)
  end

  it "takes away only an offer made on the connection that asks" do
    id = offered
    reconnect!

    expect(set_aside({ "kind" => "browser_press", "offer_id" => id }, generation: 2)).to be_nil
    expect(press::STORE.find(chat)).not_to be_nil
  end

  it "gives each kind the id it received and the connection that asks" do
    by = [ToolOfferConnection::TAB, 1]
    allow(Monadic::SecondOpinion).to receive(:decline).and_return(nil)
    allow(press).to receive(:decline).and_return(nil)

    set_aside({ "kind" => "second_opinion", "offer_id" => "so_1" })
    set_aside({ "kind" => "browser_press", "offer_id" => "bp_1" })

    expect(Monadic::SecondOpinion).to have_received(:decline).with(hash_including(chat_id: chat), chat, by: by, id: "so_1")
    expect(press).to have_received(:decline).with(chat, session[:messages], by: by, of: by, id: "bp_1")
  end

  describe "running code the AI asked to be allowed" do
    let(:consent) { Monadic::CodeRunConsent }

    before { consent.clear! }
    after { consent.clear! }

    def asked
      caller = Monadic::Workbench::Caller.new(chat_id: chat, request_id: "req_1", tab: ToolOfferConnection::TAB, generation: 1)
      consent.offer(caller)
      consent.reply_kept(chat_id: chat, request_id: "req_1", reply: { "mid" => "r1", "role" => "assistant" })["offer_id"]
    end

    it "is taken away by its id, and the chat is not allowed" do
      id = asked

      expect(set_aside({ "kind" => "code_run", "offer_id" => id })).not_to be_nil
      expect(consent::STORE.find(chat)).to be_nil
      expect(consent.allowed?(chat)).to be(false)
    end

    it "stays for another id or another kind, and for a connection that replaced its own" do
      id = asked

      expect(set_aside({ "kind" => "code_run", "offer_id" => "cr_#{'0' * 32}" })).to be_nil
      expect(set_aside({ "kind" => "browser_press", "offer_id" => id })).to be_nil
      reconnect!
      expect(set_aside({ "kind" => "code_run", "offer_id" => id }, generation: 2)).to be_nil
      expect(consent::STORE.find(chat)).not_to be_nil
    end
  end
end

# frozen_string_literal: true

require 'spec_helper'
require 'json'
require_relative '../../../../lib/monadic/utils/websocket'
require_relative '../../../../lib/monadic/shared_tools/browser_tools'
require_relative '../../../support/tool_offer_connection'

# A button the AI of a live conversation offered to press: the page's
# answer has the server press it once, and the session ends the question
# with the user's next utterance, with its own end and with the chat's.
RSpec.describe 'A button offered in a Live Conversation' do
  include ToolOfferConnection

  let(:live) { Monadic::BrowserPress::Live }
  let(:tools) { MonadicSharedTools::BrowserTools }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:queue) { [].tap { |q| def q.enqueue(cmd) = push(cmd) } }
  let(:state) { { cmd_queue: queue, chat_id: chat, session_ready: true, offered_tool_names: %w[press_in_browser], turn: { n: 2, response_id: 'r1' } } }
  let(:host) do
    Class.new do
      include WebSocketHelper

      attr_accessor :session

      def sent = (@sent ||= [])
      def send_or_broadcast(payload, _id) = sent << JSON.parse(payload)
      def sync_session_state!; end
    end.new
  end
  let(:conn) do
    Class.new do
      def writes = (@writes ||= [])
      def write(body) = writes << JSON.parse(body)
      def flush; end
    end.new
  end
  let(:told) { [] }
  let(:target) { Monadic::BrowserPress::Target.new(text: 'English', kind: 'button', occurrence: 1, address: 'https://example.com/') }

  before do
    live.clear!
    host.session = { chat_id: chat, _ws_generation: 1, _sts: state, parameters: {}, messages: [] }
    Thread.current[:websocket_session_id] = 'tab-1'
    allow(WebSocketHelper).to receive(:send_to_live_connection) do |tab, json, chat_id:|
      told << [tab, JSON.parse(json).slice('event', 'offer_id', 'state'), chat_id]
      true
    end
    allow(Thread).to receive(:new).and_yield
    allow(tools).to receive(:press_agreed).and_return({ success: true, navigated: false })
  end

  after { Thread.current[:websocket_session_id] = nil }

  def offer(bridge: state, turn: 2)
    live.offer(chat_id: chat, target: target, tab: 'tab-1', generation: 1, browser: 4, window: 'W1', document: 'L1',
               bridge: bridge, turn: turn)
  end

  def answer(id, with = 'allow')
    host.send(:handle_browser_press_live, nil, { 'offer_id' => id, 'answer' => with })
  end

  describe 'the answer of the page' do
    it 'has the button pressed once, and tells the page and the model' do
      made = offer
      answer(made.id)
      expect(tools).to have_received(:press_agreed).once.with(made, have_attributes(chat_id: chat, tab: 'tab-1', voice: true),
                                                              still: kind_of(Proc))
      expect(told).to eq([['tab-1', { 'event' => 'press_closed', 'offer_id' => made.id, 'state' => 'pressed' }, chat]])
      expect(queue).to eq([[:press_outcome, { outcome: 'pressed',
                                              record: { 'text' => 'English', 'state' => 'accepted', 'host' => 'example.com' } }]])
      expect(live.find(chat)).to be_nil

      answer(made.id)
      expect(tools).to have_received(:press_agreed).once
    end

    it 'says the browser moved, that the page was not the same, or that the result is not known' do
      allow(tools).to receive(:press_agreed).and_return({ success: true, navigated: true },
                                                        { success: false, error_code: 'page_changed' })
      answer(offer.id)
      answer(offer.id)
      allow(tools).to receive(:press_agreed).and_raise(IOError)
      answer(offer.id)
      expect(queue.map { |_, payload| payload[:outcome] }).to eq(%w[pressed_moved failed unknown])
      expect(queue.map { |_, payload| payload.key?(:record) }).to eq([true, false, false])
      expect(told.map { |_, message, _| message['state'] }).to eq(%w[pressed failed failed])
    end

    it 'sets the button aside for any answer but allow' do
      made = offer
      answer(made.id, 'yes')
      expect(tools).not_to have_received(:press_agreed)
      expect(told.map { |_, message, _| message['state'] }).to eq(%w[declined])
      expect(queue).to eq([[:press_outcome, { outcome: 'declined' }]])
      expect(live.find(chat)).to be_nil
      expect(live.refusal(state, target)).to eq(:set_aside)
    end

    it 'is not set aside from another tab or an earlier connection' do
      made = offer
      Thread.current[:websocket_session_id] = 'tab-2'
      answer(made.id, 'skip')
      Thread.current[:websocket_session_id] = 'tab-1'
      host.session[:_ws_generation] = 0
      answer(made.id, 'skip')
      expect(live.find(chat)).to equal(made)
      expect(told).to be_empty
      expect(queue).to be_empty
    end

    it 'changes nothing for another id of the same form' do
      made = offer
      answer("bpl_#{'0' * 32}")
      answer("bpl_#{'0' * 32}", 'skip')
      expect(tools).not_to have_received(:press_agreed)
      expect(live.find(chat)).to equal(made)
      expect(queue).to be_empty
    end

    it 'presses nothing for the offer of a session that is over, of another chat, or without the tool' do
      made = offer(bridge: { cmd_queue: queue })
      answer(made.id)
      host.session[:chat_id] = Monadic::Workspace::Ids.generate(:chat)
      answer(offer.id)
      host.session[:chat_id] = chat
      state[:offered_tool_names] = []
      answer(offer.id)
      expect(tools).not_to have_received(:press_agreed)
      expect(queue).to be_empty
    end

    it 'does not tell a session that ended while the button was pressed' do
      made = offer
      allow(tools).to receive(:press_agreed) do |_offer, _caller, still:|
        host.session[:_sts] = nil
        expect(still.call).to be(false)
        { success: true }
      end
      answer(made.id)
      expect(queue).to be_empty
    end
  end

  describe 'the end of the question' do
    it "comes with the user's next utterance, not with words of the turn that asked or of one before" do
      made = offer(turn: 2)
      turn = { n: 2, user_partial: +'', user_msg_ref: { 'text' => 'Press it' }, item_id: 'i1', pending_fragments: [] }
      host.send(:sts_close_press_for_utterance, state, turn)
      host.send(:sts_close_press_for_utterance, state, { n: 1 })
      expect(live.find(chat)).to equal(made)

      host.send(:sts_close_press_for_utterance, state, { n: 3 })
      expect(live.find(chat)).to be_nil
      expect(told.map { |_, message, _| message['state'] }).to eq(%w[expired])
      expect(queue).to eq([[:press_outcome, { outcome: 'expired' }]])
    end

    it 'comes with words confirmed for a later turn, and an allow after it presses nothing' do
      made = offer(turn: 2)
      later = { id: 'C', n: 3, item_id: 'i9', user_partial: +'', pending_fragments: [],
                user_msg_ref: { 'mid' => 'm9', 'role' => 'user', 'text' => 'Never' } }
      state[:turn] = later
      state[:items] = { 'i9' => later }
      host.send(:sts_handle_transcription_completed, state, { 'item_id' => 'i9', 'transcript' => 'Never mind.' }, 'tab-1')
      expect(live.find(chat)).to be_nil
      expect(state[:spoken_n]).to eq(3)
      queue.clear
      answer(made.id)
      expect(tools).not_to have_received(:press_agreed)
      expect(queue).to be_empty
    end

    it 'does not let a button set aside be asked about again for a turn without words' do
      answer(offer.id, 'skip')
      state[:turn] = { n: 3 }
      expect(live.refusal(state, target)).to eq(:set_aside)
      host.send(:sts_close_press_for_utterance, state, { n: 2 })
      expect(live.refusal(state, target)).to eq(:set_aside)
      host.send(:sts_close_press_for_utterance, state, { n: 3 })
      expect(live.refusal(state, target)).to be_nil
    end

    it 'is not brought by an utterance without words' do
      made = offer(turn: 2)
      later = { n: 3, user_partial: +'', pending_fragments: [] }
      state[:turn] = later
      state[:items] = { 'i9' => later }
      allow(host).to receive(:sts_close_press_for_utterance).and_call_original
      host.send(:sts_handle_transcription_completed, state, { 'item_id' => 'i9', 'transcript' => '  ' }, 'tab-1')
      expect(host).not_to have_received(:sts_close_press_for_utterance)
      expect(live.find(chat)).to equal(made)
    end

    it 'comes when the session is torn down, for its own offer only' do
      other = offer(bridge: {})
      WebSocketHelper.sts_close_press_of(state, chat)
      expect(live.find(chat)).to equal(other)

      made = offer
      WebSocketHelper.sts_close_press_of(state, chat)
      expect(live.find(chat)).to be_nil
      expect(told).to eq([['tab-1', { 'event' => 'press_closed', 'offer_id' => made.id, 'state' => 'expired' }, chat]])
    end
  end

  describe 'what the model is told' do
    let(:press_turn) { { n: 9 } }

    before do
      allow(host).to receive(:sts_start_new_turn).and_return(press_turn)
      allow(host).to receive(:sts_open_gate)
    end

    def tell(outcome)
      host.send(:sts_tell_press_outcome, conn, state, { outcome: outcome }, 'tab-1')
    end

    def note
      WebSocketHelper::STS_NOTE_PREFIX
    end

    it 'is a note of the app with nothing of the page in it, then a reply is asked for' do
      tell('pressed')
      item = conn.writes.first['item']
      expect(item).to include('type' => 'message', 'role' => 'user')
      expect(item['content']).to eq([{ 'type' => 'input_text', 'text' => note + WebSocketHelper::STS_PRESS_OUTCOMES['pressed'] }])
      expect(JSON.generate(conn.writes)).not_to include('English', 'example.com')
      expect(conn.writes.last).to eq('type' => 'response.create')
      expect(state[:pending_response_turn]).to equal(press_turn)
    end

    it "keeps what was pressed for the next reply's card, and tells the model nothing of it" do
      record = { 'text' => 'English', 'state' => 'accepted', 'host' => 'example.com' }
      host.send(:sts_tell_press_outcome, conn, state, { outcome: 'pressed', record: record }, 'tab-1')
      expect(JSON.generate(conn.writes)).not_to include('English', 'example.com')
      expect(state[:press_record]).to eq(record)

      allow(host).to receive_messages(get_session_params: { 'app_name' => 'A' }, detect_language: 'en', sts_keep_turn_records: nil)
      2.times { host.send(:sts_send_assistant_card, state, { id: 't' }, 'It is in English now.', 'tab-1', interrupted: false) }
      cards = host.session[:messages].last(2)
      expect(cards.map { |card| card['browser_press'] }).to eq([record, nil])

      # Folded into the reply before it when the conversation stops.
      into = { 'role' => 'assistant', 'text' => 'Look above the browser.' }
      cards.first['ground_changes'] = [{ 'op' => 'drop', 'cid' => 'c1', 'id' => 'i1' }]
      host.send(:sts_fold_records, into, cards.first, host.session)
      expect(into['browser_press']).to eq(record)
      expect(into['ground_changes'].size).to eq(1)
    end

    it 'asks for no reply when the button was set aside or the question ran out' do
      tell('declined')
      tell('expired')
      expect(conn.writes.map { |w| w['type'] }).to eq(%w[conversation.item.create conversation.item.create])
    end

    it 'waits for the response being spoken to end before it asks for the reply' do
      state[:response_open] = true
      tell('failed')
      expect(conn.writes.map { |w| w['type'] }).to eq(%w[conversation.item.create])
      expect(state[:note_reply_due]).to be(true)

      allow(host).to receive(:sts_turn_for_response).and_raise(StopIteration)
      expect { host.send(:sts_handle_response_done, state, {}, 'tab-1') }.to raise_error(StopIteration)
      expect(queue).to eq([[:note_reply, nil]])
      host.send(:sts_reply_after_note, conn, state, 'tab-1')
      expect(conn.writes.last).to eq('type' => 'response.create')
    end

    it "asks for no reply of its own while the user's utterance waits for one" do
      state[:turn] = { n: 3 }
      tell('pressed')
      expect(conn.writes.map { |w| w['type'] }).to eq(%w[conversation.item.create])
      expect(host).not_to have_received(:sts_start_new_turn)
    end

    it 'goes to Gemini as a client turn that asks for the reply' do
      state[:provider] = 'gemini'
      tell('pressed')
      tell('declined')
      expect(conn.writes.map { |w| w['clientContent']['turnComplete'] }).to eq([true, false])
      expect(conn.writes.first['clientContent']['turns']).to eq([{ 'role' => 'user', 'parts' => [{ 'text' => note + WebSocketHelper::STS_PRESS_OUTCOMES['pressed'] }] }])
    end

    it 'says nothing of an outcome it does not know, or before the session is ready' do
      tell('bought')
      state[:session_ready] = false
      tell('pressed')
      expect(conn.writes).to be_empty
    end
  end
end

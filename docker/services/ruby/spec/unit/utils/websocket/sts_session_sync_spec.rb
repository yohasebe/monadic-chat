# frozen_string_literal: true

require 'spec_helper'
require 'json'
require_relative '../../../../lib/monadic/utils/websocket'

# The cards of a Live Conversation are made by its bridge, which runs apart
# from the tab's connection: the session's state (and with it the history)
# is kept under the conversation's tab as each card is made.
RSpec.describe 'Keeping the session of a Live Conversation as its cards are made' do
  let(:session) { { _ws_generation: 3, parameters: { 'app_name' => 'LiveConversationOpenAI' }, messages: [] } }
  let(:host) do
    sess = session
    Class.new do
      include WebSocketHelper

      define_method(:session) { sess }
      def send_or_broadcast(_payload, _id); end
      def get_session_params = session[:parameters]
      def detect_language(_text) = 'en'
      def record_history = (@recorded ||= []) << Thread.current[:websocket_session_id]
      def recorded = @recorded || []
    end.new
  end
  let(:kept) { [] }

  before do
    allow(WebSocketHelper).to receive(:update_session_state) do |tab, **given|
      kept << [tab, given[:messages].map { |m| m['text'] }, given[:generation]]
      true
    end
  end

  around do |example|
    was = Thread.current[:websocket_session_id]
    Thread.current[:websocket_session_id] = nil
    example.run
  ensure
    Thread.current[:websocket_session_id] = was
  end

  it "keeps the reply's card under the tab the conversation runs in, where no tab is the thread's own" do
    host.send(:sts_send_assistant_card, {}, { id: 't1' }, 'Hello.', 'tab-1', interrupted: false)
    expect(kept).to eq([['tab-1', ['Hello.'], 3]])
    expect(host.recorded).to eq(['tab-1'])
    expect(Thread.current[:websocket_session_id]).to be_nil
  end

  it 'keeps what the user said the same way' do
    state = { turn: { id: 't1', user_partial: +'', pending_fragments: [] } }
    host.send(:sts_handle_transcription_completed, state, { 'transcript' => 'Draw a cat.', 'item_id' => 'i1' }, 'tab-1')
    expect(kept.last).to eq(['tab-1', ['Draw a cat.'], 3])
  end

  it "puts the thread's tab back when keeping the session fails" do
    allow(WebSocketHelper).to receive(:update_session_state).and_raise(IOError)
    expect { host.send(:sts_send_assistant_card, {}, { id: 't1' }, 'Hello.', 'tab-1', interrupted: false) }.to raise_error(IOError)
    expect(Thread.current[:websocket_session_id]).to be_nil
  end

  describe 'after the session went on to another chat' do
    let(:began) { Monadic::Workspace::Ids.generate(:chat) }
    let(:state) { { chat_id: began, turn: { id: 't1', user_partial: +'', pending_fragments: [] } } }

    before { session[Monadic::Workspace::Chats::SESSION_KEY] = Monadic::Workspace::Ids.generate(:chat) }

    it 'makes no card of the reply still coming, and keeps nothing' do
      host.send(:sts_send_assistant_card, state, state[:turn], 'Hello.', 'tab-1', interrupted: false)
      expect(session[:messages]).to be_empty
      expect(kept).to be_empty
      expect(host.recorded).to be_empty
    end

    it 'makes no card of what the user said' do
      host.send(:sts_handle_transcription_completed, state, { 'transcript' => 'Draw a cat.', 'item_id' => 'i1' }, 'tab-1')
      expect(session[:messages]).to be_empty
      expect(kept).to be_empty
    end

    it 'makes the cards while the session is in the chat the conversation began in' do
      session[Monadic::Workspace::Chats::SESSION_KEY] = began
      host.send(:sts_send_assistant_card, state, state[:turn], 'Hello.', 'tab-1', interrupted: false)
      expect(session[:messages].map { |m| m['text'] }).to eq(['Hello.'])
    end
  end

  it 'makes the cards of a conversation begun before the session had a chat, until the session goes on to another' do
    state = { chat_id: nil }
    card = ->(text) { host.send(:sts_send_assistant_card, state, { id: text }, text, 'tab-1', interrupted: false) }
    card.call('One.')
    first = Monadic::Workspace::Chats.current(session)
    card.call('Two.')
    expect(state[:chat_id]).to eq(first)
    session[Monadic::Workspace::Chats::SESSION_KEY] = Monadic::Workspace::Ids.generate(:chat)
    card.call('Three.')
    expect(session[:messages].map { |m| m['text'] }).to eq(['One.', 'Two.'])
  end

  it 'does not write the history of a chat that hides words' do
    plain = Class.new do
      include WebSocketHelper

      attr_accessor :held

      def session = held
      def send_or_broadcast(_payload, _id); end
      def get_session_params = session[:parameters]
      def detect_language(_text) = 'en'
    end.new
    plain.held = session.merge(Monadic::Workspace::Chats::SESSION_KEY => Monadic::Workspace::Ids.generate(:chat))
    allow(Monadic::Utils::Privacy::Taint).to receive(:allows?).and_return(false)
    store = instance_double(Monadic::History::Store)
    allow(Monadic::History::Store).to receive(:default).and_return(store)
    expect(store).not_to receive(:save)
    plain.send(:sts_send_assistant_card, {}, { id: 't1' }, 'Hello.', 'tab-1', interrupted: false)
    expect(kept.size).to eq(1)
  end

  it "leaves the thread's own tab as it was" do
    Thread.current[:websocket_session_id] = 'tab-9'
    host.send(:sts_send_assistant_card, {}, { id: 't1' }, 'Hello.', 'tab-1', interrupted: false)
    expect(kept.last.first).to eq('tab-1')
    expect(Thread.current[:websocket_session_id]).to eq('tab-9')
  end
end

# frozen_string_literal: true

require 'spec_helper'
require 'async'
require 'async/queue'
require 'json'
require_relative '../../../../lib/monadic/utils/websocket'

# The user's own instructions in a Live conversation: settled as the server
# takes a Start, the same until the Stop, and kept with what the user says.
RSpec.describe 'Own instructions in a Live conversation' do
  own = Monadic::OwnInstructions
  key = own::KEY
  span_key = WebSocketHelper::STS_SPAN

  let(:sent) { [] }
  let(:logged) { [] }

  let(:harness) do
    msgs = sent
    Class.new do
      include WebSocketHelper
      attr_accessor :session
      public :handle_sts_start, :handle_sts_stop, :handle_sts_initiate, :handle_sts_audio_chunk,
             :build_sts_session_update_payload, :sts_greeting_instructions, :send_sts_session_update,
             :sts_handle_transcription_completed, :sts_merge_conversation_fragments!, :teardown_sts_session,
             :sts_session_notice

      define_method(:send_or_broadcast) { |json, _sid| msgs << (json.is_a?(String) ? JSON.parse(json) : json) }
      define_method(:send_to_client) { |_connection, payload| msgs << payload }
      def get_session_params = session[:parameters]
      def sync_session_state!; end
      def detect_language(_text) = 'en'
    end.new
  end

  def start(obj = {})
    harness.handle_sts_start(nil, { 'chat_model' => 'gpt-realtime-2.1', 'span' => 'one' }.merge(obj))
    harness.session[:_sts]
  end

  def stop = harness.handle_sts_stop(nil, {})

  def notices = sent.select { |m| m['type'] == 'sts_session' }.map { |m| m.slice('state', 'span') }

  before do
    taking = Struct.new(:settings).new({ 'allow_own_instructions' => true, 'initial_prompt' => 'The app prompt.' })
    stub_const('CONFIG', { 'OPENAI_API_KEY' => 'k', 'XAI_API_KEY' => 'k', 'GEMINI_API_KEY' => 'k' })
    stub_const('APPS', { 'Live' => taking, 'Plain' => Struct.new(:settings).new({ 'initial_prompt' => 'Plain prompt.' }) })
    harness.session = { parameters: { 'app_name' => 'Live', 'model' => 'gpt-realtime-2.1',
                                      'initial_prompt' => 'The app prompt.' },
                        messages: [{ 'role' => 'system', 'text' => 'The app prompt.' }] }
    allow(harness).to receive(:run_sts_bridge!) { sleep }
    allow(Thread.current).to receive(:[]).and_call_original
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |*args, &block| logged << (block ? block.call : args.first).to_s }
  end

  around { |example| Sync { example.run } }

  after { harness.teardown_sts_session(harness.session) }

  it 'puts the text after the prompt of the chat, under its heading, and nowhere else' do
    state = start(key => 'Answer in one sentence.')

    expect(state[:instructions]).to eq("The app prompt.\n\n#{own::HEADING}\n\nAnswer in one sentence.")
    expect(harness.session[:parameters][key]).to eq('Answer in one sentence.')
    expect(harness.session[:parameters]['initial_prompt']).to eq('The app prompt.')
    expect(harness.session[:messages].first['text']).to eq('The app prompt.')
    expect(notices).to eq([{ 'state' => 'accepted', 'span' => 'one' }])
  end

  it 'sends it to each provider in the session instructions and in the greeting' do
    { 'gpt-realtime-2.1' => 'openai', 'grok-voice-3.0' => 'xai', 'gemini-4-live' => 'gemini' }.each do |model, provider|
      state = start('chat_model' => model, key => 'Answer in one sentence.')
      expect(state[:provider]).to eq(provider)
      payload = harness.build_sts_session_update_payload(state)
      text = provider == 'gemini' ? payload.dig(:setup, :systemInstruction, :parts, 0, :text) : payload.dig(:session, :instructions)
      expect(text).to start_with("The app prompt.\n\n#{own::HEADING}\n\nAnswer in one sentence.")
      expect(harness.sts_greeting_instructions(state)).to include("#{own::HEADING}\n\nAnswer in one sentence.")
      stop
    end
  end

  it 'has the same text until the Stop, whatever is sent or set meanwhile' do
    first = start(key => 'First.')
    again = start(key => 'Second.')
    expect(again).to equal(first)
    expect(harness.session[:parameters][key]).to eq('First.')

    # The bridge made again (another voice): the conversation goes on.
    harness.session[:parameters][key] = 'Set meanwhile.'
    harness.teardown_sts_session(harness.session, keep_span: true)
    harness.handle_sts_audio_chunk(nil, { 'chat_model' => 'gpt-realtime-2.1', 'content' => '' })
    expect(harness.session[:_sts][:instructions]).to end_with("\n\nFirst.")
    expect(harness.session[:_sts][:own_instructions]).to eq('First.')
  end

  it 'takes the text of the next Start after a Stop: another, none, or the chat\'s' do
    start(key => 'First.')
    stop
    expect(harness.session[span_key]).to be_nil

    expect(start(key => 'Second.')[:instructions]).to end_with("\n\nSecond.")
    stop
    expect(start[:instructions]).to end_with("\n\nSecond.")
    stop
    state = start(key => '')
    expect(state[:instructions]).to eq('The app prompt.')
    expect(state[:own_instructions]).to be_nil
    expect(harness.session[:parameters]).not_to have_key(key)
  end

  it 'starts nothing with a text over the limit or a value that is not a text' do
    harness.session[:parameters][key] = 'Kept.'
    ['x' * (own::LIMIT + 1), 7, nil].each do |value|
      sent.clear
      expect(start(key => value)).to be_nil
      expect(harness.session[span_key]).to be_nil
      expect(harness.session[:parameters][key]).to eq('Kept.')
      expect(sent.find { |m| m['type'] == 'error' }['content']).to eq(own::REFUSED)
      expect(notices).to eq([{ 'state' => 'stopped', 'span' => 'one' }])
    end
  end

  it 'opens no bridge on audio alone, and none after the conversation ended' do
    harness.handle_sts_audio_chunk(nil, { 'chat_model' => 'gpt-realtime-2.1', 'content' => '' })
    expect(harness.session[:_sts]).to be_nil

    start(key => 'First.')
    harness.teardown_sts_session(harness.session)
    harness.handle_sts_audio_chunk(nil, { 'chat_model' => 'gpt-realtime-2.1', 'content' => '' })
    expect(harness.session[:_sts]).to be_nil
  end

  it 'leaves an app that does not take the text as it was' do
    harness.session[:parameters].merge!('app_name' => 'Plain', 'initial_prompt' => 'Plain prompt.')
    harness.handle_sts_audio_chunk(nil, { 'chat_model' => 'gpt-realtime-2.1', 'content' => '' })
    expect(harness.session[:_sts][:instructions]).to eq('Plain prompt.')
    stop

    state = start(key => 'Not taken.')
    expect(state[:instructions]).to eq('Plain prompt.')
    expect(state[:own_instructions]).to be_nil
    expect(harness.session[:parameters]).not_to have_key(key)
  end

  it 'keeps the text with what the user says, and not with the answer' do
    state = start(key => 'Answer in one sentence.')
    state[:turn] = { id: 't1', user_partial: +'', assistant_transcript: +'', gate_open: true, pending_fragments: [] }
    allow(Monadic::Workspace::TurnRange).to receive(:html).and_return({ 'type' => 'html' })

    harness.sts_handle_transcription_completed(state, { 'transcript' => 'Hello there' }, nil)

    said = harness.session[:messages].last
    expect(said).to include('role' => 'user', 'text' => 'Hello there', key => 'Answer in one sentence.')
  end

  it 'folds what the user said under the same text only' do
    said = lambda do |text, value|
      { 'role' => 'user', 'text' => text }.tap { |m| m[key] = value if value }
    end
    harness.session[:messages] = [said['a', 'A.'], said['b', 'A.'], said['c', 'B.'], said['d', nil], said['e', nil]]

    harness.sts_merge_conversation_fragments!(harness.session, { canon_start: 0 })

    expect(harness.session[:messages].map { |m| [m['text'], m[key]] })
      .to eq([["a\n\nb", 'A.'], ['c', 'B.'], ["d\n\ne", nil]])
  end

  it 'logs the size of what it sends, not the text' do
    state = start(key => 'A text that is only the user\'s.')
    conn = Struct.new(:written) do
      def write(body) = written << body
      def flush; end
    end.new([])

    harness.send_sts_session_update(conn, state)

    expect(conn.written.first).to include('only the user')
    expect(logged.join("\n")).not_to include('only the user')
    expect(logged.join("\n")).to match(/session\.update provider=openai bytes=\d+ instructions=\d+/)
  end

  it 'names the conversation in what it tells the page, with a name it can take' do
    expect(WebSocketHelper.sts_span_name('span' => 'k3x-9a_b')).to eq('k3x-9a_b')
    [nil, 7, '', 'a b', 'x' * 65].each { |name| expect(WebSocketHelper.sts_span_name('span' => name)).to be_nil }
    expect(WebSocketHelper.sts_session_notice('stopped', nil)).to eq({ 'type' => 'sts_session', 'state' => 'stopped' })

    start(key => 'First.')
    sent.clear
    stop
    expect(notices).to eq([{ 'state' => 'stopped', 'span' => 'one' }])
  end

  it 'goes on with the same text when a Start comes while its bridge is being made again' do
    first = start(key => 'First.')
    harness.teardown_sts_session(harness.session, keep_span: true)
    sent.clear

    start(key => 'Second.')
    expect(harness.session[:_sts]).not_to equal(first)
    expect(harness.session[:_sts][:own_instructions]).to eq('First.')
    expect(harness.session[:parameters][key]).to eq('First.')
    expect(notices).to be_empty

    start('span' => 'two', key => 'Third.')
    expect(harness.session[span_key]).to include(own: 'First.', name: 'one')
    expect(notices).to eq([{ 'state' => 'stopped', 'span' => 'two' }])
  end

  it 'does not ask for a greeting again with a Start sent again' do
    state = start('greet' => false)
    start('greet' => true)
    queued = []
    queued << state[:cmd_queue].dequeue until state[:cmd_queue].empty?
    expect(queued).to eq([[:start, false]])
  end

  it 'says a conversation that cannot start stopped, and settles nothing for it' do
    harness.session[:messages] = []
    harness.session[:parameters][key] = 'Kept.'
    allow(harness).to receive(:run_sts_bridge!).and_call_original

    stub_const('CONFIG', {})
    start(key => 'New.')
    expect(sent.map { |m| m['type'] }).to eq(%w[error sts_session])
    expect(sent.first['content']).to match(/OPENAI_API_KEY/)
    expect(notices).to eq([{ 'state' => 'stopped', 'span' => 'one' }])

    stub_const('CONFIG', { 'OPENAI_API_KEY' => 'k' })
    harness.session[:_sts_fatal] = 'gpt-realtime-2.1'
    sent.clear
    start(key => 'New.')
    expect(sent).to eq([{ 'type' => 'sts_session', 'state' => 'stopped', 'span' => 'one' }])

    expect(harness.session[:_sts]).to be_nil
    expect(harness.session[span_key]).to be_nil
    expect(harness.session[:messages]).to be_empty
    expect(harness.session[:parameters][key]).to eq('Kept.')
  end

  it 'tells the page the Start is taken before a bridge that fails says it stopped' do
    allow(harness).to receive(:run_sts_bridge!) do |state, sid|
      harness.send(:send_or_broadcast, harness.sts_session_notice('stopped', state[:span]).to_json, sid)
      harness.session[:_sts] = nil
      harness.session.delete(span_key)
    end

    start(key => 'First.')

    expect(notices.map { |n| n['state'] }).to eq(%w[accepted stopped])
    expect(harness.session[:parameters][key]).to eq('First.')
  end

  it 'stops the conversation a Stop names, and no later one' do
    start(key => 'First.')
    sent.clear

    harness.handle_sts_stop(nil, { 'span' => 'before' })
    expect(harness.session[span_key]).to include(name: 'one')
    expect(harness.session[:_sts]).not_to be_nil
    expect(sent).to eq([{ 'type' => 'sts_session', 'state' => 'stopped', 'span' => 'before', 'merged' => false }])

    harness.handle_sts_stop(nil, { 'span' => 'one' })
    expect(harness.session[span_key]).to be_nil
    expect(harness.session[:_sts]).to be_nil
  end

  it 'folds the conversation\'s messages at a Stop that comes while its bridge is being made again' do
    start(key => 'First.')
    2.times { |n| harness.session[:messages] << { 'role' => 'user', 'text' => "part #{n}", key => 'First.' } }
    harness.teardown_sts_session(harness.session, keep_span: true)
    expect(WebSocketHelper.sts_going?(harness.session)).to be(true)
    sent.clear

    stop

    expect(sent.last).to include('state' => 'stopped', 'span' => 'one', 'merged' => true)
    expect(harness.session[:messages].map { |m| m['text'] }).to eq(['The app prompt.', "part 0\n\npart 1"])
    expect(WebSocketHelper.sts_going?(harness.session)).to be(false)
  end

  it 'is not kept for a tab that connects again' do
    start(key => 'First.')
    expect(Monadic::Workspace::Chats.chat_state(harness.session)).not_to have_key(span_key)
  end

  it 'makes a new bridge for a Start that finds one left without its conversation' do
    left = start(key => 'First.')
    harness.session.delete(span_key)

    state = start('span' => 'two', key => 'Second.')

    expect(state).not_to equal(left)
    expect(state[:instructions]).to end_with("\n\nSecond.")
    expect(state[:span]).to eq('two')
  end

  it 'keeps the bridge audio opened in an app that does not take the text' do
    harness.session[:parameters].merge!('app_name' => 'Plain', 'initial_prompt' => 'Plain prompt.')
    harness.handle_sts_audio_chunk(nil, { 'chat_model' => 'gpt-realtime-2.1', 'content' => '' })
    opened = harness.session[:_sts]

    expect(start('greet' => true)).to equal(opened)
    queued = []
    queued << opened[:cmd_queue].dequeue until opened[:cmd_queue].empty?
    expect(queued.last).to eq([:start, true])
  end

  it 'ends with a bridge that ends by itself' do
    state = start(key => 'First.')
    waiting = state[:bridge_task]
    stub_const('CONFIG', {})
    allow(harness).to receive(:run_sts_bridge!).and_call_original

    harness.send(:run_sts_bridge!, state, nil)
    waiting.stop

    expect(harness.session[:_sts]).to be_nil
    expect(harness.session[span_key]).to be_nil
    harness.handle_sts_audio_chunk(nil, { 'chat_model' => 'gpt-realtime-2.1', 'content' => '' })
    expect(harness.session[:_sts]).to be_nil
  end

  it 'goes on over another model or voice of the same app, and ends with another app' do
    allow(Monadic::Utils::ContainerDependencies).to receive(:ensure_services_async)
    allow(WebSocketHelper).to receive(:send_to_session)
    update = lambda do |changed|
      harness.send(:handle_ws_update_params, nil, { 'params' => { 'app_name' => 'Live' }.merge(changed) }, harness.session)
    end

    start(key => 'First.')
    update.call('tts_voice' => 'another')
    expect(harness.session[:_sts]).to be_nil
    expect(harness.session[span_key]).to include(own: 'First.')
    harness.handle_sts_audio_chunk(nil, { 'chat_model' => 'gpt-realtime-2.1', 'content' => '' })
    expect(harness.session[:_sts][:own_instructions]).to eq('First.')

    update.call('app_name' => 'Plain')
    expect(harness.session[:_sts]).to be_nil
    expect(harness.session[span_key]).to be_nil
  end

  # The conversation while its bridge is being made again (another voice).
  describe 'with its bridge gone for a moment' do
    before do
      start(key => 'First.')
      harness.teardown_sts_session(harness.session, keep_span: true)
      sent.clear
    end

    it 'ends when the chat begins to hide its words' do
      harness.send(:stop_live_conversation_for_words, nil, harness.session)

      expect(harness.session[span_key]).to be_nil
      expect(sent.first).to eq({ 'type' => 'sts_session', 'state' => 'stopped', 'span' => 'one' })
    end

    it 'keeps what was said from being edited or deleted' do
      expect(harness.card_change_busy?(harness.session, nil, nil)).to be_truthy
    end
  end
end

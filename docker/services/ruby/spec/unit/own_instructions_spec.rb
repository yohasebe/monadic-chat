# frozen_string_literal: true

require 'spec_helper'
require_relative '../../lib/monadic/utils/websocket'
require_relative '../../lib/monadic/utils/websocket/privacy_handler'
require_relative '../../lib/monadic/own_instructions'

RSpec.describe Monadic::OwnInstructions do
  let(:own) { described_class }
  let(:key) { described_class::KEY }
  let(:app) { 'OwnInstructionsApp' }
  let(:other) { 'OwnInstructionsOther' }
  let(:text) { "Answer in two sentences.\nUse plain words." }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:socket) { Class.new { include WebSocketHelper }.new }
  let(:session) do
    { chat_id: chat,
      parameters: { 'app_name' => app, key => 'Current ones.' },
      messages: [{ 'role' => 'system', 'mid' => 's', 'text' => 'You are an assistant.', key => 'Begin briefly.' },
                 { 'role' => 'user', 'mid' => 'u', 'text' => 'Go', key => text },
                 { 'role' => 'assistant', 'mid' => 'a', 'text' => 'Done', key => text },
                 { 'role' => 'user', 'mid' => 'v', 'text' => 'Again' }] }
  end

  before do
    settings = Struct.new(:settings)
    stub_const('APPS', { app => settings.new({ 'allow_own_instructions' => true }),
                         other => settings.new({ 'allow_own_instructions' => 'true' }) })
    allow(Monadic::Workbench::Channel).to receive(:changed)
    allow(Monadic::History).to receive(:enabled?).and_return(true)
  end

  after do
    Monadic::Utils::Privacy::Taint::LOCK.synchronize { Monadic::Utils::Privacy::Taint::CHATS.delete(chat) }
  end

  def export(options = {})
    answer = nil
    allow(socket).to receive(:send_to_client) { |_, data| answer = data }
    socket.send(:handle_ws_privacy_export, nil, session, options)
    JSON.parse(Base64.strict_decode64(answer.fetch('content_base64')))
  end

  describe '.clean' do
    it 'keeps a text with something in it, as written' do
      expect(own.clean(text)).to eq(text)
      expect(own.clean('é' * own::LIMIT)).to eq('é' * own::LIMIT)
    end

    it 'keeps nothing of a text over the limit, an empty one or another kind of value' do
      ['x' * (own::LIMIT + 1), '', " \n\t", nil, 1, true, ['x'], { 'x' => 1 }, (+"\xff").force_encoding('UTF-8')].each do |value|
        expect(own.clean(value)).to be_nil
      end
    end
  end

  describe '.of' do
    it 'reads the instructions of a user message and of a system message only' do
      expect(session[:messages].map { |m| own.of(m) }).to eq(['Begin briefly.', text, nil, nil])
      expect(own.of(role: 'user', own_instructions: text)).to eq(text)
      expect(own.of(nil)).to be_nil
    end
  end

  describe '.allowed?' do
    it 'is true only for an app whose definition says so' do
      expect(own.allowed?(app)).to be(true)
      expect(own.allowed?(other)).to be(false)
      expect(own.allowed?('NoSuchApp')).to be(false)
      expect(own.allowed?(nil)).to be(false)
    end
  end

  describe '.kept' do
    it 'keeps them in the parameters, the user messages and a first system message, as copies' do
      session[:messages] << { 'role' => 'system', 'mid' => 't', 'text' => 'A note.', key => 'Later.' }
      params, messages = own.kept(session[:parameters], session[:messages])
      expect(params[key]).to eq('Current ones.')
      expect(messages.map { |m| m[key] }).to eq(['Begin briefly.', text, nil, nil, nil])
      expect(session[:messages][2][key]).to eq(text)
      expect(session[:messages][4][key]).to eq('Later.')
    end

    it 'does not take a system message after the first for the one the chat began with' do
      later = [{ 'role' => 'user', 'text' => 'Go' }, { 'role' => 'system', 'text' => 'A note.', key => text }]
      expect(own.kept(session[:parameters], later).last.map { |m| m[key] }).to eq([nil, nil])
    end

    it 'keeps none in an app that does not take them, under either kind of key' do
      session[:parameters]['app_name'] = other
      session[:messages][1] = { role: 'user', text: 'Go', own_instructions: text }
      params, messages = own.kept(session[:parameters], session[:messages])
      expect([params, *messages]).to all(satisfy { |holder| own::KEYS.none? { |k| holder.key?(k) } })
    end

    it 'reads a value under a symbol key and keeps it under the string one' do
      params, messages = own.kept({ app_name: app, own_instructions: text }, [{ role: 'user', own_instructions: text }])
      expect(params).to include(key => text)
      expect(params).not_to have_key(:own_instructions)
      expect(messages.first).to eq(role: 'user', key => text)
    end

    it 'leaves out a value that is not a text or is over the limit' do
      session[:parameters][key] = ['x']
      session[:messages][1][key] = 'x' * (own::LIMIT + 1)
      session[:messages][3][key] = { 'x' => 1 }
      params, messages = own.kept(session[:parameters], session[:messages])
      expect(params).not_to have_key(key)
      expect(messages.map { |m| m[key] }).to eq(['Begin briefly.', nil, nil, nil])
    end
  end

  describe '.restore!' do
    it 'changes the chat in place to what is kept, and counts what it left out' do
      session[:messages][3][key] = 'x' * (own::LIMIT + 1)
      expect(own.restore!(session[:parameters], session[:messages])).to eq(2)
      expect(session[:parameters][key]).to eq('Current ones.')
      expect(session[:messages].map { |m| m[key] }).to eq(['Begin briefly.', text, nil, nil])
    end

    it 'keeps none in an app that does not take them' do
      session[:parameters]['app_name'] = other
      expect(own.restore!(session[:parameters], session[:messages])).to eq(4)
      expect([session[:parameters], *session[:messages]]).to all(satisfy { |holder| !holder.key?(key) })
    end
  end

  describe 'a setting sent from the page' do
    before do
      allow(socket).to receive(:send_or_broadcast)
      allow(socket).to receive(:send_to_client)
      allow(Monadic::Utils::ContainerDependencies).to receive(:ensure_services_async)
    end

    it 'does not bring them into the chat' do
      session[:parameters].delete(key)
      socket.send(:handle_ws_update_params, nil, { 'params' => { key => 'From a setting.', 'model' => 'm' } }, session)
      expect(session[:parameters]).to include('model' => 'm')
      expect(session[:parameters]).not_to have_key(key)
      expect(own.without(key => text, key.to_sym => text, 'model' => 'm')).to eq('model' => 'm')
    end

    it 'does not carry them to the chat of another app' do
      allow(Monadic::Workspace::Chats).to receive(:begin_new!)
      session[:messages] = []
      socket.send(:handle_ws_update_params, nil, { 'params' => { 'app_name' => other } }, session)
      expect(session[:parameters]['app_name']).to eq(other)
      expect(session[:parameters]).not_to have_key(key)
    end
  end

  it 'comes back from the history with the chat, and only where the app takes them' do
    session[:messages].each { |m| m['app_name'] = app }
    Monadic::History.record(session)
    payload = Monadic::History::Store.default.get(chat)['payload']
    expect(payload['parameters'][key]).to eq('Current ones.')
    expect(payload['messages'].map { |m| m[key] }).to eq(['Begin briefly.', text, nil, nil])

    restored = {}
    socket.send(:put_history_chat, restored, chat, payload)
    expect(restored[:parameters][key]).to eq('Current ones.')
    expect(restored[:messages].map { |m| m[key] }).to eq(['Begin briefly.', text, nil, nil])

    stub_const('APPS', {})
    closed = {}
    socket.send(:put_history_chat, closed, chat, payload)
    expect([closed[:parameters], *closed[:messages]]).to all(satisfy { |holder| !holder.key?(key) })
  end

  it 'is not written to the history or to a file when it does not fit or the app does not take them' do
    session[:parameters][key] = 'x' * (own::LIMIT + 1)
    session[:messages][1][key] = ['x']
    [Monadic::History::Serializer.payload(session), export].each do |saved|
      expect(saved['parameters']).not_to have_key(key)
      expect(saved['messages'].map { |m| m[key] }).to eq(['Begin briefly.', nil, nil, nil])
    end

    session[:parameters].merge!('app_name' => other, key => text)
    [Monadic::History::Serializer.payload(session), export].each do |saved|
      expect([saved['parameters'], *saved['messages']]).to all(satisfy { |holder| !holder.key?(key) })
    end
  end

  it 'goes into a file of the chat with its messages and parameters' do
    file = export
    expect(file['parameters'][key]).to eq('Current ones.')
    expect(file['messages'].map { |m| m[key] }).to eq(['Begin briefly.', text, nil, nil])
  end

  it 'does not write a file that hides words when a replaced word makes them too long' do
    word = 'Zq'
    session[:parameters][key] = Array.new(own::LIMIT / 3, word).join(' ')
    Monadic::Utils::Privacy::Words.start!(session).confirm_all!([[word, 'PERSON']])
    answer = nil
    allow(socket).to receive(:send_to_client) { |_, data| answer = data }
    socket.send(:handle_ws_privacy_export, nil, session, { 'content' => 'masked' })
    expect(answer).to include('type' => 'privacy_export_error', 'error' => 'export_failed')
  end

  it 'has a hidden word replaced in a file that hides words' do
    word = "Zorvath#{SecureRandom.hex(4)}"
    session[:parameters][key] = "Call me #{word}."
    session[:messages][1][key] = "Call me #{word}."
    session[:messages][1]['text'] = "I am #{word}."
    Monadic::Utils::Privacy::Words.start!(session).confirm_all!([[word, 'PERSON']])

    file = export('content' => 'masked')
    expect(file.to_json).not_to include(word)
    expect(file['parameters'][key]).to start_with('Call me ')
    expect(file['messages'][1][key]).to eq(file['parameters'][key])
    expect(export.to_json).to include(word)
  end
end

RSpec.describe 'The apps that take own instructions' do
  it 'are the Chat, Live Conversation and Language Practice apps, each naming the setting in its own definition' do
    apps = File.expand_path('../../apps', __dir__)
    taking = Dir.glob(File.join(apps, '**', '*.mdsl')).select { |path| File.read(path).match?(/^\s*allow_own_instructions\s+true\b/) }
    named = Dir.glob(File.join(apps, 'chat', 'chat_*.mdsl')) + Dir.glob(File.join(apps, 'live_conversation', 'live_conversation_*.mdsl')) +
            Dir.glob(File.join(apps, 'live_practice', 'live_practice_*.mdsl'))
    expect(taking.map { |path| File.basename(path) }.sort).to eq(named.map { |path| File.basename(path) }.sort)
    expect(taking.size).to eq(17)
  end

  it 'shows a chat taken in the prompt it begins with' do
    stub_const('APPS', { 'Taking' => Struct.new(:settings).new({ 'allow_own_instructions' => true,
                                                                 'initial_prompt' => 'The app\'s.' }),
                         'Plain' => Struct.new(:settings).new({}) })
    messages = [{ 'role' => 'system', 'text' => 'Saved with the chat.' }, { 'role' => 'user', 'text' => 'Hi' }]
    params = { 'app_name' => 'Taking', 'initial_prompt' => 'Another.' }
    Monadic::OwnInstructions.restore!(params, messages)
    expect(params['initial_prompt']).to eq('Saved with the chat.')

    plain = { 'app_name' => 'Plain', 'initial_prompt' => 'Another.' }
    Monadic::OwnInstructions.restore!(plain, messages.map(&:dup))
    expect(plain['initial_prompt']).to eq('Another.')

    empty = { 'app_name' => 'Taking', 'initial_prompt' => 'Another.' }
    Monadic::OwnInstructions.restore!(empty, [{ 'role' => 'system', 'text' => ' ' }])
    expect(empty['initial_prompt']).to eq('The app\'s.')

    none = { 'app_name' => 'Taking', 'initial_prompt' => 'Another.' }
    Monadic::OwnInstructions.restore!(none, [{ 'role' => 'user', 'text' => 'Hi' }])
    expect(none['initial_prompt']).to eq('The app\'s.')
  end
end

RSpec.describe 'MonadicDSL based_on and own instructions' do
  before do
    MonadicDSL.app('OwnInstructionsBase') do
      description 'the base'
      icon 'comment'
      system_prompt "You are the base.\n"
      llm { provider 'openai' }
      features do
        allow_own_instructions true
        easy_submit false
      end
    end
  end

  def taken_by(name, &definition)
    state = MonadicDSL.app(name, &definition)
    # MonadicDSL.app defines the app's class under its name.
    settings = Object.const_get(name).instance_variable_get(:@settings) || {}
    stub_const('APPS', { name => Struct.new(:settings).new(settings) })
    [state, Monadic::OwnInstructions.allowed?(name)]
  end

  it 'takes them in the app that says so' do
    expect(taken_by('OwnInstructionsSame') { based_on 'OwnInstructionsBase'; features { allow_own_instructions true } }.last).to be(true)
  end

  it 'does not pass the permission of the base on to an app based on it, however the base wrote it' do
    MonadicDSL.app('OwnInstructionsDirect') do
      based_on 'OwnInstructionsBase'
      @state.features['allow_own_instructions'] = true
      @state.settings[:allow_own_instructions] = true
      @state.settings['allow_own_instructions'] = true
    end
    %w[OwnInstructionsBase OwnInstructionsDirect].each_with_index do |base, index|
      state, allowed = taken_by("OwnInstructionsChild#{index}") { based_on base }
      expect(allowed).to be(false)
      expect(state.features).to include(easy_submit: false)
    end
  end

  it 'does not pass it on through an app that said so again' do
    MonadicDSL.app('OwnInstructionsOpen') do
      based_on 'OwnInstructionsBase'
      features { allow_own_instructions true }
    end
    expect(taken_by('OwnInstructionsGrandchild') { based_on 'OwnInstructionsOpen' }.last).to be(false)
  end
end

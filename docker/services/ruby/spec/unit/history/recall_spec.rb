# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'securerandom'
require_relative '../../../lib/monadic/history'
require_relative '../../../lib/monadic/history/recall'
require_relative '../../../lib/monadic/history/in_chats'

# What the AI is given of the user's past chats: pieces of the few a search
# finds, and the text of one a search of the same chat returned.
RSpec.describe Monadic::History::Recall do
  let(:dir) { Dir.mktmpdir('recall-spec') }
  let(:store) { Monadic::History::Store.new(File.join(dir, 'history.sqlite3')) }
  let(:here) { 'chat_here' }
  let(:apps) do
    { 'ChatOpenAI' => 'openai', 'ChatClaude' => 'anthropic', 'ChatOllama' => 'ollama', 'MyOwnChat' => 'openai' }.transform_values do |provider|
      double(settings: { provider: provider })
    end
  end

  before do
    described_class.clear!
    stub_const('APPS', apps)
    allow(MonadicDSL::BuiltInApps).to receive(:include?) { |name| name.to_s.start_with?('Chat') }
  end

  after do
    store.close
    FileUtils.rm_rf(dir)
  end

  def message(role, text, **more)
    { 'role' => role, 'text' => text }.merge(more.transform_keys(&:to_s))
  end

  def keep(id, *messages, app: 'ChatOpenAI', day: 1, **payload)
    data = { 'messages' => messages, 'parameters' => { 'app_name' => app } }.merge(payload.transform_keys(&:to_s))
    store.save(id, data, app_name: app, headings: Monadic::History::Serializer.headings(data),
                         search_text: Monadic::History::Serializer.search_text(data), now: Time.utc(2025, 1, day))
  end

  def search(query, chat: here, request: SecureRandom.hex(4), local: false)
    described_class.search(chat_id: chat, request_id: request, query: query, local: local, store: store)
  end

  def read(number, chat: here, request: SecureRandom.hex(4), local: false, from: 1)
    described_class.read(chat_id: chat, request_id: request, number: number, local: local, from: from, store: store)
  end

  it 'finds nothing by the words that stand for a removed text, and shows them in their place' do
    gone = Monadic::Workspace::ErasedText.of(message('user', 'the harbor'))
    keep('chat_a', gone, message('assistant', 'a walk'))
    expect(search('harbor')).to be_empty
    expect(search('removed')).to be_empty
    keep('chat_b', gone, message('assistant', 'the removed tree'), day: 2)
    expect(search('removed').first[:text]).to eq('the removed tree')
    search('walk')
    expect(read(2)[:messages].map { |m| m[:text] }).to eq([Monadic::Workspace::ErasedText::TEXT, 'a walk'])
  end

  describe 'search' do
    it 'finds the chats with every word, the latest first, with a short piece around the first' do
      keep('chat_a', message('user', "#{'x' * 200} the harbor walk #{'y' * 200}"), message('assistant', 'fine'))
      keep('chat_b', message('user', 'a harbor'), message('assistant', 'and a walk'), day: 2)
      keep('chat_c', message('user', 'a harbor only'), message('assistant', 'yes'), day: 3)
      found = search('harbor walk')
      expect(found.map { |f| f[:date] }).to eq(%w[2025-01-02 2025-01-01])
      expect(found.last[:text]).to include('harbor walk').and start_with('…').and end_with('…')
      expect(found.last[:text].length).to be <= (described_class::AROUND * 2) + 2
    end

    it 'gives at most RESULTS chats, and no id of any' do
      7.times { |i| keep("chat_#{i}", message('user', 'harbor'), message('assistant', 'ok'), day: i + 1) }
      found = search('harbor')
      expect(found.size).to eq(described_class::RESULTS)
      expect(found.to_s).not_to include('chat_')
    end

    it 'refuses a query that would match anything' do
      ['', ' ', 'a', 'の', '%', '...', '- _'].each do |query|
        expect { search(query) }.to raise_error(described_class::Refused), query.inspect
      end
      expect { search('海辺') }.not_to raise_error
    end

    it 'leaves out the chat that asks and a chat with a word table' do
      keep(here, message('user', 'harbor'), message('assistant', 'ok'))
      keep('chat_words', message('user', 'harbor'), message('assistant', 'ok'), word_table: {})
      expect(search('harbor')).to eq([])
    end

    it 'gives a chat a local model answered in to a local model only' do
      keep('chat_local', message('user', 'harbor'), message('assistant', 'ok'), app: 'ChatOllama')
      expect(search('harbor')).to eq([])
      expect(search('harbor', local: true).size).to eq(1)
    end

    it 'takes a message to a local model that got no answer as local too' do
      keep('chat_unanswered', message('user', 'harbor'), app: 'ChatOllama')
      keep('chat_moved', message('user', 'harbor'), message('assistant', 'ok'), message('user', 'and then?', app_name: 'ChatOllama'))
      expect(search('harbor')).to eq([])
      expect(search('harbor', local: true).size).to eq(2)
    end

    it 'takes a chat as local when one answer in it is, or its app is not known' do
      keep('chat_mixed', message('user', 'harbor'), message('assistant', 'ok'), message('assistant', 'ok', app_name: 'ChatOllama'))
      keep('chat_gone', message('user', 'harbor'), message('assistant', 'ok'), app: 'NoSuchApp')
      expect(search('harbor')).to eq([])
    end

    it 'gives a chat with an app of the user to a local model only, in a message too' do
      keep('chat_own', message('user', 'harbor'), message('assistant', 'ok'), app: 'MyOwnChat')
      keep('chat_own_later', message('user', 'harbor'), message('assistant', 'ok', app_name: 'MyOwnChat'), day: 2)
      keep('chat_own_named_later', message('user', 'harbor', app_name: 'ChatOpenAI'), app: 'MyOwnChat', day: 3)
      expect(search('harbor')).to eq([])
      numbers = search('harbor', local: true).map { |f| f[:number] }
      expect(numbers.size).to eq(3)
      numbers.each { |number| expect { read(number) }.to raise_error(described_class::Refused, /cannot be read/) }
    end

    it 'goes by the messages where the chat names no app' do
      keep('chat_unnamed', message('user', 'harbor', app_name: 'ChatOpenAI'), app: nil)
      keep('chat_unnamed_local', message('user', 'harbor', app_name: 'ChatOllama'), app: nil, day: 2)
      expect(search('harbor').map { |f| f[:date] }).to eq(['2025-01-01'])
    end

    it 'finds chats past those left out' do
      25.times { |i| keep("chat_l#{i}", message('user', 'harbor'), message('assistant', 'ok'), app: 'ChatOllama', day: 5) }
      keep('chat_a', message('user', 'harbor'), message('assistant', 'ok'))
      expect(search('harbor').size).to eq(1)
    end

    it 'removes a key that became known after the chat was kept' do
      key = "sk-test-#{SecureRandom.hex(16)}"
      keep('chat_a', message('user', "harbor #{key}"), message('assistant', 'ok'))
      allow(Monadic::Utils::SecretRedactor).to receive(:secret_values).and_return([key])
      found = search('harbor')
      expect(found.size).to eq(1)
      expect(found.to_s + read(found.first[:number]).to_s).not_to include(key)
    end
  end

  describe 'read' do
    it 'gives the text of the messages of the user and the AI, and nothing else of the chat' do
      keep('chat_a', message('system', 'harbor rules'), message('user', 'harbor', terminal: 'ls out', own_instructions: 'mine'),
           message('assistant', 'ok', workbench_selection: 'picked'), monadic_state: { 'notes' => 'kept' })
      given = read(search('harbor').first[:number])
      expect(given[:messages].map { |m| m.slice(:role, :text) }).to eq([{ role: 'user', text: 'harbor' }, { role: 'assistant', text: 'ok' }])
      expect(given.to_s).not_to match(/rules|ls out|mine|picked|kept/)
    end

    it 'reads only a number a search of the same chat gave' do
      keep('chat_a', message('user', 'harbor'), message('assistant', 'ok'))
      number = search('harbor').first[:number]
      expect { read(number, chat: 'chat_other') }.to raise_error(described_class::Refused)
      expect { read(number + 1) }.to raise_error(described_class::Refused)
      expect { read('chat_a') }.to raise_error(described_class::Refused)
      described_class.forget(here)
      expect { read(number) }.to raise_error(described_class::Refused)
    end

    it 'looks again at the chat before it is read' do
      keep('chat_a', message('user', 'harbor'), message('assistant', 'ok'))
      keep('chat_b', message('user', 'harbor'), message('assistant', 'ok'), day: 2)
      keep('chat_l', message('user', 'harbor'), message('assistant', 'ok'), app: 'ChatOllama', day: 3)
      local, second, first = search('harbor', local: true).map { |f| f[:number] }
      store.delete('chat_a')
      keep('chat_b', message('user', 'harbor'), message('assistant', 'ok'), word_table: {}, day: 2)
      expect { read(first) }.to raise_error(described_class::Refused, /no longer/)
      expect { read(second) }.to raise_error(described_class::Refused, /cannot be read/)
      expect { read(local) }.to raise_error(described_class::Refused, /cannot be read/)
      expect { read(local, local: true) }.not_to raise_error
    end

    it 'gives a long chat in parts' do
      long = 'z' * 5_000
      keep('chat_a', message('user', 'harbor'), message('assistant', long), message('user', long), message('assistant', 'z' * 9_000))
      number = search('harbor').first[:number]
      part = read(number)
      expect(part.slice(:first, :last, :total)).to eq(first: 1, last: 2, total: 4)
      expect(read(number, from: 3).slice(:first, :last)).to eq(first: 3, last: 3)
      cut = read(number, from: 4)[:messages].first[:text]
      expect(cut.length).to be < 8_100
      expect(cut).to end_with('(cut)')
      expect { read(number, from: 5) }.to raise_error(described_class::Refused)
    end
  end

  it 'searches and reads PER_REPLY times each for one reply' do
    keep('chat_a', message('user', 'harbor'), message('assistant', 'ok'))
    number = search('harbor').first[:number]
    3.times { search('harbor', request: 'req-1') }
    expect { search('harbor', request: 'req-1') }.to raise_error(described_class::Refused, /3 times/)
    3.times { read(number, request: 'req-1') }
    expect { read(number, request: 'req-1') }.to raise_error(described_class::Refused, /3 times/)
    expect { search('harbor', request: 'req-2') }.not_to raise_error
    expect { search('harbor', request: nil) }.to raise_error(described_class::Refused)
  end

  it 'is off in every chat unless the setting says true' do
    { nil => false, 'false' => false, '' => false, 'yes' => false, 'true' => true, true => true }.each do |value, on|
      stub_const('CONFIG', { 'HISTORY_IN_CHATS' => value })
      expect(Monadic::History::InChats.on?).to be(on), value.inspect
    end
  end
end

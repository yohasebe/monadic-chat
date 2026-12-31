# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/agents/ai_user_agent'
require_relative '../../../lib/monadic/utils/privacy/words'

# The suggestion of the AI User, asked in a chat that hides its words with a
# word table: what the other model is sent, and what its answer is put back
# with.
RSpec.describe 'The AI User in a chat with a word table' do
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:session) do
    { parameters: {}, messages: [
      { 'role' => 'user', 'text' => 'Who was Ada Lovelace?', 'mid' => 'u1', 'app_name' => 'ChatOpenAI', 'active' => true },
      { 'role' => 'assistant', 'text' => 'Ada Lovelace wrote literal <<PERSON_1>>.', 'mid' => 'a1',
        'app_name' => 'ChatOpenAI', 'active' => true }
    ] }.tap { |s| Monadic::Workspace::Chats.start_new!(s) }
  end
  let(:table) { words.start!(session) }

  before { table.confirm!('Ada Lovelace', 'PERSON') }
  after { words::LOCK.synchronize { words::TABLES.clear } }

  describe 'the AI User' do
    let(:agent) { Class.new { include AIUserAgent }.new }
    let(:sent) { [] }
    let(:app) { double('app', settings: { 'group' => 'OpenAI', 'display_name' => 'Chat' }) }

    before do
      stub_const('MonadicApp::AI_USER_INITIAL_PROMPT', 'You are simulating a user.')
      stub_const('CONFIG', CONFIG.merge('OPENAI_API_KEY' => 'test-not-sent'))
      stub_const('APPS', { 'ChatOpenAI' => app })
    end

    def suggest(reply)
      allow(app).to receive(:send_query) do |options, **|
        sent << options['messages'].first['content']
        reply.respond_to?(:call) ? reply.call : reply
      end
      agent.process_ai_user(session, { 'ai_user_provider' => 'openai' })
    end

    it 'sends the conversation with the words hidden, and puts the suggestion back' do
      result = suggest('Tell me more about <<PERSON_1>>.')
      expect(sent.join).to include('Who was <<PERSON_1>>?', '<<PERSON_1>> wrote literal ‹‹PERSON_1››.')
      expect(sent.join).not_to include('Ada Lovelace')
      expect(result).to include('type' => 'ai_user', 'content' => 'Tell me more about Ada Lovelace.')
    end

    it 'is told by the time of each post whether another word was hidden meanwhile' do
      current = []
      suggest(lambda do
        current << words.sending_current?
        table.confirm!('literal', 'OTHER')
        current << words.sending_current?
        'x'
      end)
      expect(current).to eq([true, false])
    end

    it "sends nothing when the chat's table is not there" do
      words::LOCK.synchronize { words::TABLES.clear }
      result = suggest('x')
      expect(result['type']).to eq('error')
      expect(sent).to be_empty
    end
  end
end

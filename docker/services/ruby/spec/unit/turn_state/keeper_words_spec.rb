# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/utils/websocket'

# The request for a chat's notes, while the user hides a first word.
RSpec.describe 'Keeping notes of a chat that begins to hide words' do
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:session) { { messages: [] }.tap { |s| Monadic::Workspace::Chats.start_new!(s) } }
  let(:host) { Object.new.extend(WebSocketHelper) }
  let(:job) { Struct.new(:app_name, :model, :user_text, :reply_text).new('SpecNotes', 'm', 'Who is Ada?', 'A writer.') }

  after { words::LOCK.synchronize { words::TABLES.clear } }

  def another_connection(session)
    {}.tap { |other| Monadic::Workspace::Chats.resume!(other, session[Monadic::Workspace::Chats::SESSION_KEY]) }
  end

  [false, true].each do |reconnected|
    it "does not send the exchange again once the word is hidden#{', the page having connected again' if reconnected}" do
      expect(asked_while_hiding(reconnected ? another_connection(session) : session)).to eq([true, false])
    end
  end

  # Whether the request may be posted, before and after a word is hidden
  # through the session given.
  def asked_while_hiding(through)
    current = []
    app = double('app', settings: { provider: 'openai' })
    allow(app).to receive(:send_query) do
      current << words.sending_current?
      words.start!(through).confirm!('Ada', 'PERSON')
      current << words.sending_current?
      'Error: stopped'
    end
    stub_const('APPS', { 'SpecNotes' => app })
    allow(host).to receive_messages(notes_live?: true, notes_exchange?: true)
    host.send(:keep_notes_for, session, job)
    current
  end
end

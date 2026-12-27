# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/monadic/workspace'
require_relative '../../../../lib/monadic/utils/privacy/taint'

RSpec.describe Monadic::Utils::Privacy::Taint do
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:chats) { Monadic::Workspace::Chats }

  def chat
    { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [], parameters: {} }
  end

  after do
    words::LOCK.synchronize { words::TABLES.clear }
    described_class::LOCK.synchronize { described_class::CHATS.clear }
  end

  it 'has one row for each sink' do
    expect(described_class::SINKS.keys)
      .to contain_exactly(:speech, :voice_input, :work_screen, :files, :code_run, :history, :library,
                          :live_conversation, :past_chats, :second_opinion)
  end

  it 'refuses a sink it does not know' do
    expect { described_class.allows?(chat, :printer) }.to raise_error(KeyError)
  end

  describe 'a clean chat' do
    it 'is taken by every sink' do
      session = chat
      described_class::SINKS.each_key do |sink|
        expect(described_class.allows?(session, sink)).to be(true), sink.to_s
        expect(described_class.allows?(session[:chat_id], sink)).to be(true), sink.to_s
      end
    end
  end

  describe 'a chat whose table leaves words as they are' do
    it 'is not tainted, and is not taken by the sinks that need a chat without a table' do
      session = chat
      words.start!(session).keep!('Ada')

      expect(described_class.tainted?(session)).to be(false)
      described_class::SINKS.each do |sink, need|
        expect(described_class.allows?(session, sink)).to eq(need == :clean), sink.to_s
        expect(described_class.allows?(session[:chat_id], sink)).to eq(need == :clean), sink.to_s
      end
    end
  end

  describe 'a chat whose table hides a word, without the label' do
    it 'is taken by no sink, by its session or by its id' do
      session = chat
      words.start!(session).confirm!('Ada Lovelace', 'PERSON')

      expect(described_class.tainted?(session)).to be(true)
      described_class::SINKS.each_key do |sink|
        expect(described_class.allows?(session, sink)).to be(false), sink.to_s
        expect(described_class.allows?(session[:chat_id], sink)).to be(false), sink.to_s
      end
    end

    it 'stays closed once every word is taken off again' do
      session = chat
      table = words.start!(session)
      table.confirm!('Ada Lovelace', 'PERSON')
      table.disable!('Ada Lovelace')

      expect(table.active_words).to be_empty
      expect(described_class.tainted?(session)).to be(true)
      expect(described_class.tainted?(session[:chat_id])).to be(true)
    end

    it 'is closed by its session when its table is not held here' do
      session = chat
      words.start!(session).confirm!('Ada Lovelace', 'PERSON')
      words::LOCK.synchronize { words::TABLES.clear }

      described_class::SINKS.each_key do |sink|
        expect(described_class.allows?(session, sink)).to be(false), sink.to_s
      end
    end
  end

  describe 'a tainted chat' do
    it 'is taken by no sink, by its session or by its id' do
      session = chat
      described_class.taint!(session)

      described_class::SINKS.each_key do |sink|
        expect(described_class.allows?(session, sink)).to be(false), sink.to_s
        expect(described_class.allows?(session[:chat_id], sink)).to be(false), sink.to_s
      end
    end

    it 'says whether it was tainted just now' do
      session = chat

      expect(described_class.taint!(session)).to be(true)
      expect(described_class.taint!(session)).to be(false)
    end

    it 'is tainted in a copy of its session made before, and with string keys' do
      session = chat
      copy = { 'chat_id' => session[:chat_id] }
      described_class.taint!(session)

      expect(described_class.tainted?(copy)).to be(true)
    end

    it 'is known by the label in its session alone (a saved state)' do
      chat_id = Monadic::Workspace::Ids.generate(:chat)

      expect(described_class.tainted?({ chat_id: chat_id, described_class::SESSION_KEY => chat_id })).to be(true)
      expect(described_class.tainted?({ chat_id: chat_id, described_class::SESSION_KEY => 'another' })).to be(false)
    end

    it 'stays tainted when its table holds no word any more' do
      session = chat
      words.start!(session).confirm!('Ada', 'PERSON')
      described_class.taint!(session)
      words.table(session).keep!('Ada')

      expect(described_class.tainted?(session)).to be(true)
    end

    it 'leaves the next chat of the session clean' do
      session = chat
      described_class.taint!(session)

      chats.begin_new!(session)

      expect(session).not_to have_key(described_class::SESSION_KEY)
      expect(described_class.tainted?(session)).to be(false)
      expect(chats::KEPT_KEYS).not_to include(described_class::SESSION_KEY.to_s)
    end
  end

  it 'takes nothing that is not a chat for a tainted one' do
    expect(described_class.tainted?(nil)).to be(false)
    expect(described_class.tainted?('not a chat id')).to be(false)
    expect(described_class.tainted?({})).to be(false)
  end
end

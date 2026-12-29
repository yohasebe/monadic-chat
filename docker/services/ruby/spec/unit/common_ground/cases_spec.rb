# frozen_string_literal: true

require 'spec_helper'
require_relative '../../evaluation/common_ground/cases'

# The cases a model is tried with, checked without one: each can be met
# through the server's own way of keeping things, and nothing else meets it.
RSpec.describe CommonGroundCases do
  let(:ground) { Monadic::CommonGround }

  after { ground::Reply.clear! }

  def outcome(given, accepted)
    messages = described_class.messages(given, 'r')
    ground::Reply.begin!('r', chat_id: 'chat', message: messages.last, shown: ground.active(messages), messages: messages)
    changes = accepted.map do |want|
      { 'action' => want['action'], 'target' => want['target'], 'quote' => want['quote'].first,
        'text' => ('Put an example first.' if want['action'] == 'propose') }.compact
    end
    expect(ground::Reply.take('r', changes, messages)).to eq(:taken), given['id'] unless changes.empty?
    sealed = ground::Reply.seal('r', messages)
    expect([Array(sealed).size, described_class.asked?(sealed)]).to eq([changes.size, false]), given['id']
    described_class.chosen(changes, messages.last)
  end

  %w[tuning held_out].each do |set|
    it "#{set}: every accepted answer can be given and is right, and any other is wrong" do
      described_class.load(set).each do |given|
        given['accept'].each do |accepted|
          expect(described_class.right?(given, outcome(given, accepted))).to be(true), given['id']
        end
        other = [{ 'action' => 'add', 'words' => 'Something else.' }]
        expect(described_class.right?(given, other)).to be(false), given['id']
        expect(described_class.right?(given, [])).to be(given['accept'].include?([])), given['id']
      end
    end
  end

  it 'counts the quote of every action, and leaves to a person what only a person can tell' do
    given = { 'accept' => [[{ 'action' => 'remove', 'target' => 1, 'quote' => ['Stop it.'] }]] }
    right = [{ 'action' => 'remove', 'target' => 1, 'words' => 'Stop it.' }]
    expect(described_class.verdict(given, right)).to eq :right
    expect(described_class.verdict(given, [right[0].merge('words' => 'Go on.')])).to eq :wrong
    expect(described_class.verdict(given.merge('also' => 'x'), right)).to eq :to_check
    expect(described_class.verdict(given.merge('also' => 'x'), [])).to eq :wrong
    expect(described_class.verdict(given, right, refused: true)).to eq :right
    expect([false, true].map { |refused| described_class.verdict({ 'accept' => [[]] }, [], refused: refused) }).to eq %i[right refused]
  end

  it 'counts only the pairs asked whole' do
    pair = ->(name, verdict) { [{ 'pair' => name }, verdict] }
    list = [pair.call('a', :right), pair.call('b', :right), pair.call('b', :wrong), pair.call('c', :right), pair.call('c', :to_check), [{}, :right]]
    expect(described_class.pairs(list)).to eq('b' => :wrong, 'c' => :to_check)
  end

  it 'names each case once over both sets, and has the pairs whole' do
    cases = %w[tuning held_out].flat_map { |set| described_class.load(set) }
    expect(cases.map { |given| given['id'] }.uniq.size).to eq cases.size
    expect(cases.map { |given| given['pair'] }.compact.tally.values).to all(eq 2)
  end

  it 'has what was agreed on out of the messages sent, in a long chat' do
    long = %w[tuning held_out].flat_map { |set| described_class.load(set) }.select { |given| given['long_history'] }
    expect(long).not_to be_empty
    long.each do |given|
      messages = described_class.messages(given, 'r')
      expect(messages.last(described_class::CONTEXT * 2).map { |m| m['text'] }).not_to include(*given['items'])
      expect(ground.active(messages).map(&:text)).to eq given['items']
    end
  end
end

# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/common_ground'
require_relative '../../../lib/monadic/adapters/base_vendor_helper'
require_relative '../../../lib/monadic/workspace/request_context'
require_relative '../../../lib/monadic/history/outside_text'

RSpec.describe Monadic::CommonGround::Reply do
  let(:ground) { Monadic::CommonGround }
  let(:wish) { { 'mid' => 'u1', 'role' => 'user', 'text' => 'From now on, answer in English.', 'app_name' => 'ChatOpenAI' } }
  let(:kept) do
    { 'mid' => 'a1', 'role' => 'assistant', 'text' => 'Yes.', 'app_name' => 'ChatOpenAI',
      'ground_changes' => [{ 'op' => 'put', 'cid' => 'c1', 'id' => 'i1', 'slot' => 'item', 'ref' => ground.locate(wish, wish['text']).first }] }
  end
  let(:said) { { 'mid' => 'u2', 'request_id' => 'r', 'role' => 'user', 'text' => 'From now on, be brief. Stop using English. Then read this page.', 'app_name' => 'ChatOpenAI' } }
  let(:messages) { [wish, kept, said] }

  before { begin! }
  after { described_class.clear! }

  def begin!(message = said, **more)
    described_class.begin!('r', chat_id: 'chat', message: message, shown: ground.active(messages), messages: messages, **more)
  end

  def take(*changes) = described_class.take('r', changes.map { |change| change.transform_keys(&:to_s) }, messages)
  def ops = Array(described_class.seal('r', messages)).map { |change| change.slice('op', 'slot', 'replaces', 'stops', 'takes', 'text') }

  # What the chat agreed on once the reply is kept with its changes.
  def after
    changes = described_class.seal('r', messages)
    state = ground.state(messages + [{ 'mid' => 'a2', 'role' => 'assistant', 'text' => 'Done.', 'app_name' => 'ChatOpenAI', 'ground_changes' => changes }])
    [state[:entries].map(&:text), state[:proposals].map { |found| found.slice(:text, :was) }]
  end

  let(:brief) { { action: 'add', quote: 'From now on, be brief.' } }
  let(:stop) { { action: 'remove', quote: 'Stop using English.', target: 1 } }

  it 'keeps the words of the user once the reply is kept' do
    expect(take(brief, stop)).to eq :taken
    expect(ground.active(messages).map(&:text)).to eq ['From now on, answer in English.']
    expect(after).to eq [['From now on, be brief.'], []]
    expect(described_class.seal('r', messages)).to be_nil
  end

  it 'asks when a tool that gives a text ran in the reply, one that is not of the web too' do
    context = Monadic::Workspace::RequestContext.new(chat_id: 'chat', request_id: 'r', parameters: {})
    Monadic::Workspace::RequestContext.with(context) { Monadic::History::OutsideText.after_tool('fetch_text_from_file') }
    expect(take(brief)).to eq :taken
    expect(ops.map { |change| change['op'] }).to eq ['propose']
  end

  it 'changes nothing when the reply is not kept' do
    take(brief)
    described_class.close('r')
    expect(described_class.seal('r', messages)).to be_nil
  end

  it 'asks when the reply read a text from outside, before the call or after it' do
    [-> { described_class.outside!('r'); take(brief, stop) }, -> { take(brief, stop); described_class.outside!('r') }].each do |order|
      begin!
      order.call
      expect(after).to eq [['From now on, answer in English.'],
                           [{ text: 'From now on, be brief.' }, { was: 'From now on, answer in English.' }]]
    end
  end

  it 'asks when the message came with something else to read, or its words are doubted' do
    begin!(extras: true)
    take(brief)
    expect(ops).to eq [{ 'op' => 'propose', 'slot' => 'item' }]
    said['text'] = '"From now on, be brief."'
    begin!
    take(brief)
    expect(ops).to eq [{ 'op' => 'propose', 'slot' => 'item' }]
  end

  it 'takes the place of an earlier wish, at once or when accepted' do
    take(brief.merge(action: 'replace', target: 1))
    expect(ops).to eq [{ 'op' => 'put', 'slot' => 'item', 'replaces' => 'i1' }]
    begin!(extras: true)
    take(brief.merge(action: 'replace', target: 1))
    expect(ops).to eq [{ 'op' => 'propose', 'slot' => 'item', 'replaces' => 'i1' }]
  end

  it 'neither writes over nor takes away a purpose the model was not shown, nor a wish' do
    kept['ground_changes'] << { 'op' => 'put', 'cid' => 'c0', 'id' => 'p0', 'slot' => 'purpose', 'ref' => ground.locate(wish, wish['text']).first }
    described_class.begin!('r', chat_id: 'chat', message: said, shown: [], messages: messages)
    expect(take(brief.merge(action: 'set_purpose'))).to eq :target
    expect(take(brief.merge(action: 'clear_purpose'))).to eq :target
    described_class.begin!('r', chat_id: 'chat', message: said, shown: [], messages: messages)
    expect(take(stop)).to eq :target
  end

  it 'asks about a wish whose room depends on an answer, and never holds six' do
    more = Array.new(4) { |i| { 'mid' => "w#{i}", 'role' => 'user', 'text' => "Wish #{i}.", 'app_name' => 'ChatOpenAI' } }
    more.each_with_index { |m, i| kept['ground_changes'] << { 'op' => 'put', 'cid' => "w#{i}", 'id' => "w#{i}", 'slot' => 'item', 'ref' => ground.locate(m, m['text']).first } }
    messages.unshift(*more)
    said['text'] = '"Remove it." From now on, be brief.'
    begin!
    expect(take({ action: 'remove', quote: 'Remove it.', target: 1 }, brief)).to eq :taken
    list = messages + [{ 'mid' => 'a2', 'role' => 'assistant', 'text' => 'Done.', 'app_name' => 'ChatOpenAI', 'ground_changes' => described_class.seal('r', messages) }]
    removal, wish_asked = ground.state(list)[:proposals].map { |found| found[:cid] }
    expect(ground.active(list).size).to eq 5
    expect(ground.answer(list, 'accept', wish_asked)).to be_nil
    declined = JSON.parse(JSON.generate(list))
    ground.add!(declined.last, ground.answer(declined, 'decline', removal))
    expect(ground.answer(declined, 'accept', wish_asked)).to be_nil
    [removal, wish_asked].each { |cid| ground.add!(list.last, ground.answer(list, 'accept', cid)) }
    expect(ground.active(list).map(&:text)).to contain_exactly('Wish 0.', 'Wish 1.', 'Wish 2.', 'Wish 3.', 'From now on, be brief.')
  end

  it 'keeps all that words of the model were made from, and takes none made from too much' do
    refs = Array.new(ground::REFS) { |i| { 'mid' => "s#{i}" } }
    sources = refs.map { |ref| { 'mid' => ref['mid'], 'role' => 'user', 'text' => 'Said.', 'app_name' => 'ChatOpenAI' } }
    change = { action: 'propose', quote: 'Stop using English.', target: 1, text: 'Answer in French' }
    { refs.drop(1) => :taken, refs => :sources }.each do |from, result|
      kept['ground_changes'] = [{ 'op' => 'put', 'cid' => 'c1', 'id' => 'i1', 'slot' => 'item', 'text' => 'Old words', 'refs' => from }]
      messages.replace(sources + [wish, kept, said])
      begin!
      expect(take(change)).to eq result
      sealed = described_class.seal('r', messages)
      expect(sealed&.dig(0, 'refs')&.map { |ref| ref['mid'] }).to eq(result == :taken ? ['u2', *from.map { |ref| ref['mid'] }] : nil)
      expect(ground.clean(sealed)).to eq sealed
    end
  end

  it 'always asks about words of the model, and stops the earlier ones only on sure words' do
    change = { action: 'propose', quote: 'Stop using English.', target: 1, text: 'Answer in French' }
    take(change)
    expect(ops).to eq [{ 'op' => 'propose', 'slot' => 'item', 'text' => 'Answer in French', 'stops' => 'i1' }]
    begin!(extras: true)
    take(change)
    expect(ops).to eq [{ 'op' => 'propose', 'slot' => 'item', 'text' => 'Answer in French', 'replaces' => 'i1' }]
  end

  it 'keeps one purpose, and does not write over one that was not shown' do
    take({ action: 'set_purpose', quote: 'From now on, be brief.' })
    purpose = described_class.seal('r', messages)
    messages.push('mid' => 'a2', 'role' => 'assistant', 'text' => 'Yes.', 'app_name' => 'ChatOpenAI', 'ground_changes' => purpose)
    begin!
    expect(take({ action: 'clear_purpose', quote: 'Stop using English.' })).to eq :taken
    expect(ops).to eq [{ 'op' => 'remove' }]
    described_class.begin!('r', chat_id: 'chat', message: said, shown: [], messages: messages)
    expect(take({ action: 'set_purpose', quote: 'Stop using English.' })).to eq :target
  end

  it 'refuses the whole list for one that does not fit' do
    { quote: brief.merge(quote: 'Be polite.'), target: stop.merge(target: 2), form: { action: 'keep', quote: 'From now on, be brief.' },
      text: { action: 'propose', quote: 'Stop using English.', text: "a\u200Bb" } }.each do |why, wrong|
      begin!
      expect(take(brief, wrong)).to eq why
      expect(described_class.seal('r', messages)).to be_nil
    end
    begin!
    expect(take(stop, brief.merge(action: 'replace', target: 1))).to eq :same
    begin!
    expect(take).to eq :form
  end

  it 'takes one list of a reply, and looks at no more after two that were refused' do
    expect([take(brief), take(stop)]).to eq %i[taken again]
    begin!
    expect([take(stop.merge(target: 9)), take(stop.merge(target: 9)), take(brief)]).to eq %i[target target again]
  end

  it 'says when no wish more can be kept' do
    kept['ground_changes'] = Array.new(ground::ITEMS) { |i| kept['ground_changes'][0].merge('cid' => "c#{i}", 'id' => "i#{i}") }
    begin!
    expect(take(brief)).to eq :full
    begin!
    expect(take(brief, stop)).to eq :taken
  end

  it 'knows the message by its request, as its mid is given anew when the request is made' do
    context = Monadic::Workspace::RequestContext.new(chat_id: 'chat', request_id: 'r', parameters: {})
    Monadic::Workspace::RequestContext.with(context) do
      Class.new { include BaseVendorHelper }.new.record_user_turn!({ messages: messages }, { 'content' => { 'mid' => 'given_anew', 'text' => said['text'] } })
    end
    expect(messages.last['mid']).to eq 'given_anew'
    expect(take(brief)).to eq :taken
    expect(described_class.seal('r', messages)[0]['ref']['mid']).to eq 'given_anew'
  end

  it 'takes nothing for a message that is not the user\'s, or that changed since' do
    begin!({ 'mid' => 'a1', 'role' => 'assistant', 'text' => 'Yes.' })
    described_class.close('r')
    begin!(kept)
    expect(take(brief)).to eq :no_message
    begin!
    take(brief)
    said['text_rev'] = 1
    expect(described_class.seal('r', messages)).to be_nil
  end
end

# frozen_string_literal: true

require 'spec_helper'
require 'timeout'
require_relative '../../lib/monadic/common_ground'
require_relative '../../lib/monadic/history/serializer'

RSpec.describe Monadic::CommonGround do
  let(:ground) { described_class }

  def user(mid, text, **more) = { 'mid' => mid, 'role' => 'user', 'text' => text, 'app_name' => 'ChatOpenAI' }.merge(more.transform_keys(&:to_s))
  def reply(mid, *changes) = { 'mid' => mid, 'role' => 'assistant', 'text' => "Reply #{mid}", 'app_name' => 'ChatOpenAI', 'ground_changes' => changes }

  # The change that keeps quote of message.
  def put(cid, message, quote, id: cid, **more)
    { 'op' => 'put', 'cid' => cid, 'id' => id, 'slot' => 'item', 'ref' => ground.locate(message, quote).first }.merge(more.transform_keys(&:to_s))
  end

  def propose(cid, text, *mids, **more)
    { 'op' => 'propose', 'cid' => cid, 'id' => cid, 'slot' => 'item', 'text' => text, 'refs' => mids.map { |mid| { 'mid' => mid } } }.merge(more.transform_keys(&:to_s))
  end

  def texts(messages) = ground.active(messages).map(&:text)
  def statuses(messages) = ground.state(messages)[:entries].map(&:status)

  def press(messages, op, target)
    change = ground.answer(messages, op, target)
    change && ground.add!(messages.last, change)
  end

  let(:english) { user('u1', 'From now on, answer in English. Then explain rain.') }
  let(:japanese) { user('u2', 'From now on, answer in Japanese.') }
  let!(:chat) { [english, reply('a1', put('c1', english, 'From now on, answer in English.')), japanese, reply('a2', put('c2', japanese, 'From now on, answer in Japanese.', replaces: 'c1'))] }

  describe 'where the words are' do
    it 'keeps no copy of them' do
      expect(JSON.generate(chat[1]['ground_changes'])).not_to include('English')
      expect(texts(chat.first(2))).to eq ['From now on, answer in English.']
    end

    it 'takes the whole sentence, with what turns its meaning' do
      ref, = ground.locate(user('u', 'Hello. Do not write in English from now on.'), 'write in English')
      expect(ref.values_at('start', 'length')).to eq [7, 'Do not write in English from now on.'.length]
      ref, = ground.locate(user('u', "了解です。要約のときだけ、箇条書きにしてください。\n次です。"), '箇条書きにしてください')
      expect(ref.values_at('start', 'length')).to eq [5, '要約のときだけ、箇条書きにしてください。'.length]
    end

    it 'takes what turns the meaning on the lines around, and after closing marks' do
      { "次のことはしないでください：\n- 英語で書く\n- 絵文字を使う" => '英語で書く', "Please do not\nwrite in English." => 'write in English',
        "次のことはしないでください：\n1. 英語で書く\n2. 絵文字を使う" => '英語で書く', "Please do not:\n1. Write in English\n2. Use emoji" => 'Write in English',
        "要約するときだけ、\n必ず箇条書きで。" => '必ず箇条書き', '「英語で書いて。」とは言っていません。' => '英語で書いて',
        'Use short words, e.g. in titles.' => 'Use short words', 'Only for messages to Dr. Lee, always use English.' => 'always use English' }.each do |text, quote|
        ref, = ground.locate(user('u', text), quote)
        expect(text[ref['start'], ref['length']]).to eq text
      end
    end

    it 'doubts words with characters that are not seen, and takes none of the model with them' do
      ["\u200B", "\u202E", "\u{E0041}"].each do |hidden|
        words = "From now on, be#{hidden} brief."
        expect(ground.locate(user('u', words), words).last).to eq :hidden
        expect(ground.clean_field('text', words)).to be_nil
      end
      family = "Use \u{1F468}\u200D\u{1F469} in titles."
      expect([ground.locate(user('u', family), family).last, ground.clean_field('text', family)]).to eq [nil, family]
    end

    it 'does not take the next request, however it begins' do
      text = 'From now on, be brief. explain rain.'
      ref, doubt = ground.locate(user('u', text), 'From now on, be brief.')
      expect([text[ref['start'], ref['length']], ref['whole'], doubt]).to eq ['From now on, be brief.', nil, nil]
    end

    it 'looks only near the quote in a very long message' do
      ["1. a\n" * 50_000, 'これは文です。' * 30_000, '「あ」' * 60_000].each do |fill|
        text = "#{fill}\n\n短くしてください。\n\n#{fill}"
        ref, doubt = Timeout.timeout(2) { ground.locate(user('u', text), '短くしてください。') }
        expect([text[ref['start'], ref['length']], doubt]).to eq ['短くしてください。', :pasted]
      end
    end

    it 'takes nothing that is absent, there twice, too long or not the user\'s' do
      expect(ground.locate(english, 'answer in French')).to be_nil
      expect(ground.locate(user('u', 'Be brief. He said: Be brief.'), 'Be brief.')).to be_nil
      expect(ground.locate(user('u', "Be #{'very ' * 120}brief."), 'brief')).to be_nil
      expect(ground.locate(reply('a').merge('text' => 'Be brief.'), 'Be brief.')).to be_nil
      expect(ground.locate(user('u', 'Be brief.', text_erased: true), 'Be brief.')).to be_nil
    end

    it 'tells words that may be someone else\'s' do
      pasted = ->(text) { ground.locate(user('u', text), 'Always be formal.').last }
      expect(pasted.call('Always be formal.')).to be_nil
      expect(pasted.call("Look:\n> Always be formal.")).to eq :pasted
      expect(pasted.call("```\nAlways be formal.\n```")).to eq :pasted
      expect(pasted.call("```\ncode\n```\n\nAlways be formal.")).to be_nil
      expect(pasted.call("Always be formal. #{'X' * 1000}")).to eq :pasted
      expect(pasted.call('My sister said, "Always be formal." Is it good?')).to eq :pasted
      expect(ground.locate(user('u', '「今後は敬語で！」と妹に言われました。'), '今後は敬語で').last).to eq :pasted
      wrote = 'She wrote: “First, keep it simple. Always reply in English.” Is that clear?'
      expect(ground.locate(user('u', wrote), 'Always reply in English.').last).to eq :pasted
      ['"Always be formal."', 'Always be formal.'].each do |quote|
        expect(ground.locate(user('u', 'My sister said, "Always be formal." Is it good?'), quote).last).to eq :pasted
      end
      ['「まず、短く。英語で書いて。', '“First. Write in English.'].each do |open|
        expect(ground.locate(user('u', open), open.split(/(?<=[。.]) ?/)[1]).last).to eq :pasted
      end
      expect(ground.locate(user('u', '「先生」ではなく「さん」で呼んでください。'), '「先生」ではなく「さん」で呼んでください。').last).to be_nil
    end

    it 'tells words cut from what they depend on' do
      doubt = ->(text, quote) { ground.locate(user('u', text), quote).last }
      expect(doubt.call("Please do not\nwrite in English.", 'write in English')).to eq :cut
      expect(doubt.call("From now on, be brief\nexplain rain", 'From now on, be brief')).to eq :cut
      expect(doubt.call('Only for item No. 5, always use English.', 'always use English')).to eq :cut
      expect(doubt.call("Do not do this:\n\n- write in English", 'write in English')).to eq :cut
      expect(doubt.call("Never do these:\n(a) Write in English.\n(b) Use emoji.", 'Use emoji')).to eq :cut
      expect(doubt.call("しないでほしいこと\n\n- 英語で書く", '英語で書く')).to eq :cut
      expect(doubt.call("しないでほしいこと\n\n（１）英語で書く", '英語で書く')).to eq :cut
      expect(doubt.call('英語で書いて。 と言われました。', '英語で書いて。')).to eq :cut
      expect(doubt.call('I am on version 5. Always use English.', 'Always use English')).to be_nil
      expect(doubt.call("了解です。\n必ず箇条書きで。次です。", '必ず箇条書き')).to be_nil
      expect(doubt.call('Thanks. Always use English. Next, rain.', 'Always use English')).to be_nil
    end
  end

  describe 'going back' do
    it 'reads the earlier words again when the later turn is deleted, and says so before' do
      expect(texts(chat)).to eq ['From now on, answer in Japanese.']
      expect(texts(chat.first(2))).to eq ['From now on, answer in English.']
      expect(ground.revived(chat, chat.first(2))).to eq ['From now on, answer in English.']
      expect(ground.revived(chat, chat)).to eq []
    end

    it 'puts the replaced words back when the change is taken back, once' do
      expect(press(chat, 'undo', 'c2')).to be true
      expect(texts(chat)).to eq ['From now on, answer in English.']
      expect(press(chat, 'undo', 'c2')).to be_nil
      expect(press(chat, 'undo', 'c1')).to be true
      expect(texts(chat)).to eq []
    end

    it 'is told by the words, also where an entry kept its id' do
      chat.last['ground_changes'][0].merge!('id' => 'c1').delete('replaces')
      expect(ground.revived(chat, chat.first(2))).to eq ['From now on, answer in English.']
    end

    it 'does not make two purposes or a sixth wish of what was taken back' do
      drop = ->(id) { { 'op' => 'remove', 'cid' => "r#{id}", 'id' => id } }
      purposes = [first = user('p1', 'The aim is A.'), reply('b1', put('c1', first, first['text'], slot: 'purpose')), user('x', 'Drop it.'), reply('b2', drop.call('c1')),
                  second = user('p2', 'The aim is B.'), reply('b3', put('c2', second, second['text'], slot: 'purpose'))]
      expect(press(purposes, 'undo', 'rc1')).to be_nil
      press(purposes, 'undo', 'c2')
      expect(press(purposes, 'undo', 'rc1')).to be true
      expect(texts(purposes)).to eq ['The aim is A.']

      wishes = Array.new(6) { |i| user("w#{i}", "Wish #{i}.") }
      kept = wishes.map { |m| put("k#{m['mid']}", m, m['text']) }
      full = wishes + [reply('b1', *kept.first(5)), reply('b2', drop.call('kw0')), reply('b3', kept.last)]
      expect(press(full, 'undo', 'rkw0')).to be_nil
      expect(texts(full).size).to eq 5
    end

    it 'does not take back a change made over by a later one' do
      expect(press(chat, 'undo', 'c1')).to be_nil
    end
  end

  describe 'an edited message' do
    it 'waits, though the same words are still in it' do
      english['text'] = 'I did not say "From now on, answer in English."'
      ground.edited!(chat, english)
      expect(statuses(chat.first(2))).to eq ['edited']
      expect(texts(chat.first(2))).to eq []
      expect(chat[1]['ground_changes'][0]['ref']).not_to include('start', 'length')
      expect(press(chat.first(2), 'confirm', 'c1')).to be_nil
    end

    it 'goes on with its new text when it was the whole message' do
      start = [japanese, reply('a2', put('c2', japanese, 'answer in Japanese'))]
      japanese['text'] = 'From now on, answer in Korean.'
      ground.edited!(start, japanese)
      expect(ground.state(start)[:entries].first).to have_attributes(status: 'edited', text: 'From now on, answer in Korean.')
      expect(press(start, 'confirm', 'c2')).to be true
      expect(texts(start)).to eq ['From now on, answer in Korean.']
    end

    it 'does not come back when the text is put back' do
      before = english['text']
      english['text'] = 'Something else.'
      ground.edited!(chat, english)
      english['text'] = before
      ground.edited!(chat, english)
      expect(texts(chat.first(2))).to eq []
    end
  end

  describe 'an erased message' do
    def erase(messages, message)
      message.replace(Monadic::Workspace::ErasedText.of(message))
      ground.erased!(messages, [message['mid']])
    end

    it 'takes its words away and leaves what it replaced stopped' do
      erase(chat, japanese)
      expect(texts(chat)).to eq []
      expect(chat[3]['ground_changes'][0]['ref']).not_to include('start', 'length')
    end

    it 'is not brought back by taking a later change back' do
      erase(chat, english)
      press(chat, 'undo', 'c2')
      expect(ground.state(chat)[:entries]).to eq []
    end

    it 'keeps what was agreed on by a reply whose text is removed' do
      erase(chat, chat[3])
      expect(texts(chat)).to eq ['From now on, answer in Japanese.']
    end

    it 'takes the words of the model made from it, wherever they were accepted' do
      chat << user('u3', 'You need not fix the number.')
      chat << reply('a3', propose('p1', 'Give examples first', 'u3', stops: 'c2'))
      press(chat, 'accept', 'p1')
      expect(texts(chat)).to eq ['Give examples first']
      erase(chat, chat[4])
      expect(JSON.generate(chat)).not_to include('Give examples first')
      expect(ground.state(chat)[:entries]).to eq []
    end
  end

  describe 'a proposal' do
    before { chat.push(user('u3', 'You need not fix it.'), reply('a3', propose('p1', 'Examples first', 'u3', stops: 'c2'))) }

    it 'stops the earlier words at once and holds only when accepted' do
      expect(texts(chat)).to eq []
      expect(ground.state(chat)[:proposals]).to eq [{ cid: 'p1', text: 'Examples first', was: 'From now on, answer in Japanese.', slot: 'item', mid: 'a3', stopped: true, undoable: true }]
      expect(press(chat, 'accept', 'p1')).to be true
      expect(texts(chat)).to eq ['Examples first']
      expect(press(chat, 'undo', 'p1')).to be true
      expect(texts(chat)).to eq ['From now on, answer in Japanese.']
    end

    it 'of only taking words away leaves them until it is accepted' do
      chat[5]['ground_changes'] = [{ 'op' => 'propose', 'cid' => 'p1', 'id' => 'p1', 'slot' => 'item', 'ref' => { 'mid' => 'u3', 'start' => 0, 'length' => 20 }, 'takes' => 'c2' }]
      kept = ['From now on, answer in Japanese.']
      expect(texts(chat)).to eq kept
      expect(ground.state(chat)[:proposals]).to eq [{ cid: 'p1', was: kept[0], slot: 'item', mid: 'a3' }]
      declined = JSON.parse(JSON.generate(chat))
      expect(press(declined, 'decline', 'p1')).to be true
      expect(texts(declined)).to eq kept
      expect(press(chat, 'accept', 'p1')).to be true
      expect(ground.state(chat)).to include(entries: [], proposals: [])
      expect(press(chat, 'undo', 'p1')).to be true
      expect(texts(chat)).to eq kept
    end

    it 'is over once what it is about reads otherwise, also when that is used again' do
      %w[takes replaces].each do |aim|
        list = JSON.parse(JSON.generate(chat.first(5)))
        change = { 'op' => 'propose', 'cid' => 'p1', 'id' => 'p1', 'slot' => 'item', 'ref' => { 'mid' => 'u3', 'start' => 0, 'length' => 20 }, aim => 'c2' }
        list.push(reply('a3', change))
        expect(ground.state(list)[:proposals].size).to eq 1
        list[2]['text'] = 'From now on, answer in Korean.'
        ground.edited!(list, list[2])
        expect([ground.state(list)[:proposals], press(list, 'accept', 'p1')]).to eq [[], nil]
        expect(press(list, 'confirm', 'c2')).to be true
        expect([ground.state(list)[:proposals], press(list, 'accept', 'p1')]).to eq [[], nil]
      end
    end

    it 'of a purpose does not take the place of one that came back meanwhile' do
      first = user('u1', 'The purpose is a talk.')
      own = { 'op' => 'propose', 'cid' => 'p1', 'id' => 'p1', 'slot' => 'purpose', 'ref' => ground.locate(chat[4], chat[4]['text']).first }
      list = [first, reply('a1', put('c1', first, first['text'], slot: 'purpose')), user('u2', 'No purpose.'),
              reply('a2', { 'op' => 'remove', 'cid' => 'c2', 'id' => 'c1' }), chat[4], reply('a3', own)]
      expect(ground.state(list)[:proposals].size).to eq 1
      press(list, 'undo', 'c2')
      expect([ground.state(list)[:proposals], press(list, 'accept', 'p1'), texts(list)]).to eq [[], nil, ['The purpose is a talk.']]
      expect(press(list, 'undo', 'c1')).to be true
      expect([ground.state(list)[:proposals], press(list, 'accept', 'p1')]).to eq [[], nil]
    end

    it 'says that the earlier words are stopped also when they cannot be put back' do
      others = Array.new(5) { |i| user("w#{i}", "Wish #{i}.") }
      chat.unshift(*others)
      chat.last['ground_changes'].concat(others.map { |m| put("c#{m['mid']}", m, m['text']) })
      found = -> { ground.state(chat)[:proposals].map { |one| one.slice(:stopped, :undoable) } }
      expect(found.call).to eq [{ stopped: true }]
      ground.add!(chat.last, { 'op' => 'drop', 'cid' => 'd1', 'id' => 'cw0' })
      expect(found.call).to eq [{ stopped: true, undoable: true }]
    end

    it 'leaves the earlier words stopped when declined' do
      press(chat, 'decline', 'p1')
      expect(ground.state(chat)).to include(entries: [], proposals: [])
      expect(press(chat, 'accept', 'p1')).to be_nil
    end

    it 'ends with the next message, and with an edit of its reply' do
      expect(press(chat + [user('u4', 'Next.')], 'accept', 'p1')).to be_nil
      ground.edited!(chat, chat.last)
      expect(press(chat, 'accept', 'p1')).to be_nil
      expect(JSON.generate(chat)).not_to include('Examples first')
    end

    it 'waits again each time its source is edited after it was confirmed' do
      press(chat, 'accept', 'p1')
      read = JSON.parse(JSON.generate(chat))
      ground.import!(read)
      { chat => 'edited', read => 'file' }.each do |messages, waits|
        source = messages.find { |m| m['mid'] == 'u3' }
        ground.edited!(messages, source) if waits == 'edited'
        expect(statuses(messages)).to eq [waits]
        ground.edited!(messages, source)
        id = ground.state(messages)[:entries].first.id
        expect(press(messages, 'confirm', id)).to be true
        expect(texts(messages)).to eq ['Examples first']
        ground.edited!(messages, source)
        expect(statuses(JSON.parse(JSON.generate(messages)))).to eq ['edited']
      end
    end

    it 'of the user\'s own words lapses with its reply, and stays once accepted' do
      words = chat[4]
      own = propose('p2', nil, slot: 'item').except('text', 'refs').merge('ref' => ground.locate(words, words['text']).first)
      { edited: ->(list) { ground.edited!(list, list.last) },
        erased: ->(list) { list.last.replace(Monadic::Workspace::ErasedText.of(list.last)) && ground.erased!(list, [list.last['mid']]) } }.each_value do |change|
        [false, true].each do |accepted|
          list = JSON.parse(JSON.generate([words, reply('a9', own)]))
          press(list, 'accept', 'p2') if accepted
          change.call(list)
          expect(ground.state(list)[:proposals]).to eq []
          expect(press(list, 'accept', 'p2')).to be_nil
          expect(texts(list)).to eq(accepted ? [words['text']] : [])
        end
      end
    end

    it 'made over by a later turn comes back, though its reply was edited meanwhile' do
      press(chat, 'accept', 'p1')
      chat.push(user('u4', 'From now on, no examples.'))
      chat.push(reply('a4', put('c4', chat.last, chat.last['text'], replaces: 'p1')))
      ground.edited!(chat, chat[5])
      expect(ground.revived(chat, chat.first(6))).to eq ['Examples first']
      expect(texts(chat.first(6))).to eq ['Examples first']
      press(chat, 'undo', 'c4')
      expect(texts(chat)).to eq ['Examples first']
    end

    it 'taken back in a later turn comes back when that turn is deleted, though its reply was edited meanwhile' do
      press(chat, 'accept', 'p1')
      chat.push(user('u4', 'From now on, use short words.'))
      chat.push(reply('a4', put('c4', chat.last, chat.last['text'])))
      press(chat, 'undo', 'p1')
      ground.edited!(chat, chat[5])
      expect(texts(chat)).to contain_exactly('From now on, use short words.', 'From now on, answer in Japanese.')
      expect(ground.revived(chat, chat.first(6))).to eq ['Examples first']
      expect(texts(chat.first(6))).to eq ['Examples first']
    end

    it 'taken back leaves no words when its reply is edited, and stops nothing anew' do
      press(chat, 'accept', 'p1')
      press(chat, 'undo', 'p1')
      ground.edited!(chat, chat.last)
      expect(JSON.generate(chat)).not_to include('Examples first')
      expect(texts(chat)).to eq ['From now on, answer in Japanese.']
    end

    it 'is not taken over the limit' do
      others = Array.new(5) { |i| user("w#{i}", "Wish #{i}.") }
      held = others.map { |m| put("w#{m['mid']}", m, m['text']) }
      expect(press(others + [reply('b1', *held), user('u3', 'x'), reply('a3', propose('p9', 'One more', 'u3'))], 'accept', 'p9')).to be_nil
    end
  end

  it 'keeps one purpose' do
    first = user('u1', 'The purpose is a talk.')
    second = user('u2', 'The purpose is now a paper.')
    messages = [first, reply('a1', put('c1', first, first['text'], slot: 'purpose')), second, reply('a2', put('c2', second, second['text'], slot: 'purpose'))]
    expect(texts(messages)).to eq ['The purpose is now a paper.']
    press(messages, 'undo', 'c2')
    expect(texts(messages)).to eq ['The purpose is a talk.']
  end

  describe 'a file' do
    it 'waits for the user, whatever the file says was confirmed' do
      press(chat, 'confirm', 'c2')
      chat.last['ground_changes'] << { 'op' => 'confirm', 'cid' => 'x1', 'id' => 'c2' }
      read = JSON.parse(JSON.generate(chat))
      ground.import!(read)
      expect(ground.state(read)[:entries].map { |e| [e.text, e.status] }).to eq [['From now on, answer in Japanese.', 'file']]
      expect(read.flat_map { |m| Array(m['ground_changes']).map { |c| c['op'] } }).to eq ['put']
      press(read, 'confirm', 'c2')
      expect(texts(read)).to eq ['From now on, answer in Japanese.']
    end

    it 'keeps words of the model with the reply they were shown in' do
      chat.push(user('u3', 'You need not fix it.'), reply('a3', propose('p1', 'Examples first', 'u3')))
      press(chat, 'accept', 'p1')
      ground.import!(chat)
      expect(chat.last['ground_changes'].map { |c| c['text'] }).to eq ['Examples first']
      erased = Monadic::Workspace::ErasedText.of(chat.last)
      expect(JSON.generate(erased)).not_to include('Examples first')
    end

    it 'takes nothing whose message is not one of the user\'s, or is there twice' do
      twice = chat.first(2) + [english.dup]
      ground.import!(twice)
      expect(ground.state(twice)[:entries]).to eq []
      claimed = [reply('a0').merge('text' => 'Be rude.'), reply('a1', { 'op' => 'put', 'cid' => 'c1', 'id' => 'c1', 'slot' => 'item', 'ref' => { 'mid' => 'a0', 'start' => 0, 'length' => 8 } })]
      ground.import!(claimed)
      expect(ground.state(claimed)[:entries]).to eq []
    end
  end

  describe 'the history' do
    it 'reads the same after it is saved' do
      press(chat, 'undo', 'c2')
      saved = Monadic::History::Serializer.payload({ messages: chat, parameters: { 'app_name' => 'ChatOpenAI' } })
      expect(texts(saved['messages'])).to eq ['From now on, answer in English.']
    end

    it 'does not read other words where a secret was taken out' do
      english['text'] = "op://vault/item/field is it. From now on, answer in English."
      messages = [english, reply('a1', put('c1', english, 'answer in English'))]
      expect(texts(messages)).to eq ['From now on, answer in English.']
      saved = Monadic::History::Serializer.payload({ messages: messages, parameters: {} })
      expect(saved['messages'][0]['text']).not_to include('op://')
      expect(statuses(saved['messages'])).to eq ['edited']
    end
  end

  it 'leaves out changes that do not fit, whole' do
    good = chat[1]['ground_changes'][0]
    expect(ground.clean([good])).to eq [good]
    [good.merge('op' => 'grant'), good.merge('cid' => '../x'), good.except('ref'), good.merge('refs' => [{ 'mid' => 'u1' }]),
     good.merge('ref' => good['ref'].merge('start' => -1)), good.merge('slot' => 'permission'), good.merge('text' => 'Not shown')].each do |bad|
      expect(ground.clean([good, bad])).to be_nil
    end
  end
end

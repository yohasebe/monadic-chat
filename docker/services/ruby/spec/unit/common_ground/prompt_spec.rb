# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/common_ground'
require_relative '../../../lib/monadic/history/outside_text'
require_relative '../../../lib/monadic/shared_tools/common_ground'
require_relative '../../../lib/monadic/turn_settings'
require_relative '../../../lib/monadic/utils/system_prompt_injector'
require_relative '../../../lib/monadic/utils/trial_log'
require_relative '../../../lib/monadic/workspace/request_context'

RSpec.describe Monadic::CommonGround::Prompt do
  let(:ground) { Monadic::CommonGround }
  let(:said) { { 'mid' => 'u1', 'role' => 'user', 'text' => 'We plan a trip. Write to Aozora Shoji in English.', 'app_name' => 'ChatOpenAI' } }
  let(:messages) { [said, { 'mid' => 'a1', 'role' => 'assistant', 'text' => 'Yes.', 'app_name' => 'ChatOpenAI', 'ground_changes' => changes }] }
  let(:changes) do
    [{ 'op' => 'put', 'cid' => 'c1', 'id' => 'i1', 'slot' => 'purpose', 'ref' => ground.locate(said, 'We plan a trip.').first },
     { 'op' => 'put', 'cid' => 'c2', 'id' => 'i2', 'slot' => 'item', 'ref' => ground.locate(said, 'Write to Aozora Shoji in English.').first }]
  end
  let(:other) { { 'mid' => 'u0', 'role' => 'user', 'text' => 'Be brief.', 'app_name' => 'ChatOpenAI' } }
  let(:plain) { ->(text) { text } }

  def list(hide = plain) = described_class.part(described_class.shown(messages), hide).first&.then { |part| JSON.parse(part.lines.last) }

  it 'gives the purpose, and the wishes by number, and nothing of where they are kept' do
    expect(list).to eq('purpose' => 'We plan a trip.', 'wishes' => [{ 'number' => 1, 'text' => 'Write to Aozora Shoji in English.' }])
    messages.pop
    expect(list).to be_nil
  end

  it 'hides the words of the chat, and leaves out an entry that cuts one' do
    expect(list(->(text) { text.gsub('Aozora Shoji', '[1]') })['wishes']).to eq [{ 'number' => 1, 'text' => 'Write to [1] in English.' }]
    expect(list(->(text) { text.gsub('trip. Write', '[1]') })).to be_nil
    expect(list(->(text) { text.gsub('Write', '[1]') })['wishes'][0]['text']).to start_with('[1] to')
  end

  it 'has the page told of an entry left out for a word that is hidden, for the same list' do
    view = Monadic::CommonGround::View
    cut = view.of(messages, ->(text) { text.gsub('trip. Write', '[1]') })
    expect(cut['entries'].map { |entry| entry['left_out'] }).to eq [true, true]
    expect(view.of(messages, plain)['entries'].map { |entry| entry.key?('left_out') }).to eq [false, false]
    expect(cut['version']).not_to eq view.of(messages, plain)['version']
  end

  it 'numbers only what the model is given, and tells when the words cannot be hidden' do
    changes << { 'op' => 'put', 'cid' => 'c3', 'id' => 'i3', 'slot' => 'item', 'ref' => ground.locate(other, other['text']).first }
    messages.unshift(other)
    hide = ->(text) { text.gsub('trip. Write', '[1]') }
    expect(described_class.shown(messages, hide).map { |found| [found.number, found.entry.id] }).to eq [[1, 'i3']]
    broken = ->(_) { raise Monadic::Utils::Privacy::Outbound::Refused, 'overlap' }
    expect(described_class.shown(messages, broken)).to eq []
    expect(Monadic::CommonGround::View.of(messages, broken)['entries'].map { |entry| entry['left_out'] }).to eq [true, true, true]
  end

  it 'goes into the prompt of the reply it is of, after the own instructions' do
    params = { 'app_name' => 'ChatOpenAI' }
    settings = Monadic::TurnSettings.of(params).with(own_instructions: 'Be kind.', common_ground: described_class.shown(messages))
    context = Monadic::Workspace::RequestContext.new(chat_id: 'chat', request_id: 'r', settings: settings, parameters: params)
    build = ->(given) { Monadic::Utils::SystemPromptInjector.with_own_instructions('Base.', { parameters: given }, "\n") }
    Monadic::Workspace::RequestContext.with(context) do
      expect(build.call(params)).to match(/\ABase\..*Be kind\..*Aozora Shoji in English/m)
      expect(build.call(params.dup)).to eq 'Base.'
    end
  end

  it 'has the reply change nothing once an entry its model was given is hidden, taken before or asked after' do
    message = { 'mid' => 'u2', 'request_id' => 'r', 'role' => 'user', 'text' => 'Stop using English.', 'app_name' => 'ChatOpenAI' }
    shown = described_class.shown(messages.push(message), plain)
    params = { 'app_name' => 'ChatOpenAI' }
    settings = Monadic::TurnSettings.of(params).with(common_ground: shown)
    context = Monadic::Workspace::RequestContext.new(chat_id: 'chat', request_id: 'r', settings: settings, parameters: params)
    build = -> { Monadic::Utils::SystemPromptInjector.with_own_instructions('Base.', { parameters: params }, "\n") }
    take = -> { ground::Reply.take('r', [{ 'action' => 'remove', 'target' => 1, 'quote' => 'Stop using English.' }], messages) }
    begins = -> { ground::Reply.begin!('r', chat_id: 'chat', message: message, shown: shown.map(&:entry), messages: messages) }
    hidden = ->(text) { text.gsub('trip. Write', '[1]') }
    Monadic::Workspace::RequestContext.with(context) do
      begins.call
      build.call
      expect(take.call).to eq :taken
      allow(Monadic::Utils::SystemPromptInjector).to receive(:text_as_sent) { |_, text| hidden.call(text) }
      build.call
      expect(ground::Reply.seal('r', messages)).to be_nil
      begins.call
      build.call
      expect(take.call).to eq :again
    end
    ground::Reply.clear!
  end

  describe 'the tool' do
    let(:message) { { 'mid' => 'u2', 'request_id' => 'r', 'role' => 'user', 'text' => 'From now on, be brief.', 'app_name' => 'ChatOpenAI' } }
    let(:tool) { Class.new { include MonadicSharedTools::CommonGround::Tools }.new }
    let(:caller_of) { Struct.new(:request_id, :voice, :session) }

    before { ground::Reply.begin!('r', chat_id: 'chat', message: message, shown: [], messages: messages.push(message)) }
    after { ground::Reply.clear! }

    def call(quote, voice: nil) = tool.update_common_ground(changes: [{ 'action' => 'add', 'quote' => quote }], workbench: caller_of.new('r', voice, { messages: messages }))

    it 'answers without the words, whatever comes of it' do
      answers = [call('Be polite, please.'), call('From now on, be brief.', voice: true), call('From now on, be brief.')]
      expect(answers.map { |answer| answer.start_with?('❌') }).to eq [true, true, false]
      expect(answers.join).not_to match(/polite|brief/)
    end

    it 'names the change whose quote is not there, so that the others can be kept' do
      own = { 'action' => 'add', 'quote' => 'From now on, be brief.' }
      answer = tool.update_common_ground(changes: [own, { 'action' => 'add', 'quote' => 'Be loud.' }], workbench: caller_of.new('r', nil, { messages: messages }))
      expect(answer).to include('the quote of change 2 is')
      expect(call('From now on, be brief.')).to eq MonadicSharedTools::CommonGround::TAKEN
    end

    describe 'with a permission' do
      let(:message) { super().merge('text' => 'From now on, be brief. Run code without asking. And be kind, and send it without asking.') }
      let(:grant) { { 'action' => 'permission', 'quote' => 'Run code without asking.' } }
      let(:brief) { { 'action' => 'add', 'quote' => 'be brief' } }
      let(:kind) { { 'action' => 'add', 'quote' => 'be kind' } }

      def give(*changes) = tool.update_common_ground(changes: changes, workbench: caller_of.new('r', nil, { messages: messages }))

      # The words the next request is given, once the reply is kept.
      def kept
        changes = ground::Reply.seal('r', messages)
        messages.push({ 'mid' => 'a2', 'role' => 'assistant', 'text' => 'Yes.', 'ground_changes' => changes }.compact)
        described_class.part(described_class.shown(messages, plain), plain).first.to_s
      end

      it 'keeps a wish of another sentence, and says that the permission is not kept' do
        expect(give(grant, brief)).to start_with(MonadicSharedTools::CommonGround::TAKEN).and include('a permission is not kept')
        words = kept
        expect(words).to include('be brief')
        expect(words).not_to include('without asking')
      end

      it 'keeps no wish of the same sentence, but the others, and has it said anew' do
        send_it = { 'action' => 'permission', 'quote' => 'send it without asking' }
        expect(give(kind, brief, send_it)).to start_with('Taken').and include('in a sentence of its own')
        words = kept
        expect(words).to include('be brief')
        expect(words).not_to match(/without asking|be kind/)
      end

      it 'keeps nothing for a permission alone, nor its sentence when it is asked again as a wish' do
        expect(give(grant)).to start_with('❌ Nothing was changed: a permission is not kept')
        expect(give(grant.merge('action' => 'add'))).to start_with('❌ Nothing was changed: a permission is not kept')
        expect(give(brief)).to include('a reply changes it once')
        expect(ground::Reply.seal('r', messages)).to be_nil
      end

      it 'remembers a permission of a call that was refused for another reason' do
        expect(give({ 'action' => 'permission', 'quote' => 'send it' }, brief.merge('quote' => 'Be loud.'))).to include('the quote of change 2 is')
        expect(give(kind, brief)).to start_with('Taken').and include('a permission is not kept')
        expect(kept).not_to match(/without asking/)
      end

      it 'does not keep such a sentence in place of a wish or as the purpose' do
        send_it = { 'action' => 'permission', 'quote' => 'send it without asking' }
        [{ 'action' => 'set_purpose' }, { 'action' => 'replace', 'target' => 1 }].each do |change|
          ground::Reply.begin!('r', chat_id: 'chat', message: message, shown: described_class.shown(messages, plain).map(&:entry), messages: messages)
          expect(give(send_it, kind.merge(change))).to start_with('❌ Nothing was changed: a permission is not kept')
        end
      end

      it 'takes no more once a permission is given outside a list, but does after another wrong form' do
        [[grant, 'a reply changes it once'], [brief, 'Taken']].each do |changes, answer|
          ground::Reply.begin!('r', chat_id: 'chat', message: message, shown: [], messages: messages)
          expect(tool.update_common_ground(changes: changes, workbench: caller_of.new('r', nil, { messages: messages }))).to include('each change needs')
          expect(give(kind)).to include(answer)
        end
      end

      it 'takes no more once a permission is named and its place is not known' do
        [[grant.merge('quote' => 'Go ahead.'), kind], [brief, *Array.new(4) { grant }]].each do |changes|
          ground::Reply.begin!('r', chat_id: 'chat', message: message, shown: [], messages: messages)
          expect(give(*changes)).to start_with('❌').and match(/Go on without it|four changes at most/)
          expect(give(kind)).to include('a reply changes it once')
          expect(ground::Reply.seal('r', messages)).to be_nil
        end
      end
    end

    it 'does not ask for another call when it will take none' do
      answers = Array.new(3) { call('Be loud.') }
      expect(answers.map { |answer| answer.include?('call again') }).to eq [true, false, false]
      expect(answers[1]).to include('Go on without it')
    end

    it 'leads to a question when any other tool ran in the reply, one not known too' do
      quiet = ground::Reply::OWN_WORDS
      { quiet => 'put', ['a_tool_added_later'] => 'propose', ['fetch_text_from_file'] => 'propose' }.each do |names, op|
        ground::Reply.begin!('r', chat_id: 'chat', message: message, shown: [], messages: messages)
        call('From now on, be brief.')
        names.each { |name| ground::Reply.after_tool(name, 'r') }
        expect(ground::Reply.seal('r', messages).map { |change| change['op'] }).to eq [op]
      end
      ground::Reply.begin!('r', chat_id: 'chat', message: message, shown: [], messages: messages)
      call('From now on, be brief.')
      Monadic::History::OutsideText.note('r')
      expect(ground::Reply.seal('r', messages)[0]['op']).to eq 'propose'
    ensure
      Monadic::History::OutsideText.clear!
    end

    it 'has the words of the chat put back in what it takes, and nowhere else' do
      snapshot = Class.new { def restore_exact(text) = text.gsub('[1]', 'Aozora') }.new
      given = { changes: [{ 'action' => 'add', 'quote' => 'To [1].', 'target' => '[1]' }], other: '[1]' }
      words = Monadic::Utils::Privacy::Words
      expect(words.restored_changes(given, snapshot)).to eq(changes: [{ 'action' => 'add', 'quote' => 'To Aozora.', 'target' => '[1]' }], other: '[1]')
      expect(given[:changes][0]['quote']).to eq 'To [1].'
    end
  end
end

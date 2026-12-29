# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/workspace/erased_text'
require_relative '../../../lib/monadic/history'
require_relative '../../../lib/monadic/history/recall'
require_relative '../../../lib/monadic/library/conversation_record'
require_relative '../../../lib/monadic/second_opinion/payload'
require_relative '../../../lib/monadic/adapters/base_vendor_helper'
require_relative '../../../lib/monadic/utils/websocket'

# What is left of a message whose text the user removed, wherever the
# chat's messages are kept or read.
RSpec.describe Monadic::Workspace::ErasedText do
  let(:whole) do
    { 'mid' => 'u', 'role' => 'user', 'app_name' => 'Chat', 'request_id' => 'one', 'text' => 'secret', 'images' => ['secret'],
      'thinking' => 'secret', 'attachments' => ['secret'], 'workbench_runs' => ['secret'], 'own_instructions' => 'secret' }
  end
  let(:erased) { described_class.of(whole) }
  # As a file made by hand could give it.
  let(:forged) { whole.merge('text_erased' => true) }

  it 'names the message and holds none of its words' do
    expect(erased).to eq('mid' => 'u', 'role' => 'user', 'app_name' => 'Chat', 'request_id' => 'one',
                         'text' => described_class::TEXT, 'text_erased' => true)
  end

  it 'is told by its mark only' do
    expect(described_class.erased?('text' => described_class::TEXT)).to be(false)
    expect(described_class.erased?('text_erased' => 'true')).to be(false)
    expect(described_class.clean(whole)).to equal(whole)
    expect(described_class.clean(forged)).to eq(erased)
  end

  it 'stays erased in the history and in a file, whatever came with the mark' do
    socket = Class.new { include WebSocketHelper }.new
    [Monadic::History::Serializer.message(forged), socket.send(:privacy_clean_messages, [forged]).first].each do |kept|
      expect(kept).to include('text' => described_class::TEXT, 'text_erased' => true, 'mid' => 'u')
      expect(kept.to_json).not_to include('secret')
    end
  end

  it 'leaves the turns of a file as they were, without the ids of requests' do
    socket = Class.new { include WebSocketHelper }.new
    cards = [erased, { 'mid' => 'a', 'role' => 'assistant', 'reply_to' => 'one', 'text' => 'A' },
             { 'mid' => 'b', 'role' => 'assistant', 'reply_to' => 'other', 'text' => 'B' },
             { 'mid' => 'c', 'role' => 'assistant', 'text' => 'C', 'exchange' => 9 }]
    file = socket.send(:privacy_clean_messages, cards)
    expect(file.map { |m| m['exchange'] }).to eq([1, 1, 2, nil])
    expect(file.flat_map(&:keys)).not_to include('request_id', 'reply_to')
  end

  it 'keeps a chat in the history, without its words as heading or text to find' do
    payload = Monadic::History::Serializer.payload(messages: [erased], parameters: { 'app_name' => 'Chat' }, chat_id: 'c')
    expect(payload['messages'].size).to eq(1)
    said = [Monadic::History::Serializer.headings(payload), Monadic::History::Serializer.search_text(payload)]
    expect(said.to_json).not_to include('removed')
  end

  it 'gives a Library document its title from what is still said' do
    record = lambda do |*messages|
      Monadic::Library::ConversationRecord.of(messages, app_name: 'Chat', model: 'm', at: Time.utc(2026, 1, 2))
    end
    expect(record.call(erased)).to be_nil
    content = record.call(erased, { 'role' => 'assistant', 'text' => 'tides' })[:content]
    expect(content.lines.first).to eq("# tides\n")
    expect(content).to include(described_class::TEXT)
  end

  it 'has no second opinion, and none on a reply to it' do
    reply = { 'mid' => 'a', 'role' => 'assistant', 'app_name' => 'Chat', 'reply_to' => 'one', 'text' => 'Answer' }
    earlier = { 'mid' => 'e', 'role' => 'user', 'app_name' => 'Chat', 'request_id' => 'zero', 'text' => 'Earlier' }
    build = ->(*messages) { Monadic::SecondOpinion::Payload.build(messages, mid: 'a') }
    expect { build.call(earlier, erased, reply) }.to raise_error(Monadic::SecondOpinion::Payload::Refused)
    expect { build.call(earlier, whole.slice('mid', 'role', 'app_name', 'request_id', 'text'), described_class.of(reply)) }
      .to raise_error(Monadic::SecondOpinion::Payload::Refused)
  end

  it 'is given to a model as its fixed text, and not at all where it was an instruction' do
    helper = Class.new { include BaseVendorHelper }.new
    prompt = { 'role' => 'system', 'text' => 'Be brief.' }
    given = helper.model_facing_context([prompt, erased, erased.merge('role' => 'system'), { 'role' => 'assistant', 'text' => 'Hi' }])
    expect(given.map { |m| m.values_at('role', 'text') }).to eq(
      [['system', 'Be brief.'], ['user', described_class::TEXT], %w[assistant Hi]]
    )
  end

  it 'is not among the instructions given to Claude, which are read apart from the rest' do
    require_relative '../../../lib/monadic/adapters/vendors/claude_helper'
    helper = Class.new { include ClaudeHelper }.new
    session = { messages: [{ 'role' => 'system', 'text' => 'Be brief.' }, erased.merge('role' => 'system'),
                           { 'role' => 'system', 'text' => 'Use metres.' }], parameters: {} }
    given = helper.send(:build_claude_system_prompts, session, {}, false).map { |part| part[:text] }
    expect(given.size).to eq(2)
    expect(given.join).to include('Be brief.', 'Use metres.')
    expect(given.join).not_to include(described_class::TEXT)
  end

  # Each provider converts what this gives it.
  it 'goes through that step with every provider' do
    helpers = Dir[File.expand_path('../../../lib/monadic/adapters/vendors/*_helper.rb', __dir__)]
              .select { |file| File.read(file).include?('def api_request') }
    expect(helpers.size).to be >= 9
    expect(helpers.reject { |file| File.read(file).include?('model_facing_context(') }).to be_empty
  end
end

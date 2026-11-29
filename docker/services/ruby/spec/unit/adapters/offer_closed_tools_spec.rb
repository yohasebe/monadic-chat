# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/adapters/base_vendor_helper'
require_relative '../../../lib/monadic/utils/privacy/taint'

# A chat that hides words is offered none of the tools of what it keeps
# closed (files, the work screen), in every provider's shape of a request,
# whatever path its tool list took; a call of one is refused.
RSpec.describe 'The tools offered to a chat that hides words' do
  let(:helper) { Class.new { include BaseVendorHelper }.new }
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:closed) { %w[read_file_from_shared_folder write_file_to_shared_folder show_on_workbench] }
  let(:open_tool) { 'library_search' }

  def chat
    { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [], parameters: {} }
  end

  def hiding_chat
    chat.tap { |session| words.start!(session).confirm!('Ada Lovelace', 'PERSON') }
  end

  before { stub_const('APPS', { 'SpecApp' => Struct.new(:settings).new({}) }) }

  after do
    words::LOCK.synchronize { words::TABLES.clear }
    taint::LOCK.synchronize { taint::CHATS.clear }
  end

  shapes = {
    'Chat Completions (OpenAI, Mistral, DeepSeek, Grok, Ollama)' =>
      ->(name) { { 'type' => 'function', 'function' => { 'name' => name } } },
    'Responses (OpenAI)' => ->(name) { { 'type' => 'function', 'name' => name } },
    'Claude' => ->(name) { { 'name' => name, 'input_schema' => { 'type' => 'object' } } },
    'Cohere' => ->(name) { { 'type' => 'function', 'function' => { 'name' => name, 'parameters' => {} } } }
  }

  def names_in(tools)
    Monadic::Utils::ToolDispatchGuard.offered_names(tools).to_a.sort
  end

  shapes.each do |shape, tool|
    it "leaves them out for a chat that hides words, and refuses a call of one (#{shape})" do
      session = hiding_chat
      body = { 'tools' => (closed + [open_tool]).map { |name| tool.call(name) } }
      helper.offer_tools!(body, session, 'SpecApp', provider: 'openai', model: 'spec-model')

      expect(names_in(body['tools'])).to eq([open_tool])
      expect(Monadic::Utils::ToolDispatchGuard.refusal(session, 'SpecApp', 'read_file_from_shared_folder')).not_to be_nil
      expect(Monadic::Utils::ToolDispatchGuard.refusal(session, 'SpecApp', open_tool)).to be_nil
    end

    it "keeps them for a chat that does not (#{shape})" do
      session = chat
      body = { 'tools' => (closed + [open_tool]).map { |name| tool.call(name) } }
      helper.offer_tools!(body, session, 'SpecApp', provider: 'openai', model: 'spec-model')

      expect(names_in(body['tools'])).to eq((closed + [open_tool]).sort)
    end
  end

  it "leaves them out of Gemini's function declarations" do
    session = hiding_chat
    body = { 'tools' => [{ 'function_declarations' => (closed + [open_tool]).map { |name| { 'name' => name } } }] }
    helper.offer_tools!(body, session, 'SpecApp', provider: 'gemini', model: 'spec-model')

    expect(names_in(body['tools'])).to eq([open_tool])
  end

  it 'offers no tools at all when only closed ones were listed' do
    session = hiding_chat
    body = { 'tools' => closed.map { |name| { 'type' => 'function', 'function' => { 'name' => name } } }, 'tool_choice' => 'auto' }
    helper.offer_tools!(body, session, 'SpecApp', provider: 'openai', model: 'spec-model')

    expect(body).not_to have_key('tools')
    expect(body).not_to have_key('tool_choice')
  end
end

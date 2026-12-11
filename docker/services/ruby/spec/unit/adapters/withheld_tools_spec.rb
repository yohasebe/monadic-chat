# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/adapters/base_vendor_helper'
require_relative '../../../lib/monadic/utils/model_spec'

# withheldTools (model_spec.js) names the tools a provider's models are not
# offered: a request of that provider leaves them out and a call of one is
# refused, but for the models the entry excepts. The examples use a table of
# their own, whatever the table lists now.
RSpec.describe 'The tools a provider is not offered' do
  let(:helper) { Class.new { include BaseVendorHelper }.new }
  let(:model_spec) { Monadic::Utils::ModelSpec }
  let(:table) { { 'cohere' => { 'draw_on_whiteboard' => { 'except' => ['spec-passed'] } } } }
  let(:listed) { %w[draw_on_whiteboard show_on_workbench] }

  def chat
    { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [], parameters: {} }
  end

  def names_in(tools)
    Monadic::Utils::ToolDispatchGuard.offered_names(tools).to_a.sort
  end

  before do
    stub_const('APPS', { 'SpecApp' => Struct.new(:settings).new({}) })
    allow(model_spec).to receive(:withheld_tools_table).and_return(table)
  end

  shapes = {
    'Chat Completions' => ->(names) { names.map { |name| { 'type' => 'function', 'function' => { 'name' => name } } } },
    'Responses' => ->(names) { names.map { |name| { 'type' => 'function', 'name' => name } } },
    'Claude' => ->(names) { names.map { |name| { 'name' => name, 'input_schema' => { 'type' => 'object' } } } },
    'Gemini' => ->(names) { [{ 'function_declarations' => names.map { |name| { 'name' => name } } }] }
  }

  shapes.each do |shape, tools|
    it "is left out of the provider's request, and a call of it is refused (#{shape})" do
      session = chat
      body = { 'tools' => tools.call(listed) }
      helper.offer_tools!(body, session, 'SpecApp', provider: 'cohere', model: 'spec-model')

      expect(names_in(body['tools'])).to eq(%w[show_on_workbench])
      expect(Monadic::Utils::ToolDispatchGuard.refusal(session, 'SpecApp', 'draw_on_whiteboard')).not_to be_nil
      expect(Monadic::Utils::ToolDispatchGuard.refusal(session, 'SpecApp', 'show_on_workbench')).to be_nil
    end
  end

  it 'is offered to a model the entry excepts' do
    body = { 'tools' => shapes['Chat Completions'].call(listed) }
    helper.offer_tools!(body, chat, 'SpecApp', provider: 'cohere', model: 'spec-passed')

    expect(names_in(body['tools'])).to eq(listed)
  end

  it 'is offered to every other provider, under any of its names' do
    %w[openai claude anthropic gemini grok mistral deepseek ollama].each do |provider|
      body = { 'tools' => shapes['Chat Completions'].call(listed) }
      helper.offer_tools!(body, chat, 'SpecApp', provider: provider, model: 'spec-model')

      expect(names_in(body['tools'])).to eq(listed)
    end
    expect(model_spec.withheld_tools('Cohere', 'spec-model')).to eq(%w[draw_on_whiteboard])
  end

  it 'leaves no tools and no choice among them when the only tool listed is withheld' do
    body = { 'tools' => shapes['Chat Completions'].call(%w[draw_on_whiteboard]), 'tool_choice' => 'auto' }
    helper.offer_tools!(body, chat, 'SpecApp', provider: 'cohere', model: 'spec-model')

    expect(body).not_to have_key('tools')
    expect(body).not_to have_key('tool_choice')
  end

  describe 'the table in model_spec.js' do
    # Loaded before the examples' own APPS is in place: the loader fills APPS once.
    before(:all) { TestAppLoader.load_all_apps }
    before { allow(model_spec).to receive(:withheld_tools_table).and_call_original }

    it 'names providers by their providerDefaults keys, tools the apps declare, and models that are listed' do
      declared = MonadicApp.subclasses.flat_map do |klass|
        settings = klass.instance_variable_get(:@settings) || {}
        Monadic::Utils::ToolDispatchGuard.offered_names(settings[:tools] || settings['tools']).to_a
      end.uniq

      model_spec.withheld_tools_table.each do |provider, entries|
        expect(model_spec.load_provider_defaults).to have_key(provider)
        entries.each do |tool, rule|
          expect(declared).to include(tool)
          expect(rule).to match('except' => an_instance_of(Array))
          expect(rule['except']).to all(satisfy { |model| model_spec.model_exists?(model) })
        end
      end
    end
  end
end

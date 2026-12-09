# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/monadic/adapters/vendors/openai_helper'

# GPT-6.2 Astra and Sol list reasoning levels low..max and reject "none",
# as GPT-6.1 Sol does: an app asking for "none" gets the lowest level.
RSpec.describe 'GPT-6.2 request contract' do
  let(:spec) { Monadic::Utils::ModelSpec }
  let(:helper) { Class.new { include OpenAIHelper }.new }
  let(:tool) { { 'type' => 'function', 'function' => { 'name' => 'noop', 'description' => 'No operation', 'parameters' => { 'type' => 'object', 'properties' => {} } } } }

  before do
    stub_const('APPS', {})
    stub_const('CONFIG', { 'OPENAI_API_KEY' => 'test-key' })
    allow(Monadic::Utils::ExtraLogger).to receive(:log)
    allow(HTTP).to receive(:headers).and_return(double('http'))
  end

  def chat_body(model, effort)
    obj = { 'reasoning_effort' => effort }
    caps = helper.send(:resolve_openai_model_capabilities, model, obj, spec.responses_api?(model))
    base = helper.send(:build_openai_base_body, model, obj, nil, caps, 4096, 0.7, 0.5, 0.5)
    base['messages'] = [{ 'role' => 'user', 'content' => 'Hello' }]
    base['tools'] = [tool]
    helper.send(:convert_to_responses_api_body, base, obj, model, {}, 4096, model)
  end

  %w[gpt-6.2-astra gpt-6.2-sol].each do |model|
    describe model do
      it 'declares the contract, with no "none" level, through the Responses API' do
        expect(spec.responses_api?(model)).to be(true)
        expect(spec.get_reasoning_effort_options(model)).to eq(options: %w[low medium high xhigh max], default: 'low')
        expect(spec.get_model_property(model, 'context_window')).to eq([1, 1_050_000])
        expect(spec.get_model_property(model, 'max_output_tokens')).to eq([1, 128_000])
        expect(spec.tool_capability?(model)).to be(true)
        expect(spec.get_model_property(model, 'vision_capability')).to be(true)
      end

      it 'sends a listed level as is, and the lowest level for "none"' do
        expect(chat_body(model, 'max').dig('reasoning', 'effort')).to eq('max')
        expect(chat_body(model, 'none').dig('reasoning', 'effort')).to eq('low')
        expect(chat_body(model, nil)).not_to have_key('temperature')
      end
    end
  end

  it 'offers Sol after the chat default and first for code; Astra only in the chat list' do
    expect(spec.get_provider_models('openai', 'chat').take(3)).to eq(%w[gpt-6.1-terra gpt-6.2-sol gpt-6.2-astra])
    expect(spec.default_code_model('openai')).to eq('gpt-6.2-sol')
    expect(spec.get_provider_models('openai', 'code')).not_to include('gpt-6.2-astra')
  end

  it 'sends the models that end on 2026-12-11 to their successors' do
    { 'gpt-5' => 'gpt-6.2-sol', 'gpt-5-mini' => 'gpt-6.1-terra', 'gpt-5-nano' => 'gpt-6-luna' }.each do |old, successor|
      expect(spec.deprecated?(old)).to be(true)
      expect(spec.resolve_deprecated_model(old)).to eq(successor)
    end
  end
end

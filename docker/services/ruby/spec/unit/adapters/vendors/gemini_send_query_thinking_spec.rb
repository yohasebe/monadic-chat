# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/monadic/adapters/vendors/gemini_helper'

# send_query (a tool asking a model) sends a thinking budget only for a model
# whose spec has one; another model thinks as it does by default.
RSpec.describe 'Gemini send_query thinking settings' do
  let(:helper) { Class.new { include GeminiHelper }.new }
  let(:sent) { [] }

  before do
    stub_const('CONFIG', { 'GEMINI_API_KEY' => 'AIza_NOT_A_REAL_KEY_SPEC_ONLY' })
    allow(Monadic::Utils::ExtraLogger).to receive(:log)
    allow(helper).to receive(:post_json_with_retries) do |_http, _uri, body, *|
      sent << JSON.parse(JSON.generate(body))
      raise 'stop after the request is built'
    end
  end

  def thinking_config(model, effort)
    helper.send_query({ 'messages' => [{ 'role' => 'user', 'content' => 'Hi' }], 'reasoning_effort' => effort }, model: model)
    sent.last.dig('generationConfig', 'thinkingConfig')
  end

  it 'sends no thinking budget for a model whose spec has none' do
    expect(thinking_config('gemini-model-not-in-the-spec', 'low')).to be_nil
  end

  it "sends the spec's budget for a model that has one" do
    budget = Monadic::Utils::ModelSpec.get_thinking_budget('gemini-3.5-flash-lite')
    expect(thinking_config('gemini-3.5-flash-lite', 'medium')).to include('thinkingBudget' => budget['presets']['medium'])
  end
end

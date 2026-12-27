# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/monadic/adapters/vendors/openai_helper'
require_relative '../../../../lib/monadic/dsl'

# The Responses API turns a tool that does not say whether it is strict into
# a strict one, with every parameter required.
RSpec.describe 'Optional tool parameters on OpenAI' do
  let(:helper) { Class.new { include OpenAIHelper }.new }
  let(:tool) do
    definition = MonadicDSL::ToolDefinition.new('paint', 'Paint a picture')
    definition.parameter(:prompt, 'string', 'What to paint', required: true)
    definition.parameter(:size, 'string', 'Its size')
    MonadicDSL::ToolFormatters::OpenAIFormatter.new.format(definition)
  end

  it 'stay optional in a request to the Responses API' do
    model = Monadic::Utils::ModelSpec.default_chat_model('openai')
    body = { 'messages' => [{ 'role' => 'user', 'content' => 'Hello' }], 'tools' => [tool] }
    sent = helper.send(:convert_to_responses_api_body, body, {}, model, {}, 4096, model)['tools'].first

    expect(sent['strict']).to be(false)
    expect(sent.dig('parameters', 'properties').keys).to eq(%w[prompt size])
    expect(sent.dig('parameters', 'required')).to eq(%w[prompt])
  end
end

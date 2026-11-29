# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/monadic/adapters/vendors/claude_helper'

# Every request of a Claude turn offers the same tools: the first one and
# those that return tool results, web search included when it is on.
RSpec.describe 'The tools of each Claude request in a turn' do
  let(:model) { 'claude-opus-5-5' }
  let(:helper) { Class.new { include ClaudeHelper }.new }

  before do
    tool = { 'name' => 'noop', 'description' => 'No operation',
             'input_schema' => { 'type' => 'object', 'properties' => {} } }
    stub_const('APPS', { 'SpecApp' => Struct.new(:settings).new({ 'tools' => [tool] }) })
    stub_const('CONFIG', { 'ANTHROPIC_API_KEY' => 'test-key' })
    allow(Monadic::Utils::ExtraLogger).to receive(:log)
  end

  def tool_names(role:, websearch:)
    obj = { 'model' => model, 'reasoning_effort' => 'high', 'websearch' => websearch }
    body = { 'model' => model }
    helper.send(:configure_claude_tools, body, obj, 'SpecApp', { parameters: {} }, role, true, websearch)
    Array(body['tools']).map { |t| t['name'] }.sort
  end

  %w[user tool].each do |role|
    it "offers the app's tools and web search on a #{role} request when web search is on" do
      expect(tool_names(role: role, websearch: true)).to eq(%w[noop web_search])
    end

    it "offers no web search on a #{role} request when it is off" do
      expect(tool_names(role: role, websearch: false)).to eq(%w[noop])
    end
  end
end

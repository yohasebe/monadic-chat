# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/monadic/utils/websocket'

# Ollama may start or stop while the server runs: whether its apps can be
# chosen is what is so each time the apps are sent to a page.
RSpec.describe 'The Ollama apps sent to a page' do
  let(:host) { Class.new { include WebSocketHelper }.new }

  def app(provider, disabled)
    double(settings: { 'provider' => provider, 'disabled' => disabled, 'models' => ['default'] })
  end

  def sent
    host.prepare_apps_data('en', session: { parameters: {} })
        .transform_values { |settings| [settings['disabled'], JSON.parse(settings['models'])] }
  end

  before do
    stub_const('APPS', { 'One' => app('ollama', false), 'Two' => app('local', false),
                         'Other' => app('openai', false), 'NoKey' => app('claude', true) })
    allow(OllamaHelper).to receive(:list_models).and_return(['installed'])
  end

  it 'can be chosen once Ollama runs, and not while it does not; the others stay as they are' do
    allow(OllamaHelper).to receive(:find_endpoint).and_return(nil, 'http://ollama', nil)
    others = { 'Other' => ['false', ['default']], 'NoKey' => ['true', ['default']] }
    expect(sent).to eq({ 'One' => ['true', ['default']], 'Two' => ['true', ['default']] }.merge(others))
    expect(sent).to eq({ 'One' => ['false', ['installed']], 'Two' => ['false', ['installed']] }.merge(others))
    expect(sent.values_at('One', 'Two').map(&:first)).to eq(%w[true true])
    expect(OllamaHelper).to have_received(:find_endpoint).exactly(3).times
  end
end

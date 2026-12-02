# frozen_string_literal: true

# The second opinion evaluator (Monadic::SecondOpinion::Evaluator) with real
# provider APIs: each provider returns a complete evaluation with a validity
# score, within the evaluator's output limit.
#
# Run with:
#   RUN_API=true bundle exec rspec spec/integration/second_opinion_api_spec.rb
#
# Run specific provider:
#   PROVIDERS=gemini RUN_API=true bundle exec rspec spec/integration/second_opinion_api_spec.rb

require 'spec_helper'
require_relative '../../lib/monadic/second_opinion/evaluator'

RSpec.describe 'Second opinion evaluator API Integration', :api, :integration do
  let(:evaluator) { Monadic::SecondOpinion::Evaluator }

  PROVIDER_KEYS = {
    'openai' => 'OPENAI_API_KEY',
    'anthropic' => 'ANTHROPIC_API_KEY',
    'gemini' => 'GEMINI_API_KEY',
    'xai' => 'XAI_API_KEY',
    'mistral' => 'MISTRAL_API_KEY',
    'cohere' => 'COHERE_API_KEY',
    'deepseek' => 'DEEPSEEK_API_KEY'
  }.freeze

  # A query that asks for a detailed evaluation (an answer cut short by the
  # output limit has no validity score).
  DETAILED_TEST_CASE = {
    query: <<~QUERY,
      I've been considering switching to a plant-based diet for health reasons.
      What are the key nutritional considerations I should be aware of?
    QUERY
    response: <<~RESPONSE
      Switching to a plant-based diet can offer many health benefits when done properly.

      1. Protein sources: Combine legumes, nuts, seeds, and whole grains.
      2. Vitamin B12: Supplementation is often necessary.
      3. Iron: Pair plant-based iron with vitamin C for better absorption.
      4. Omega-3 fatty acids: Consider algae-based supplements, flaxseeds and walnuts.
    RESPONSE
  }.freeze

  def require_run_api!
    skip('RUN_API is not enabled') unless ENV['RUN_API'] == 'true'
  end

  def providers_from_env
    list = (ENV['PROVIDERS'] || '').split(',').map(&:strip).reject(&:empty?)
    list.empty? ? PROVIDER_KEYS.keys : list
  end

  def api_key_available?(provider)
    env_key = PROVIDER_KEYS[provider]
    key = ENV[env_key]
    key = CONFIG[env_key] if (key.nil? || key.empty?) && defined?(CONFIG)
    key && !key.to_s.empty?
  end

  describe 'Response completeness' do
    PROVIDER_KEYS.each_key do |provider|
      context "with #{provider}" do
        before(:each) do
          require_run_api!
          skip("Provider #{provider} not in PROVIDERS list") unless providers_from_env.include?(provider)
          skip("API key not available for #{provider}") unless api_key_available?(provider)
        end

        it 'returns a complete evaluation with a validity score' do
          result = evaluator.client_opinion(provider: provider, model: nil,
                                            query: DETAILED_TEST_CASE[:query], response: DETAILED_TEST_CASE[:response])

          expect(result[:comments]).to be_a(String)
          expect(result[:comments].strip).not_to be_empty
          expect(result[:validity]).not_to eq('incomplete'), "#{provider} evaluation was cut short"
          expect(result[:validity]).to match(%r{\A\d+/10\z}).or eq('unknown')
          expect(result[:comments]).to include('Evaluator model:')
        end

        it 'reports the provider it asked' do
          result = evaluator.client_opinion(provider: provider, model: nil, query: 'What is 2 + 2?', response: '2 + 2 equals 4')

          expect(result[:model]).to start_with("#{evaluator.normalized_name(provider)}:")
        end
      end
    end
  end

  describe 'Provider helpers' do
    it 'has a helper that responds to send_query for every provider' do
      PROVIDER_KEYS.each_key do |provider|
        expect(evaluator.helper_for(evaluator.normalized_name(provider))).to respond_to(:send_query), provider
      end
    end

    it 'refuses an unknown provider' do
      expect { evaluator.helper_for('unknown_provider_xyz') }.to raise_error(RuntimeError, /Unknown provider/)
    end
  end
end

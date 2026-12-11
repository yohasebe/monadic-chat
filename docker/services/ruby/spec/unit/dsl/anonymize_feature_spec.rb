# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/dsl'
require_relative '../../../lib/monadic/dsl/loader'

# The `anonymize` feature: the apps that offer hiding words in their chats.
APPS_DIR_ANONYMIZE = File.expand_path('../../../apps', __dir__)

Dir["#{APPS_DIR_ANONYMIZE}/**/*.rb"].sort.each do |f|
  begin
    require f
  rescue Exception
    # capability_consistency_spec surfaces MDSL load failures
  end
end

# Chat, and the apps that are Chat with something changed (`based_on`) and
# keep it (Translate turns it off).
ANONYMIZE_APP_DIRS = %w[chat mail_composer].freeze

RSpec.describe 'The anonymize feature of an app' do
  def state_of(name, &features)
    state = MonadicDSL::AppState.new(name)
    state.features = {}
    state.settings[:provider] = 'OpenAI'
    MonadicDSL::SimplifiedFeatureConfiguration.new(state).instance_eval(&features) if features
    state
  end

  it 'is declared by every Chat variant and the apps based on one, and by no other app' do
    offered = Dir["#{APPS_DIR_ANONYMIZE}/**/*.mdsl"].sort.filter_map do |path|
      state = MonadicDSL::Loader.load(path)
      next unless state.respond_to?(:features)

      expect([true, false]).to include(state.features[:anonymize])
      path.sub("#{APPS_DIR_ANONYMIZE}/", '') if state.features[:anonymize]
    end
    expected = Dir["#{APPS_DIR_ANONYMIZE}/{#{ANONYMIZE_APP_DIRS.join(',')}}/*.mdsl"].map { |p| p.sub("#{APPS_DIR_ANONYMIZE}/", '') }

    expect(offered).to match_array(expected)
  end

  it 'is false unless declared' do
    state = state_of('NoWords')
    MonadicDSL.finalize_anonymize!(state)
    expect(state.features[:anonymize]).to be(false)

    state = state_of('Words') { anonymize true }
    MonadicDSL.finalize_anonymize!(state)
    expect(state.features[:anonymize]).to be(true)
  end

  it 'takes only true or false' do
    state = state_of('Odd') { anonymize 'yes' }

    expect { MonadicDSL.finalize_anonymize!(state) }.to raise_error(MonadicDSL::ConfigurationError, /true or false/)
  end

  it 'is refused for an app with a work screen mode' do
    mode = Monadic::Utils::SystemPromptInjector::WORK_SCREEN_PROMPTS.keys.first
    state = state_of('Desk') do
      anonymize true
      work_screen mode
    end

    expect { MonadicDSL.finalize_anonymize!(state) }.to raise_error(MonadicDSL::ConfigurationError, /work_screen/)
  end

  it 'is refused for an app that reads aloud by itself' do
    state = state_of('Voice') do
      anonymize true
      auto_speech true
    end

    expect { MonadicDSL.finalize_anonymize!(state) }.to raise_error(MonadicDSL::ConfigurationError, /auto_speech/)
  end
end

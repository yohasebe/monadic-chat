# frozen_string_literal: true

require_relative '../dsl/provider_config'
require_relative '../utils/model_spec'
require_relative '../utils/system_defaults'

module Monadic
  module SecondOpinion
    # The providers a chat's second opinion can come from: offered
    # (ModelSpec.provider_offered?) and with a key set, never the provider of
    # the chat's own app (by any of its names), never Ollama. In ORDER; the
    # first is the one asked when the model names none. The model is the
    # provider's default model (SystemDefaults).
    module Targets
      ORDER = %w[openai anthropic gemini xai deepseek mistral cohere meta].freeze
      LABELS = {
        'openai' => 'OpenAI', 'anthropic' => 'Claude', 'gemini' => 'Gemini', 'xai' => 'Grok',
        'deepseek' => 'DeepSeek', 'mistral' => 'Mistral', 'cohere' => 'Cohere', 'meta' => 'Meta'
      }.freeze

      module_function

      # The provider's key (ProviderConfig's standard key) for any of its
      # names, or nil for a name that is not one of ORDER.
      def key_of(name)
        return nil if name.to_s.strip.empty?

        key = MonadicDSL::ProviderConfig.new(name.to_s.strip).standard_key
        ORDER.include?(key) ? key : nil
      end

      # The key of the provider of app (an APPS key), or nil.
      def own(app_name)
        app = defined?(APPS) && app_name ? APPS[app_name.to_s] : nil
        settings = app.respond_to?(:settings) ? app.settings : nil
        provider = settings.respond_to?(:[]) ? (settings[:provider] || settings['provider']) : nil
        return nil if provider.to_s.strip.empty?

        MonadicDSL::ProviderConfig.new(provider.to_s).standard_key
      end

      # The providers app's chat can ask, in ORDER; none for an app whose
      # provider is not known.
      def for_app(app_name)
        own_key = own(app_name)
        return [] unless own_key

        ORDER.select { |key| key != own_key && Monadic::Utils::ModelSpec.provider_offered?(key) && keyed?(key) }
      end

      def keyed?(key)
        name = MonadicDSL::ProviderConfig::PROVIDER_INFO.dig(key, :api_key)
        value = name && defined?(CONFIG) && CONFIG.respond_to?(:[]) ? CONFIG[name] : nil
        !value.to_s.strip.empty?
      end

      def label(key)
        LABELS.fetch(key, key.to_s)
      end

      # The provider's default model, or nil.
      def model(key)
        model = SystemDefaults.get_default_model(key).to_s.strip
        model.empty? ? nil : model
      end
    end
  end
end

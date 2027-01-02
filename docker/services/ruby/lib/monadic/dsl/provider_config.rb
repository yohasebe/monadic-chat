# frozen_string_literal: true

module MonadicDSL
  class ProviderConfig
    # Provider information mapping
    PROVIDER_INFO = {
      # Anthropic/Claude
      "anthropic" => {
        helper_module: 'ClaudeHelper',
        api_key: 'ANTHROPIC_API_KEY',
        default_model_env: 'ANTHROPIC_DEFAULT_MODEL',
        display_group: 'Anthropic',
        aliases: ['claude', 'anthropicclaude']
      },
      # Google/Gemini
      "gemini" => {
        helper_module: 'GeminiHelper',
        api_key: 'GEMINI_API_KEY',
        default_model_env: 'GEMINI_DEFAULT_MODEL',
        display_group: 'Google',
        aliases: ['google', 'googlegemini']
      },
      # Cohere
      "cohere" => {
        helper_module: 'CohereHelper',
        api_key: 'COHERE_API_KEY',
        default_model_env: 'COHERE_DEFAULT_MODEL',
        display_group: 'Cohere',
        aliases: ['command', 'commandr', 'coherecommandr']
      },
      # Mistral
      "mistral" => {
        helper_module: 'MistralHelper',
        api_key: 'MISTRAL_API_KEY',
        default_model_env: 'MISTRAL_DEFAULT_MODEL',
        display_group: 'Mistral',
        aliases: ['mistralai']
      },
      # DeepSeek
      "deepseek" => {
        helper_module: 'DeepSeekHelper',
        api_key: 'DEEPSEEK_API_KEY',
        default_model_env: 'DEEPSEEK_DEFAULT_MODEL',
        display_group: 'DeepSeek',
        aliases: ['deep seek']
      },
      # XAI/Grok
      "xai" => {
        helper_module: 'GrokHelper',
        api_key: 'XAI_API_KEY',
        default_model_env: 'GROK_DEFAULT_MODEL',
        display_group: 'xAI',
        aliases: ['grok', 'xaigrok']
      },
      # Meta
      "meta" => {
        helper_module: 'MetaHelper',
        api_key: 'META_API_KEY',
        default_model_env: 'META_DEFAULT_MODEL',
        display_group: 'Meta',
        aliases: ['muse']
      },
      # OpenAI (default)
      "openai" => {
        helper_module: 'OpenAIHelper',
        api_key: 'OPENAI_API_KEY',
        default_model_env: 'OPENAI_DEFAULT_MODEL',
        display_group: 'OpenAI',
        aliases: ['gpt']
      },
      # Ollama (local)
      "ollama" => {
        helper_module: 'OllamaHelper',
        api_key: nil,  # Ollama doesn't need an API key
        default_model_env: 'OLLAMA_DEFAULT_MODEL',
        display_group: 'Ollama',
        aliases: ['local', 'ollama-local']
      }
    }.freeze

    # Whether a provider (a key, an alias or a display group) is offered:
    # not listed in unsupportedProviders (model_spec.js).
    def self.offered?(provider_name)
      Monadic::Utils::ModelSpec.provider_offered?(new(provider_name).standard_key)
    end

    # Whether an app is loaded: its provider (or, without one, its group)
    # is offered. `settings` are the class settings the DSL declares.
    def self.offered_app?(settings)
      declared = (settings || {}).to_h.transform_keys(&:to_s)
      offered?(declared["provider"] || declared["group"])
    end

    # PROVIDER_INFO without the providers that are not offered.
    def self.offered_providers
      PROVIDER_INFO.select { |key, _| offered?(key) }
    end

    # The key of a provider by any of its names, or nil for another name.
    def self.key_for(name)
      name = plain(name)
      return name if PROVIDER_INFO.key?(name)

      PROVIDER_INFO.find { |_, config| config[:aliases].any? { |other| plain(other) == name } }&.first
    end

    def self.plain(name)
      name.to_s.downcase.gsub(/[\s\-]+/, "")
    end
    private_class_method :plain

    # Constructor
    def initialize(provider_name)
      @provider_name = provider_name.to_s.downcase.gsub(/[\s\-]+/, "")
      @config = find_provider_config
    end

    # Get helper module name
    def helper_module
      @config[:helper_module]
    end

    # Get API key environment variable name
    def api_key_name
      @config[:api_key]
    end

    # Get display group name
    def display_group
      @config[:display_group]
    end

    # Get standard provider key
    def standard_key
      @config[:standard_key] || @provider_name
    end

    # Get default model environment variable name (e.g., "ANTHROPIC_DEFAULT_MODEL")
    def default_model_env
      @config[:default_model_env]
    end

    # Get model list using the appropriate helper
    def model_list
      if Object.const_defined?(@config[:helper_module])
        helper_class = Object.const_get(@config[:helper_module])
        if helper_class.respond_to?(:list_models)
          return helper_class.list_models
        end
      end
      []
    end

    private

    # Find the provider configuration based on name or aliases
    def find_provider_config
      key = self.class.key_for(@provider_name)
      # Default to OpenAI if no match
      key ? PROVIDER_INFO[key].merge(standard_key: key) : PROVIDER_INFO["openai"]
    end
  end
end

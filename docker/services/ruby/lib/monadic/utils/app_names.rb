# frozen_string_literal: true

module Monadic
  module Utils
    # The names apps had before they were merged into another app or
    # removed, and the app each one is now. A saved chat, the state it keeps
    # and a knowledge base entry carry the name of the app they were made
    # with; what reads them asks here, so an old name finds the app that took
    # its place. Only the names listed are changed.
    module AppNames
      # Apps that were removed, each with the Chat its chats open in, without
      # the prompt they were saved with: it asks for tools Chat does not have.
      # A Second Opinion, Web Insight or Video Describer chat opens in Chat of
      # its provider (OpenAI for a provider that has no Chat), and so does a
      # typed Language Practice chat.
      REMOVED = %w[MonadicHelpOpenAI WikipediaOpenAI Wikipedia SecondOpinionPerplexity
                   VideoDescriber VideoDescriberApp VideoDescriberOpenAI].to_h { |name| [name, "ChatOpenAI"] }.merge(
        %w[OpenAI Claude Gemini Grok Mistral DeepSeek Cohere Ollama].to_h { |provider| ["SecondOpinion#{provider}", "Chat#{provider}"] },
        %w[WebInsight VisualWebExplorer].product(%w[OpenAI Claude Gemini Grok]).to_h { |app, provider| ["#{app}#{provider}", "Chat#{provider}"] },
        %w[Gemini Grok].to_h { |provider| ["VideoDescriber#{provider}", "Chat#{provider}"] },
        %w[OpenAI Claude Gemini Grok DeepSeek Cohere Ollama].to_h { |provider| ["LanguagePractice#{provider}", "Chat#{provider}"] },
        %w[OpenAI Claude].to_h { |provider| ["LanguagePracticePlus#{provider}", "Chat#{provider}"] },
        { "LanguagePracticeMistralAI" => "ChatMistral" }
      ).freeze

      RENAMED = %w[OpenAI Claude Gemini Grok Mistral DeepSeek Cohere].to_h do |provider|
        ["ChatPlus#{provider}", "Chat#{provider}"]
      end.merge(REMOVED).freeze

      FORMER = RENAMED.each_with_object({}) { |(old, now), out| (out[now] ||= []) << old }
                      .transform_values(&:freeze).freeze

      module_function

      # The app a name stands for now; any other value is returned as given.
      def current(name)
        RENAMED.fetch(name.to_s, name)
      end

      # The name of an app with the names it took the place of.
      def with_former(name)
        [name.to_s, *FORMER.fetch(name.to_s, [])]
      end

      # A chat saved with a removed app (saved_name) takes the prompt of the
      # app it now opens as, in its parameters and its system messages.
      # Returns whether it did; other chats are left as they are.
      def replace_removed_prompt!(saved_name, params, messages)
        return false unless REMOVED.key?(saved_name.to_s)

        prompt = prompt_of(current(saved_name)).to_s
        params["initial_prompt"] = prompt if params
        Array(messages).each do |message|
          next unless message["role"] == "system"

          message["text"] = prompt
          message["html"] = prompt if message.key?("html")
        end
        true
      end

      # The prompt of a loaded app, or nil.
      def prompt_of(app_name)
        return nil unless defined?(::APPS) && ::APPS.respond_to?(:[])

        settings = ::APPS[app_name].respond_to?(:settings) ? ::APPS[app_name].settings : nil
        return nil unless settings.respond_to?(:[])

        settings["initial_prompt"] || settings[:initial_prompt]
      end
    end
  end
end

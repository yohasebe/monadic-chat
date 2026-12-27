# frozen_string_literal: true

require "spec_helper"
require_relative "../../../support/turn_settings_turn"
%w[openai claude gemini grok meta cohere deepseek mistral].each do |provider|
  require_relative "../../../../lib/monadic/adapters/vendors/#{provider}_helper"
end

# The model is told of web search once, in every request of a message that
# searches, and in none of one that does not. (Ollama's requests ask the
# local server for its models first: ollama_turn_settings_spec.rb.)
RSpec.describe "What a model is told of web search" do
  include TurnSettingsTurn

  native = Monadic::WebSearchSetting::NATIVE_PROMPT
  {
    "openai" => [OpenAIHelper, StreamContract::Responses, :sse, "OPENAI_API_KEY", native],
    "anthropic" => [ClaudeHelper, StreamContract::Claude, :sse, "ANTHROPIC_API_KEY", native],
    "gemini" => [GeminiHelper, StreamContract::Gemini, :sse, "GEMINI_API_KEY", native],
    "xai" => [GrokHelper, StreamContract::Responses, :sse, "XAI_API_KEY", native],
    "meta" => [MetaHelper, StreamContract::Responses, :sse, "META_API_KEY", native],
    "cohere" => [CohereHelper, StreamContract::Cohere, :ndjson, "COHERE_API_KEY",
                 Monadic::SharedTools::TavilyDefinitions::PROMPT],
    "deepseek" => [DeepSeekHelper, StreamContract::ChatCompletions, :sse, "DEEPSEEK_API_KEY",
                   Monadic::SharedTools::DeepSeekSearch::PROMPT],
    "mistral" => [MistralHelper, StreamContract::ChatCompletions, :sse, "MISTRAL_API_KEY",
                  Monadic::SharedTools::MistralSearch::PROMPT]
  }.each do |provider, (helper, format, kind, key, prompt)|
    it "is said once by #{provider} when the message searches, and not otherwise" do
      stub_const("CONFIG", CONFIG.to_h.merge("TAVILY_API_KEY" => "k"))
      model = Monadic::Utils::ModelSpec.get_provider_models(provider, "chat").first
      text = JSON.generate(prompt.strip)[1..-2]
      told = lambda do |searches|
        turn_bodies(helper, format: format, kind: kind, key: key,
                    message: { "model" => model, "context_size" => "5", "websearch" => searches })
          .map { |body| JSON.generate(body).scan(text).size }
      end
      expect(told.call(true)).to eq([1, 1])
      expect(told.call(false)).to eq([0, 0])
    end
  end

  it "is not part of the text of an app that searches without help from it" do
    require_relative "../../../support/mdsl_source"
    root = File.expand_path("../../../..", __dir__)
    files = Dir[File.join(root, "apps/{chat,voice_chat,research_assistant,code_interpreter}/*.mdsl")]
    expect(files.size).to be >= 31
    files.each { |file| expect(MdslSource.system_prompt(file)).not_to match(/web search|up-to-date/i) }
  end
end

# frozen_string_literal: true

require "spec_helper"
require_relative "../../../support/turn_settings_turn"
%w[openai claude gemini grok mistral cohere deepseek ollama].each do |name|
  require_relative "../../../../lib/monadic/adapters/vendors/#{name}_helper"
end

# The request of a chat the assistant begins: what stands for the user's
# message names the language to begin in.
RSpec.describe "The request of a chat the assistant begins" do
  include TurnSettingsTurn

  # name => [helper, provider of the model spec, key, stream format, line format]
  OPENED = {
    "OpenAI" => [OpenAIHelper, "openai", "OPENAI_API_KEY", StreamContract::Responses, :sse],
    "Claude" => [ClaudeHelper, "anthropic", "ANTHROPIC_API_KEY", StreamContract::Claude, :sse],
    "Gemini" => [GeminiHelper, "gemini", "GEMINI_API_KEY", StreamContract::Gemini, :sse],
    "Grok" => [GrokHelper, "xai", "XAI_API_KEY", StreamContract::Responses, :sse],
    "Mistral" => [MistralHelper, "mistral", "MISTRAL_API_KEY", StreamContract::ChatCompletions, :sse],
    "Cohere" => [CohereHelper, "cohere", "COHERE_API_KEY", StreamContract::Cohere, :ndjson],
    "DeepSeek" => [DeepSeekHelper, "deepseek", "DEEPSEEK_API_KEY", StreamContract::ChatCompletions, :sse],
    "Ollama" => [OllamaHelper, "ollama", nil, StreamContract::Ollama, :ndjson]
  }.freeze

  def requests(name, answers: nil, **options)
    helper, provider, key, format, kind = OPENED.fetch(name)
    model = provider == "ollama" ? "local-model" : Monadic::Utils::ModelSpec.get_provider_models(provider, "chat").first
    if helper == OllamaHelper
      allow(OllamaHelper).to receive(:find_endpoint).and_return("http://localhost:11434/api")
      allow(OllamaHelper).to receive(:fetch_model_capabilities).and_return({ capabilities: %w[completion tools] })
    end
    bodies = turn_bodies(helper, format: format, kind: kind, key: key, models: [model], answers: answers&.call(format) || [format.text(["Hi."])],
                         message: { "model" => model, "context_size" => "9", "max_tokens" => "300",
                                    "initiate_from_assistant" => true, "ui_language" => "ja" }.merge(options))
    bodies.map { |body| JSON.generate(body) }
  end

  def request(name, **options) = requests(name, **options).first

  OPENED.each_key do |name|
    it "is in the interface's language with #{name}" do
      expect(request(name, "message" => nil).scan("write this first message in Japanese.").size).to eq(1)
    end

    it "comes once, before the tool it called, with #{name}" do
      allow(Monadic::Utils::ToolDispatchGuard).to receive(:refusal).and_return(nil)
      answers = ->(format) { [format.calls([["first_tool", { "word" => "called_here" }]]), format.text(["Hi."])] }
      after_tool = requests(name, "message" => nil, answers: answers).fetch(1)

      expect(after_tool.scan("write this first message in Japanese.").size).to eq(1)
      expect(after_tool.index("write this first message in")).to be < after_tool.index("called_here")
    end

    it "is not in the request of a message with #{name}" do
      expect(request(name, "message" => "Bonjour")).not_to include("write this first message in")
    end
  end
end

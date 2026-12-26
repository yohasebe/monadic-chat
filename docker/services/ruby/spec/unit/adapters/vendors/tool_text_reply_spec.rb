# frozen_string_literal: true

require "spec_helper"
require_relative "../../../support/turn_settings_turn"
%w[openai claude gemini grok mistral cohere deepseek ollama].each do |name|
  require_relative "../../../../lib/monadic/adapters/vendors/#{name}_helper"
end

# A reply whose text is what a tool was given (tts_target): the provider
# returns no text of its own, whatever tools ran before, so that the text the
# tool was given is shown.
RSpec.describe "The result of a reply whose text a tool takes" do
  include TurnSettingsTurn

  # name => [helper, provider of the model spec, key, stream format, line format]
  SPEAKERS = {
    "OpenAI" => [OpenAIHelper, "openai", "OPENAI_API_KEY", StreamContract::Responses, :sse],
    "Claude" => [ClaudeHelper, "anthropic", "ANTHROPIC_API_KEY", StreamContract::Claude, :sse],
    "Gemini" => [GeminiHelper, "gemini", "GEMINI_API_KEY", StreamContract::Gemini, :sse],
    "Grok" => [GrokHelper, "xai", "XAI_API_KEY", StreamContract::Responses, :sse],
    "Mistral" => [MistralHelper, "mistral", "MISTRAL_API_KEY", StreamContract::ChatCompletions, :sse],
    "Cohere" => [CohereHelper, "cohere", "COHERE_API_KEY", StreamContract::Cohere, :ndjson],
    "DeepSeek" => [DeepSeekHelper, "deepseek", "DEEPSEEK_API_KEY", StreamContract::ChatCompletions, :sse],
    "Ollama" => [OllamaHelper, "ollama", nil, StreamContract::Ollama, :ndjson]
  }.freeze

  before do
    stub_const("TurnSettingsTurn::ChangingApp", Class.new(TurnSettingsTurn::ChangingApp) do
      def settings = super.merge(tts_target: [:tool_param, "save_response", "message"])
      def save_response(message:, **) = { success: true }.to_json
    end)
  end

  def reply(name, calls)
    helper, provider, key, format, kind = SPEAKERS.fetch(name)
    model = provider == "ollama" ? "local-model" : Monadic::Utils::ModelSpec.get_provider_models(provider, "chat").first
    if helper == OllamaHelper
      allow(OllamaHelper).to receive(:find_endpoint).and_return("http://localhost:11434/api")
      allow(OllamaHelper).to receive(:fetch_model_capabilities).and_return({ capabilities: %w[completion tools] })
    end
    allow(Monadic::Utils::ToolDispatchGuard).to receive(:refusal).and_return(nil)
    turn_bodies(helper, format: format, kind: kind, key: key, models: [model], answers: calls.map { |c| format.calls([c]) },
                        message: { "model" => model, "context_size" => "9", "max_tokens" => "300" })
    @turn_results
  end

  %w[Gemini Grok].each do |name|
    it "has a text in its place with #{name} when no tool took one" do
      calls = [["first_tool", {}]]
      helper, provider, key, format, kind = SPEAKERS.fetch(name)
      model = Monadic::Utils::ModelSpec.get_provider_models(provider, "chat").first
      allow(Monadic::Utils::ToolDispatchGuard).to receive(:refusal).and_return(nil)
      turn_bodies(helper, format: format, kind: kind, key: key, models: [model],
                          answers: [format.calls(calls), format.text([""])],
                          message: { "model" => model, "context_size" => "9", "max_tokens" => "300" })

      expect(@turn_results.dig(0, "choices", 0, "message", "content").to_s).not_to be_empty
    end
  end

  SPEAKERS.each_key do |name|
    it "has no text with #{name}, also after another tool" do
      say = ["save_response", { "message" => "Bonjour" }]
      [[say], [["first_tool", {}], say]].each do |calls|
        result = reply(name, calls)
        expect(result.size).to eq(1)
        expect(result.dig(0, "choices", 0, "message", "content")).to eq("")
      end
    end
  end
end

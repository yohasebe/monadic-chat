# frozen_string_literal: true

require "spec_helper"
require_relative "../../../support/turn_settings_turn"
require_relative "../../../../lib/monadic/own_instructions"
%w[openai claude gemini grok mistral cohere deepseek ollama].each do |name|
  require_relative "../../../../lib/monadic/adapters/vendors/#{name}_helper"
end

# What the detail logs say of the requests a provider is sent for one
# message.
RSpec.describe "The log of a message's requests" do
  include TurnSettingsTurn

  # name => [helper, provider of the model spec, key, stream format, line format]
  LOGGED = {
    "OpenAI" => [OpenAIHelper, "openai", "OPENAI_API_KEY", StreamContract::Responses, :sse],
    "Claude" => [ClaudeHelper, "anthropic", "ANTHROPIC_API_KEY", StreamContract::Claude, :sse],
    "Gemini" => [GeminiHelper, "gemini", "GEMINI_API_KEY", StreamContract::Gemini, :sse],
    "Grok" => [GrokHelper, "xai", "XAI_API_KEY", StreamContract::Responses, :sse],
    "Mistral" => [MistralHelper, "mistral", "MISTRAL_API_KEY", StreamContract::ChatCompletions, :sse],
    "Cohere" => [CohereHelper, "cohere", "COHERE_API_KEY", StreamContract::Cohere, :ndjson],
    "DeepSeek" => [DeepSeekHelper, "deepseek", "DEEPSEEK_API_KEY", StreamContract::ChatCompletions, :sse],
    "Ollama" => [OllamaHelper, "ollama", nil, StreamContract::Ollama, :ndjson]
  }.freeze

  WRITTEN = { "the message" => "Zorvath", "the app's prompt" => "Quillon", "the own instructions" => "Brindlemoor",
              "an earlier message" => "Halcyrene" }.freeze

  let(:helper) { Class.new(MonadicApp) { include OpenAIHelper }.new }

  describe "the outline of a request" do
    it "has the field names, and each text as its length" do
      body = { "model" => "m-1", "stream" => true, "max_tokens" => 300, "temperature" => nil,
               "messages" => [{ "role" => "user", "content" => [{ "type" => "text", "text" => "Hello Ada" }] }],
               tools: [{ type: :function, name: "first_tool" }] }
      expect(helper.request_outline(body)).to eq(
        "model" => "m-1", "stream" => true, "max_tokens" => 300, "temperature" => nil,
        "messages" => [{ "role" => "user", "content" => [{ "type" => "text", "text" => "(9 characters)" }] }],
        tools: [{ type: "function", name: "(10 characters)" }]
      )
    end

    it "gives a text under such a key as its length when it is more than a word" do
      expect(helper.request_outline({ "part" => { "type" => "Call me Ada.", "role" => "a" * 65 } }))
        .to eq("part" => { "type" => "(12 characters)", "role" => "(65 characters)" })
    end

    it "gives the arguments and the result of a tool call as one length" do
      parts = [{ "type" => "tool_use", "name" => "cast", "input" => { "role" => "detective", "Ada" => 1 } },
               { "functionCall" => { "name" => "cast", "args" => { "role" => "detective" } } },
               { "functionResponse" => { "name" => "cast", "response" => { "type" => "villain" } } }]
      logged = JSON.generate(helper.request_outline({ "input" => [{ "role" => "user", "content" => parts }] }))
      expect(logged).to include('"role":"user"')
      %w[detective villain Ada].each { |word| expect(logged).not_to include(word) }
      expect(helper.request_outline({ "input" => { "a" => "b" } })).to eq("input" => "(9 characters)")
    end

    it "names the class of anything else" do
      expect(helper.request_outline({ "result" => Object.new })).to eq("result" => "(Object)")
    end
  end

  # The model's streams of a turn, each response in them repeating the
  # request's instructions as the Responses API does.
  def repeating(format, instructions)
    [format.calls([["first_tool", {}]]), format.text(["Done."])].map do |records|
      records.map { |r| r["response"] ? r.merge("response" => r["response"].merge("instructions" => instructions)) : r }
    end
  end

  LOGGED.each do |name, (vendor, provider, key, format, kind)|
    it "has none of the texts of a request to #{name}" do
      lines = []
      logger = Monadic::Utils::ExtraLogger
      allow(logger).to receive(:enabled?).and_return(true)
      %i[log log_raw].each do |m|
        allow(logger).to receive(m) { |message = nil, &block| lines << (block ? block.call : message).to_s }
      end
      allow(DebugHelper).to receive(:debug) { |message, **| lines << message.to_s }
      allow(Monadic::OwnInstructions).to receive(:allowed?).and_return(true)
      model = provider == "ollama" ? "local-model" : Monadic::Utils::ModelSpec.get_provider_models(provider, "chat").first
      if vendor == OllamaHelper
        allow(OllamaHelper).to receive(:find_endpoint).and_return("http://localhost:11434/api")
        allow(OllamaHelper).to receive(:fetch_model_capabilities).and_return({ capabilities: %w[completion tools] })
      end
      messages = [{ "role" => "system", "text" => "Speak as Quillon.", "active" => true },
                  { "role" => "user", "text" => "Who is Halcyrene?", "active" => true },
                  { "role" => "assistant", "text" => "A name.", "active" => true }]
      answers = format == StreamContract::Responses ? repeating(format, "Speak as Quillon. Call me Brindlemoor.") : nil
      bodies = turn_bodies(vendor, format: format, kind: kind, key: key, models: [model], messages: messages,
                                   answers: answers,
                                   message: { "model" => model, "context_size" => "9", "max_tokens" => "300",
                                              "message" => "Where is Zorvath Lane?",
                                              "initial_prompt" => "Speak as Quillon.",
                                              "own_instructions" => "Call me Brindlemoor." })
      sent = bodies.map { |body| JSON.generate(body) }.join
      logged = lines.join("\n")
      WRITTEN.each_value { |word| expect(sent).to include(word) }
      expect(logged).not_to be_empty
      WRITTEN.each { |what, word| expect(logged).not_to include(word), "the log has #{what}" }
    end
  end
end

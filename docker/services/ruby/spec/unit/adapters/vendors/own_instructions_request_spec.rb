# frozen_string_literal: true

require "spec_helper"
require_relative "../../../support/turn_settings_turn"
require_relative "../../../../lib/monadic/own_instructions"
require_relative "../../../../lib/monadic/common_ground"
%w[openai claude gemini grok meta mistral cohere deepseek ollama].each do |name|
  require_relative "../../../../lib/monadic/adapters/vendors/#{name}_helper"
end

# The user's own instructions of a chat in the requests a provider is sent
# for one message: the first, and the one after a tool was called.
RSpec.describe "The requests of a message sent with own instructions" do
  include TurnSettingsTurn

  # name => [helper, provider of the model spec, key, stream format, line format]
  INSTRUCTED = {
    "OpenAI" => [OpenAIHelper, "openai", "OPENAI_API_KEY", StreamContract::Responses, :sse],
    "Claude" => [ClaudeHelper, "anthropic", "ANTHROPIC_API_KEY", StreamContract::Claude, :sse],
    "Gemini" => [GeminiHelper, "gemini", "GEMINI_API_KEY", StreamContract::Gemini, :sse],
    "Grok" => [GrokHelper, "xai", "XAI_API_KEY", StreamContract::Responses, :sse],
    "Meta" => [MetaHelper, "meta", "META_API_KEY", StreamContract::Responses, :sse],
    "Mistral" => [MistralHelper, "mistral", "MISTRAL_API_KEY", StreamContract::ChatCompletions, :sse],
    "Cohere" => [CohereHelper, "cohere", "COHERE_API_KEY", StreamContract::Cohere, :ndjson],
    "DeepSeek" => [DeepSeekHelper, "deepseek", "DEEPSEEK_API_KEY", StreamContract::ChatCompletions, :sse],
    "Ollama" => [OllamaHelper, "ollama", nil, StreamContract::Ollama, :ndjson]
  }.freeze

  let(:own) { Monadic::OwnInstructions }
  let(:text) { "Answer in exactly two sentences." }

  before { allow(own).to receive(:allowed?).and_return(true) }

  # The requests of one message, each as the text of its body.
  def requests(name, message: {}, **options)
    helper, provider, key, format, kind = INSTRUCTED.fetch(name)
    model = provider == "ollama" ? "local-model" : Monadic::Utils::ModelSpec.get_provider_models(provider, "chat").first
    if helper == OllamaHelper
      allow(OllamaHelper).to receive(:find_endpoint).and_return("http://localhost:11434/api")
      allow(OllamaHelper).to receive(:fetch_model_capabilities).and_return({ capabilities: %w[completion tools] })
    end
    bodies = turn_bodies(helper, format: format, kind: kind, key: key, models: [model],
                         message: { "model" => model, "context_size" => "9", "max_tokens" => "300" }.merge(message),
                         **options)
    bodies.map { |body| JSON.generate(body) }
  end

  INSTRUCTED.each_key do |name|
    describe name do
      it "has them once in each request, also after a tool changed what the chat keeps" do
        sent = requests(name, message: { own::KEY => text }, change: { own::KEY => "Changed meanwhile." })
        expect(sent.size).to eq(2)
        expect(sent.map { |body| body.scan(text).size }).to eq([1, 1])
        expect(sent.map { |body| body.scan(own::HEADING).size }).to eq([1, 1])
        expect(sent.join).not_to include("Changed meanwhile.")
      end

      it "has the chat's when the message names none, and none when it names an empty text" do
        expect(requests(name, kept: { own::KEY => text }).map { |body| body.scan(text).size }).to eq([1, 1])
        cleared = requests(name, kept: { own::KEY => text }, message: { own::KEY => "" }).join
        expect(cleared).not_to include(text)
        expect(cleared).not_to include(own::HEADING)
      end

      it "has them once in a chat with a later system message" do
        history = [{ "role" => "user", "text" => "Earlier question.", "active" => true },
                   { "role" => "assistant", "text" => "Earlier answer.", "active" => true },
                   { "role" => "system", "text" => "A later note.", "active" => true }]
        sent = requests(name, message: { own::KEY => text }, history: history)
        expect(sent.map { |body| body.scan(text).size }).to eq([1, 1])
      end

      it "has a word the chat hides as its placeholder" do
        sent = requests(name, message: { own::KEY => "Call me Ada Lovelace." }, hidden: ["Ada Lovelace"]).join
        expect(sent).not_to include("Ada Lovelace")
        expect(sent.scan("Call me <<PERSON_1>>.").size).to eq(2)
      end

      it "has what the chat agreed on when the reply began once in each request, without where it is kept" do
        said = { "mid" => "u_said", "role" => "user", "text" => "From now on, write to Ada Lovelace in verse.", "app_name" => "SpecApp" }
        words = Monadic::CommonGround
        put = { "op" => "put", "cid" => "c_put", "id" => "i_kept", "slot" => "item", "ref" => words.locate(said, said["text"]).first }
        agreed = words::Prompt.shown([said, { "mid" => "a_said", "role" => "assistant", "text" => "Yes.", "ground_changes" => [put] }])
        sent = requests(name, ground: agreed, hidden: ["Ada Lovelace"])
        expect(sent.map { |body| body.scan("From now on, write to <<PERSON_1>> in verse.").size }).to eq([1, 1])
        expect(sent.map { |body| body.scan(words::Prompt::HEADING).size }).to eq([1, 1])
        expect(sent.join).not_to match(/Ada Lovelace|u_said|i_kept|c_put|ground_changes/)
        expect(requests(name).join).not_to include(words::Prompt::HEADING)
      end

      it "has none when the request is made for a message of another chat" do
        sent = requests(name, kept: { own::KEY => text }, answering: { "model" => "another" }).join
        expect(sent).not_to include(text)
        expect(sent).not_to include(own::HEADING)
      end
    end
  end

  it "Ollama: sends a later system message as it is with the results of a tool" do
    history = [{ "role" => "user", "text" => "Earlier question.", "active" => true },
               { "role" => "assistant", "text" => "Earlier answer.", "active" => true },
               { "role" => "system", "text" => "A later note.", "active" => true }]
    after_tool = JSON.parse(requests("Ollama", message: { own::KEY => text }, history: history).last)
    systems = after_tool["messages"].select { |m| m["role"] == "system" }.map { |m| m["content"] }
    expect(systems.size).to eq(2)
    expect(systems.first).to start_with("S").and include(text)
    expect(systems.last).to eq("A later note.")
  end
end

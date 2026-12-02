# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/mcp/conduit"
require_relative "../../../lib/monadic/second_opinion/evaluator"

# The MCP server's monadic_second_opinion evaluates the query and response
# its client gave, through the same Evaluator as a chat's second opinion,
# and nothing of any chat.
RSpec.describe "The MCP server's second opinion" do
  let(:evaluator) { Monadic::SecondOpinion::Evaluator }
  let(:sent) { [] }

  before do
    Monadic::MCP::CostGuard.reset!
    calls = sent
    helper = Object.new
    helper.define_singleton_method(:send_query) do |parameters, model:|
      calls << { parameters: parameters, model: model }
      "### COMMENTS\nFine.\n\n### VALIDITY\n9/10"
    end
    allow(evaluator).to receive(:helper_for).and_return(helper)
    stub_const("CONFIG", { "OPENAI_DEFAULT_MODEL" => "spec-gpt" })
  end

  after do
    Monadic::MCP::CostGuard.reset!
    Thread.current[:rack_session] = nil
  end

  it "sends only the client's query and response, whatever chat is open" do
    Thread.current[:rack_session] = { chat_id: "c_x", messages: [{ "role" => "user", "text" => "MARK_CHAT_MESSAGE" }],
                                      parameters: { "app_name" => "ChatOpenAI" } }
    expect(Monadic::Utils::Privacy::Words).not_to receive(:table)

    result = Monadic::MCP::Conduit.call("monadic_second_opinion", { "user_query" => "2+2?", "agent_response" => "4" })

    expect(result).to include(provider: "openai", model: "openai:spec-gpt", success: true, validity: "9/10")
    expect(sent.size).to eq(1)
    parameters = sent.first[:parameters]
    expect(parameters["messages"].size).to eq(1)
    text = parameters["messages"].first["content"]
    expect(text).to include("### Query\n2+2?", "[RESPONSE BEGIN]\n4\n[RESPONSE END]")
    expect(text).not_to include("MARK_CHAT_MESSAGE", "Earlier Conversation", "### Focus")
  end

  it "keeps its request as before: OpenAI with its default model when none is named, temperature 0.7, no thinking" do
    Monadic::MCP::Conduit.call("monadic_second_opinion", { "user_query" => "q", "agent_response" => "a" })
    parameters = sent.first[:parameters]
    expect(sent.first[:model]).to eq("spec-gpt")
    expect(parameters).to include("model" => "spec-gpt", "temperature" => 0.7, "reasoning_effort" => "none")
    expect(parameters[OpenAIHelper::OUTPUT_TOKEN_KEY_STR]).to eq(evaluator::MAX_TOKENS)
  end

  it "takes a provider's other names as before" do
    expect(evaluator.provider_and_model("anthropic", "m")).to eq(%w[claude m])
    expect(evaluator.provider_and_model("xai", "m")).to eq(%w[grok m])
    expect(evaluator.provider_and_model("google", "m")).to eq(%w[gemini m])
  end
end

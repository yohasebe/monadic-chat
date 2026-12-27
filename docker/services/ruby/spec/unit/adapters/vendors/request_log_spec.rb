# frozen_string_literal: true

require "spec_helper"
require_relative "../../../support/turn_settings_turn"
require_relative "../../../../lib/monadic/own_instructions"
%w[openai claude gemini grok meta mistral cohere deepseek ollama].each do |name|
  require_relative "../../../../lib/monadic/adapters/vendors/#{name}_helper"
end

# What the detail logs say of the requests a provider is sent for one
# message, and of what it answers.
RSpec.describe "The log of a message's requests" do
  include TurnSettingsTurn

  # name => [helper, provider of the model spec, key, stream format, line format]
  LOGGED = {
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

  WRITTEN = { "the message" => "Zorvath", "the app's prompt" => "Quillon", "the own instructions" => "Brindlemoor",
              "an earlier message" => "Halcyrene" }.freeze
  # Said by the model, and returned by the tool, after more text than a log
  # line begins with.
  ANSWERED = "Marigoldine"
  RETURNED = "Thistlewick"
  # Given to the tool by the model.
  ARGUED = "Hawthornby"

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

  # The model's streams of a turn: a tool call, then a long answer. Each
  # response in them repeats the request's instructions, as the Responses
  # API does.
  def streams(format, instructions)
    [format.calls([["first_tool", { "note" => ARGUED }]]), format.text(["a" * 250, " #{ANSWERED}."])].map do |records|
      records.map { |r| r["response"] ? r.merge("response" => r["response"].merge("instructions" => instructions)) : r }
    end
  end

  describe "the outline of a record of a reply" do
    it "has its texts as lengths and how the reply went as written" do
      record = { "type" => "response.failed", "delta" => "Hello Ada",
                 "response" => { "status" => "failed", "instructions" => "Be kind.",
                                 "error" => { "code" => "server_error", "message" => "Try again." },
                                 "incomplete_details" => { "reason" => "max_output_tokens" } },
                 "choices" => [{ "finish_reason" => "length", "delta" => { "role" => "assistant", "content" => "Hi" } }],
                 "candidates" => [{ "finishReason" => "MAX_TOKENS" }], "delta_end" => { "stop_reason" => "end_turn" } }
      expect(helper.record_outline(record)).to eq(
        "type" => "response.failed", "delta" => "(9 characters)",
        "response" => { "status" => "failed", "instructions" => "(8 characters)",
                        "error" => { "code" => "server_error", "message" => "Try again." },
                        "incomplete_details" => { "reason" => "max_output_tokens" } },
        "choices" => [{ "finish_reason" => "length", "delta" => { "role" => "assistant", "content" => "(2 characters)" } }],
        "candidates" => [{ "finishReason" => "MAX_TOKENS" }], "delta_end" => { "stop_reason" => "end_turn" }
      )
    end

    it "gives the arguments of a tool call as one length" do
      record = { "candidates" => [{ "content" => { "parts" => [{ "functionCall" => { "name" => "cast", "args" => { "role" => "detective" } } }] } }] }
      expect(JSON.generate(helper.record_outline(record))).not_to include("detective")
    end
  end

  describe "the start of a text" do
    it "is the text when short, and its first part with its length when long" do
      logger = Monadic::Utils::ExtraLogger
      expect(logger.head("done")).to eq("done")
      expect(logger.head("a" * 200)).to eq("a" * 200)
      expect(logger.head("#{'a' * 200}b")).to eq("#{'a' * 200}... (201 characters)")
      expect(logger.head("abcdef", 3)).to eq("abc... (6 characters)")
      expect(logger.head(nil)).to eq("")
    end

    it "has no part of a secret left at its end" do
      key = "sk-#{'k' * 40}"
      logger = Monadic::Utils::ExtraLogger
      expect(logger.head("#{'a' * 180} #{key} after")).not_to include("sk-k")
      expect(logger.error_body("#{'a' * 492} #{key} after")).not_to include("sk-k")
      expect(logger.error_body("a" * 600).length).to eq(500)
    end
  end

  # The lines of the detail log and of the output for one message, whose tool
  # call the provider writes as given.
  def logged_for(vendor, provider, key, format, kind, answers)
    lines = []
    printed = StringIO.new
    stub_const("CONFIG", CONFIG.to_h.merge("EXTRA_LOGGING" => true))
    logger = Monadic::Utils::ExtraLogger
    allow(logger).to receive(:enabled?).and_return(true)
    %i[log log_raw].each do |m|
      allow(logger).to receive(m) { |message = nil, &block| lines << (block ? block.call : message).to_s }
    end
    allow(DebugHelper).to receive(:debug) { |message, **| lines << message.to_s }
    model = Monadic::Utils::ModelSpec.get_provider_models(provider, "chat").first
    begin
      outputs = [$stdout, $stderr]
      $stdout = $stderr = printed
      turn_bodies(vendor, format: format, kind: kind, key: key, models: [model], answers: answers,
                          message: { "model" => model, "message" => "Hello" })
    ensure
      $stdout, $stderr = outputs
    end
    (lines + [printed.string]).join("\n")
  end

  describe "a tool call that cannot be read" do
    it "is written by Claude as its length when its arguments are not JSON" do
      format = StreamContract::Claude
      records = format.calls([["first_tool", { "note" => ARGUED }]]).map do |r|
        json = r.dig("delta", "partial_json")
        json&.end_with?("}") ? r.merge("delta" => r["delta"].merge("partial_json" => json.chomp("}"))) : r
      end
      logged = logged_for(ClaudeHelper, "anthropic", "ANTHROPIC_API_KEY", format, :sse, [records, format.text(["Done."])])
      expect(logged).to include("JSON Parse Error")
      expect(logged).not_to include(ARGUED)
    end

    it "is written by Gemini as the length of what it says of the call" do
      format = StreamContract::Gemini
      said = "Malformed function call: first_tool(note=\"#{ARGUED}\")"
      records = [{ "candidates" => [{ "finishReason" => "MALFORMED_FUNCTION_CALL", "finishMessage" => said }] }]
      logged = logged_for(GeminiHelper, "gemini", "GEMINI_API_KEY", format, :sse, [records, format.text(["Done."])])
      expect(logged).to include("MALFORMED_FUNCTION_CALL")
      expect(logged).not_to include(ARGUED)
    end

    it "is written by OpenAI as its length and the class of the error" do
      lines = []
      allow(Monadic::Utils::ExtraLogger).to receive(:log) { |&block| lines << block.call }
      error = JSON::ParserError.new("unexpected token at '#{ARGUED}'")
      arguments = %({"note": "#{ARGUED}")
      helper.send(:log_tool_argument_failure, "first_tool", arguments, error: error)
      expect(lines.join).to include("first_tool", "JSON::ParserError", "#{arguments.length} characters")
      expect(lines.join).not_to include(ARGUED)
    end
  end

  LOGGED.each do |name, (vendor, provider, key, format, kind)|
    it "has none of the texts of a request to #{name}, of a tool's arguments, nor the end of a long answer or tool result" do
      lines = []
      printed = StringIO.new
      stub_const("CONFIG", CONFIG.to_h.merge("EXTRA_LOGGING" => true))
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
      answers = streams(format, "Speak as Quillon. Call me Brindlemoor.")
      bodies = begin
        outputs = [$stdout, $stderr]
        $stdout = $stderr = printed
        turn_bodies(vendor, format: format, kind: kind, key: key, models: [model], messages: messages,
                            answers: answers, result: "#{'b' * 250} #{RETURNED}.",
                            message: { "model" => model, "context_size" => "9", "max_tokens" => "300",
                                       "message" => "Where is Zorvath Lane?",
                                       "initial_prompt" => "Speak as Quillon.",
                                       "own_instructions" => "Call me Brindlemoor." })
      ensure
        $stdout, $stderr = outputs
      end
      sent = bodies.map { |body| JSON.generate(body) }.join
      logged = (lines + [printed.string]).join("\n")
      WRITTEN.each_value { |word| expect(sent).to include(word) }
      expect(logged).not_to be_empty
      WRITTEN.each { |what, word| expect(logged).not_to include(word), "the log has #{what}" }
      expect(JSON.generate(answers)).to include(ANSWERED)
      expect(logged).not_to include(ANSWERED)
      expect(sent).to include(RETURNED)
      expect(logged).not_to include(RETURNED)
      expect(sent).to include(ARGUED)
      expect(logged).not_to include(ARGUED)
    end
  end
end

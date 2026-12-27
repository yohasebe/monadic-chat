# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../../lib/monadic/adapters/vendors/meta_helper"

RSpec.describe MetaHelper do
  let(:helper) do
    mod = described_class
    Class.new(MonadicApp) { include mod }.new
  end
  let(:model) { Monadic::Utils::ModelSpec.default_chat_model("meta") }
  let(:tool) { { "type" => "function", "function" => { "name" => "look_up", "description" => "d", "parameters" => parameters } } }
  let(:parameters) { { "type" => "object", "properties" => { "word" => { "type" => "string" } }, "required" => ["word"] } }
  let(:app) do
    tools = [tool]
    Class.new do
      define_method(:settings) { { "tools" => tools } }
      def look_up(word:) = "found #{word}"
    end.new
  end
  let(:bodies) { [] }
  let(:posts) { [] }
  let(:events) { [] }

  before do
    allow(helper).to receive(:sleep)
    stub_const("APPS", { "SpecApp" => app })
    stub_const("CONFIG", CONFIG.merge("META_API_KEY" => "k"))
  end

  # Each answer is the events of a stream, or a whole body ({ status:, body: }).
  def answer_with(*answers)
    chain = double("http")
    allow(HTTP).to receive(:headers) do |headers|
      posts << headers
      chain
    end
    allow(chain).to receive(:timeout).and_return(chain)
    allow(chain).to receive(:post) do |uri, json:|
      posts << uri
      bodies << JSON.parse(JSON.generate(json))
      answer = answers.length > 1 ? answers.shift : answers.first
      if answer.is_a?(Hash)
        next double("res", status: HTTP::Response::Status.new(answer[:status]), body: JSON.generate(answer[:body]))
      end

      text = answer.map { |event| "data: #{JSON.generate(event)}\n\n" }.join + "data: [DONE]\n\n"
      body = Object.new.tap { |b| b.define_singleton_method(:each) { |&blk| blk.call(text.dup) } }
      double("res", status: HTTP::Response::Status.new(200), body: body)
    end
  end

  def said(text, **response)
    [{ "type" => "response.output_text.delta", "item_id" => "m", "delta" => text },
     { "type" => "response.completed", "response" => { "status" => "completed" }.merge(response.transform_keys(&:to_s)) }]
  end

  def ask(parameters: {}, messages: [])
    session = { parameters: { "app_name" => "SpecApp", "model" => model, "message" => "Hello", "context_size" => "10" }.merge(parameters),
                messages: [{ "role" => "system", "text" => "S", "active" => true }, *messages] }
    chat = Monadic::Workspace::Ids.generate(:chat)
    session[Monadic::Workspace::Chats::SESSION_KEY] = chat
    Monadic::Workspace::RequestContext.with(Monadic::Workspace::RequestContext.new(chat_id: chat)) do
      helper.api_request("user", session) { |event| events << event }
    end
  end

  def user_parts(body = bodies.last)
    body["input"].reverse.find { |item| item["role"] == "user" }["content"]
  end

  describe "the request" do
    it "goes to the Responses endpoint with the key, is not kept there, and streams" do
      answer_with(said("Hi"))
      ask

      expect(posts.last).to eq("https://api.meta.ai/v1/responses")
      expect(posts.first).to include("Authorization" => "Bearer k")
      expect(bodies.last).to include("model" => model, "store" => false, "stream" => true)
      expect(bodies.last["input"].map { |item| item["role"] }).to eq(%w[system user])
    end

    it "asks for the chosen effort, and leaves out a level the model does not list" do
      answer_with(said("Hi"))
      ask(parameters: { "reasoning_effort" => "xhigh" })
      ask(parameters: { "reasoning_effort" => "none" })

      expect(bodies.map { |body| body["reasoning"] }).to eq([{ "effort" => "xhigh" }, nil])
      expect(bodies.last["include"]).to eq(["reasoning.encrypted_content"])
    end

    it "sends no field the API refuses, and no name of the user" do
      answer_with(said("Hi"))
      ask(parameters: { "presence_penalty" => "0.5", "frequency_penalty" => "0.5", "max_tokens" => "4" })

      expect(bodies.last.keys).to contain_exactly("model", "store", "stream", "include", "input", "tools", "max_output_tokens")
      expect(bodies.last["max_output_tokens"]).to eq(16)
    end

    it "gives the app's tools in the flat shape, with Meta's own search only when the chat searches" do
      answer_with(said("Hi"))
      flat = { "type" => "function", "name" => "look_up", "description" => "d", "parameters" => parameters }
      ask
      ask(parameters: { "websearch" => true })

      expect(bodies.map { |body| body["tools"] }).to eq([[flat], [flat, { "type" => "web_search" }]])
    end

    it "sends an attached image as an image and a PDF as a file, with their messages" do
      answer_with(said("Hi"))
      earlier = { "role" => "user", "text" => "These", "active" => true, "images" => [
        { "title" => "a.png", "type" => "image/png", "data" => "data:image/png;base64,AAAA" },
        { "title" => "b.pdf", "type" => "application/pdf", "data" => "data:application/pdf;base64,BBBB" }
      ] }
      ask(messages: [earlier, { "role" => "assistant", "text" => "Seen", "active" => true }])

      _system, first, reply, = bodies.last["input"]
      expect(first["content"]).to eq([
        { "type" => "input_text", "text" => "These" },
        { "type" => "input_image", "image_url" => "data:image/png;base64,AAAA", "detail" => "high" },
        { "type" => "input_file", "filename" => "b.pdf", "file_data" => "data:application/pdf;base64,BBBB" }
      ])
      expect(reply).to eq("role" => "assistant", "content" => [{ "type" => "output_text", "text" => "Seen" }])
    end

    it "asks for the first message in the language of the interface where the assistant begins" do
      answer_with(said("Bonjour"))
      ask(parameters: { "ui_language" => "fr", "message" => "" })
      expect(user_parts.map { |part| part["text"] }).to contain_exactly(a_string_ending_with("write this first message in French."))
    end

    it "is not made without a key" do
      stub_const("CONFIG", CONFIG.merge("META_API_KEY" => ""))
      answer_with(said("Hi"))

      expect(ask.first).to include("type" => "error", "content" => a_string_including("META_API_KEY"))
      expect(bodies).to be_empty
    end
  end

  describe "a round of tool calls" do
    let(:reasoning) { { "type" => "reasoning", "id" => "rs_1", "summary" => [], "encrypted_content" => "sealed", "status" => "completed" } }
    let(:preamble) do
      { "type" => "message", "id" => "m_1", "role" => "assistant", "phase" => "commentary", "status" => "completed",
        "content" => [{ "type" => "output_text", "text" => "Let me look.", "annotations" => [] }] }
    end

    def call(number, word)
      { "type" => "function_call", "id" => "fc_#{number}", "call_id" => "call_#{number}", "name" => "look_up",
        "arguments" => JSON.generate("word" => word), "namespace" => nil, "status" => "completed" }
    end

    def round(*items, before: "")
      text = before.empty? ? [] : [{ "type" => "response.output_text.delta", "item_id" => "m_1", "delta" => before }]
      text + items.map { |item| { "type" => "response.output_item.done", "item" => item } } +
        [{ "type" => "response.completed", "response" => { "status" => "completed" } }]
    end

    it "sends back the encrypted reasoning, what was written and the calls, in order, then their results" do
      answer_with(round(reasoning, preamble, call(1, "a"), call(2, "b"), before: "Let me look."), said("Done."))
      reply = ask

      expect(bodies.last["input"].last(6)).to eq([
        { "type" => "reasoning", "id" => "rs_1", "summary" => [], "encrypted_content" => "sealed" },
        { "type" => "message", "role" => "assistant", "phase" => "commentary",
          "content" => [{ "type" => "output_text", "text" => "Let me look." }] },
        call(1, "a").slice("type", "id", "call_id", "name", "arguments"),
        call(2, "b").slice("type", "id", "call_id", "name", "arguments"),
        { "type" => "function_call_output", "call_id" => "call_1", "output" => "found a" },
        { "type" => "function_call_output", "call_id" => "call_2", "output" => "found b" }
      ])
      expect(reply.first.dig("choices", 0, "message", "content")).to eq("Let me look.\n\nDone.")
    end

    it "keeps every earlier round of the turn before the newest" do
      answer_with(round(call(1, "a")), round(call(2, "b")), said("Done."))
      ask

      expect(bodies.last["input"].filter_map { |item| item["call_id"] }).to eq(%w[call_1 call_1 call_2 call_2])
    end

    it "gives an image a tool made once in the turn, after the tool's result" do
      image = { media_type: "image/png", base64_data: "AAAA" }
      allow(Monadic::Utils::ToolImageUtils).to receive(:encode_image_for_api).with("a.png").and_return(image)
      allow(helper).to receive(:run_tool_call)
        .and_return(ToolRun::Result.new(name: "look_up", value: { "ok" => true }, images: ["a.png"], stop: false))
      answer_with(round(call(1, "a")), round(call(2, "b")), said("Done."))
      ask

      pictures = bodies.map { |body| JSON.generate(body).scan("data:image/png;base64,AAAA").size }
      expect(pictures).to eq([0, 1, 0])
      expect(bodies[1]["input"].last["content"].last).to include("type" => "input_image")
    end

    it "offers no tool in the last request the turn may make" do
      stub_const("MetaHelper::MAX_FUNC_CALLS", 1)
      answer_with(round(call(1, "a")), said("Done."))
      ask

      expect(bodies.map { |body| body.key?("tools") }).to eq([true, false])
    end

    it "leaves out reasoning that came without its encrypted part" do
      answer_with(round(reasoning.except("encrypted_content"), call(1, "a")), said("Done."))
      ask

      expect(bodies.last["input"].map { |item| item["type"] }).not_to include("reasoning")
    end
  end

  describe "the reply" do
    it "gives the text, its end and the usage" do
      usage = { "input_tokens" => 3, "output_tokens" => 5, "total_tokens" => 8, "output_tokens_details" => { "reasoning_tokens" => 2 } }
      answer_with(said("Hi", usage: usage))
      reply = ask.first

      expect(reply.dig("choices", 0, "message")).to eq("role" => "assistant", "content" => "Hi")
      expect(reply["usage"]).to eq("input_tokens" => 3, "output_tokens" => 5, "total_tokens" => 8)
      expect(events.last).to include("type" => "message", "content" => "DONE", "finish_reason" => "stop")
    end

    it "sets a message after another apart, as shown and as kept" do
      first, *rest = said("Let me look it up.")
      answer_with([first, { "type" => "response.output_text.delta", "item_id" => "n", "delta" => "It is 3." }, *rest])

      expect(ask.first.dig("choices", 0, "message", "content")).to eq("Let me look it up.\n\nIt is 3.")
      expect(events.select { |e| e["type"] == "fragment" }.map { |e| e["content"] }.join).to eq("Let me look it up.\n\nIt is 3.")
    end

    it "is known to have read text from outside once Meta searched the web in it" do
      outside = Monadic::History::OutsideText
      allow(outside).to receive(:note)
      answer_with([{ "type" => "response.output_item.added", "item" => { "type" => "message" } }, *said("Hi")],
                  [{ "type" => "response.output_item.added", "item" => { "type" => "web_search_call" } }, *said("Rain")])
      ask
      expect(outside).not_to have_received(:note)
      ask
      expect(outside).to have_received(:note).once
    end

    it "says when the output limit cut it" do
      answer_with([{ "type" => "response.output_text.delta", "item_id" => "m", "delta" => "Hal" },
                   { "type" => "response.incomplete",
                     "response" => { "status" => "incomplete", "incomplete_details" => { "reason" => "max_output_tokens" } } }])

      expect(ask.first.dig("choices", 0, "finish_reason")).to eq("length")
    end

    it "shows a refusal as its text" do
      answer_with([{ "type" => "response.refusal.delta", "item_id" => "m", "delta" => "I can't help with that." },
                   { "type" => "response.completed", "response" => { "status" => "completed" } }])

      expect(ask.first.dig("choices", 0, "message", "content")).to eq("I can't help with that.")
    end

    it "is the error of a failed response, or of a refused request" do
      answer_with([{ "type" => "response.failed", "response" => { "error" => { "code" => "x", "message" => "overloaded" } } }])
      expect(ask).to match([{ "type" => "error", "content" => a_string_including("overloaded") }])

      answer_with({ status: 400, body: { "error" => { "message" => "bad input", "type" => "invalid_request_error" } } })
      expect(ask).to match([{ "type" => "error", "content" => a_string_including("bad input", "400") }])
    end
  end

  describe "the models" do
    let(:contributor) { "#{model}-contributor" }

    before do
      @listed = $MODELS[:meta]
      $MODELS[:meta] = nil
    end

    after { $MODELS[:meta] = @listed }

    it "are those of the catalog the key can use, and no contributor model" do
      body = { "data" => [model, contributor, "not-in-the-catalog"].map { |id| { "id" => id } } }
      http = double("http", get: double("res", status: HTTP::Response::Status.new(200), body: JSON.generate(body)))
      allow(Monadic::Utils::HttpClient).to receive(:rest).and_return(double("rest", headers: http))

      expect(helper.list_models).to eq([model])
    end

    it "get no request when they are not offered" do
      answer_with(said("Hi"))
      allow(Monadic::Utils::ModelSpec).to receive(:registered?).and_call_original
      allow(Monadic::Utils::ModelSpec).to receive(:registered?).with(contributor).and_return(true)

      [contributor, "not-in-the-catalog", Monadic::Utils::ModelSpec.default_chat_model("openai")].each do |name|
        expect(ask(parameters: { "model" => name }).first).to include("type" => "error", "content" => a_string_including(name))
        expect(helper.send_query({ "message" => "Hi" }, model: name)).to include(name)
      end
      expect(bodies).to be_empty
    end

    it "are sent to under the names the page offers" do
      offered = Monadic::Utils::ModelSpec.get_provider_models("meta", "chat")
      expect(offered).to all(satisfy { |name| described_class.offered_model?(name) })
      expect(described_class.offered_model?("muse-realtime-voice-1.0")).to be(false)
    end
  end

  it "is not asked for a second opinion" do
    require_relative "../../../../lib/monadic/second_opinion/targets"
    expect(Monadic::SecondOpinion::Targets::ORDER).not_to include("meta")
  end

  describe "an API key in a message" do
    it "is not shown, and a name that begins like one stays" do
      key = "LLM_#{'1' * 12}_#{'aB3-' * 4}"
      [Monadic::Utils::ErrorFormatter.api_error(provider: "Meta", message: "Bad key #{key} in LLM_BASE_URL_FOR_TESTS"),
       Monadic::Utils::SecretRedactor.redact("Bad key #{key} in LLM_BASE_URL_FOR_TESTS")].each do |text|
        expect(text).not_to include(key)
        expect(text).to include("LLM_BASE_URL_FOR_TESTS")
      end
    end
  end

  describe "#send_query" do
    let(:whole) { { status: 200, body: { "status" => "completed", "output" => output } } }
    let(:output) { [{ "type" => "message", "content" => [{ "type" => "output_text", "text" => "Yes" }] }] }

    it "answers with the text of one request, not streamed and not kept" do
      answer_with(whole)

      expect(helper.send_query({ "messages" => [{ "role" => "user", "content" => "Is it so?" }], "max_tokens" => 100 })).to eq("Yes")
      expect(bodies.last).to include("model" => model, "stream" => false, "store" => false, "max_output_tokens" => 100)
      expect(user_parts).to eq([{ "type" => "input_text", "text" => "Is it so?" }])
    end

    it "asks for the lowest level in place of none, and the catalog's default when none is named" do
      answer_with(whole)
      levels = Monadic::Utils::ModelSpec.get_reasoning_effort_options(model)
      helper.send_query({ "message" => "Hi", "reasoning_effort" => "none" })
      helper.send_query({ "message" => "Hi" })

      expect(bodies.map { |body| body.dig("reasoning", "effort") }).to eq([levels[:options].first, levels[:default]])
    end

    it "searches the web only while the user's setting is on" do
      answer_with(whole)
      [true, false].each do |on|
        allow(Monadic::WebSearchSetting).to receive(:on?).and_return(on)
        helper.send_query({ "message" => "Hi", "websearch" => true })
      end

      expect(bodies.map { |body| body["tools"] }).to eq([[{ "type" => "web_search" }], nil])
    end

    it "gives the calls a model makes" do
      output.replace([{ "type" => "function_call", "call_id" => "c", "name" => "look_up", "arguments" => '{"word":"a"}' }])
      answer_with(whole)

      expect(helper.send_query({ "message" => "Hi", "tools" => [tool] }))
        .to eq({ text: "", tool_calls: [{ "name" => "look_up", "args" => { "word" => "a" } }] })
    end
  end
end

# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../../lib/monadic/adapters/vendors/mistral_helper"
require_relative "../../../../lib/monadic/adapters/vendors/deepseek_helper"
require_relative "../../../../lib/monadic/adapters/vendors/ollama_helper"
require_relative "../../../../lib/monadic/adapters/vendors/cohere_helper"
require_relative "../../../../lib/monadic/adapters/vendors/grok_helper"
require_relative "../../../../lib/monadic/adapters/vendors/meta_helper"
require_relative "../../../../lib/monadic/utils/privacy/words"
require_relative "../../../../lib/monadic/utils/websocket"
require_relative "../../../../lib/monadic/utils/tts_text_extractor"

# A chat with a word table on the vendors whose requests take the shape of
# a chat request (messages with roles, tool calls and tool results): what
# is sent, what a tool is given, and what the reply is put back with.
RSpec.describe "A chat with a word table on a chat-shaped vendor" do
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:helper) { Class.new { include BaseVendorHelper }.new }
  let(:session) { {}.tap { |s| Monadic::Workspace::Chats.start_new!(s) } }
  let(:table) { words.start!(session) }

  before { table.confirm!("Ada Lovelace", "PERSON") }
  after { words::LOCK.synchronize { words::TABLES.clear } }

  describe "the request body" do
    it "sends a model's reasoning as it wrote it, in a thinking part or beside its text" do
      snapshot = table.snapshot
      budget = Monadic::Utils::Privacy::WordTable::Budget.new
      thinking = { "role" => "assistant", "content" => [
        { "type" => "thinking", "thinking" => [{ "type" => "text", "text" => "<<PERSON_1>> or Ada Lovelace" }] },
        { "type" => "text", "text" => "Ada Lovelace wrote <<PERSON_1>>" }
      ] }
      expect(helper.hide_words_in_item(thinking, snapshot, budget)["content"]).to eq([
        { "type" => "thinking", "thinking" => [{ "type" => "text", "text" => "<<PERSON_1>> or <<PERSON_1>>" }] },
        { "type" => "text", "text" => "<<PERSON_1>> wrote ‹‹PERSON_1››" }
      ])
      reasoning = { "role" => "assistant", "content" => nil, "reasoning_content" => "Ask <<PERSON_1>>, Ada Lovelace",
                    "tool_calls" => [{ "id" => "c1", "type" => "function",
                                       "function" => { "name" => "f", "arguments" => { "who" => "Ada Lovelace" } } }] }
      hidden = helper.hide_words_in_item(reasoning, snapshot, budget)
      expect(hidden["reasoning_content"]).to eq("Ask <<PERSON_1>>, <<PERSON_1>>")
      expect(hidden["content"]).to be_nil
      expect(hidden.dig("tool_calls", 0, "function", "arguments")).to eq("who" => "<<PERSON_1>>")
    end

    it "sends Ollama's thinking and a reasoning item's summary as the model wrote them" do
      snapshot = table.snapshot
      budget = Monadic::Utils::Privacy::WordTable::Budget.new
      thought = { "role" => "assistant", "content" => "", "thinking" => "Ask Ada Lovelace",
                  "tool_calls" => [{ "function" => { "name" => "f", "arguments" => {} } }] }
      expect(helper.hide_words_in_item(thought, snapshot, budget)["thinking"]).to eq("Ask <<PERSON_1>>")
      item = { "type" => "reasoning", "summary" => [{ "type" => "summary_text", "text" => "About Ada Lovelace" }],
               "encrypted_content" => "opaque" }
      hidden = helper.hide_words_in_item(item, snapshot, budget)
      expect(hidden["summary"]).to eq([{ "type" => "summary_text", "text" => "About <<PERSON_1>>" }])
      expect(hidden["encrypted_content"]).to eq("opaque")
    end
  end

  shared_examples "a round of tool calls" do |tools_in_parameters: false|
    let(:tools_in_parameters) { tools_in_parameters }
    let(:sent) { [] }
    let(:tool_app) do
      Class.new(MonadicApp) do
        attr_reader :given

        def settings
          { "tools" => %w[library_search send_note].map do |name|
            { "type" => "function",
              "function" => { "name" => name, "parameters" => { "type" => "object", "properties" => {} } } }
          end }
        end

        def library_search(query:)
          (@given ||= []) << query
          "Notes by Ada Lovelace"
        end

        def send_note(to:, content:)
          (@given ||= []) << [to, content]
          "sent"
        end
      end.new
    end

    before do
      stub_const("APPS", { "SpecApp" => tool_app })
      stub_const("CONFIG", config)
      allow(chat).to receive(:sleep)
      session[:parameters] = { "app_name" => "SpecApp", "model" => model, "context_size" => "5", "max_tokens" => "100",
                               "message" => "Read the notes of Ada Lovelace", "temperature" => "0.5" }
      session[:messages] = [{ "role" => "system", "text" => "S", "active" => true }]
      # Ollama takes the tools from the chat's parameters.
      session[:parameters]["tools"] = tool_app.settings["tools"] if tools_in_parameters
    end

    # The lines of a stream, or the whole body of a reply that is not streamed.
    def chunks(lines)
      return lines if lines.is_a?(String)

      Object.new.tap { |b| b.define_singleton_method(:each) { |&blk| lines.each { |line| blk.call(line.dup) } } }
    end

    def run_round(name, arguments, replies = [calling(name, arguments), answering("<<PERSON_1>> kept notes.")])
      chain = double("http")
      %i[timeout headers via].each { |m| allow(chain).to receive(m).and_return(chain) }
      allow(chain).to receive(:post) do |_uri, json:|
        sent << JSON.parse(JSON.generate(json))
        double("res", status: HTTP::Response::Status.new(200), body: chunks(replies.shift), code: 200, headers: {})
      end
      allow(HTTP).to receive(:headers).and_return(chain)
      allow(HTTP).to receive(:timeout).and_return(chain)
      chat.api_request("user", session) { |_| }
    end

    # Arguments whose JSON ends in the middle.
    let(:cut) { Object.new.tap { |o| o.define_singleton_method(:to_json) { |*| '{"to":"a","content":"b = nu' } } }

    it "gives the Library search the words of its query, and hides what it gives back" do
      result = run_round("library_search", { "query" => "<<PERSON_1>> notes" })
      expect(tool_app.given).to eq(["Ada Lovelace notes"])
      expect(sent.size).to eq(2)
      expect(JSON.generate(sent)).not_to include("Ada Lovelace")
      expect(JSON.generate(sent.last)).to include("Notes by <<PERSON_1>>")
      reply = Array(result).last
      expect(words.restore_reply(reply, reply_text(reply))).to eq("Ada Lovelace kept notes.")
    end

    it "gives any other tool the placeholders as the model wrote them" do
      run_round("send_note", { "to" => "<<PERSON_1>>", "content" => "About <<PERSON_1>>" })
      expect(tool_app.given).to eq([["<<PERSON_1>>", "About <<PERSON_1>>"]])
    end

    # Arguments that come as an object (tools_in_parameters) are whole.
    unless tools_in_parameters
      it "does not run a tool whose arguments were cut off, and sends the call back with none" do
        run_round("send_note", cut)
        expect(tool_app.given).to be_nil
        expect(sent.size).to eq(2)
        back = JSON.generate(sent.last)
        expect(back).to include("not complete JSON", '"arguments":"{}"')
        expect(back).not_to include("b = nu")
      end
    end
  end

  def sse(event)
    "data: #{JSON.generate(event)}\n\n"
  end

  def reply_text(reply)
    reply.dig("choices", 0, "message", "content") || reply.dig("message", "content")
  end

  describe "on Mistral" do
    let(:chat) { Class.new(MonadicApp) { include MistralHelper }.new }
    let(:model) { Monadic::Utils::ModelSpec.get_provider_models("mistral", "chat")&.first }
    let(:config) { { "MISTRAL_API_KEY" => "k" } }

    def calling(name, arguments)
      call = { "index" => 0, "id" => "call_1", "type" => "function",
               "function" => { "name" => name, "arguments" => JSON.generate(arguments) } }
      [sse("choices" => [{ "index" => 0, "delta" => { "role" => "assistant", "tool_calls" => [call] } }]),
       sse("choices" => [{ "index" => 0, "delta" => {}, "finish_reason" => "tool_calls" }]),
       "data: [DONE]\n\n"]
    end

    def answering(text)
      [sse("choices" => [{ "index" => 0, "delta" => { "role" => "assistant", "content" => text } }]),
       sse("choices" => [{ "index" => 0, "delta" => {}, "finish_reason" => "stop" }]),
       "data: [DONE]\n\n"]
    end

    it_behaves_like "a round of tool calls"
  end

  describe "on DeepSeek" do
    let(:chat) { Class.new(MonadicApp) { include DeepSeekHelper }.new }
    let(:model) { Monadic::Utils::ModelSpec.get_provider_models("deepseek", "chat")&.first }
    let(:config) { { "DEEPSEEK_API_KEY" => "k" } }

    def calling(name, arguments)
      call = { "index" => 0, "id" => "call_1", "type" => "function",
               "function" => { "name" => name, "arguments" => JSON.generate(arguments) } }
      [sse("choices" => [{ "index" => 0, "delta" => { "role" => "assistant", "content" => nil, "tool_calls" => [call] } }]),
       sse("choices" => [{ "index" => 0, "delta" => {}, "finish_reason" => "tool_calls" }]),
       "data: [DONE]\n\n"]
    end

    def answering(text)
      [sse("choices" => [{ "index" => 0, "delta" => { "role" => "assistant", "content" => text } }]),
       sse("choices" => [{ "index" => 0, "delta" => {}, "finish_reason" => "stop" }]),
       "data: [DONE]\n\n"]
    end

    it_behaves_like "a round of tool calls"

    describe "text it wrote before calling a tool" do
      let(:sent) { [] }
      let(:tool_app) do
        Class.new(MonadicApp) do
          attr_reader :given

          def settings
            { "tools" => [{ "type" => "function", "function" => { "name" => "library_search",
                                                                  "parameters" => { "type" => "object", "properties" => {} } } }] }
          end

          def library_search(query:)
            (@given ||= []) << query
            "Notes"
          end
        end.new
      end

      before do
        stub_const("APPS", { "SpecApp" => tool_app })
        stub_const("CONFIG", config)
        allow(chat).to receive(:sleep)
        session[:parameters] = { "app_name" => "SpecApp", "model" => model, "context_size" => "5", "max_tokens" => "100",
                                 "message" => "Read the notes of Ada Lovelace", "temperature" => "0.5" }
        session[:messages] = [{ "role" => "system", "text" => "S", "active" => true }]
      end

      def round(first)
        replies = [first, answering("Done.")]
        chain = double("http")
        %i[timeout headers via].each { |m| allow(chain).to receive(m).and_return(chain) }
        allow(chain).to receive(:post) do |_uri, json:|
          sent << JSON.parse(JSON.generate(json))
          lines = replies.shift
          body = Object.new.tap { |b| b.define_singleton_method(:each) { |&blk| lines.each { |l| blk.call(l.dup) } } }
          double("res", status: HTTP::Response::Status.new(200), body: body, code: 200, headers: {})
        end
        allow(HTTP).to receive(:headers).and_return(chain)
        allow(HTTP).to receive(:timeout).and_return(chain)
        shown = []
        chat.api_request("user", session) { |r| shown << r }
        shown
      end

      def expect_kept_as_a_reply(shown)
        expect(tool_app.given).to eq(["Ada Lovelace notes"])
        kept = session[:messages].find { |m| m["role"] == "assistant" && m["text"].include?("Checking") }
        expect(kept["text"]).to eq("Checking Ada Lovelace now.")
        expect(shown.find { |r| r["type"] == "html" }.dig("content", "text")).to eq("Checking Ada Lovelace now.")
        expect(sent.size).to eq(2)
        expect(JSON.generate(sent.last)).to include("Checking <<PERSON_1>> now.")
        expect(JSON.generate(sent)).not_to include("Ada Lovelace")
        expect(JSON.generate(sent)).not_to include("‹‹")
      end

      it "is kept with the words put back, and sent again with the placeholders, before a tool call" do
        call = { "index" => 0, "id" => "call_1", "type" => "function",
                 "function" => { "name" => "library_search",
                                 "arguments" => JSON.generate("query" => "<<PERSON_1>> notes") } }
        expect_kept_as_a_reply(round(
          [sse("choices" => [{ "index" => 0, "delta" => { "role" => "assistant", "content" => "Checking <<PERSON_1>> now." } }]),
           sse("choices" => [{ "index" => 0, "delta" => { "tool_calls" => [call] } }]),
           sse("choices" => [{ "index" => 0, "delta" => {}, "finish_reason" => "tool_calls" }]),
           "data: [DONE]\n\n"]
        ))
      end

      it "is kept with the words put back, and sent again with the placeholders, before a call written as text" do
        text = 'Checking <<PERSON_1>> now.<|DSML|function_calls><|DSML|invoke name="library_search">' \
               '<|DSML|param name="query"><<PERSON_1>> notes</|DSML|param></|DSML|invoke></|DSML|function_calls>'
        expect_kept_as_a_reply(round(
          [sse("choices" => [{ "index" => 0, "delta" => { "role" => "assistant", "content" => text } }]),
           sse("choices" => [{ "index" => 0, "delta" => {}, "finish_reason" => "stop" }]),
           "data: [DONE]\n\n"]
        ))
      end
    end
  end

  describe "on Cohere" do
    let(:chat) { Class.new(MonadicApp) { include CohereHelper }.new }
    let(:model) { Monadic::Utils::ModelSpec.get_provider_models("cohere", "chat")&.first }
    let(:config) { { "COHERE_API_KEY" => "k" } }

    def event(object)
      "#{JSON.generate(object)}\n"
    end

    def calling(name, arguments)
      call = { "id" => "call_1", "type" => "function", "function" => { "name" => name, "arguments" => "" } }
      [event("type" => "message-start", "id" => "m1"),
       event("type" => "tool-call-start", "index" => 0, "delta" => { "message" => { "tool_calls" => call } }),
       event("type" => "tool-call-delta", "index" => 0,
             "delta" => { "message" => { "tool_calls" => { "function" => { "arguments" => JSON.generate(arguments) } } } }),
       event("type" => "tool-call-end", "index" => 0),
       event("type" => "message-end", "delta" => { "finish_reason" => "TOOL_CALL" })]
    end

    def answering(text)
      [event("type" => "message-start", "id" => "m2"),
       event("type" => "content-delta", "index" => 0, "delta" => { "message" => { "content" => { "text" => text } } }),
       event("type" => "message-end", "delta" => { "finish_reason" => "COMPLETE" })]
    end

    it_behaves_like "a round of tool calls"
  end

  describe "on Grok" do
    let(:chat) { Class.new(MonadicApp) { include GrokHelper }.new }
    let(:model) { Monadic::Utils::ModelSpec.get_provider_models("xai", "chat")&.first }
    let(:config) { { "XAI_API_KEY" => "k" } }

    def sse_event(object)
      "event: #{object['type']}\ndata: #{JSON.generate(object)}\n\n"
    end

    def calling(name, arguments)
      item = { "type" => "function_call", "id" => "fc_1", "call_id" => "call_1", "name" => name,
               "arguments" => JSON.generate(arguments) }
      [sse_event("type" => "response.created", "response" => { "id" => "r1", "model" => model }),
       sse_event("type" => "response.output_item.added", "item" => item.merge("arguments" => "")),
       sse_event("type" => "response.output_item.done", "item" => item),
       sse_event("type" => "response.completed", "response" => { "id" => "r1", "model" => model, "status" => "completed" })]
    end

    # The request after a round of tool calls is not streamed.
    def answering(text)
      JSON.generate("id" => "r2", "model" => model, "status" => "completed",
                    "output" => [{ "type" => "message", "role" => "assistant",
                                   "content" => [{ "type" => "output_text", "text" => text }] }])
    end

    it_behaves_like "a round of tool calls" do
      it "does the same with a call in a reply that is not streamed" do
        second = JSON.generate("id" => "r2", "model" => model, "status" => "completed",
                               "output" => [{ "type" => "function_call", "id" => "fc_2", "call_id" => "call_2",
                                              "name" => "send_note", "arguments" => cut.to_json }])
        whole = { "to" => "a", "content" => "b" }
        run_round("send_note", whole, [calling("send_note", whole), second, answering("Done.")])
        expect(tool_app.given).to eq([%w[a b]])
        expect(sent.size).to eq(3)
        back = JSON.generate(sent.last)
        expect(back).to include("not complete JSON", '"arguments":"{}"')
        expect(back).not_to include("b = nu")
      end
    end

    it "runs no code in the chat, and sends no hidden word" do
      code_app = Class.new(MonadicApp) do
        def settings
          { "tools" => [{ "type" => "function", "function" => { "name" => "run_code",
                                                                "parameters" => { "type" => "object", "properties" => {} } } }] }
        end

        attr_reader :ran

        def run_code(code: "", command: "", extension: "")
          @ran = code
          "ran"
        end
      end.new
      stub_const("APPS", { "SpecApp" => code_app })
      stub_const("CONFIG", config)
      allow(chat).to receive(:sleep)
      session[:parameters] = { "app_name" => "SpecApp", "model" => model, "context_size" => "5", "max_tokens" => "100",
                               "message" => "Run it for Ada Lovelace", "temperature" => "0.5" }
      session[:messages] = [{ "role" => "system", "text" => "S", "active" => true }]
      # The model says nothing after the tool ran.
      replies = [calling("run_code", { "code" => "<<PERSON_1>>" }), answering("")]
      sent = []
      chain = double("http")
      %i[timeout headers via].each { |m| allow(chain).to receive(m).and_return(chain) }
      allow(chain).to receive(:post) do |_uri, json:|
        sent << JSON.generate(json)
        lines = replies.shift
        body = if lines.is_a?(String)
                 lines
               else
                 Object.new.tap { |b| b.define_singleton_method(:each) { |&blk| lines.each { |l| blk.call(l.dup) } } }
               end
        double("res", status: HTTP::Response::Status.new(200), body: body, code: 200, headers: {})
      end
      allow(HTTP).to receive(:headers).and_return(chain)
      allow(HTTP).to receive(:timeout).and_return(chain)
      reply = Array(chat.api_request("user", session) { |_| }).last
      text = reply.dig("choices", 0, "message", "content")
      expect(code_app.ran).to be_nil
      expect(text).to include("Unknown tool: run_code")
      expect(sent.join).not_to include("Ada Lovelace")
    end
  end

  describe "on Meta" do
    let(:chat) { Class.new(MonadicApp) { include MetaHelper }.new }
    let(:model) { Monadic::Utils::ModelSpec.get_provider_models("meta", "chat")&.first }
    let(:config) { { "META_API_KEY" => "k" } }

    def sse_event(object)
      "data: #{JSON.generate(object)}\n\n"
    end

    def calling(name, arguments)
      item = { "type" => "function_call", "id" => "fc_1", "call_id" => "call_1", "name" => name,
               "arguments" => JSON.generate(arguments) }
      [sse_event("type" => "response.output_item.added", "item" => item.merge("arguments" => "")),
       sse_event("type" => "response.output_item.done", "item" => item),
       sse_event("type" => "response.completed", "response" => { "id" => "r1", "status" => "completed" })]
    end

    def answering(text)
      [sse_event("type" => "response.output_text.delta", "item_id" => "m1", "delta" => text),
       sse_event("type" => "response.completed", "response" => { "id" => "r2", "status" => "completed" })]
    end

    it_behaves_like "a round of tool calls"

    it "hides the word in the earlier messages, the new one and what the model is told with the message" do
      stub_const("APPS", { "SpecApp" => Struct.new(:settings).new({ "tools" => [] }) })
      stub_const("CONFIG", config)
      session[:parameters] = { "app_name" => "SpecApp", "model" => model, "context_size" => "5",
                               "message" => "Who is Ada Lovelace?", "prompt_suffix" => "Speak of Ada Lovelace." }
      session[:messages] = [{ "role" => "system", "text" => "S", "active" => true },
                            { "role" => "user", "text" => "Hello from Ada Lovelace", "active" => true },
                            { "role" => "assistant", "text" => "Hello, Ada Lovelace", "active" => true }]
      sent = nil
      allow(chat).to receive(:post_json_with_retries) { |_http, _uri, body, **| sent = JSON.generate(body); nil }
      chat.api_request("user", session) { |_| }

      expect(sent).not_to include("Ada Lovelace")
      expect(sent.scan("<<PERSON_1>>").size).to eq(4)
    end
  end

  describe "on Grok, compacting a long chat" do
    let(:chat) { Class.new(MonadicApp) { include GrokHelper }.new }
    let(:model) { Monadic::Utils::ModelSpec.get_provider_models("xai", "chat")&.first }
    let(:blob) { { "type" => "compaction", "id" => "cmp_1", "encrypted_content" => "E" } }
    let(:sent) { [] }

    before do
      compacting = Class.new(MonadicApp) do
        def settings
          { "compaction" => { "compact_threshold" => 1 } }
        end
      end.new
      stub_const("APPS", { "SpecApp" => compacting })
      stub_const("CONFIG", { "XAI_API_KEY" => "k" })
      allow(chat).to receive(:sleep)
      session[:parameters] = { "app_name" => "SpecApp", "model" => model, "context_size" => "5", "max_tokens" => "100",
                               "message" => "And now?", "temperature" => "0.5" }
      session[:messages] = [{ "role" => "system", "text" => "S", "active" => true },
                            { "role" => "user", "text" => "Ask Ada Lovelace", "active" => true },
                            { "role" => "assistant", "text" => "Ada Lovelace answered", "active" => true }]
      replies = [JSON.generate("output" => [blob]),
                 JSON.generate("id" => "r1", "model" => model, "status" => "completed",
                               "output" => [{ "type" => "message", "role" => "assistant",
                                              "content" => [{ "type" => "output_text", "text" => "Fine." }] }])]
      chain = double("http")
      %i[timeout headers via].each { |m| allow(chain).to receive(m).and_return(chain) }
      allow(chain).to receive(:post) do |uri, json:|
        sent << [uri.to_s, JSON.generate(json)]
        double("res", status: HTTP::Response::Status.new(200), body: replies.shift, code: 200, headers: {})
      end
      allow(HTTP).to receive(:headers).and_return(chain)
      allow(HTTP).to receive(:timeout).and_return(chain)
    end

    it "sends the history to compact, and the blob made of it, with the chat's words hidden" do
      chat.api_request("user", session, disable_streaming: true) { |_| }
      expect(sent.map(&:first)).to eq(["#{GrokHelper::API_ENDPOINT}/responses/compact", "#{GrokHelper::API_ENDPOINT}/responses"])
      expect(sent.first.last).to include("Ask <<PERSON_1>>")
      expect(sent.last.last).to include("cmp_1")
      expect(sent.map(&:last).join).not_to include("Ada Lovelace")
    end

    it "does not send the history to compact again once the words change, and sends it hidden with them" do
      posts = 0
      answer = JSON.generate("id" => "r1", "model" => model, "status" => "completed",
                             "output" => [{ "type" => "message", "role" => "assistant",
                                            "content" => [{ "type" => "output_text", "text" => "Fine." }] }])
      allow(HTTP.headers).to receive(:post) do |uri, json:|
        sent << [uri.to_s, JSON.generate(json)]
        posts += 1
        table.confirm!("answered", "OTHER") if posts == 1
        double("res", status: HTTP::Response::Status.new(posts == 1 ? 503 : 200), body: answer, code: 200, headers: {})
      end
      chat.api_request("user", session, disable_streaming: true) { |_| }
      expect(sent.map(&:first)).to eq(["#{GrokHelper::API_ENDPOINT}/responses/compact", "#{GrokHelper::API_ENDPOINT}/responses"])
      expect(sent.first.last).to include("answered")
      expect(sent.last.last).to include("<<PERSON_1>>")
      expect(sent.last.last).not_to include("answered")
    end

    it "does not send the blob once the words change after it was made" do
      allow(chat).to receive(:apply_grok_compaction).and_wrap_original do |original, *args, **options|
        original.call(*args, **options).tap { table.confirm!("Grace Hopper", "PERSON") }
      end
      chat.api_request("user", session, disable_streaming: true) { |_| }
      expect(sent.map(&:first)).to eq(["#{GrokHelper::API_ENDPOINT}/responses/compact"])
      expect(session).not_to have_key(:grok_compaction)
    end
  end

  describe "on Ollama" do
    let(:chat) { Class.new(MonadicApp) { include OllamaHelper }.new }
    let(:model) { "spec-model" }
    let(:config) { {} }

    before do
      allow(OllamaHelper).to receive(:find_endpoint).and_return("http://ollama.invalid/api")
      allow(chat).to receive(:list_models).and_return([])
      allow(OllamaHelper).to receive(:fetch_model_capabilities)
        .and_return({ capabilities: %w[completion tools], context_length: nil, fetched_at: Time.now })
    end

    def calling(name, arguments)
      call = { "function" => { "name" => name, "arguments" => arguments } }
      ["#{JSON.generate('model' => model, 'message' => { 'role' => 'assistant', 'content' => '', 'tool_calls' => [call] }, 'done' => false)}\n",
       "#{JSON.generate('model' => model, 'message' => { 'role' => 'assistant', 'content' => '' }, 'done' => true)}\n"]
    end

    def answering(text)
      ["#{JSON.generate('model' => model, 'message' => { 'role' => 'assistant', 'content' => text }, 'done' => false)}\n",
       "#{JSON.generate('model' => model, 'message' => { 'role' => 'assistant', 'content' => '' }, 'done' => true)}\n"]
    end

    it_behaves_like "a round of tool calls", tools_in_parameters: true
  end
end

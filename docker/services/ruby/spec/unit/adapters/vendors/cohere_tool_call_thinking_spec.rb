# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../../lib/monadic/adapters/vendors/cohere_helper"
require_relative "../../../support/stream_contract"

# The assistant turn of tool calls sent back to Cohere with the results: a
# reasoning model that is not `native_multiturn_reasoning` gets back the
# thinking it streamed before the calls, as the API returned the message;
# other models get the calls alone.
RSpec.describe "CohereHelper tool-call turn sent back" do
  def stream(thinking)
    calls = StreamContract::Cohere.calls([["put_on_workbench", { "name" => "notes.txt" }]])
    pieces = thinking.map { |t| { "type" => "content-delta", "index" => 0, "delta" => { "message" => { "content" => { "thinking" => t } } } } }
    [calls.first, *pieces, *calls.drop(1)].map { |o| "#{JSON.generate(o)}\n" }
  end

  def sent_turn(model, thinking)
    helper = Class.new(MonadicApp) { include CohereHelper }.new
    context = nil
    allow(helper).to receive(:process_functions) do |*args|
      context = args[3]
      [{ "choices" => [{ "finish_reason" => "stop", "message" => { "content" => "" } }] }]
    end
    session = { parameters: { "app_name" => "SpecApp", "model" => model }, messages: [], call_depth_per_turn: 0 }
    helper.process_json_data(app: "SpecApp", session: session, query: { "model" => model }, res: stream(thinking),
                             call_depth: 0) { |_| nil }
    context.last
  end

  let(:thinking) { ["The user wants a file.", "\n\n", "I will put it on the work screen."] }

  it "sends command-a-reasoning's thinking back with its calls, spaces and line breaks kept" do
    turn = sent_turn("command-a-reasoning-08-2025", thinking)
    expect(turn["role"]).to eq("assistant")
    expect(turn["tool_calls"].map { |c| c.dig("function", "name") }).to eq(["put_on_workbench"])
    expect(turn["content"]).to eq([{ "type" => "thinking", "thinking" => thinking.join }])
    expect(turn).not_to have_key("tool_plan")
  end

  it "sends the calls alone for a model that takes the plain multi-turn exchange, or when nothing was thought" do
    expect(sent_turn("command-a-plus-05-2026", thinking)).not_to have_key("content")
    expect(sent_turn("command-a-reasoning-08-2025", [" "])).not_to have_key("content")
  end

  it "keeps the thinking out of the text a flattened conversation is given" do
    helper = Class.new(MonadicApp) { include CohereHelper }.new
    text = helper.format_conversation_as_single_text(
      [{ "role" => "user", "content" => "Put notes.txt" },
       { "role" => "assistant", "tool_calls" => [], "content" => [{ "type" => "thinking", "thinking" => "secret plan" }] },
       { "role" => "user", "content" => "Thanks" }]
    )
    expect(text).not_to include("secret plan")
  end

  describe "the arguments of a call" do
    # [the arguments the tool step gets, those in the turn sent back]
    def taken_and_sent(start, pieces)
      helper = Class.new(MonadicApp) { include CohereHelper }.new
      taken = sent = nil
      allow(helper).to receive(:process_functions) do |_app, _session, calls, context|
        taken = calls.first.dig("function", "arguments")
        sent = context.last["tool_calls"].first.dig("function", "arguments")
        []
      end
      call = ->(function) { { "delta" => { "message" => { "tool_calls" => { "function" => function } } } } }
      events = [{ "type" => "tool-call-start", **call.({ "name" => "keep" }.merge(start)) },
                *pieces.map { |piece| { "type" => "tool-call-delta", **call.({ "arguments" => piece }) } },
                { "type" => "tool-call-end" }, { "type" => "message-end", "delta" => { "finish_reason" => "MAX_TOKENS" } }]
      session = { parameters: { "app_name" => "SpecApp" }, messages: [], call_depth_per_turn: 0 }
      helper.process_json_data(app: "SpecApp", session: session, query: { "model" => "command-a-plus-05-2026" },
                               res: events.map { |event| "#{JSON.generate(event)}\n" }, call_depth: 0) { |_| nil }
      [taken, sent]
    end

    it "reach the tool step as they came when they were cut off, and are sent back as none" do
      expect(taken_and_sent({ "arguments" => "" }, ['{"value":', '"let a = null'])).to eq(['{"value":"let a = null', "{}"])
    end

    it "are whole when the start of the call names no arguments" do
      whole = '{"value":"nullable"}'
      expect(taken_and_sent({}, [whole])).to eq([whole, whole])
      expect(taken_and_sent({}, [])).to eq(["", "{}"])
    end
  end
end

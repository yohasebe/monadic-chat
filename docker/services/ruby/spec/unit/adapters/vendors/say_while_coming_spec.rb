# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../support/stream_contract"
require_relative "../../../../lib/monadic/adapters/vendors/openai_helper"
require_relative "../../../../lib/monadic/adapters/vendors/claude_helper"
require_relative "../../../../lib/monadic/adapters/vendors/grok_helper"

# A call that carries a sentence for the user (SayFirst) and a long argument
# after it: the reply shows the sentence while the rest is still coming.
RSpec.describe "The sentence of a call whose arguments are still coming" do
  let(:seen) { [] }
  let(:refused) { ->(app_name) { "no such app" unless app_name == "SpecApp" } }
  let(:session) { { parameters: { "app_name" => "SpecApp" }, messages: [], call_depth_per_turn: 0 } }

  before do
    tool = seen
    app = Class.new(MonadicApp) do
      define_method(:settings) { { "tools" => [] } }
      %i[generate_application other_tool].each { |name| define_method(name) { |content:, **| tool << [:ran, content] and "done" } }
    end.new
    stub_const("APPS", { "SpecApp" => app })
    allow(Monadic::Utils::ToolDispatchGuard).to receive(:refusal) { |_session, app_name, _name| refused.call(app_name) }
  end

  def note(fragment)
    seen << fragment["content"] if fragment["type"] == "tool_says"
  end

  # The events with the arguments in three pieces: up to a place in the
  # sentence, up to a place in the content, and the rest.
  def in_pieces(events, json)
    pieces = [json[0, 12], json[12..json.index("<p>")], json[(json.index("<p>") + 1)..]]
    events.flat_map do |event|
      part = event.dig("delta", "partial_json") if event["delta"].is_a?(Hash)
      part ||= event["delta"] if event["type"].include?("arguments.delta")
      next [event] unless part
      next [] unless json.start_with?(part)

      pieces.map { |piece| event["delta"].is_a?(Hash) ? event.merge("delta" => event["delta"].merge("partial_json" => piece)) : event.merge("delta" => piece) }
    end
  end

  # What the reply was given, with :rest where the last piece came.
  def run(helper, format, reader, name, arguments)
    json = JSON.generate(arguments)
    events = in_pieces(format.calls([[name, arguments]]), json)
    chat = Class.new(MonadicApp) { include helper }.new
    allow(chat).to receive(:process_functions) do |_app, _session, calls, *|
      calls.each do |call|
        fn = call["function"] || { "name" => call["name"], "arguments" => call["input"] }
        given = fn["arguments"].is_a?(String) ? JSON.parse(fn["arguments"]) : fn["arguments"]
        chat.run_tool_call("SpecApp", session, fn["name"], given.transform_keys(&:to_sym), call_id: call["id"], error_text: :message.to_proc) { |f| note(f) }
      end
      []
    end
    mark = seen
    body = Object.new
    body.define_singleton_method(:each) do |&blk|
      events.each do |event|
        mark << :rest if JSON.generate(event).include?("p>one</p>") && !mark.include?(:rest)
        blk.call("event: #{event['type']}\ndata: #{JSON.generate(event)}\n\n")
      end
    end
    chat.public_send(reader, app: "SpecApp", session: session, query: {}, res: body, call_depth: 0) { |f| note(f) }
    seen
  end

  {
    "OpenAI" => [OpenAIHelper, StreamContract::Responses, :process_responses_api_data],
    "Grok" => [GrokHelper, StreamContract::Responses, :process_responses_api_data],
    "Claude" => [ClaudeHelper, StreamContract::Claude, :process_json_data]
  }.each do |provider, how|
    it "is shown at once on #{provider}, and not a second time when the tool runs" do
      expect(run(*how, "generate_application", { say: 'A "counter", then.', content: "<p>one</p>" }))
        .to eq(['A "counter", then.', :rest, [:ran, "<p>one</p>"]])
    end

    it "is shown at once on #{provider} also after short arguments" do
      expect(run(*how, "generate_application", { name: 'A "b"', start_over: false, say: "A counter.", content: "<p>one</p>" }).first(2)).to eq(["A counter.", :rest])
    end

    it "waits for the tool on #{provider} when a long argument comes before it" do
      expect(run(*how, "generate_application", { content: "<p>one</p>", say: "A counter." }))
        .to eq([:rest, "A counter.", [:ran, "<p>one</p>"]])
    end

    context "with a tool that is not offered" do
      let(:refused) { ->(_app_name) { "❌ Not offered." } }

      it "is not said on #{provider}" do
        expect(run(*how, "generate_application", { say: "A counter.", content: "<p>one</p>" })).to eq([:rest])
      end
    end

    it "is not said on #{provider} once a tool ended the reply" do
      session[:tts_reply_ended] = true
      expect(run(*how, "generate_application", { say: "A counter.", content: "<p>one</p>" })).to eq([:rest])
    end

    it "is not taken from a tool that has none on #{provider}" do
      expect(run(*how, "other_tool", { say: "A counter.", content: "<p>one</p>" })).to eq([:rest, [:ran, "<p>one</p>"]])
    end
  end
end

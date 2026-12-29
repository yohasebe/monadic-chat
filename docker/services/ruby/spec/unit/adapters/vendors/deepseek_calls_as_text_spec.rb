# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../../lib/monadic/adapters/vendors/deepseek_helper"

# A call DeepSeek writes in its text (DSML) runs when it was written to its
# end; one that was cut off is answered with an error for the model.
RSpec.describe "DeepSeek's calls written as text" do
  let(:app_class) do
    Class.new(MonadicApp) do
      include DeepSeekHelper

      def calls = @calls ||= []

      def keep(value: nil)
        calls << value
        "kept"
      end
    end
  end
  let(:app) { app_class.new }

  before do
    stub_const("APPS", { "SpecApp" => app })
    stub_const("DeepSeekHelper::RETRY_DELAY", 0)
  end

  def param(value, name: "value") = "<｜DSML｜param name=\"#{name}\">#{value}</｜DSML｜param>"
  def invoke(inside) = "<｜DSML｜invoke name=\"keep\">#{inside}</｜DSML｜invoke>"

  # One turn whose reply is the text. ran: what the tool was called with;
  # sent: the arguments of the calls as they are sent back; results: what the
  # model is told of each; said: the text kept in the chat.
  def turn(text)
    app.calls.clear
    session = { parameters: { "app_name" => "SpecApp" }, messages: [], call_depth_per_turn: 0 }
    Monadic::Utils::ToolDispatchGuard.record!(session, "SpecApp", [{ "name" => "keep" }])
    context = nil
    allow(app).to receive(:api_request) do |*|
      context = session[:parameters]["function_returns"]
      []
    end
    events = [{ "choices" => [{ "index" => 0, "delta" => { "role" => "assistant", "content" => text } }] },
              { "choices" => [{ "index" => 0, "delta" => {}, "finish_reason" => "length" }] }]
    app.process_json_data(app: "SpecApp", session: session, query: { "model" => "deepseek-flash" },
                          res: events.map { |event| "data: #{JSON.generate(event)}\n\n" } + ["data: [DONE]\n\n"],
                          call_depth: 0) { |_| nil }
    calls = context.first["tool_calls"]
    results = context.drop(1)
    expect(results.map { |result| result["tool_call_id"] }).to eq(calls.map { |call| call["id"] })
    { ran: app.calls.dup, sent: calls.map { |call| call.dig("function", "arguments") },
      results: results.map { |result| result["content"] }, said: session[:messages].map { |message| message["text"] } }
  end

  it "run with their values when they are whole, and leave the text around them" do
    expect(turn("Before #{invoke(param('let a = null'))} between #{invoke(param('{"b": 1}'))}"))
      .to include(ran: ["let a = null", { "b" => 1 }], results: %w[kept kept], said: ["Before  between"])
    expect(turn('Before <｜DSML｜invoke name="keep"/> after')).to include(ran: [nil], said: ["Before  after"])
  end

  it "run with their values when they are written in DeepSeek's own form" do
    given = ->(string, value) { invoke("\n<｜DSML｜parameter name=\"value\" string=\"#{string}\">#{value}</｜DSML｜parameter>\n") }
    expect(turn(given.call("true", '{"a": 1}'))[:ran]).to eq(['{"a": 1}'])
    [" a｜b\n", "<｜DSML｜xyz>", "<｜DSML｜invoke-test>", "<｜DSML｜param-example>"].each do |text|
      expect(turn(given.call("true", text))[:ran]).to eq([text])
    end
    expect(turn(given.call("false", '{"a": 1}'))[:ran]).to eq([{ "a" => 1 }])
    expect(turn(given.call("false", '{"a": '))).to include(ran: [], results: [ToolRun::UNREADABLE])
  end

  it "are refused one by one when a value cannot be held in JSON" do
    given = ->(value) { invoke("<｜DSML｜parameter name=\"value\" string=\"false\">#{value}</｜DSML｜parameter>") }
    ["1e400", ("[" * 100) + ("]" * 100)].each do |value|
      expect(turn(given.call(value) + given.call("1")))
        .to include(ran: [1], sent: ["{}", '{"value":1}'], results: [ToolRun::UNREADABLE, "kept"])
    end
  end

  it "do not run when they hold something that is not a parameter" do
    ["let a = null", '<｜DSML｜other name="value">x</｜DSML｜other>'].each do |inside|
      expect(turn(invoke(inside))).to include(ran: [], results: [ToolRun::UNREADABLE])
    end
  end

  it "do not run wherever they were cut off, and the model is told" do
    whole = invoke(param("let a = null"))
    refused = { ran: [], sent: ["{}"], results: [ToolRun::UNREADABLE], said: [] }
    (whole.index(">")...whole.length).each { |length| expect(turn(whole[0, length])).to eq(refused) }
    expect(turn(whole)[:ran]).to eq(["let a = null"])
  end

  it "do not run without a parameter that has no end, whatever comes after it" do
    open_param = '<｜DSML｜param name="value">let a = null'
    ["", "</｜DSML｜invoke_arg>", param("x", name: "other")].each do |after|
      expect(turn(invoke(open_param + after))).to eq(ran: [], sent: ["{}"], results: [ToolRun::UNREADABLE], said: [])
    end
  end

  it "are each run or refused by themselves" do
    cut = invoke(param("cut")).delete_suffix("</｜DSML｜param></｜DSML｜invoke>")
    expect(turn(cut + invoke(param("whole")))).to include(ran: ["whole"], results: [ToolRun::UNREADABLE, "kept"], said: [])
    expect(turn(invoke(param("whole")) + cut)).to include(ran: ["whole"], results: ["kept", ToolRun::UNREADABLE], said: [])
  end
end

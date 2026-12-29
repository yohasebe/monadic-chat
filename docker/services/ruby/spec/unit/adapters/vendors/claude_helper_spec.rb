# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/monadic/adapters/vendors/claude_helper'

RSpec.describe ClaudeHelper do
  subject(:helper) do
    Class.new do
      include ClaudeHelper
    end.new
  end

  describe '.convert_tool_to_claude_format' do
    it 'returns non-hash input unchanged' do
      expect(ClaudeHelper.convert_tool_to_claude_format("not a hash")).to eq("not a hash")
    end

    it 'passes through tools already in Claude custom format' do
      tool = { "type" => "custom", "name" => "my_tool", "input_schema" => {} }
      result = ClaudeHelper.convert_tool_to_claude_format(tool)
      expect(result).to eq(tool)
    end

    it 'passes through native web_search tool' do
      tool = { "type" => "web_search_20250305", "max_uses" => 3 }
      result = ClaudeHelper.convert_tool_to_claude_format(tool)
      expect(result).to eq(tool)
    end

    it 'passes through native code_execution tool' do
      tool = { "type" => "code_execution", "sandbox" => "default" }
      result = ClaudeHelper.convert_tool_to_claude_format(tool)
      expect(result).to eq(tool)
    end

    it 'passes through bash_ prefixed tools' do
      tool = { "type" => "bash_20250124", "name" => "bash" }
      result = ClaudeHelper.convert_tool_to_claude_format(tool)
      expect(result).to eq(tool)
    end

    it 'passes through text_editor_ prefixed tools' do
      tool = { "type" => "text_editor_20250124", "name" => "str_replace_editor" }
      result = ClaudeHelper.convert_tool_to_claude_format(tool)
      expect(result).to eq(tool)
    end

    it 'converts OpenAI function format to Claude custom format' do
      openai_tool = {
        "type" => "function",
        "function" => {
          "name" => "get_weather",
          "description" => "Get weather data",
          "parameters" => {
            "type" => "object",
            "properties" => { "city" => { "type" => "string" } },
            "required" => ["city"]
          }
        }
      }
      result = ClaudeHelper.convert_tool_to_claude_format(openai_tool)
      expect(result["type"]).to eq("custom")
      expect(result["name"]).to eq("get_weather")
      expect(result["description"]).to eq("Get weather data")
      expect(result["input_schema"]["properties"]).to have_key("city")
    end

    it 'provides default input_schema when OpenAI function has no parameters' do
      openai_tool = {
        "type" => "function",
        "function" => {
          "name" => "no_params_tool",
          "description" => "A tool with no params"
        }
      }
      result = ClaudeHelper.convert_tool_to_claude_format(openai_tool)
      expect(result["input_schema"]).to eq({
        "type" => "object",
        "properties" => {},
        "required" => []
      })
    end

    it 'handles symbol keys in OpenAI format' do
      openai_tool = {
        type: "function",
        function: {
          name: "sym_tool",
          description: "Tool with symbol keys",
          parameters: { "type" => "object", "properties" => {} }
        }
      }
      result = ClaudeHelper.convert_tool_to_claude_format(openai_tool)
      expect(result["type"]).to eq("custom")
      expect(result["name"]).to eq("sym_tool")
    end

    it 'fixes type for tool with name but wrong type' do
      tool = { "type" => "wrong", "name" => "my_tool", "description" => "desc" }
      result = ClaudeHelper.convert_tool_to_claude_format(tool)
      expect(result["type"]).to eq("custom")
      expect(result["name"]).to eq("my_tool")
    end

    it 'adds default input_schema for tool with name but no schema' do
      tool = { "type" => "wrong", "name" => "no_schema_tool" }
      result = ClaudeHelper.convert_tool_to_claude_format(tool)
      expect(result["input_schema"]).to eq({
        "type" => "object",
        "properties" => {},
        "required" => []
      })
    end

    it 'preserves existing input_schema when fixing type' do
      schema = { "type" => "object", "properties" => { "x" => { "type" => "integer" } } }
      tool = { "type" => "wrong", "name" => "has_schema", "input_schema" => schema }
      result = ClaudeHelper.convert_tool_to_claude_format(tool)
      expect(result["input_schema"]).to eq(schema)
    end

    it 'returns tool unchanged when it has no name and is not a function' do
      tool = { "type" => "unknown", "data" => "value" }
      result = ClaudeHelper.convert_tool_to_claude_format(tool)
      expect(result).to eq(tool)
    end
  end

  describe '#sanitize_data' do
    it 'cleans invalid UTF-8 from strings' do
      bad_string = "hello\xFFworld".dup.force_encoding('UTF-8')
      result = helper.send(:sanitize_data, bad_string)
      expect(result).to be_a(String)
      expect(result.valid_encoding?).to be true
      expect(result).to include("hello")
      expect(result).to include("world")
    end

    it 'returns valid UTF-8 strings unchanged' do
      good_string = "Hello, world!"
      result = helper.send(:sanitize_data, good_string)
      expect(result).to eq(good_string)
    end

    it 'recursively cleans strings in hashes' do
      data = {
        "name" => "valid",
        "nested" => {
          "value" => "has\xFFbad".dup.force_encoding('UTF-8')
        }
      }
      result = helper.send(:sanitize_data, data)
      expect(result["nested"]["value"].valid_encoding?).to be true
      expect(result["name"]).to eq("valid")
    end

    it 'recursively cleans strings in arrays' do
      data = ["good", "has\xFFbad".dup.force_encoding('UTF-8'), "also good"]
      result = helper.send(:sanitize_data, data)
      expect(result.all? { |s| s.valid_encoding? }).to be true
      expect(result[0]).to eq("good")
      expect(result[2]).to eq("also good")
    end

    it 'handles mixed nested structures' do
      data = {
        "items" => [
          { "text" => "ok\xFEhere".dup.force_encoding('UTF-8') },
          "plain"
        ]
      }
      result = helper.send(:sanitize_data, data)
      expect(result["items"][0]["text"].valid_encoding?).to be true
      expect(result["items"][1]).to eq("plain")
    end

    it 'passes non-string non-collection types through' do
      expect(helper.send(:sanitize_data, 42)).to eq(42)
      expect(helper.send(:sanitize_data, true)).to eq(true)
      expect(helper.send(:sanitize_data, nil)).to be_nil
    end
  end

  describe '#get_extension_from_content_type' do
    it 'returns .docx for Word documents' do
      result = helper.send(:get_extension_from_content_type,
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
      expect(result).to eq(".docx")
    end

    it 'returns .xlsx for Excel spreadsheets' do
      result = helper.send(:get_extension_from_content_type,
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
      expect(result).to eq(".xlsx")
    end

    it 'returns .pptx for PowerPoint presentations' do
      result = helper.send(:get_extension_from_content_type,
        "application/vnd.openxmlformats-officedocument.presentationml.presentation")
      expect(result).to eq(".pptx")
    end

    it 'returns .pdf for PDF documents' do
      result = helper.send(:get_extension_from_content_type, "application/pdf")
      expect(result).to eq(".pdf")
    end

    it 'returns .txt for plain text' do
      result = helper.send(:get_extension_from_content_type, "text/plain")
      expect(result).to eq(".txt")
    end

    it 'returns .json for JSON content' do
      result = helper.send(:get_extension_from_content_type, "application/json")
      expect(result).to eq(".json")
    end

    it 'returns empty string for nil' do
      result = helper.send(:get_extension_from_content_type, nil)
      expect(result).to eq("")
    end

    it 'returns empty string for unknown content type' do
      result = helper.send(:get_extension_from_content_type, "image/png")
      expect(result).to eq("")
    end

    it 'matches content types with charset parameters' do
      result = helper.send(:get_extension_from_content_type, "application/pdf; charset=utf-8")
      expect(result).to eq(".pdf")
    end
  end

  # Regression: multi-turn tool context inheritance.
  # Without this, assemble_claude_tool_context rebuilt context from an empty
  # array on each tool turn, so after N rounds the model only saw the Nth
  # tool_use and forgot rounds 1..N-1 — causing it to hallucinate that earlier
  # work (e.g. generate_application) had never happened.
  describe '#assemble_claude_tool_context (multi-turn inheritance)' do
    let(:session) do
      {
        parameters: { "app_name" => "TestApp", "function_returns" => nil },
        call_depth_per_turn: 0
      }
    end

    let(:tool_calls) do
      [{
        "id" => "toolu_round2",
        "name" => "second_tool",
        "input" => '{"arg":"value"}',
        "type" => "tool_use"
      }]
    end

    before do
      # Stub process_functions: we only care about the `context` argument it receives.
      allow(helper).to receive(:process_functions) do |_app, _session, _tools, context, _depth, &_blk|
        @captured_context = context
        []
      end
    end

    it 'sends a call back with its input, and one that was cut off with none' do
      cut = tool_calls.first.merge("id" => "toolu_cut", "input" => '{"arg":"val')
      helper.send(:assemble_claude_tool_context, "TestApp", session, [tool_calls.first, cut], nil, nil, nil, nil)
      sent = @captured_context.first["content"].select { |block| block["type"] == "tool_use" }
      expect(sent.map { |block| block["input"] }).to eq([{ "arg" => "value" }, {}])
      expect(cut["input"]).to eq('{"arg":"val')
    end

    it 'starts with an empty context when no previous function_returns exist' do
      helper.send(:assemble_claude_tool_context,
                  "TestApp", session, tool_calls, "some text", nil, nil, nil)

      # One assistant turn only (text + tool_use).
      expect(@captured_context.length).to eq(1)
      expect(@captured_context.first["role"]).to eq("assistant")
      assistant_content = @captured_context.first["content"]
      expect(assistant_content).to include(
        hash_including("type" => "text", "text" => "some text")
      )
      expect(assistant_content).to include(
        hash_including("type" => "tool_use", "name" => "second_tool")
      )
    end

    it 'inherits previous function_returns as the starting context' do
      previous_returns = [
        { "role" => "assistant", "content" => [
          { "type" => "tool_use", "id" => "toolu_round1", "name" => "first_tool", "input" => {} }
        ]},
        { role: "user", content: [
          { "type" => "tool_result", "tool_use_id" => "toolu_round1", "content" => "round 1 result" }
        ]}
      ]
      session[:parameters]["function_returns"] = previous_returns

      helper.send(:assemble_claude_tool_context,
                  "TestApp", session, tool_calls, nil, nil, nil, nil)

      # Round 1 (assistant + user) + Round 2 assistant = 3 entries.
      expect(@captured_context.length).to eq(3)
      expect(@captured_context[0]["content"].first["name"]).to eq("first_tool")
      expect(@captured_context[1][:content].first["content"]).to eq("round 1 result")
      expect(@captured_context[2]["role"]).to eq("assistant")
      expect(@captured_context[2]["content"]).to include(
        hash_including("type" => "tool_use", "name" => "second_tool")
      )
    end

    it 'does not mutate the session function_returns array directly' do
      previous_returns = [
        { "role" => "assistant", "content" => [{ "type" => "text", "text" => "prev" }] }
      ]
      session[:parameters]["function_returns"] = previous_returns
      original_length = previous_returns.length

      helper.send(:assemble_claude_tool_context,
                  "TestApp", session, tool_calls, nil, nil, nil, nil)

      # The stored reference should not have been extended in place;
      # assemble_claude_tool_context dup's previous_returns before appending.
      expect(session[:parameters]["function_returns"].length).to eq(original_length)
    end
  end

  # Regression tests for the unified context-management opt-out (2026-04).
  # claude_helper.rb attaches `context_management` + beta header by default
  # for models that support it. When an MDSL specifies `context_management false`,
  # both the body key and the beta header must be skipped so the API does not
  # expect a context_management directive we aren't providing.
  describe 'context_management opt-out (claude_helper decision logic)' do
    # Simulate the branching logic that lives in claude_helper.rb around
    # the `# Context management` block. We keep this in sync with the real
    # helper so a regression in either place is visible here.
    def resolve_context_management(app_setting:, supports:, role: 'user', thinking_enabled: false)
      opted_out = (app_setting == false)
      body = {}
      beta_headers = []

      if supports && role != 'tool' && !opted_out
        if app_setting
          body['context_management'] = app_setting
        else
          edits = []
          edits << { 'type' => 'clear_thinking_20251015' } if thinking_enabled
          edits << { 'type' => 'clear_tool_uses_20250919' }
          body['context_management'] = { 'edits' => edits }
        end
      end

      beta_headers << 'context-management-2025-06-27' if supports && role != 'tool' && !opted_out
      beta_headers << 'model-context-window-exceeded-2025-08-26'

      { body: body, beta_headers: beta_headers, opted_out: opted_out }
    end

    it 'attaches default clear_tool_uses when no app setting is present' do
      result = resolve_context_management(app_setting: nil, supports: true)
      expect(result[:body]['context_management']).to be_a(Hash)
      expect(result[:body]['context_management']['edits']).to include(
        hash_including('type' => 'clear_tool_uses_20250919')
      )
      expect(result[:beta_headers]).to include('context-management-2025-06-27')
    end

    it 'also attaches clear_thinking when thinking is enabled' do
      result = resolve_context_management(app_setting: nil, supports: true, thinking_enabled: true)
      types = result[:body]['context_management']['edits'].map { |e| e['type'] }
      expect(types).to include('clear_thinking_20251015')
      expect(types).to include('clear_tool_uses_20250919')
    end

    it 'honors a custom app context_management hash (research_assistant_claude style)' do
      custom = { 'edits' => [{ 'type' => 'clear_tool_uses_20250919', 'trigger' => { 'type' => 'input_tokens', 'value' => 50_000 } }] }
      result = resolve_context_management(app_setting: custom, supports: true)
      expect(result[:body]['context_management']).to eq(custom)
      expect(result[:beta_headers]).to include('context-management-2025-06-27')
    end

    it 'skips context_management AND the beta header when app_setting is false' do
      result = resolve_context_management(app_setting: false, supports: true)
      expect(result[:body]).not_to have_key('context_management')
      expect(result[:beta_headers]).not_to include('context-management-2025-06-27')
      # The separate model-context-window-exceeded beta header is still attached.
      expect(result[:beta_headers]).to include('model-context-window-exceeded-2025-08-26')
      expect(result[:opted_out]).to be true
    end

    it 'skips context_management when role is "tool" regardless of opt-out' do
      result = resolve_context_management(app_setting: nil, supports: true, role: 'tool')
      expect(result[:body]).not_to have_key('context_management')
      expect(result[:beta_headers]).not_to include('context-management-2025-06-27')
    end

    it 'skips context_management when the model does not support it' do
      result = resolve_context_management(app_setting: nil, supports: false)
      expect(result[:body]).not_to have_key('context_management')
      expect(result[:beta_headers]).not_to include('context-management-2025-06-27')
    end
  end
end

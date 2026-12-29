# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/monadic/adapters/vendors/openai_helper'

RSpec.describe OpenAIHelper do
  subject(:helper) do
    Class.new do
      include OpenAIHelper
    end.new
  end

  describe '#convert_to_responses_api_body' do
    it 'sends a call that was cut off back with no arguments, whole ones as they were' do
      model = Monadic::Utils::ModelSpec.get_provider_models('openai', 'chat').first
      whole = '{"text": "a"}'
      calls = ['{"text":"b', whole].flat_map do |json|
        call = { 'id' => 'call_1', 'function' => { 'name' => 'keep', 'arguments' => json } }
        item = { 'type' => 'function_call', 'call_id' => 'call_1', 'name' => 'keep', 'phase' => 'primary' }
        [call, call.merge('raw_item' => item.merge('arguments' => json)), call.merge('raw_item' => item.merge('arguments' => ''))]
      end
      body = { 'model' => model, 'messages' => [{ 'role' => 'assistant', 'content' => nil, 'tool_calls' => calls }] }
      sent = helper.send(:convert_to_responses_api_body, body, {}, model, { parameters: {}, messages: [] }, nil, model)
      items = sent['input'].select { |item| item['type'] == 'function_call' }
      expect(items.map { |item| item['arguments'] }).to eq((['{}'] * 3) + ([whole] * 3))
      expect(items.map { |item| item['phase'] }).to eq([nil, 'primary', 'primary'] * 2)
    end
  end

  describe '#assemble_openai_chat_tool_results' do
    it 'sends a call that was cut off back with no arguments, and runs the call as it was given' do
      call = { 'id' => 'call_1', 'function' => { 'name' => 'keep', 'arguments' => '{"text":"b' } }
      expect(helper).to receive(:process_functions) do |_app, _session, calls, context, _depth|
        expect(calls).to eq([call])
        expect(context.last['tool_calls'].map { |back| back.dig('function', 'arguments') }).to eq(['{}'])
        []
      end
      session = { call_depth_per_turn: 0, parameters: {}, messages: [] }
      helper.send(:assemble_openai_chat_tool_results, 'SpecApp', session, [call], nil)
    end
  end

  describe '#document_type?' do
    it 'returns true for PDF' do
      expect(helper.document_type?("application/pdf")).to be true
    end

    it 'returns true for XLSX' do
      expect(helper.document_type?("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")).to be true
    end

    it 'returns true for DOCX' do
      expect(helper.document_type?("application/vnd.openxmlformats-officedocument.wordprocessingml.document")).to be true
    end

    it 'returns true for CSV' do
      expect(helper.document_type?("text/csv")).to be true
    end

    it 'returns true for plain text' do
      expect(helper.document_type?("text/plain")).to be true
    end

    it 'returns false for images' do
      expect(helper.document_type?("image/jpeg")).to be false
      expect(helper.document_type?("image/png")).to be false
    end

    it 'returns false for nil' do
      expect(helper.document_type?(nil)).to be false
    end
  end

  describe '#resolve_file_id_for_input' do
    let(:session) { {} }

    before do
      stub_const("CONFIG", { "OPENAI_API_KEY" => "test-key", "EXTRA_LOGGING" => nil })
    end

    it 'returns nil for non-base64 data' do
      img = { "data" => "not-base64", "title" => "test.pdf", "type" => "application/pdf" }
      expect(helper.resolve_file_id_for_input(session, img)).to be_nil
    end

    it 'returns nil for missing data key' do
      img = { "title" => "test.pdf", "type" => "application/pdf" }
      expect(helper.resolve_file_id_for_input(session, img)).to be_nil
    end

    it 'returns file_id on successful upload' do
      fake_response = instance_double(Net::HTTPOK, code: "200", body: '{"id": "file-xyz789"}')
      allow_any_instance_of(Net::HTTP).to receive(:request).and_return(fake_response)

      img = {
        "data" => "data:application/pdf;base64,SGVsbG8=",
        "title" => "test.pdf",
        "type" => "application/pdf"
      }
      result = helper.resolve_file_id_for_input(session, img)
      expect(result).to eq("file-xyz789")
    end

    it 'returns nil on error without raising' do
      allow_any_instance_of(Net::HTTP).to receive(:request).and_raise(Errno::ECONNREFUSED)

      img = {
        "data" => "data:application/pdf;base64,SGVsbG8=",
        "title" => "test.pdf",
        "type" => "application/pdf"
      }
      expect { helper.resolve_file_id_for_input(session, img) }.not_to raise_error
      expect(helper.resolve_file_id_for_input(session, img)).to be_nil
    end
  end

  # Regression: multi-turn tool context inheritance.
  # Mirrors the Claude fix in claude_helper_spec.rb. Without this,
  # assemble_openai_chat_tool_results and assemble_openai_tool_results_from_responses
  # rebuilt context from an empty array each tool turn, so after N rounds
  # the next request only carried the Nth turn's tool_use/tool_result pair
  # and the model hallucinated that earlier work had never happened.
  describe '#assemble_openai_chat_tool_results (multi-turn inheritance)' do
    let(:session) do
      {
        parameters: { "app_name" => "TestApp", "function_returns" => nil },
        call_depth_per_turn: 0
      }
    end

    let(:tool_calls) do
      [{ 'id' => 'call_round2', 'function' => { 'name' => 'second_tool', 'arguments' => '{}' } }]
    end

    before do
      allow(helper).to receive(:process_functions) do |_app, _session, _tools, context, _depth, &_blk|
        @captured_context = context
        []
      end
    end

    it 'starts with an empty context when no previous function_returns exist' do
      helper.send(:assemble_openai_chat_tool_results, 'TestApp', session, tool_calls, nil)
      expect(@captured_context.length).to eq(1)
      expect(@captured_context.first['role']).to eq('assistant')
    end

    it 'inherits previous function_returns as the starting context' do
      previous_returns = [
        { 'role' => 'assistant', 'content' => nil,
          'tool_calls' => [{ 'id' => 'call_round1', 'function' => { 'name' => 'first_tool', 'arguments' => '{}' } }] },
        { 'role' => 'tool', 'tool_call_id' => 'call_round1', 'content' => 'round 1 result' }
      ]
      session[:parameters]['function_returns'] = previous_returns

      helper.send(:assemble_openai_chat_tool_results, 'TestApp', session, tool_calls, nil)

      # Round 1 (assistant + tool) + Round 2 assistant = 3 entries.
      expect(@captured_context.length).to eq(3)
      expect(@captured_context[0]['tool_calls'].first['function']['name']).to eq('first_tool')
      expect(@captured_context[1]['content']).to eq('round 1 result')
      expect(@captured_context[2]['tool_calls'].first['function']['name']).to eq('second_tool')
    end

    it 'does not mutate the session function_returns array in place' do
      previous_returns = [
        { 'role' => 'assistant', 'content' => 'prev', 'tool_calls' => [] }
      ]
      session[:parameters]['function_returns'] = previous_returns
      original_length = previous_returns.length

      helper.send(:assemble_openai_chat_tool_results, 'TestApp', session, tool_calls, nil)

      expect(session[:parameters]['function_returns'].length).to eq(original_length)
    end

    it 'ends a stopped turn with the stop reply of process_functions' do
      stop = [{ "choices" => [{ "finish_reason" => "stop", "message" => { "content" => "Repeated tool call cycle detected (second_tool)." } }] }]
      allow(helper).to receive(:process_functions).and_return(stop)
      session[:parameters]["stop_retrying"] = true

      result = helper.send(:assemble_openai_chat_tool_results, 'TestApp', session, tool_calls, nil)

      expect(result).to eq(stop)
    end
  end

  describe '#process_functions with a call made twice' do
    it 'runs it once and answers both of its ids' do
      session = { parameters: { "app_name" => "TestApp" }, call_depth_per_turn: 1 }
      ran = []
      allow(helper).to receive(:invoke_openai_tool_function) do |_app, _session, _obj, call, context, images|
        ran << call["id"]
        context << { tool_call_id: call["id"], role: "tool", name: "t", content: "result" }
        ["result", "t", {}, images]
      end
      allow(helper).to receive(:api_request).and_return([])
      call = { "type" => "function", "function" => { "name" => "t", "arguments" => '{"a":1}' } }
      context = []
      helper.send(:process_functions, 'TestApp', session, [call.merge("id" => "a"), call.merge("id" => "b")], context, 1)
      expect(ran).to eq(["a"])
      expect(context.map { |c| [c[:tool_call_id], c[:content]] }).to eq([%w[a result], %w[b result]])
    end
  end

  describe '#process_responses_api_data with a reasoning item whose summary is empty' do
    it 'sends the item back with the call' do
      item = { "type" => "reasoning", "id" => "rs_1", "summary" => [], "encrypted_content" => "opaque" }
      call = { "type" => "function_call", "id" => "fc_1", "call_id" => "call_1", "name" => "t", "arguments" => "{}" }
      events = [{ "type" => "response.output_item.added", "item" => item.merge("summary" => []) },
                { "type" => "response.output_item.done", "item" => item },
                { "type" => "response.output_item.added", "item" => call.merge("arguments" => "") },
                { "type" => "response.output_item.done", "item" => call },
                { "type" => "response.completed", "response" => { "id" => "r", "status" => "completed" } }]
      stream = events.map { |e| "data: #{JSON.generate(e)}\n\n" }.join
      context = nil
      allow(helper).to receive(:process_functions) do |_app, _session, _calls, given, _depth|
        context = given
        []
      end
      session = { parameters: { "app_name" => "TestApp", "model" => "m" }, messages: [], call_depth_per_turn: 0 }
      helper.process_responses_api_data(app: "TestApp", session: session, query: {}, res: [stream], call_depth: 0) { |_| }
      kept = context.flat_map { |m| Array(m["reasoning_items"]) }
      expect(kept.map { |r| r["id"] }).to eq(["rs_1"])
    end
  end
end

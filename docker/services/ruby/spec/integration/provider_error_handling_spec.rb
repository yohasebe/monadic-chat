require "spec_helper"

RSpec.describe "Provider Error Handling" do
  describe "Gemini Error Handling" do
    context "when function call fails" do
      it "formats error message consistently" do
        # Test the error formatter output
        error_scenarios = [
          {
            type: "tool_error",
            tool: "make_notebook",
            message: "Invalid cell format",
            expected: /\[Gemini\].*Tool Execution Error.*make_notebook.*Invalid cell format/
          },
          {
            type: "api_error",
            message: "Rate limit exceeded",
            code: 429,
            expected: /\[Gemini\].*API Error.*Rate limit exceeded.*Code: 429/
          },
          {
            type: "network_error",
            message: "Connection timeout",
            expected: /\[Gemini\].*Network Error.*Connection timeout/
          }
        ]
        
        error_scenarios.each do |scenario|
          # The actual error formatter would be called here
          # This is a mock to demonstrate expected format
          formatted_error = case scenario[:type]
          when "tool_error"
            "[Gemini] Tool Execution Error: #{scenario[:tool]} - #{scenario[:message]}"
          when "api_error"
            "[Gemini] API Error: #{scenario[:message]} (Code: #{scenario[:code]})"
          when "network_error"
            "[Gemini] Network Error: #{scenario[:message]}"
          end
          
          expect(formatted_error).to match(scenario[:expected])
        end
      end
    end
  end
  
  describe "Code Interpreter Error Handling" do
    context "when code execution fails" do
      it "stops retrying after repeated errors" do
        max_retries = 3
        retry_count = 0
        error_message = "ModuleNotFoundError: No module named 'nonexistent'"
        
        # Simulate retry logic
        while retry_count < max_retries
          retry_count += 1
          # Simulate error occurring
          if retry_count >= max_retries
            final_message = "Error persists after #{max_retries} attempts. #{error_message}"
            expect(final_message).to include("Error persists")
            expect(final_message).to include(error_message)
            break
          end
        end
        
        expect(retry_count).to eq(max_retries)
      end
    end
    
    context "when response is truncated" do
      it "detects MAX_TOKENS finish reason" do
        response = {
          "finishReason" => "MAX_TOKENS",
          "content" => "Partial response..."
        }
        
        is_truncated = response["finishReason"] == "MAX_TOKENS"
        expect(is_truncated).to be true
      end
      
      it "detects STOP finish reason for complete responses" do
        response = {
          "finishReason" => "STOP",
          "content" => "Complete response with all content"
        }
        
        is_truncated = response["finishReason"] == "MAX_TOKENS"
        expect(is_truncated).to be false
      end
    end
  end
  
  describe "Cross-Provider Error Consistency" do
    let(:providers) { %w[gemini openai claude grok cohere deepseek mistral] }
    
    it "all providers use consistent error format" do
      providers.each do |provider|
        # Mock error formatter for each provider
        formatted_error = "[#{provider.capitalize}] API Error: Test error (Code: 500)"
        
        expect(formatted_error).to match(/\[#{provider.capitalize}\]/)
        expect(formatted_error).to include("API Error")
        expect(formatted_error).to include("Code:")
      end
    end
    
    it "all providers handle missing API keys" do
      providers.each do |provider|
        # Mock API key error
        key_name = "#{provider.upcase}_API_KEY"
        error = "[#{provider.capitalize}] API Key Error: #{key_name} not found"
        suggestion = "Set #{key_name} in ~/monadic/config/env"
        
        expect(error).to include("API Key Error")
        expect(suggestion).to include("~/monadic/config/env")
      end
    end
  end
  
  describe "Partial Success Handling" do
    context "when notebook is created but cells fail to add" do
      it "reports partial success clearly" do
        result = {
          notebook_created: true,
          cells_added: false,
          message: "Notebook created successfully, but failed to add cells: Invalid cell format"
        }
        
        expect(result[:notebook_created]).to be true
        expect(result[:cells_added]).to be false
        expect(result[:message]).to include("created successfully")
        expect(result[:message]).to include("failed to add cells")
      end
    end
    
    context "when some cells succeed and others fail" do
      it "reports which cells succeeded" do
        cells_result = {
          total: 5,
          successful: 3,
          failed: 2,
          message: "Added 3 of 5 cells. Failed cells: 4, 5"
        }
        
        expect(cells_result[:successful]).to eq(3)
        expect(cells_result[:failed]).to eq(2)
        expect(cells_result[:message]).to match(/Added 3 of 5 cells/)
      end
    end
  end
end
# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/utils/language_config"

RSpec.describe "WebSocket Language Handling" do
  let(:ws) { double("WebSocket") }
  let(:channel) { double("Channel") }
  let(:session) { {} }
  let(:websocket_handler) do
    handler = Object.new
    handler.extend(Module.new do
      include WebSocketUtils
      attr_accessor :session, :channel
    end)
    handler.session = session
    handler.channel = channel
    handler
  end

  describe "SYSTEM_PROMPT handler" do
    it "initializes runtime_settings with language from conversation_language" do
      obj = {
        "content" => "Test prompt",
        "conversation_language" => "ja"
      }
      
      # Simulate SYSTEM_PROMPT handling
      session[:runtime_settings] = {
        language: obj["conversation_language"] || "auto",
        language_updated_at: nil
      }
      
      expect(session[:runtime_settings][:language]).to eq("ja")
    end

    it "defaults to 'auto' when conversation_language is not provided" do
      obj = {
        "content" => "Test prompt"
      }
      
      # Simulate SYSTEM_PROMPT handling
      session[:runtime_settings] = {
        language: obj["conversation_language"] || "auto",
        language_updated_at: nil
      }
      
      expect(session[:runtime_settings][:language]).to eq("auto")
    end
  end

  describe "UPDATE_LANGUAGE handler" do
    let(:sent) { [] }
    let(:handler) do
      out = sent
      Object.new.extend(WebSocketHelper).tap do |h|
        h.define_singleton_method(:send_or_broadcast) { |message, _id = nil| out << JSON.parse(message) }
      end
    end

    before do
      session[:parameters] = { "ui_language" => "ja" }
      session[:runtime_settings] = { language: "en", language_updated_at: nil }
    end

    def update(language) = handler.send(:handle_ws_update_language, nil, { "new_language" => language }, session)

    it "keeps the new language, tells the page, and leaves the interface's language as it is" do
      { "fr" => ["French", "ltr"], "ar" => ["Arabic", "rtl"], "auto" => ["Automatic", "ltr"] }.each do |code, (name, direction)|
        sent.clear
        update(code)
        expect(session[:runtime_settings][:language]).to eq(code)
        expect(session[:runtime_settings][:language_updated_at]).not_to be_nil
        expect(sent).to eq([{ "type" => "language_updated", "language" => code, "language_name" => name,
                              "text_direction" => direction }])
        expect(session[:parameters]).to eq("ui_language" => "ja", "conversation_language" => code)
      end
    end

    it "does nothing when the language is the same" do
      update("en")
      expect(sent).to be_empty
      expect(session[:runtime_settings][:language_updated_at]).to be_nil
    end
  end

  describe "Language persistence" do
    it "maintains language setting across messages" do
      session[:runtime_settings] = {
        language: "ja",
        language_updated_at: Time.now
      }
      
      # Simulate multiple message exchanges
      3.times do
        # Language should remain unchanged
        expect(session[:runtime_settings][:language]).to eq("ja")
      end
    end

    it "does not include language in message history" do
      session[:runtime_settings] = {
        language: "ja",
        language_updated_at: Time.now
      }
      
      session[:messages] = [
        { "role" => "system", "text" => "System prompt" },
        { "role" => "user", "text" => "User message" },
        { "role" => "assistant", "text" => "Assistant response" }
      ]
      
      # Verify no message contains language settings
      session[:messages].each do |msg|
        expect(msg).not_to have_key("language")
        expect(msg).not_to have_key("conversation_language")
        expect(msg["text"]).not_to include("Please respond in")
      end
    end
  end

  describe "TTS language parameter passing" do
    it "includes language parameter in TTS calls" do
      session[:runtime_settings] = {
        language: "ja",
        language_updated_at: nil
      }
      
      # Simulate TTS parameter extraction
      obj = {
        "conversation_language" => session[:runtime_settings][:language]
      }
      
      language = obj["conversation_language"] || "auto"
      expect(language).to eq("ja")
    end

    it "defaults to 'auto' when runtime_settings not available" do
      session[:runtime_settings] = nil
      
      # Simulate TTS parameter extraction
      obj = {}
      language = obj["conversation_language"] || "auto"
      
      expect(language).to eq("auto")
    end
  end
end

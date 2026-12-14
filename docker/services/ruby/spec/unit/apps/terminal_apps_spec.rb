# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/workbench/terminal"

# Which apps have the terminal tab, and how they offer the tools that run
# code and commands: always where the app is about running code, on request
# in Chat and the apps based on it that may need it, and not at all where
# nothing is run.
RSpec.describe "The terminal in each app" do
  before(:all) { TestAppLoader.load_all_apps }

  let(:terminal) { Monadic::Workbench::Terminal }

  def family(prefix)
    APPS.keys.grep(/\A#{prefix}(OpenAI|Claude|Gemini|Grok|DeepSeek|Cohere|Mistral(AI)?|Ollama)\z/)
  end

  def visibility_of(app, name)
    settings = APPS[app].settings
    metadata = settings[:progressive_tools] || settings["progressive_tools"] || {}
    read = ->(hash, key) { hash[key] || hash[key.to_s] }
    return :always if Array(read.call(metadata, :always_visible)).map(&:to_s).include?(name)
    return :conditional if Array(read.call(metadata, :conditional)).any? { |entry| read.call(entry, :name).to_s == name }

    nil
  end

  it "offers run_code always where the app is about running code" do
    apps = %w[CodeInterpreter MathTutor ResearchAssistant].flat_map { |prefix| family(prefix) }
    expect(apps.size).to be >= 21
    apps.each do |app|
      expect(visibility_of(app, "run_code")).to eq(:always), app
      expect(terminal.available?(app)).to be(true), app
    end
  end

  it "offers run_code on request in Chat and Coding Assistant" do
    apps = family("Chat") + family("CodingAssistant")
    expect(apps.size).to eq(16)
    apps.each do |app|
      expect(visibility_of(app, "run_code")).to eq(:conditional), app
      expect(terminal.available?(app)).to be(true), app
    end
  end

  it "has no terminal where nothing is run" do
    apps = %w[Translate NovelWriter LanguagePractice MailComposer VoiceInterpreter].flat_map { |prefix| family(prefix) }
    expect(apps.size).to be >= 40
    apps.each { |app| expect(terminal.available?(app)).to be(false), app }
  end
end

# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/second_opinion"

# Every app has the second opinion tools; the built-in apps where an
# independent check of an answer makes no sense leave them out in their desk.
RSpec.describe "The second opinion in apps" do
  let(:desk) { Monadic::Workbench::Desk }
  let(:guard) { Monadic::Utils::ToolDispatchGuard }

  def tool_names(tools)
    list = tools.is_a?(Hash) ? Array(tools["function_declarations"] || tools[:function_declarations]) : Array(tools)
    list.map { |tool| guard.name_of(tool) }
  end

  %w[openai claude gemini grok deepseek ollama].each do |provider|
    it "is in every app with #{provider}, with the module that runs it" do
      state = MonadicDSL.app("SecondOpinionApps#{provider.capitalize}") do
        description "x"
        llm { provider provider }
      end
      expect(tool_names(state.settings[:tools])).to include("offer_second_opinion", "ask_second_opinion")
      expect(state.settings[:imported_tool_groups].map { |g| g[:name] }).to include(:second_opinion)
    end
  end

  describe "the built-in apps" do
    before(:all) { TestAppLoader.load_all_apps }

    def desks
      built_in = Dir.glob(File.expand_path("../../../apps/**/*.mdsl", __dir__))
                    .map { |file| File.read(file)[/^app\s+"([^"]+)"/, 1].gsub(/\s+/, "") }
      MonadicApp.subclasses.each_with_object({}) do |klass, all|
        settings = klass.instance_variable_get(:@settings) || {}
        name = settings[:app_name] || settings["app_name"]
        next unless built_in.include?(name)

        all[name] = desk.for_app(nil).merge((settings[:desk] || settings["desk"] || {}).transform_keys(&:to_sym))
      end
    end

    it "leave it out of translation, interpretation, language practice, generation, AutoForge and Live Conversation" do
      off = desks.reject { |_, value| value[:second_opinion] }.keys
      pattern = /\A(Translate|VoiceInterpreter|LanguagePractice|ImageGenerator|VideoGenerator|MusicGenerator|
                    AutoForge|LiveConversation|SecondOpinion)/x
      expect(off.grep_v(pattern)).to be_empty
      expect(off).to include("TranslateOpenAI", "VoiceInterpreterOpenAI", "LanguagePracticeClaude", "ImageGeneratorOpenAI",
                             "VideoGeneratorGemini", "MusicGeneratorGemini", "AutoForgeOpenAI", "LiveConversationOpenAI")
      expect(desks).to include("ChatOpenAI" => include(second_opinion: true))
    end
  end
end

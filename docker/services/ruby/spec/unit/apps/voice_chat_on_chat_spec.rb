# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/mdsl_source"

# Voice Chat is Chat of the same provider, spoken with.
RSpec.describe "Voice Chat, built on Chat" do
  apps = File.expand_path("../../../apps", __dir__)

  Dir[File.join(apps, "voice_chat", "*.mdsl")].each do |file|
    describe File.basename(file, ".mdsl") do
      let(:state) { MdslSource.load(file) }
      let(:chat) { MdslSource.load(file.gsub("voice_chat", "chat")) }

      def tools(state)
        MonadicDSL.tool_entries(state.settings[:tools]).map { |tool| MonadicDSL.tool_name_of(tool) }
      end

      it "speaks first, is spoken to and read aloud, and hides no words" do
        expect(state.features).to include(auto_speech: true, easy_submit: true, initiate_from_assistant: true,
                                          show_thinking: false, anonymize: false)
      end

      it "has the tools of Chat but those of a behavior and of what a chat agreed on, and works by none" do
        expect(tools(state)).to match_array(tools(chat) - %w[write_section update_common_ground])
        expect(state.features.keys).not_to include(:behavior, :behaviors)
      end

      it "is told to answer briefly, in words to be spoken, in place of Chat's introduction" do
        prompt = state.prompts[:initial]
        expect(prompt).to include(VoiceChatPrompt::TALK, ChatPrompt::FILES, ChatPrompt::NOTES)
        expect(prompt).not_to include("emoji", ChatPrompt::GUIDELINES)
      end

      it "starts with the small model at its least effort" do
        model = state.settings[:model]
        expect(model).to include("haiku")
        expect(state.settings[:reasoning_effort])
          .to eq(Monadic::Utils::ModelSpec.get_reasoning_effort_options(model)[:options].first)
      end if file.end_with?("_claude.mdsl")

      it "asks for no more reasoning than the provider's own default, where Chat asks for some" do
        expect(state.settings[:reasoning_effort]).to be_nil
      end if file.match?(/_(deepseek|grok)\.mdsl\z/)

      it "starts with a model of its list" do
        expect(state.settings[:models]).to include(state.settings[:model]) if state.settings[:model]
      end
    end
  end
end

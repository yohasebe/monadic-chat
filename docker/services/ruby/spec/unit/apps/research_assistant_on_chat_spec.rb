# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/mdsl_source"

# Research Assistant is Chat of the same provider, with what research needs.
RSpec.describe "Research Assistant, built on Chat" do
  apps = File.expand_path("../../../apps", __dir__)
  agents = { "openai" => "openai_code_agent", "grok" => "grok_code_agent" }

  Dir[File.join(apps, "research_assistant", "*.mdsl")].each do |file|
    provider = File.basename(file, ".mdsl").delete_prefix("research_assistant_")

    describe provider do
      let(:state) { MdslSource.load(file) }
      let(:chat) { MdslSource.load(file.gsub("research_assistant", "chat")) }
      let(:prompt) { state.prompts[:initial] }

      def tools(state)
        MonadicDSL.tool_entries(state.settings[:tools]).map { |tool| MonadicDSL.tool_name_of(tool) }
      end

      it "has the tools of Chat but those of a behavior and of what a chat agreed on, and what research adds" do
        expect(tools(state)).to include(*(tools(chat) - %w[write_section update_common_ground]), "run_code", "propose_plan",
                                        "dispatch_parallel_tasks", "fetch_text_from_pdf")
        expect(tools(state)).not_to include("write_section")
      end

      it "names in its prompt only tools it has" do
        named = prompt.scan(/`([a-z]+(?:_[a-z]+)+)[`(]/).flatten.uniq
        expect(named - tools(state) - ["saved_as"]).to eq([])
      end

      it "keeps research notes, but with DeepSeek" do
        expect(tools(state).include?("save_research_progress")).to be(provider != "deepseek")
        expect(prompt.include?("save_research_progress")).to be(provider != "deepseek")
      end

      it "has the code agent of its own provider alone" do
        expect(tools(state) & agents.values).to eq([agents[provider]].compact)
      end

      it "hides no words" do
        expect(state.features[:anonymize]).to be(false)
      end

      it "says how much to search only for when it can search" do
        expect(prompt).to include("When you can search the web") unless provider == "deepseek"
      end
    end
  end
end

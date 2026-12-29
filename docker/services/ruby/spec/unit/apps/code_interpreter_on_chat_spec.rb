# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/mdsl_source"

# Code Interpreter is Chat of the same provider, with what running code needs.
RSpec.describe "Code Interpreter, built on Chat" do
  apps = File.expand_path("../../../apps", __dir__)
  agents = { "openai" => "openai_code_agent", "grok" => "grok_code_agent" }

  Dir[File.join(apps, "code_interpreter", "*.mdsl")].each do |file|
    provider = File.basename(file, ".mdsl").delete_prefix("code_interpreter_")

    describe provider do
      let(:state) { MdslSource.load(file) }
      let(:chat) { MdslSource.load(file.gsub("code_interpreter", "chat")) }
      let(:prompt) { state.prompts[:initial] }

      def tools(state)
        MonadicDSL.tool_entries(state.settings[:tools]).map { |tool| MonadicDSL.tool_name_of(tool) }
      end

      it "has the tools of Chat but those of a behavior and of what a chat agreed on, and what running code adds" do
        expect(tools(state)).to include(*(tools(chat) - %w[write_section update_common_ground]), "run_code", "parallel_run_code",
                                        "propose_plan", "report_verification", "fetch_text_from_file")
        expect(tools(state)).not_to include("write_section")
      end

      it "hides no words" do
        expect(state.features[:anonymize]).to be(false)
      end

      it "names in its prompt only tools it has" do
        named = prompt.scan(/`([a-z]+(?:_[a-z]+)+)[`(]/).flatten.uniq
        expect(named - tools(state) - ["saved_as"]).to eq([])
      end

      it "is told to run the code it writes" do
        expect(prompt).to include("call `run_code` in the same reply")
      end

      it "has the code agent of its own provider alone" do
        expect(tools(state) & agents.values).to eq([agents[provider]].compact)
      end
    end
  end
end

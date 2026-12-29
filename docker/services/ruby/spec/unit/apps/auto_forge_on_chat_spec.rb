# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/mdsl_source"

# AutoForge is Chat of the same provider, with a code agent that builds applications.
RSpec.describe "AutoForge, built on Chat" do
  Dir[File.expand_path("../../../apps/auto_forge/*.mdsl", __dir__)].each do |file|
    describe File.basename(file, ".mdsl") do
      let(:state) { MdslSource.load(file) }
      let(:chat) { MdslSource.load(file.gsub("auto_forge", "chat")) }

      def tools(state)
        MonadicDSL.tool_entries(state.settings[:tools]).map { |tool| MonadicDSL.tool_name_of(tool) }
      end

      it "has the tools of Chat but those of a behavior and of what a chat agreed on, and those that build" do
        expect(tools(state)).to include(*(tools(chat) - %w[write_section update_common_ground]), "generate_application", "list_projects",
                                        "add_project_file", "debug_application")
      end

      it "has the calls that wait for the code agent carry a sentence for the user" do
        says = MonadicDSL.tool_entries(state.settings[:tools]).to_h { |tool| [MonadicDSL.tool_name_of(tool), tool.to_s] }
        waiting = %w[generate_application add_project_file]
        expect(MonadicSharedTools::SayFirst::TOOLS).to include(*waiting)
        expect(says.values_at(*waiting)).to all(include(MonadicSharedTools::SayFirst::PARAMETER[:description]))
      end

      it "hides no words, as its code agent is given them" do
        expect(state.features[:anonymize]).to be(false)
      end

      it "names in its prompt only tools it has" do
        named = state.prompts[:initial].scan(/`([a-z]+(?:_[a-z]+)+)[`(]/).flatten.uniq
        expect(named - tools(state) - ["saved_as"]).to eq([])
      end
    end
  end
end

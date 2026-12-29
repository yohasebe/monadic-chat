# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/mdsl_source"

# The diagram apps are Chat of the same provider, with one diagram tool open
# from the start.
RSpec.describe "The diagram apps, built on Chat" do
  apps = File.expand_path("../../../apps", __dir__)
  diagram_tools = {
    "drawio_grapher" => "preview_drawio",
    "mermaid_grapher" => "preview_mermaid",
    "syntax_tree" => "render_syntax_tree",
    "concept_visualizer" => "generate_concept_diagram"
  }

  def tools(state)
    MonadicDSL.tool_entries(state.settings[:tools]).map { |tool| MonadicDSL.tool_name_of(tool) }
  end

  def conditional(state)
    Array(state.settings.dig(:progressive_tools, :conditional)).map { |entry| entry[:name] }
  end

  diagram_tools.each do |app, tool|
    Dir[File.join(apps, app, "*.mdsl")].each do |file|
      describe File.basename(file, ".mdsl") do
        let(:state) { MdslSource.load(file) }
        let(:chat) { MdslSource.load(file.gsub(app, "chat")) }
        let(:prompt) { state.prompts[:initial] }

        it "has the tools of Chat but those of a behavior and of what a chat agreed on" do
          expect(tools(state)).to match_array(tools(chat) - %w[write_section update_common_ground])
        end

        it "has its diagram tool open from the start, which Chat opens when asked" do
          expect(conditional(chat)).to include(tool)
          expect(conditional(state)).not_to include(tool)
          expect(state.settings.dig(:progressive_tools, :always_visible)).to include(tool)
        end

        it "records each tool group once, as it is offered" do
          groups = state.settings[:imported_tool_groups]
          expect(groups.map { |group| group[:name] }.tally.values.uniq).to eq([1])
          own = groups.find { |group| MonadicSharedTools::Registry.tools_for(group[:name]).map(&:name).include?(tool) }
          expect(own).to include(visibility: "always")
          expect(own[:tool_count]).to be_positive
        end

        it "adds its instructions to those of Chat" do
          expect(prompt).to start_with(chat.prompts[:initial].rstrip)
          expect(prompt).to include("`#{tool}`")
        end

        it "names in its prompt only tools it has" do
          named = prompt.scan(/`([a-z]+(?:_[a-z]+)+)[`(]/).flatten.uniq
          expect(named - tools(state) - ["saved_as"]).to eq([])
        end

        it "hides no words" do
          expect(state.features[:anonymize]).to be(false)
        end
      end
    end
  end
end

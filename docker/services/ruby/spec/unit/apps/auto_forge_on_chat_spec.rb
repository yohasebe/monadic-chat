# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/mdsl_source"
require_relative "../../../lib/monadic/work_screen/app_steps"

# AutoForge is Chat of the same provider, with tools that build applications.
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

      it "is read with its own tools by the checks that read definitions as text" do
        expect(MdslSource.own(file).scan(/define_tool "(\w+)"/).flatten)
          .to match_array(%w[generate_application list_projects add_project_file debug_application])
      end

      it "has the calls that carry a whole file begin with a sentence for the user" do
        says = MonadicDSL.tool_entries(state.settings[:tools]).to_h { |tool| [MonadicDSL.tool_name_of(tool), tool.to_s] }
        waiting = %w[generate_application add_project_file]
        expect(MonadicSharedTools::SayFirst::TOOLS).to include(*waiting)
        expect(says.values_at(*waiting)).to all(include(MonadicSharedTools::SayFirst::PARAMETER[:description]))
      end

      it "tells the provider what a step is made of" do
        tool = MonadicDSL.tool_entries(state.settings[:tools]).find { |entry| MonadicDSL.tool_name_of(entry) == "debug_application" }
        sent = JSON.parse(JSON.generate(tool))
        given = (sent["function"] || sent).then { |own| own["parameters"] || own["input_schema"] }
        item = given.dig("properties", "steps", "items")
        expect(given["required"].to_a).not_to include("steps")
        expect(item["required"]).to eq(["action"])
        expect(item["properties"].keys - ["action"]).to match_array(Monadic::WorkScreen::AppSteps::ACTIONS.values.flatten.uniq)
        expect(item.dig("properties", "action", "enum")).to eq(Monadic::WorkScreen::AppSteps::ACTIONS.keys)
        expect(item.dig("properties", "dialog", "enum")).to eq(Monadic::WorkScreen::AppSteps::DIALOGS)
      end

      it "has the provider's own limit of tool rounds" do
        expect(state.features[:max_tool_rounds]).to eq(0)
      end

      it "hides no words, as its files hold them" do
        expect(state.features[:anonymize]).to be(false)
      end

      it "begins with thinking on where the toggle decides whether the model thinks" do
        expect(state.features[:show_thinking]).to be(true) if state.settings[:provider] == "ollama"
      end

      it "names in its prompt only tools it has" do
        named = state.prompts[:initial].scan(/`([a-z]+(?:_[a-z]+)+)[`(]/).flatten.uniq
        expect(named - tools(state) - ["saved_as"]).to eq([])
      end
    end
  end
end

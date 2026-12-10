# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/dsl"

# The DSL includes a shared tool group's module with `include X if defined?(X)`,
# so a module nobody requires is skipped without a word and its tools fail
# when the model calls them. Every registry module must be loaded by dsl.rb.
RSpec.describe MonadicSharedTools::Registry do
  it "has every tool group's module loaded once the DSL is loaded" do
    missing = described_class::TOOL_GROUPS.keys.filter_map do |group|
      name = described_class.module_name_for(group)
      next if name.nil?
      group unless Object.const_defined?(name)
    end
    expect(missing).to be_empty, "modules not loaded for: #{missing.join(', ')}"
  end

  it "tells the model, for each tool that fetches a page, to put nothing else of the conversation into the address" do
    note = Monadic::SharedTools::FetchAddress::NOTE
    expect(note).to include("Put nothing else of the conversation into it")
    registry = described_class.tools_for(:web_search_tools).select { |spec| %w[fetch_web_content tavily_fetch].include?(spec.name) }
    expect(registry.size).to eq(2)
    urls = registry.map { |spec| spec.parameters.find { |param| param[:name] == :url }[:description] }
    [Monadic::SharedTools::TavilyDefinitions::TOOLS, Monadic::SharedTools::DeepSeekSearch::TOOLS].each do |tools|
      fetch = tools.find { |tool| tool[:function][:name].end_with?("_fetch") }
      urls << fetch[:function][:parameters][:properties][:url][:description]
    end
    expect(urls.size).to eq(4)
    expect(urls).to all(end_with(note))
  end
end

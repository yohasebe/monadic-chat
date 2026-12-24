# frozen_string_literal: true

require "spec_helper"

# A tool a model is offered is a method of the app that offers it.
RSpec.describe "The tools each app offers" do
  before(:all) { TestAppLoader.load_all_apps }

  let(:built_in_apps) do
    Dir[File.expand_path("../../../apps/**/*.mdsl", __dir__)].map { |file| File.read(file)[/^app\s+"([^"]+)"/, 1].delete(" ") }
  end

  # request_tool is answered by the conversation loop, not by the app.
  let(:answered_elsewhere) { ["request_tool"] }

  it "are methods of the app" do
    checked = 0
    missing = MonadicApp.subclasses.filter_map do |klass|
      settings = klass.instance_variable_get(:@settings)
      next unless settings && built_in_apps.include?((settings[:app_name] || settings["app_name"]).to_s)

      checked += 1
      names = MonadicDSL.tool_entries(settings[:tools] || settings["tools"]).filter_map { |tool| MonadicDSL.tool_name_of(tool) }
      left = (names - answered_elsewhere).reject { |name| klass.method_defined?(name) }
      "#{klass}: #{left.join(', ')}" if left.any?
    end
    expect(checked).to be > 100
    expect(missing).to eq([])
  end
end

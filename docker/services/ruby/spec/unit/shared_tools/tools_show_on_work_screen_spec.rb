# frozen_string_literal: true

require "shellwords"
require_relative "../../spec_helper"
require_relative "../../../apps/auto_forge/auto_forge_tools"

# What a tool makes is shown in the work screen for the reply (the
# screenshot AutoForge's debug took); the
# result tells the model so, and is as it was when it cannot be shown.
RSpec.describe "Tools that show what they made in the work screen" do
  # The caller of a reply with no chat (as for an MCP call): notebooks are
  # named as given.
  let(:workbench) { Struct.new(:chat_id).new(nil) }
  let(:shown) { [] }
  let(:said) { JSON.generate("status" => "shown_in_work_screen") }

  before do
    allow(MonadicSharedTools::WorkbenchTools).to receive(:show_file) do |path, caller|
      shown << [path, caller]
      said
    end
  end

  describe "AutoForge's debug" do
    let(:output) { "#{JSON.generate(success: true, screenshot: 'debug.png', checked_errors: true, javascript_errors: [{ message: 'x is not defined' }], warnings: [], functionality_tests: [], performance: { loadTime: 12 })}\n" }
    let(:tool) do
      Class.new { include AutoForgeTools }.new.tap { |own| allow(own).to receive(:send_command).and_return(output) }
    end
    let(:page) { AutoForge::Projects::Project.new(name: "App_20260101_000000", path: "/data/App_20260101_000000", main: "index.html") }

    before do
      allow(AutoForge::Projects).to receive(:find).and_return(page)
      allow(Monadic::Utils::SharedPathGuard).to receive(:command_path).and_return("/monadic/data/index.html")
      allow_any_instance_of(AutoForge::PageCheck).to receive(:check_selenium_or_error).and_return(nil)
      allow(MonadicSharedTools::BrowserOwner).to receive(:with_job).and_yield
    end

    it "shows the screenshot in the work screen, and gives what the page did" do
      result = JSON.parse(tool.debug_application(name: "App", workbench: workbench))
      expect(shown).to eq([["debug.png", workbench]])
      expect(result).to include("loaded" => true, "load_ms" => 12, "javascript_errors" => [{ "message" => "x is not defined" }],
                                "screenshot" => { "status" => "shown_in_work_screen" })
    end

    it "says why the screenshot is not in the work screen when it cannot be shown" do
      allow(MonadicSharedTools::WorkbenchTools).to receive(:show_file).and_return("❌ The file was not shown in the work screen: full.")
      expect(JSON.parse(tool.debug_application(name: "App"))["screenshot"]).to start_with("❌ The file was not shown")
    end

    it "does not give an empty list of errors when they could not be read" do
      allow(tool).to receive(:send_command).and_return(JSON.generate(success: true, checked_errors: false, javascript_errors: []))
      expect(JSON.parse(tool.debug_application(name: "App"))).not_to have_key("javascript_errors")
    end

    it "says that the page was not checked when the browser is not there or gives nothing" do
      allow(tool).to receive(:send_command).and_return("Error")
      expect(tool.debug_application(name: "App")).to start_with("❌ The page was not checked")
      allow_any_instance_of(AutoForge::PageCheck).to receive(:check_selenium_or_error).and_return({ error: "No browser.", suggestion: "Start it." })
      expect(tool.debug_application(name: "App")).to include("No browser. Start it.")
    end
  end
end

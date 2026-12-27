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
    let(:tool) { Class.new { include AutoForgeTools }.new }
    let(:debugger) { double("debugger") }
    let(:report) do
      { success: true, screenshot: "auto_forge/App_1/debug.png", javascript_errors: [], warnings: [],
        summary: ["✅ Page loaded successfully"], performance: {}, functionality_tests: [] }
    end

    before do
      tool.instance_variable_set(:@context, {})
      allow(tool).to receive(:resolve_project_context).and_return(success: true, project_name: "App", html_path: "/x/index.html")
      allow(AutoForge::Debugger).to receive(:new).and_return(debugger)
      allow(debugger).to receive(:check_selenium_or_error).and_return(nil)
      allow(debugger).to receive(:debug_html).and_return(report)
    end

    it "shows the screenshot in the work screen and names it, with no image in the chat" do
      result = tool.debug_application({ "spec" => { "name" => "App" } }, workbench: workbench)
      expect(result).to be_a(String)
      expect(shown).to eq([["auto_forge/App_1/debug.png", workbench]])
      expect(result).to include("Screenshot: auto_forge/App_1/debug.png")
      expect(result).to include("shown in the work screen beside the chat")
    end

    it "takes its arguments as keywords too" do
      result = tool.debug_application(spec: { name: "App" }, workbench: workbench)
      expect(result).to include("Screenshot: auto_forge/App_1/debug.png")
      expect(tool).to have_received(:resolve_project_context).with({ spec: { name: "App" } })
    end

    it "says why the screenshot is not in the work screen when it cannot be shown" do
      allow(MonadicSharedTools::WorkbenchTools).to receive(:show_file).and_return("❌ The file was not shown in the work screen: full.")
      result = tool.debug_application(spec: { name: "App" })
      expect(result).to include("❌ The file was not shown in the work screen")
    end
  end
end

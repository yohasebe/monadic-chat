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
    let(:found) { { loaded: true, load_ms: 12, javascript_errors: [{ "message" => "x is not defined" }], screenshot: "debug.png" } }
    let(:check) { instance_double(AutoForge::PageCheck) }
    let(:tool) { Class.new { include AutoForgeTools }.new }
    let(:page) { AutoForge::Projects::Project.new(name: "App_20260101_000000", path: "/data/App_20260101_000000", main: "index.html") }

    before do
      allow(AutoForge::Projects).to receive(:find).and_return(page)
      allow(AutoForge::Projects).to receive_messages(current_chat: { id: "chat" }, relative: "App/index.html", made: nil)
      allow(AutoForge::PageCheck).to receive(:new).and_return(check)
      allow(check).to receive(:call).with("App/index.html", chat: "chat", steps: nil) { found.dup }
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

    it "has the steps done, and nothing when one of them is wrong" do
      allow(check).to receive(:call).with("App/index.html", chat: "chat", steps: [have_attributes(action: "press", target: "Add")]) { found.merge(steps: [{ step: 1 }]) }
      expect(JSON.parse(tool.debug_application(name: "App", steps: [{ "action" => "press", "target" => "Add" }]))["steps"]).to eq([{ "step" => 1 }])
      expect(tool.debug_application(name: "App", steps: [{ "action" => "press" }])).to eq("❌ Step 1 (press) needs target. Nothing was done: give the steps again.")
      expect(check).to have_received(:call).once
    end

    it "leaves out what was not looked at" do
      found.delete(:javascript_errors)
      expect(JSON.parse(tool.debug_application(name: "App"))).not_to have_key("javascript_errors")
    end

    it "says that the page was not checked when it could not be" do
      allow(check).to receive(:call).and_raise(AutoForge::PageCheck::Unavailable, "No browser.")
      expect(tool.debug_application(name: "App")).to eq("❌ The page was not checked: No browser. The application itself is saved.")
    end
  end
end

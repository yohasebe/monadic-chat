# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require_relative "../../../lib/monadic/shared_tools/mermaid"
require_relative "../../../lib/monadic/workspace"

# preview_mermaid with a file name: the code that drew is kept as a .mmd
# file in the chat's folder and shown on the work screen, in the same call.
# Without a name it only checks, as the Mermaid Grapher app uses it.
RSpec.describe MonadicSharedTools::Mermaid::Tools do
  let(:tools) do
    Class.new do
      include MonadicSharedTools::Mermaid::Tools

      attr_accessor :render_error, :screenshot

      def send_command(command:, **)
        if command.include?("--action start") then '{"success": true, "session_id": "wd-preview"}'
        elsif command.include?("--action check_render_error") then render_error
        elsif command.include?("--action full_screenshot") then screenshot || '{"success": true, "screenshot": "browser_1.png"}'
        else '{"success": true}'
        end
      end
    end.new
  end
  let(:owner) { MonadicSharedTools::BrowserOwner }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:workbench) { Struct.new(:chat_id).new(chat) }
  let(:code) { "flowchart TD\n  A[Start] --> B[End]" }
  let(:drawn) { '{"success": true, "render_error": false, "error_text": null}' }

  around do |example|
    Dir.mktmpdir("mermaid-keep-spec") do |dir|
      @data = File.realpath(FileUtils.mkdir_p(File.join(dir, "data")).first)
      @state = File.join(dir, "state")
      example.run
    end
  end

  before do
    allow(Monadic::Utils::Environment).to receive_messages(shared_volume: @data, data_path: @data, state_path: @state)
    owner.reset!
    allow(owner).to receive(:observe).and_return({ sessions: [], max: 3 })
    owner.runner = ->(args, _) { tools.send_command(command: "web_navigator.py #{args.join(' ')}") }
    capture = "conversations/c/work/.browser"
    FileUtils.mkdir_p(File.join(@data, capture))
    File.binwrite(File.join(@data, capture, "browser_1.png"), "png")
    allow(owner).to receive(:capture_dir).and_return(capture)
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    allow(MonadicSharedTools::WorkbenchTools).to receive(:show_file).and_return('{"status":"shown_in_work_screen"}')
    allow(Monadic::Utils::ContainerDependencies).to receive(:start_service_async)
    allow(tools).to receive(:sleep)
    # The check page carries the app's Mermaid; a stand-in keeps this spec off the built assets.
    allow(described_class).to receive(:library).and_return("window.mermaid = { initialize: function () {} };")
    tools.render_error = drawn
  end

  def kept_files
    Dir.glob(File.join(@data, "conversations", "*", "artifacts", "*", "*.mmd"))
  end

  it "keeps the code that drew, shows it, and tells the model where it is" do
    result = tools.preview_mermaid(code: code, filename: "order flow", workbench: workbench)

    expect(result[:success]).to be true
    path = result[:message][%r{conversations/\S+/artifacts/j_[a-z0-9]+/order flow\.mmd}]
    expect(File.read(File.join(@data, path))).to eq("#{code}\n")
    expect(MonadicSharedTools::WorkbenchTools).to have_received(:show_file).with(path, workbench)
    expect(result[:message]).to include("work screen", "do not put its content")
    expect(result[:_image]).to be_a(String)
  end

  it "keeps nothing when the browser drew Mermaid's error" do
    tools.render_error = '{"success": true, "render_error": true, "error_text": "Syntax error in text"}'
    result = JSON.parse(tools.preview_mermaid(code: code, filename: "x", workbench: workbench))

    expect(result["success"]).to be false
    expect(result["error"]).to include("Syntax error in text")
    expect(kept_files).to be_empty
  end

  # Drawn, kept and shown are told apart: a diagram asked for as a file that
  # could not be kept is not a success, and is not drawn again.
  {
    "there is no chat folder to keep it in" => [:run_folder, { and_return: nil }],
    "the file could not be written" => [:keep, { and_raise: Errno::ENOSPC }]
  }.each do |reason, (method, outcome)|
    it "is not a success when #{reason}, and asks for the code in the reply instead" do
      stub = allow(Monadic::Workbench::ChatOutput).to receive(method)
      outcome.key?(:and_raise) ? stub.and_raise(outcome[:and_raise]) : stub.and_return(outcome[:and_return])
      result = JSON.parse(tools.preview_mermaid(code: code, filename: "x", workbench: workbench))

      expect(result["success"]).to be false
      expect(result["error"]).to include("The diagram drew", reason, "Do not call preview_mermaid again", "Mermaid code block")
      expect(result).not_to have_key("_image")
      expect(kept_files).to be_empty
    end
  end

  it "says so when the file is kept but the work screen does not show it" do
    allow(Monadic::Workbench::ChatOutput).to receive(:show).and_return(false)
    result = tools.preview_mermaid(code: code, filename: "x", workbench: workbench)

    expect(result[:success]).to be true
    expect(result[:message]).to include("was saved as", "could not show it")
    expect(kept_files.size).to eq(1)
  end

  it "keeps the file and gives no image when the image of the drawing cannot be made" do
    allow(Monadic::Utils::SharedPathGuard).to receive(:copy_file!).and_raise(Errno::EIO)
    result = tools.preview_mermaid(code: code, filename: "x", workbench: workbench)

    expect(result[:success]).to be true
    expect(result).not_to have_key(:_image)
    expect(result).not_to have_key(:filename)
    expect(kept_files.size).to eq(1)
    expect(tools.preview_mermaid(code: code, workbench: workbench)[:message]).to include("no image of it could be made")
  end

  it "keeps the file and gives no image when no tile of a tall drawing can be copied" do
    tools.screenshot = '{"success": true, "tiled": true, "screenshots": ["tile_1.png", "tile_2.png"]}'
    result = tools.preview_mermaid(code: code, filename: "x", workbench: workbench)

    expect(result[:success]).to be true
    expect(result).not_to have_key(:_image)
    expect(kept_files.size).to eq(1)
    expect(tools.preview_mermaid(code: code, workbench: workbench)[:message]).to include("no image of it could be made")
  end

  it "gives the tiles of a tall drawing that could be copied" do
    File.binwrite(File.join(@data, "conversations/c/work/.browser", "tile_2.png"), "png")
    tools.screenshot = '{"success": true, "tiled": true, "screenshots": ["tile_1.png", "tile_2.png"]}'
    result = tools.preview_mermaid(code: code, workbench: workbench)

    expect(result[:success]).to be true
    expect(Array(result[:_image]).size).to eq(1)
    expect(result[:message]).to include("passed the preview", "1 tiled images")
  end

  it "does not say the drawing passed when the browser could not be asked whether it drew an error" do
    tools.render_error = '{"success": false, "error": "no session"}'
    result = tools.preview_mermaid(code: code, workbench: workbench)

    expect(result[:success]).to be true
    expect(result[:message]).to include("could not be looked at")
    expect(result[:message]).not_to include("passed the preview")
  end

  it "only checks without a file name" do
    result = tools.preview_mermaid(code: code, workbench: workbench)

    expect(result[:success]).to be true
    expect(result[:message]).to include("passed the preview")
    expect(kept_files).to be_empty
    expect(MonadicSharedTools::WorkbenchTools).not_to have_received(:show_file)
  end

  it "refuses a file name with a folder in it before drawing" do
    %w[../x a/b .hidden].each do |name|
      result = JSON.parse(tools.preview_mermaid(code: code, filename: name, workbench: workbench))
      expect(result["success"]).to be(false), name
    end
    expect(kept_files).to be_empty
  end

  it "starts the browser's services when they are not running, and asks to be called again" do
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(false)
    result = JSON.parse(tools.preview_mermaid(code: code, filename: "x", workbench: workbench))

    expect(result["success"]).to be false
    expect(result["error"]).to include("starting", "again")
    expect(Monadic::Utils::ContainerDependencies).to have_received(:start_service_async).with(:selenium, anything)
    expect(Monadic::Utils::ContainerDependencies).to have_received(:start_service_async).with(:python, anything)
    expect(kept_files).to be_empty
  end
end

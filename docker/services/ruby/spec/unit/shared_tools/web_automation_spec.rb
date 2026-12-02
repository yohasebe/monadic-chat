# frozen_string_literal: true

require_relative "../../spec_helper"
require 'fileutils'
require 'tmpdir'
require 'shellwords'
require_relative "../../../lib/monadic/shared_tools/web_automation"

# Minimal stubs for dependencies
module MonadicHelper
end unless defined?(MonadicHelper)

module Monadic
  module Utils
    module SeleniumHelper
    end
  end
end unless defined?(Monadic::Utils::SeleniumHelper)

RSpec.describe "MonadicSharedTools::WebAutomation" do
  let(:test_class) do
    Class.new do
      include MonadicSharedTools::WebAutomation

      # Stub external dependencies
      def check_selenium_or_error
        nil
      end

      attr_accessor :mock_response, :last_command, :commands

      private

      # Private, as in MonadicApp.
      def send_command(command:, container:, **_)
        @last_command = command
        @mock_response || '{"success": true, "session_id": "wd-spec"}'
      end
    end
  end

  let(:app) { test_class.new }
  let(:capture) { "conversations/c/work/.browser" }
  let(:shared) { Dir.mktmpdir("web-automation-") }
  after { FileUtils.rm_rf(shared) }

  # The action tools act on a browser this chat has open (BrowserOwner).
  before do
    owner = MonadicSharedTools::BrowserOwner
    owner.reset!
    allow(owner).to receive(:current_work).and_return(["chat-spec", 0])
    allow(owner).to receive(:observe).and_return({ sessions: [], max: 3 })
    allow(owner).to receive(:start_worker)
    # The navigator in the Python container: what it was asked, and what it
    # answers (the close before a new start goes through it too).
    tool = app
    owner.runner = lambda do |args, _|
      tool.last_command = Shellwords.join(args)
      (tool.commands ||= []) << args
      tool.mock_response || '{"success": true, "session_id": "wd-spec"}'
    end
    # What the navigator saves goes in the chat's capture folder.
    allow(owner).to receive(:capture_dir).and_return(capture)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(shared)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(File.join(shared, ".state"))
    owner.begin_start("chat-spec", 0)
    owner.finish_start("chat-spec", "wd-spec", 0)
  end

  # The start's arguments (the browser starts blank; the address follows).
  def start_args
    app.commands.find { |args| args.include?("start") }
  end

  describe "#start_browser headless parameter normalization" do
    before do
      # Mock successful browser start response
      app.mock_response = JSON.generate({
        success: true,
        session_id: "test-session-123",
        screenshot: "screenshot_001.png",
        page_info: { url: "https://example.com", title: "Example" }
      })
    end

    context "with boolean true (default)" do
      it "passes --headless true to Python" do
        app.start_browser(url: "https://example.com")
        expect(start_args).to include("--headless", "true")
      end

      it "does not include novnc_url in response" do
        result = app.start_browser(url: "https://example.com")
        expect(result).not_to have_key(:novnc_url)
      end

      it "includes headless mode message" do
        result = app.start_browser(url: "https://example.com")
        expect(result[:message]).to include("headless mode")
      end
    end

    context "with boolean false" do
      it "passes --headless false to Python" do
        app.start_browser(url: "https://example.com", headless: false)
        expect(start_args).to include("--headless", "false")
      end

      it "includes novnc_url in response" do
        result = app.start_browser(url: "https://example.com", headless: false)
        expect(result[:novnc_url]).to eq("http://localhost:7900")
      end
    end

    context "with a visible browser that reports where it is" do
      it "passes the desktop geometry on" do
        display = { screen: { width: 1920, height: 1080 }, fits_screen: true }
        app.mock_response = JSON.generate({ success: true, session_id: "s", page_info: {}, display: display })
        result = app.start_browser(url: "https://example.com", headless: false)
        expect(result[:display]).to eq(display)
      end

      it "leaves it out for a headless browser" do
        result = app.start_browser(url: "https://example.com")
        expect(result).not_to have_key(:display)
      end
    end

    context "with string 'false' (LLM may send this)" do
      it "normalizes to headless OFF" do
        app.start_browser(url: "https://example.com", headless: "false")
        expect(start_args).to include("--headless", "false")
      end

      it "includes novnc_url in response" do
        result = app.start_browser(url: "https://example.com", headless: "false")
        expect(result[:novnc_url]).to eq("http://localhost:7900")
      end
    end

    context "with string 'true'" do
      it "normalizes to headless ON" do
        app.start_browser(url: "https://example.com", headless: "true")
        expect(start_args).to include("--headless", "true")
      end

      it "does not include novnc_url" do
        result = app.start_browser(url: "https://example.com", headless: "true")
        expect(result).not_to have_key(:novnc_url)
      end
    end

    context "with nil (parameter omitted)" do
      it "normalizes to headless ON" do
        app.start_browser(url: "https://example.com", headless: nil)
        expect(start_args).to include("--headless", "true")
      end
    end
  end

  describe "#start_browser _image injection" do
    before do
      app.mock_response = JSON.generate({
        success: true,
        session_id: "test-session-123",
        screenshot: "screenshot_001.png",
        page_info: { url: "https://example.com", title: "Example" }
      })
    end

    it "includes _image key when screenshot is present" do
      result = app.start_browser(url: "https://example.com")
      expect(result[:_image]).to eq("#{capture}/screenshot_001.png")
    end

    it "leaves the screenshot out of the chat" do
      result = app.start_browser(url: "https://example.com")
      expect(result).not_to have_key(:gallery_html)
    end
  end

  describe "browser action tools _image injection" do
    before do
      # Initialize browser session state
      app.instance_variable_set(:@browser_action_count, 0)
      app.instance_variable_set(:@browser_last_action, nil)
      app.instance_variable_set(:@browser_consecutive_count, 0)

      app.mock_response = JSON.generate({
        success: true,
        screenshot: "action_screenshot.png",
        page_info: { url: "https://example.com", title: "Example" }
      })
    end

    %i[browser_navigate browser_click browser_type browser_scroll
       browser_press_key browser_back browser_forward].each do |method|
      it "#{method} includes _image in response" do
        args = case method
               when :browser_navigate then { url: "https://example.com" }
               when :browser_click then { selector: "#btn" }
               when :browser_type then { selector: "#input", text: "hello" }
               when :browser_scroll then { direction: "down", amount: 500 }
               when :browser_press_key then { key: "Enter" }
               when :browser_back, :browser_forward then {}
               end

        result = app.send(method, **args)
        expect(result[:_image]).to eq("#{capture}/action_screenshot.png")
      end
    end

    it "browser_screenshot includes _image in response" do
      result = app.browser_screenshot
      expect(result[:_image]).to eq("#{capture}/action_screenshot.png")
    end

    it "browser_select includes _image in response" do
      app.mock_response = JSON.generate({
        success: true,
        screenshot: "select_screenshot.png",
        selected: { value: "opt1" },
        page_info: { url: "https://example.com", title: "Example" }
      })

      result = app.browser_select(selector: "#dropdown", value: "opt1")
      expect(result[:_image]).to eq("#{capture}/select_screenshot.png")
    end
  end

  describe "#annotate_elements" do
    before do
      app.instance_variable_set(:@browser_action_count, 0)
      app.instance_variable_set(:@browser_last_action, nil)
      app.instance_variable_set(:@browser_consecutive_count, 0)
    end

    context "with successful annotation" do
      before do
        app.mock_response = JSON.generate({
          success: true,
          screenshot: "annotated_001.png",
          elements: [
            { index: 1, found: true, selector: "#btn1", tag: "button", text: "Search" },
            { index: 2, found: true, selector: ".nav-link", tag: "a", text: "About" },
            { index: 3, found: false, selector: "#missing" }
          ],
          element_count: 2
        })
      end

      it "includes _image in response" do
        result = app.annotate_elements(selectors: ["#btn1", ".nav-link", "#missing"])
        expect(result[:_image]).to eq("#{capture}/annotated_001.png")
      end

      it "leaves the annotated screenshot out of the chat" do
        result = app.annotate_elements(selectors: ["#btn1", ".nav-link"])
        expect(result).not_to have_key(:gallery_html)
      end

      it "includes element metadata" do
        result = app.annotate_elements(selectors: ["#btn1", ".nav-link", "#missing"])
        expect(result[:elements].length).to eq(3)
        expect(result[:message]).to include("2 elements")
      end

      it "includes actions_remaining" do
        result = app.annotate_elements(selectors: ["#btn1"])
        expect(result[:actions_remaining]).to eq(19)
      end
    end

    context "with action guard" do
      it "counts as a browser action" do
        app.mock_response = JSON.generate({
          success: true, screenshot: "s.png", elements: [], element_count: 0
        })
        app.annotate_elements(selectors: ["#btn"])
        expect(app.instance_variable_get(:@browser_action_count)).to eq(1)
      end

      it "returns error when action limit exceeded" do
        app.instance_variable_set(:@browser_action_count, 20)
        result = app.annotate_elements(selectors: ["#btn"])
        expect(result[:success]).to be false
        expect(result[:error]).to include("Action limit reached")
      end
    end

    it "caps selectors at 9 and passes to Python" do
      app.mock_response = JSON.generate({
        success: true, screenshot: "s.png", elements: [], element_count: 0
      })
      selectors = (1..15).map { |i| "#el#{i}" }
      app.annotate_elements(selectors: selectors)
      # The command should contain a JSON array of max 9 selectors
      cmd = app.last_command
      # Shellwords.escape uses backslash escaping; extract and unescape
      escaped_json = cmd.match(/--selectors\s+(.+)/)[1]
      unescaped_json = Shellwords.shellsplit("x #{escaped_json}")[1]
      parsed_selectors = JSON.parse(unescaped_json)
      expect(parsed_selectors.length).to eq(9)
    end
  end

  describe "#browser_action_guard!" do
    it "allows actions up to MAX_BROWSER_ACTIONS" do
      app.instance_variable_set(:@browser_action_count, 0)
      app.instance_variable_set(:@browser_last_action, nil)
      app.instance_variable_set(:@browser_consecutive_count, 0)
      # Alternate actions to avoid consecutive-same-action limit
      20.times do |i|
        action = i.even? ? "click" : "scroll"
        expect(app.browser_action_guard!(action)).to be_nil
      end
    end

    it "returns error when action limit exceeded" do
      app.instance_variable_set(:@browser_action_count, 20)
      result = app.browser_action_guard!("click")
      expect(result[:success]).to be false
      expect(result[:error]).to include("Action limit reached")
    end

    it "returns error for consecutive same actions exceeding limit" do
      app.instance_variable_set(:@browser_action_count, 0)
      app.instance_variable_set(:@browser_last_action, nil)
      app.instance_variable_set(:@browser_consecutive_count, 0)

      3.times { app.browser_action_guard!("click") }
      result = app.browser_action_guard!("click")
      expect(result[:success]).to be false
      expect(result[:error]).to include("Same action")
    end

    it "resets consecutive count when action changes" do
      app.instance_variable_set(:@browser_action_count, 0)
      app.instance_variable_set(:@browser_last_action, nil)
      app.instance_variable_set(:@browser_consecutive_count, 0)

      3.times { app.browser_action_guard!("click") }
      expect(app.browser_action_guard!("scroll")).to be_nil
    end
  end
end

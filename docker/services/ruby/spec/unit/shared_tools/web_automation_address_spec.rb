# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require_relative "../../spec_helper"
require_relative "../../../lib/monadic/shared_tools/web_automation"
require_relative "../../../lib/monadic/adapters/selenium_helper"

# The addresses the browser tools open: the AI's never local or private,
# the user's never Monadic Chat's own services, each address one argument
# with no shell.
RSpec.describe "MonadicSharedTools::WebAutomation addresses" do
  let(:test_class) do
    Class.new do
      include MonadicSharedTools::WebAutomation

      def check_selenium_or_error
        nil
      end

      attr_accessor :mock_response
    end
  end

  let(:app) { test_class.new }
  let(:owner) { MonadicSharedTools::BrowserOwner }
  let(:guard) { MonadicSharedTools::BrowserGuard }
  let(:shared) { File.realpath(Dir.mktmpdir("web-addresses-")) }
  let(:calls) { [] }

  before do
    owner.reset!
    allow(owner).to receive(:current_work).and_return(["chat-spec", 0])
    allow(owner).to receive(:observe).and_return({ sessions: [], max: 3 })
    allow(owner).to receive(:start_worker)
    allow(owner).to receive(:capture_dir).and_return("capture")
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(shared)
    allow(Monadic::Utils::Environment).to receive(:shared_volume).and_return(shared)
    FileUtils.mkdir_p(File.join(shared, "capture"))
    tool = app
    log = calls
    owner.runner = lambda do |args, _|
      log << args
      tool.mock_response || '{"success": true, "session_id": "wd-spec"}'
    end
    owner.begin_start("chat-spec", 0)
    owner.finish_start("chat-spec", "wd-spec", 0)
    app.instance_variable_set(:@browser_action_count, 0)
  end

  # The action limits count each call; each case here is a first try.
  def fresh!
    app.instance_variable_set(:@browser_action_count, 0)
    app.instance_variable_set(:@browser_last_action, nil)
  end

  after do
    owner.reset!
    Thread.current[:workbench_opener] = nil
    FileUtils.rm_rf(shared)
  end

  let(:local_urls) do
    %w[http://localhost:8080/ http://app.localhost/ http://127.0.0.1./ http://2130706433/ http://0x7f.1/
             http://127.1/ http://192.168.1.1/ http://10.0.0.2/ http://172.16.0.1/ http://169.254.169.254/
             http://100.64.0.1/ http://[::1]/ http://[fd00::1]/ http://[fe80::1]/ http://host.docker.internal/
             http://gateway.docker.internal/ http://selenium_service:4444/ http://monadic-chat-python-container/]
  end

  describe "the AI's tools" do
    it "do not open a local or private address: browser_navigate and start_browser refuse before the browser" do
      local_urls.each do |url|
        fresh!
        expect(app.browser_navigate(url: url)).to include(success: false, error_code: "blocked_address"), url
        expect(app.start_browser(url: url)).to include(success: false, error_code: "blocked_address"), url
      end
      expect(calls).to be_empty
    end

    it "do not capture or fetch one either" do
      local_urls.each do |url|
        expect(app.capture_viewport_screenshots(url: url)).to include(success: false, error_code: "blocked_address")
        expect(app.selenium_fetch(url: url)).to start_with("Error occurred:")
      end
    end

    it "open a public address" do
      app.mock_response = '{"success": true, "page_info": {"url": "https://example.com/"}}'
      expect(app.browser_navigate(url: "https://example.com/")[:success]).to be(true)
      expect(calls.last.first(4)).to eq(["--action", "navigate", "--url", "https://example.com/"])
      expect(calls.last).not_to include("--no-picture")
    end

    it "give an address with shell syntax to the navigator as one argument, or refuse it" do
      expect(Open3).not_to receive(:capture3).with("bash", any_args)
      app.mock_response = '{"success": true}'
      ["https://example.com/a;id", "https://example.com/a|id", "https://example.com/$(id)", "https://example.com/`id`",
       "https://example.com/a\nid", "https://example.com/a'b\"c"].each do |url|
        calls.clear
        fresh!
        result = app.browser_navigate(url: url)
        if calls.empty?
          expect(result[:success]).to be(false), url
        else
          expect(calls.last[calls.last.index("--url") + 1]).to eq(url)
        end
      end
    end

    it "start a browser blank and open the address once the browser is watched" do
      allow(guard).to receive(:required?).and_return(true)
      allow(guard).to receive(:attach).and_return(true)
      allow(guard).to receive(:settle).and_return(true)
      app.mock_response = '{"success": true, "session_id": "wd-new", "page_info": {}}'
      app.start_browser(url: "https://example.com/")
      start = calls.find { |args| args.include?("start") }
      expect(start).not_to include("--url")
      expect(guard).to have_received(:attach).with("chat-spec", "wd-new").ordered
      expect(calls.last).to include("navigate", "https://example.com/")
    end

    it "act on no browser that cannot be watched" do
      allow(guard).to receive(:required?).and_return(true)
      allow(guard).to receive(:attach).and_return(false)
      expect(app.browser_scroll).to include(success: false, error_code: "browser_unavailable")
      expect(calls).to be_empty
    end
  end

  describe "a page stopped while the AI acted" do
    before do
      allow(guard).to receive(:required?).and_return(true)
      allow(guard).to receive(:attach).and_return(true)
      allow(guard).to receive(:settle).and_return(true)
      File.binwrite(File.join(shared, "capture", "shot.png"), "png")
      app.mock_response = '{"success": true, "screenshot": "shot.png", "page_info": {"url": "https://rebind.example/", ' \
                          '"title": "Router admin"}}'
    end

    it "gives nothing of the page: the tool is told blocked_address and the screenshot is removed" do
      allow(guard).to receive(:mark).and_return(0)
      allow(guard).to receive(:blocked_since?).and_return(true)
      result = app.browser_navigate(url: "https://rebind.example/")
      expect(result).to include(success: false, error_code: "blocked_address")
      expect(result.to_s).not_to include("Router admin")
      expect(result).not_to have_key(:_image)
      expect(File.exist?(File.join(shared, "capture", "shot.png"))).to be(false)
    end
  end

  describe "while the browser shows a local page the user opened" do
    before do
      allow(guard).to receive(:required?).and_return(true)
      allow(guard).to receive(:attach).and_return(true)
      allow(guard).to receive(:local_page?).and_return(true)
    end

    it "the AI's tools neither act on it nor read it" do
      %i[browser_screenshot browser_get_page_info browser_scroll browser_back].each do |tool|
        fresh!
        expect(app.public_send(tool)).to include(success: false, error_code: "local_page"), tool.to_s
      end
      expect(app.browser_click(selector: "#a")).to include(error_code: "local_page")
      expect(calls).to be_empty
    end

    it "the user still opens another address there" do
      Thread.current[:workbench_opener] = { tab: "t1", generation: 1 }
      allow(guard).to receive(:settle).and_return(true)
      app.mock_response = '{"success": true, "page_info": {}}'
      expect(app.browser_navigate(url: "http://192.168.1.20/")[:success]).to be(true)
    end
  end

  describe "the user's address bar (workbench_opener)" do
    before { Thread.current[:workbench_opener] = { tab: "t1", generation: 1 } }

    it "opens the computer and the local network" do
      app.mock_response = '{"success": true, "page_info": {}}'
      %w[http://host.docker.internal:8000/ http://192.168.1.10/ http://10.0.0.5:3000/].each do |url|
        fresh!
        expect(app.browser_navigate(url: url)[:success]).to be(true), url
      end
    end

    it "takes no screenshot of the page it opens" do
      allow(guard).to receive(:required?).and_return(true)
      allow(guard).to receive(:attach).and_return(true)
      allow(guard).to receive(:settle).and_return(true)
      app.mock_response = '{"success": true, "session_id": "wd-new", "page_info": {}}'
      expect(app.browser_navigate(url: "https://example.com/")[:success]).to be(true)
      expect(calls.last).to eq(["--action", "navigate", "--url", "https://example.com/", "--managed",
                                "--session-id", "wd-spec", "--no-picture"])
      calls.clear
      fresh!
      app.start_browser(url: "https://example.com/")
      expect(calls.find { |args| args.include?("start") }).not_to include("--no-picture")
      expect(calls.last).to include("navigate", "https://example.com/", "--no-picture")
    end

    it "never opens Monadic Chat's own services" do
      %w[http://localhost:7900/ http://127.0.0.1:4444/ http://vnc.localhost/ http://selenium_service:4444/
         http://monadic-chat-ruby-container:4567/ http://qdrant_service:6333/].each do |url|
        fresh!
        expect(app.browser_navigate(url: url)).to include(success: false, error_code: "blocked_address"), url
      end
      expect(calls).to be_empty
    end
  end
end

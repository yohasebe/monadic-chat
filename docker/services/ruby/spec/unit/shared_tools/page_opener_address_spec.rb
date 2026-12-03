# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require_relative "../../spec_helper"
require_relative "../../../lib/monadic/shared_tools/page_opener"
require_relative "../../../lib/monadic/adapters/selenium_helper"

# The addresses the chat's browser opens: the AI's never local or private,
# the user's never Monadic Chat's own services, each address one argument
# with no shell.
RSpec.describe "MonadicSharedTools::PageOpener addresses" do
  let(:test_class) do
    Class.new do
      include MonadicSharedTools::PageOpener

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

  describe "the AI's opening" do
    it "does not open a local or private address: go_to_page and start_on_page refuse before the browser" do
      local_urls.each do |url|
        expect(app.go_to_page(url: url)).to include(success: false, error_code: "blocked_address"), url
        expect(app.start_on_page(url: url)).to include(success: false, error_code: "blocked_address"), url
      end
      expect(calls).to be_empty
    end

    it "does not fetch one either" do
      local_urls.each do |url|
        expect(app.selenium_fetch(url: url)).to start_with("Error occurred:")
      end
    end

    it "opens a public address, on the chat's own session, with nothing but the address" do
      app.mock_response = '{"success": true, "page_info": {"url": "https://example.com/"}}'
      expect(app.go_to_page(url: "https://example.com/")[:success]).to be(true)
      expect(calls.last).to eq(["--action", "navigate", "--url", "https://example.com/", "--managed",
                                "--session-id", "wd-spec"])
    end

    it "gives an address with shell syntax to the navigator as one argument, or refuse it" do
      expect(Open3).not_to receive(:capture3).with("bash", any_args)
      app.mock_response = '{"success": true}'
      ["https://example.com/a;id", "https://example.com/a|id", "https://example.com/$(id)", "https://example.com/`id`",
       "https://example.com/a\nid", "https://example.com/a'b\"c"].each do |url|
        calls.clear
        result = app.go_to_page(url: url)
        if calls.empty?
          expect(result[:success]).to be(false), url
        else
          expect(calls.last[calls.last.index("--url") + 1]).to eq(url)
        end
      end
    end

    it "starts a browser blank and opens the address once the browser is watched" do
      allow(guard).to receive(:required?).and_return(true)
      allow(guard).to receive(:attach).and_return(true)
      allow(guard).to receive(:settle).and_return(true)
      app.mock_response = '{"success": true, "session_id": "wd-new", "page_info": {}}'
      app.start_on_page(url: "https://example.com/")
      start = calls.find { |args| args.include?("start") }
      expect(start).not_to include("--url")
      expect(guard).to have_received(:attach).with("chat-spec", "wd-new").ordered
      expect(calls.last).to include("navigate", "https://example.com/")
    end

    it "acts on no browser that cannot be watched" do
      allow(guard).to receive(:required?).and_return(true)
      allow(guard).to receive(:attach).and_return(false)
      expect(app.go_to_page(url: "https://example.com/")).to include(success: false, error_code: "browser_unavailable")
      expect(calls).to be_empty
    end
  end

  describe "a page stopped while the AI acted" do
    before do
      allow(guard).to receive(:required?).and_return(true)
      allow(guard).to receive(:attach).and_return(true)
      allow(guard).to receive(:settle).and_return(true)
      app.mock_response = '{"success": true, "page_info": {"url": "https://rebind.example/", "title": "Router admin"}}'
    end

    it "gives nothing of the page: the AI is told blocked_address" do
      allow(guard).to receive(:mark).and_return(0)
      allow(guard).to receive(:blocked_since?).and_return(true)
      result = app.go_to_page(url: "https://rebind.example/")
      expect(result).to include(success: false, error_code: "blocked_address")
      expect(result.to_s).not_to include("Router admin", "rebind")
    end
  end

  describe "while the browser shows a local page the user opened" do
    before do
      allow(guard).to receive(:required?).and_return(true)
      allow(guard).to receive(:attach).and_return(true)
      allow(guard).to receive(:local_page?).and_return(true)
    end

    it "the AI does not open another address there" do
      expect(app.go_to_page(url: "https://example.com/")).to include(success: false, error_code: "local_page")
      expect(calls).to be_empty
    end

    it "the user still opens another address there" do
      Thread.current[:workbench_opener] = { tab: "t1", generation: 1 }
      allow(guard).to receive(:settle).and_return(true)
      app.mock_response = '{"success": true, "page_info": {}}'
      expect(app.go_to_page(url: "http://192.168.1.20/")[:success]).to be(true)
    end
  end

  describe "the user's address bar (workbench_opener)" do
    before { Thread.current[:workbench_opener] = { tab: "t1", generation: 1 } }

    it "opens the computer and the local network" do
      app.mock_response = '{"success": true, "page_info": {}}'
      %w[http://host.docker.internal:8000/ http://192.168.1.10/ http://10.0.0.5:3000/].each do |url|
        expect(app.go_to_page(url: url)[:success]).to be(true), url
      end
    end

    it "opens the page with the same commands as the AI's opening" do
      allow(guard).to receive(:required?).and_return(true)
      allow(guard).to receive(:attach).and_return(true)
      allow(guard).to receive(:settle).and_return(true)
      app.mock_response = '{"success": true, "session_id": "wd-new", "page_info": {}}'
      expect(app.go_to_page(url: "https://example.com/")[:success]).to be(true)
      expect(calls.last).to eq(["--action", "navigate", "--url", "https://example.com/", "--managed",
                                "--session-id", "wd-spec"])
      calls.clear
      app.start_on_page(url: "https://example.com/")
      expect(calls).to include(["--action", "start", "--managed"])
      expect(calls.last).to eq(["--action", "navigate", "--url", "https://example.com/", "--managed",
                                "--session-id", "wd-new"])
    end

    it "never opens Monadic Chat's own services" do
      %w[http://localhost:7900/ http://127.0.0.1:4444/ http://vnc.localhost/ http://selenium_service:4444/
         http://monadic-chat-ruby-container:4567/ http://qdrant_service:6333/].each do |url|
        expect(app.go_to_page(url: url)).to include(success: false, error_code: "blocked_address"), url
      end
      expect(calls).to be_empty
    end
  end
end

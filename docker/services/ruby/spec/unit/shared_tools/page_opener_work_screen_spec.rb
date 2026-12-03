# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require_relative "../../spec_helper"
require_relative "../../../lib/monadic/shared_tools/page_opener"

# Opening a page in the chat's browser, as the work screen shows it: no
# screenshot is taken and nothing is kept in the shared folder.
RSpec.describe "MonadicSharedTools::PageOpener and the work screen" do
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
  let(:root) { Dir.mktmpdir }
  let(:store) { Monadic::Workbench::Store.new(File.join(root, "state", "workbench").tap { |d| FileUtils.mkdir_p(File.dirname(d)) }) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:board) { Monadic::Workbench::Board.for(chat, store: store) }
  let(:owner) { MonadicSharedTools::BrowserOwner }
  let(:request) { Monadic::Workspace::RequestContext.new(chat_id: chat, tab: "t1", generation: 1) }

  before do
    Monadic::Workbench::Board.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    Monadic::Workbench::Board.live = ->(tab) { { "t1" => 1, "t2" => 2 }[tab] }
    owner.reset!
    allow(owner).to receive(:current_work).and_return([chat, Monadic::Workspace::Chats.epoch(chat)])
    allow(owner).to receive(:observe).and_return({ sessions: [], max: 3 })
    allow(owner).to receive(:start_worker)
    # The navigator in the Python container (BrowserOwner.navigator).
    tool = app
    owner.runner = lambda do |args, _|
      next '{"success": true}' if args.include?('stop')

      tool.mock_response || '{"success": true, "session_id": "wd-spec"}'
    end
    # The shared folder: a temporary one, never the user's.
    @shared = File.realpath(FileUtils.mkdir_p(File.join(root, "data")).first)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@shared)
    allow(Monadic::Utils::Environment).to receive(:shared_volume).and_return(@shared)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(File.join(root, "state"))
    # The work screen as start_on_page tells it (a stand-in: each case says
    # what placing the browser does).
    stub_const("Monadic::WorkScreen", Module.new {
      const_set(:FULL_NOTE, "The work screen is full, so this browser is not shown there.")
      def self.browser_opened(_chat) = nil
    })
  end

  after do
    Monadic::Workbench::Board.live = nil
    owner.reset!
    FileUtils.rm_rf(root)
  end

  def open_browser
    epoch = Monadic::Workspace::Chats.epoch(chat)
    owner.begin_start(chat, epoch)
    owner.finish_start(chat, "wd-spec", epoch)
    owner.view(chat).instance
  end

  it "takes no screenshot and leaves nothing in the shared folder, starting or opening" do
    app.mock_response = JSON.generate(success: true, session_id: "wd-new", page_info: { url: "https://example.com" })
    started = Monadic::Workspace::RequestContext.with(request) { app.start_on_page(url: "https://example.com") }
    opened = Monadic::Workspace::RequestContext.with(request) { app.go_to_page(url: "https://example.org") }
    [started, opened].each do |result|
      expect(result).to include(success: true)
      expect(result.keys).to all(satisfy { |key| %i[success page_info work_screen].include?(key) })
    end
    expect(Dir.children(@shared)).to be_empty
  end

  describe "#start_on_page" do
    before do
      app.mock_response = JSON.generate(success: true, session_id: "wd-new", page_info: {})
    end

    it "says the browser is not on a full work screen, not that the user sees it there" do
      allow(Monadic::WorkScreen).to receive(:browser_opened).and_return(:full)
      result = Monadic::Workspace::RequestContext.with(request) { app.start_on_page(url: "https://example.com") }
      expect(result[:work_screen]).to eq(Monadic::WorkScreen::FULL_NOTE)
    end

    it "keeps the page of the browser it replaces before letting that browser go" do
      expect(Monadic::Workbench::PagePictures).to receive(:before_close).with(chat).ordered
      expect(owner).to receive(:release).ordered.and_call_original
      Monadic::Workspace::RequestContext.with(request) { app.start_on_page(url: "https://example.com") }
    end

    # The reply's one address: a second start in the reply is refused before
    # the browser it has is closed; a start that failed gives it back.
    describe "in a reply" do
      before do
        board.begin_reply(request.request_id)
        allow(Monadic::WorkScreen).to receive(:browser_opened).and_return(nil)
      end

      def start = Monadic::Workspace::RequestContext.with(request) { app.start_on_page(url: "https://example.com") }

      it "opens another page in the same reply in place of the browser it has (one browser at a time)" do
        expect(start[:success]).to be(true)
        expect(owner).to receive(:release).and_call_original

        expect(start[:success]).to be(true)
      end

      it "does not start a second browser while one is being started" do
        board.reserve_slot('url', origin: { actor: 'agent', request_id: request.request_id }, epoch: Monadic::Workspace::Chats.epoch(chat))
        refused = start
        expect(refused[:success]).to be(false)
        expect(refused[:error]).to eq("❌ A page is being opened now: use it once it is on the work screen.")
      end

      it "gives the reply's page back when the browser did not start" do
        app.mock_response = JSON.generate(success: false, error: "no")
        expect(start[:success]).to be(false)

        app.mock_response = JSON.generate(success: true, session_id: "wd-new", page_info: {})
        expect(start[:success]).to be(true)
      end

      it "opens a page again in the next reply" do
        expect(start[:success]).to be(true)
        board.end_reply(request.request_id)
        board.begin_reply(request.request_id)
        expect(start[:success]).to be(true)
      end
    end
  end
end

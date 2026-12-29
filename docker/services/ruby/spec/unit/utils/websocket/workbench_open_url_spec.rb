# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/monadic/utils/websocket'

RSpec.describe 'Opening an address on the work screen from the page' do
  let(:host) do
    Class.new do
      include WebSocketHelper
      def sent
        @sent ||= Queue.new
      end

      def send_to_client(_connection, payload)
        sent << payload
      end

      def send_or_broadcast(json, _tab)
        sent << JSON.parse(json)
      end
    end.new
  end
  let(:session) { { chat_id: Monadic::Workspace::Ids.generate(:chat) } }
  let(:opener) { double('page browser host') }
  # The chat's board: the turn's one address is taken there first.
  let(:slots) { double('board', reserve_slot: 'slot-1', release_slot: nil) }

  before do
    Thread.current[:websocket_session_id] = 'tab-open-url'
    allow(Monadic::Workbench::Board).to receive(:for).with(session[:chat_id]).and_return(slots)
    allow(WebSocketHelper).to receive(:page_browser_host).and_return(double(new: opener))
    allow(Monadic::Workbench::UrlFile).to receive(:put).and_return(nil)
  end

  after { Thread.current[:websocket_session_id] = nil }

  def answer
    Timeout.timeout(5) { host.sent.pop }
  end

  it 'opens an http or https address for the tab\'s chat, in a thread of its own' do
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    seen = Queue.new
    allow(opener).to receive(:start_on_page) do |url:|
      seen << [url, Thread.current[:rack_session], Thread.current[:websocket_session_id]]
      { success: true }
    end

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => ' https://example.com/a?b=1 ' }, session)

    expect(answer).to eq('type' => 'workbench_open_url', 'success' => true)
    expect(seen.pop).to eq(['https://example.com/a?b=1', session, 'tab-open-url'])
  end

  it 'counts as newer than an application still to be opened, unless it is refused' do
    owner = MonadicSharedTools::BrowserOwner
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    allow(opener).to receive(:start_on_page).and_return({ success: true })
    number = owner.app_asked(session[:chat_id])

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'example.com' }, session)
    answer
    expect(owner.newest_ask?(session[:chat_id], number)).to be(true)
    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'https://example.com/' }, session)
    answer
    expect(owner.newest_ask?(session[:chat_id], number)).to be(false)
  end

  it 'refuses an address that is not http or https, or is too long, without starting anything' do
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    expect(opener).not_to receive(:start_on_page)

    ['file:///etc/passwd', 'javascript:alert(1)', 'example.com', "https://example.com/#{'a' * 2000}"].each do |url|
      host.send(:handle_ws_workbench_open_url, nil, { 'url' => url }, session)
      expect(answer).to eq('type' => 'workbench_open_url', 'success' => false, 'error' => 'invalid_url')
    end
  end

  it 'never echoes or logs what was typed, also when it is refused' do
    marker = "mk#{SecureRandom.hex(8)}"
    logged = []
    allow(Monadic::Utils::ExtraLogger).to receive(:enabled?).and_return(true)
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |message = nil, &block| logged << (block ? block.call : message).to_s }
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    allow(opener).to receive(:start_on_page).and_raise(RuntimeError, "failed at https://example.com/#{marker}")
    answers = []
    ["javascript:#{marker}", "https://example.com/#{marker}#{'a' * 2000}", "https://example.com/#{marker}"].each do |url|
      host.send(:handle_ws_workbench_open_url, nil, { 'url' => url }, session)
      answers << answer
    end
    expect(answers.map { |a| a['error'] }).to eq(%w[invalid_url invalid_url open_failed])
    expect(JSON.generate(answers)).not_to include(marker)
    expect(logged.join("\n")).not_to include(marker)
  end

  describe 'the Browser button' do
    let(:board) { double('board', reserve_slot: 'slot-1', release_slot: nil, snapshot: { items: [] }) }

    before do
      allow(Monadic::Workbench::Board).to receive(:existing).with(session[:chat_id]).and_return(board)
      allow(Monadic::Workbench::Board).to receive(:for).with(session[:chat_id]).and_return(board)
      allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    end

    it 'opens the page kept when the browser last closed, through the same checks, and says it was restored' do
      allow(board).to receive(:last_page).and_return({ 'url' => 'https://example.com/a?q=1', 'title' => 'A' })
      opened = Queue.new
      allow(opener).to receive(:start_on_page) { |url:| opened << url; { success: true } }
      host.send(:handle_ws_workbench_browser, nil, session)
      expect(answer).to eq('type' => 'workbench_open_url', 'restored' => true, 'success' => true)
      expect(opened.pop).to eq('https://example.com/a?q=1')
      expect(board).to have_received(:reserve_slot).with('url', hash_including(epoch: anything))
    end

    it 'refuses a kept address that is not a web page, and says when none is kept' do
      expect(opener).not_to receive(:start_on_page)
      allow(board).to receive(:last_page).and_return({ 'url' => 'file:///etc/passwd' })
      host.send(:handle_ws_workbench_browser, nil, session)
      expect(answer).to include('success' => false, 'error' => 'invalid_url')
      allow(board).to receive(:last_page).and_return(nil)
      host.send(:handle_ws_workbench_browser, nil, session)
      expect(answer).to eq('type' => 'workbench_browser', 'kept' => false)
    end

    it 'is refused, like an address typed, while a reply runs' do
      allow(board).to receive(:last_page).and_return({ 'url' => 'https://example.com/' })
      allow(board).to receive(:reserve_slot).and_raise(Monadic::Workbench::Board::Refused, Monadic::Workbench::Board::BUSY)
      expect(opener).not_to receive(:start_on_page)
      host.send(:handle_ws_workbench_browser, nil, session)
      expect(answer).to include('success' => false, 'error' => 'replying')
    end
  end

  describe 'a page of the browser\'s drawer' do
    let(:board) { double('board', reserve_slot: 'slot-1', release_slot: nil, snapshot: { items: [] }) }

    before do
      allow(Monadic::Workbench::Board).to receive(:existing).with(session[:chat_id]).and_return(board)
      allow(Monadic::Workbench::Board).to receive(:for).with(session[:chat_id]).and_return(board)
      allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    end

    it 'opens the address kept with it as the user\'s own, checked again now, and never sends it back' do
      allow(board).to receive(:bookmark_href).with('i_page').and_return('https://example.com/a?q=kept')
      opened = Queue.new
      allow(opener).to receive(:start_on_page) do |url:|
        opened << [url, Thread.current[:workbench_opener]]
        { success: true }
      end
      host.send(:handle_ws_workbench_bookmark_open, nil, { 'item_id' => 'i_page' }, session)
      reply = answer
      expect(reply).to eq('type' => 'workbench_open_url', 'bookmark' => true, 'success' => true)
      url, opener_mark = opened.pop
      expect(url).to eq('https://example.com/a?q=kept')
      expect(opener_mark).to include(tab: 'tab-open-url')
      expect(JSON.generate(reply)).not_to include('q=kept')
    end

    it 'says when no address is kept, and opens nothing' do
      expect(opener).not_to receive(:start_on_page)
      allow(board).to receive(:bookmark_href).and_return(nil)
      host.send(:handle_ws_workbench_bookmark_open, nil, { 'item_id' => 'i_page' }, session)
      expect(answer).to eq('type' => 'workbench_open_url', 'bookmark' => true, 'success' => false, 'error' => 'no_address')
      host.send(:handle_ws_workbench_bookmark_open, nil, { 'item_id' => %w[i_page] }, session)
      expect(answer).to include('error' => 'no_address')
    end
  end

  it 'starts the browser\'s containers and says so when the browser is not there yet' do
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(false)
    started = []
    allow(Monadic::Utils::ContainerDependencies).to receive(:start_service_async) { |service, **| started << service }
    expect(opener).not_to receive(:start_on_page)

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'https://example.com' }, session)

    expect(answer).to eq('type' => 'workbench_open_url', 'success' => false, 'error' => 'browser_starting')
    expect(started).to eq(%i[python selenium])
  end

  it 'says the page did not open when the browser could not start' do
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    allow(opener).to receive(:start_on_page).and_return({ success: false, error: 'no' })

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'https://example.com' }, session)

    expect(answer).to eq('type' => 'workbench_open_url', 'success' => false, 'error' => 'open_failed')
  end

  it 'puts a PDF the address serves on the work screen as a file, for the tab, without the browser' do
    connected = session.merge(_ws_generation: 3)
    allow(WebSocketHelper::WORKBENCH_LIVE).to receive(:call).with('tab-open-url').and_return(3)
    expect(opener).not_to receive(:start_on_page)
    expect(Monadic::Workbench::UrlFile).to receive(:put)
      .with('https://example.com/paper.pdf', connected, tab: 'tab-open-url', generation: 3,
                                                      live: WebSocketHelper::WORKBENCH_LIVE)
      .and_return({ 'as_file' => true, 'item_id' => 'i_paper' })

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'https://example.com/paper.pdf' }, connected)

    expect(answer).to eq('type' => 'workbench_open_url', 'as_file' => true, 'item_id' => 'i_paper', 'success' => true)
  end

  it 'says why a PDF was not put on the work screen, without the browser' do
    expect(opener).not_to receive(:start_on_page)
    allow(Monadic::Workbench::UrlFile).to receive(:put).and_raise(Monadic::Workbench::UrlFile::Failed.new('too_large'))

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'https://example.com/big.pdf' }, session)

    expect(answer).to eq('type' => 'workbench_open_url', 'as_file' => true, 'error' => 'too_large', 'success' => false)
  end

  it 'names the browser item of the board when the page opened' do
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    allow(opener).to receive(:start_on_page).and_return({ success: true })
    board = double('board', snapshot: { items: [{ id: 'i_file', kind: 'file' }, { id: 'i_browser', kind: 'browser' }] })
    allow(Monadic::Workbench::Board).to receive(:existing).with(session[:chat_id]).and_return(board)

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'https://example.com' }, session)

    expect(answer).to eq('type' => 'workbench_open_url', 'success' => true, 'item_id' => 'i_browser')
  end

  it 'takes the address for the tab before anything is fetched, and gives it back once the page opened' do
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    allow(opener).to receive(:start_on_page).and_return({ success: true })
    expect(slots).to receive(:reserve_slot)
      .with('url', origin: { actor: :user, source: :panel, tab: 'tab-open-url', generation: nil },
                   epoch: Monadic::Workspace::Chats.epoch(session[:chat_id]))
      .and_return('slot-1')
    expect(slots).to receive(:release_slot).with('url', 'slot-1')

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'https://example.com' }, session)

    expect(answer).to include('success' => true)
  end

  it 'refuses a second address while one is being opened, before anything is fetched' do
    allow(slots).to receive(:reserve_slot)
      .and_raise(Monadic::Workbench::Board::Refused, Monadic::Workbench::Board::URL_USED)
    expect(Monadic::Workbench::UrlFile).not_to receive(:put)
    expect(opener).not_to receive(:start_on_page)

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'https://example.com' }, session)

    expect(answer).to eq('type' => 'workbench_open_url', 'success' => false, 'error' => 'url_used')
  end

  it 'gives the turn\'s address back, by its reservation, when neither a file nor a page was placed' do
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    allow(opener).to receive(:start_on_page).and_return({ success: false, error: 'no' })
    allow(Monadic::Workbench::UrlFile).to receive(:put).and_return(nil)
    expect(slots).to receive(:release_slot).with('url', 'slot-1')

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'https://example.com' }, session)

    expect(answer).to include('success' => false)
  end

  it 'gives it back when a PDF could not be put on the work screen' do
    allow(Monadic::Workbench::UrlFile).to receive(:put).and_raise(Monadic::Workbench::UrlFile::Failed.new('too_large'))
    expect(slots).to receive(:release_slot).with('url', 'slot-1')

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'https://example.com/big.pdf' }, session)

    expect(answer).to include('success' => false, 'error' => 'too_large')
  end

  it 'takes the browser open in Now to the address instead of starting another, as the user\'s' do
    allow(MonadicSharedTools::PageOpener).to receive(:available?).and_return(true)
    live = { id: 'i_browser', kind: 'browser', place: 'current', status: 'open' }
    board = double('board', snapshot: { items: [live] })
    allow(Monadic::Workbench::Board).to receive(:existing).with(session[:chat_id]).and_return(board)
    opener_seen = Queue.new
    expect(opener).not_to receive(:start_on_page)
    allow(opener).to receive(:go_to_page) do |url:|
      opener_seen << [url, Thread.current[:workbench_opener]]
      { success: true }
    end

    host.send(:handle_ws_workbench_open_url, nil, { 'url' => 'https://example.com/next' }, session)

    expect(answer).to eq('type' => 'workbench_open_url', 'success' => true, 'item_id' => 'i_browser')
    expect(opener_seen.pop).to eq(['https://example.com/next', { tab: 'tab-open-url', generation: nil }])
  end

  it 'starts the browser with the browser tools\' own start, on an app object' do
    allow(WebSocketHelper).to receive(:page_browser_host).and_call_original
    built = WebSocketHelper.page_browser_host
    expect(built.ancestors).to include(MonadicApp, MonadicSharedTools::PageOpener)
    expect(built.new).to respond_to(:start_on_page)
  end
end

# frozen_string_literal: true

require_relative '../../spec_helper'
require 'json'
require 'securerandom'
require 'stringio'
require 'tmpdir'
require_relative '../../../lib/monadic/utils/websocket'
require_relative '../../../lib/monadic/work_screen/page_text'

# The main text of the page the chat's browser shows, read when the user asks
# (the browser item's menu), by web_navigator.py's fixed page_text action on
# the same session, under the turns of the user's input; it goes to the page
# only, and nothing of the page is logged.
RSpec.describe Monadic::WorkScreen::PageText do
  let(:owner) { MonadicSharedTools::BrowserOwner }
  let(:operator) { MonadicSharedTools::BrowserOperator }
  let(:chat) { 'chat-page-text' }
  let(:marker) { "mk#{SecureRandom.hex(8)}" }
  let(:runs) { [] }
  let(:logged) { [] }
  let(:answer) { { 'success' => true, 'title' => "#{marker} title", 'url' => "https://example.com/#{marker}?q=1", 'text' => "#{marker} body" } }

  before do
    operator.reset!
    allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
    allow(owner).to receive(:view).with(chat).and_return(owner::View.new(chat, 1, 1, 'wd-1', 'w-1'))
    owner.runner = lambda do |args, timeout|
      runs << [args, timeout]
      JSON.generate(answer)
    end
    allow(Monadic::Utils::ExtraLogger).to receive(:enabled?).and_return(true)
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |message = nil, &block| logged << (block ? block.call : message).to_s }
  end

  after do
    owner.runner = nil
    operator.reset!
  end

  it 'runs only the fixed action, with the length and the session, and shapes the title and address as a look does' do
    expect(described_class.read(chat)).to eq(title: "#{marker} title", url: "https://example.com/#{marker}",
                                             text: "#{marker} body")
    expect(runs).to eq([[['--action', 'page_text', '--limit', '50000', '--managed', '--session-id', 'wd-1'],
                         described_class::LIMIT]])
  end

  it 'is not read when what the browser shows changed before it could be' do
    view = owner::View.new(chat, 1, 1, 'wd-1', 'w-1', nil, 1)
    allow(owner).to receive(:view).with(chat).and_return(view, owner::View.new(chat, 1, 1, 'wd-1', 'w-2', nil, 2))
    expect(described_class.read(chat)).to eq(error: 'unavailable')
    expect(runs).to be_empty
  end

  it 'leaves the run out of the command log' do
    owner.runner = nil
    seen = nil
    allow(Monadic::Shell).to receive(:exec) do |**kw|
      seen = kw
      [JSON.generate(answer), '', instance_double(Process::Status, success?: true)]
    end
    described_class.read(chat)
    expect(seen).to include(container: :python, log: false,
                            argv: ['web_navigator.py', '--action', 'page_text', '--limit', '50000', '--managed',
                                   '--session-id', 'wd-1'])
  end

  it 'keeps a command run with log: false out of the command log' do
    Dir.mktmpdir do |dir|
      log = File.join(dir, 'command.log')
      allow(Monadic::Shell).to receive(:command_log_file).and_return(log)
      allow(Monadic::Utils::Environment).to receive(:rotate_log)
      Monadic::Shell.capture(['sh', '-c', 'printf "%s" "$1"', 'sh', marker], log: false)
      expect(File.exist?(log) ? File.read(log) : '').not_to include(marker)
      Monadic::Shell.capture(['sh', '-c', 'printf "%s" "$1"', 'sh', marker])
      expect(File.read(log)).to include(marker)
    end
  end

  it 'is refused while a reply runs, a tool holds the browser or another action is on it, and where there is no work screen' do
    operator.reply_begins(chat, 'r1')
    expect(described_class.read(chat)).to eq(error: 'replying')
    operator.reply_ends('r1')
    token = operator.reserve(chat)
    expect(described_class.read(chat)).to eq(error: 'browser_busy')
    operator.done(chat, token)
    held = Queue.new
    release = Queue.new
    holder = Thread.new { owner.op_lock(chat).synchronize { held << true; release.pop } }
    held.pop
    expect(described_class.read(chat)).to eq(error: 'browser_busy')
    release << true
    holder.join
    allow(owner).to receive(:view).with(chat).and_return(nil)
    expect(described_class.read(chat)).to eq(error: 'no_browser')
    allow(Monadic::WorkScreen).to receive(:available?).and_return(false)
    expect(described_class.read(chat)).to eq(error: 'unavailable')
    expect(runs).to be_empty
  end

  it 'keeps to its length again, and answers anything else with a fixed reason' do
    answer['text'] = 'x' * (described_class::CHARS + 500)
    expect(described_class.read(chat)[:text].length).to eq(described_class::CHARS)
    answer['text'] = "  \n "
    expect(described_class.read(chat)).to eq(error: 'fetch_empty')
    [{ 'success' => false, 'error_code' => marker }, { 'success' => true, 'text' => [marker] }, marker].each do |bad|
      owner.runner = ->(_, _) { bad.is_a?(String) ? bad : JSON.generate(bad) }
      expect(described_class.read(chat)).to eq(error: 'fetch_failed')
    end
    owner.runner = ->(_, _) { raise Monadic::Shell::TimedOut, marker }
    expect(described_class.read(chat)).to eq(error: 'fetch_failed')
    expect(logged.join("\n")).not_to include(marker)
  end

  # The user's own gesture: any page the user has open there is read.
  it 'reads any page the browser shows, with no address refused' do
    answer['url'] = 'http://host.docker.internal:8080/admin'
    expect(described_class.read(chat)).to include(url: 'http://host.docker.internal:8080/admin')
    answer['url'] = 'http://192.168.1.10/'
    expect(described_class.read(chat)).to include(url: 'http://192.168.1.10/')
  end

  describe 'from the page (WORKBENCH_PAGE_TEXT)' do
    let(:host) do
      Class.new do
        include WebSocketHelper
        def sent = (@sent ||= Queue.new)
        def send_to_client(_connection, payload) = sent << payload
        def send_or_broadcast(json, _tab) = sent << JSON.parse(json)
      end.new
    end
    let(:session) { { chat_id: chat, _ws_generation: 3 } }

    before do
      Thread.current[:websocket_session_id] = 'tab-page-text'
      allow(Monadic::Workbench::Channel).to receive(:chat_id_of).with(session).and_return(chat)
      allow(WebSocketHelper::WORKBENCH_LIVE).to receive(:call).with('tab-page-text').and_return(3)
    end

    after { Thread.current[:websocket_session_id] = nil }

    def reply = Timeout.timeout(5) { host.sent.pop }

    it 'answers this tab with the page\'s title, address and text, which are nowhere else' do
      host.send(:handle_ws_workbench_page_text, nil, { 'message' => 'WORKBENCH_PAGE_TEXT' }, session)
      out = reply
      expect(out).to eq('type' => 'workbench_page_text', 'success' => true, 'title' => "#{marker} title",
                        'url' => "https://example.com/#{marker}", 'text' => "#{marker} body")
      expect(logged.join("\n")).not_to include(marker)
      expect(JSON.generate(session)).not_to include(marker)
    end

    it 'takes a message that names nothing: anything more is refused, and nothing is run' do
      [{ 'message' => 'WORKBENCH_PAGE_TEXT', 'selector' => 'main' }, { 'message' => 'WORKBENCH_PAGE_TEXT', 'script' => 'x' },
       { 'message' => 'WORKBENCH_PAGE_TEXT', 'limit' => 1 }].each do |obj|
        host.send(:handle_ws_workbench_page_text, nil, obj, session)
        expect(reply).to eq('type' => 'workbench_page_text', 'success' => false, 'error' => 'invalid_request')
      end
      expect(runs).to be_empty
    end

    it 'tells a failure by its reason only' do
      owner.runner = ->(_, _) { raise RuntimeError, marker }
      host.send(:handle_ws_workbench_page_text, nil, { 'message' => 'WORKBENCH_PAGE_TEXT' }, session)
      expect(reply).to eq('type' => 'workbench_page_text', 'success' => false, 'error' => 'fetch_failed')
      expect(logged.join("\n")).not_to include(marker)
    end
  end
end

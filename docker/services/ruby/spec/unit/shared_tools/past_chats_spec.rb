# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'securerandom'
require_relative '../../../lib/monadic/utils/websocket'
require_relative '../../../lib/monadic/shared_tools/past_chats'
require_relative '../../../lib/monadic/adapters/base_vendor_helper'

# The past chats as the AI's tools: asked for in a chat not allowed yet,
# and not used after text from outside.
RSpec.describe MonadicSharedTools::PastChats do
  let(:dir) { Dir.mktmpdir('past-chats-spec') }
  let(:store) { Monadic::History::Store.new(File.join(dir, 'history.sqlite3')) }
  let(:consent) { Monadic::HistoryConsent }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:past) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { Monadic::Workspace::Chats::SESSION_KEY => chat, messages: [], parameters: { 'app_name' => 'ChatOpenAI' } } }
  let(:host) { Class.new { include MonadicSharedTools::PastChats::Tools }.new }
  let(:request) { Monadic::Workspace::Ids.generate(:request) }

  around do |example|
    was = Monadic::Consent::Connections.live
    Monadic::Consent::Connections.live = ->(tab, generation, _chat, &block) { tab == 'tab-1' && generation == 1 && (block ? block.call : true) }
    example.run
  ensure
    Monadic::Consent::Connections.live = was
  end

  before do
    consent.clear!
    Monadic::History::Recall.clear!
    Monadic::History::OutsideText.clear!
    stub_const('CONFIG', {})
    stub_const('APPS', { 'ChatOpenAI' => double(settings: { provider: 'openai' }), 'MyOwnChat' => double(settings: { provider: 'openai' }),
                         'MyOwnLocalChat' => double(settings: { provider: 'ollama' }) })
    allow(MonadicDSL::BuiltInApps).to receive(:include?) { |name| name == 'ChatOpenAI' }
    allow(Monadic::History).to receive(:enabled?).and_return(true)
    allow(Monadic::History::Store).to receive(:default).and_return(store)
    data = { 'messages' => [{ 'role' => 'user', 'text' => 'the harbor' }, { 'role' => 'assistant', 'text' => 'a reply' }],
             'parameters' => { 'app_name' => 'ChatOpenAI' } }
    store.save(past, data, app_name: 'ChatOpenAI', headings: ['the harbor', nil], search_text: 'the harbor a reply')
  end

  after do
    store.close
    FileUtils.rm_rf(dir)
  end

  def caller_of(request_id = request, voice: nil)
    Monadic::Workbench::Caller.new(chat_id: chat, epoch: 0, request_id: request_id, session: session, tab: 'tab-1',
                                   generation: 1, voice: voice)
  end

  def allow_by_chip
    host.history_search(query: 'harbor', workbench: caller_of('req_ask'))
    offer = consent.reply_kept(chat_id: chat, request_id: 'req_ask', reply: { 'mid' => 'm1' })
    session[:messages] << { 'mid' => 'm1', 'role' => 'assistant' }
    consent.receive(session, chat_id: chat, offer_id: offer['offer_id'], request_id: 'req_next', message: { 'mid' => 'm2' },
                             tab: 'tab-1', generation: 1)
  end

  it 'takes the model asking by the app as it is now, one of the user too' do
    expect(%w[MyOwnLocalChat MyOwnChat ChatOpenAI].map { |app| described_class.local?({ parameters: { 'app_name' => app } }) })
      .to eq([true, false, false])
  end

  it 'asks the user in place of searching until they press the chip' do
    expect(Monadic::History::Recall).not_to receive(:search)
    expect(host.history_search(query: 'harbor', workbench: caller_of)).to eq(described_class::ASKED)
    expect(consent.reply_kept(chat_id: chat, request_id: request, reply: { 'mid' => 'm1' })).to include('type' => 'history_offer', 'mid' => 'm1')
    expect(consent.allowed?(chat)).to be(false)
    expect(host.history_read(number: 1, workbench: caller_of)).to eq(described_class::NOT_ASKED)
  end

  it 'searches and reads once the chip was pressed, in that chat only' do
    expect(allow_by_chip).not_to be_nil
    expect(consent.allowed?(chat)).to be(true)
    expect(consent.allowed?(past)).to be(false)
    expect(host.history_search(query: 'harbor', workbench: caller_of)).to include('1. the harbor', described_class::DATA)
    expect(host.history_read(number: 1, workbench: caller_of)).to include('User: the harbor', 'AI: a reply', described_class::DATA)
  end

  it 'searches without asking while the setting is on' do
    stub_const('CONFIG', { 'HISTORY_IN_CHATS' => 'true' })
    expect(host.history_search(query: 'harbor', workbench: caller_of)).to include('1. the harbor')
  end

  it 'keeps with the reply which messages of which chat it read, without title or text' do
    stub_const('CONFIG', { 'HISTORY_IN_CHATS' => 'true' })
    host.history_search(query: 'harbor', workbench: caller_of)
    host.history_read(number: 1, workbench: caller_of)
    kept = Monadic::History::Readings.take(request)[:records]
    expect(kept).to eq([{ 'chat_id' => past, 'first' => 1, 'last' => 2 }])
    expect(host.history_read(number: 1, workbench: caller_of)).to eq(described_class::NO_REPLY)
  end

  it 'does not search or read after text from outside, until the next message' do
    stub_const('CONFIG', { 'HISTORY_IN_CHATS' => 'true' })
    host.history_search(query: 'harbor', workbench: caller_of)
    Monadic::History::OutsideText.note(request)
    expect(host.history_search(query: 'harbor', workbench: caller_of)).to eq(described_class::AFTER_OUTSIDE)
    expect(host.history_read(number: 1, workbench: caller_of)).to eq(described_class::AFTER_OUTSIDE)
    expect(host.history_search(query: 'harbor', workbench: caller_of('req_later'))).to include('1. the harbor')
  end

  it 'gives nothing without a reply to a message, or in a voice turn' do
    stub_const('CONFIG', { 'HISTORY_IN_CHATS' => 'true' })
    [nil, caller_of(nil), caller_of(voice: true)].each do |caller|
      expect(host.history_search(query: 'harbor', workbench: caller)).to eq(described_class::NO_REPLY)
    end
  end

  it 'offers the search to ask with, and the reading once allowed; neither where words are kept' do
    expect(described_class.withheld_names(session)).to eq(%w[history_read])
    allow_by_chip
    expect(described_class.withheld_names(session)).to eq([])
    allow(Monadic::Utils::Privacy::Taint).to receive(:allows?).with(chat, :past_chats).and_return(false)
    expect(described_class.withheld_names(session)).to eq(%w[history_search history_read])
    expect(consent.allowed?(chat)).to be(false)
  end

  it 'tells the page the titles of the chats a reply read, and nothing of one removed since' do
    gone = Monadic::Workspace::Ids.generate(:chat)
    session[:messages] << { 'mid' => 'm1', 'role' => 'assistant',
                            'history_readings' => [past, gone, past].map { |id| { 'chat_id' => id, 'first' => 1, 'last' => 2 } } }
    page = Object.new.extend(WebSocketHelper)
    sent = []
    allow(page).to receive(:send_to_client) { |_, message| sent << message }
    page.send(:handle_ws_history_readings, nil, { 'mid' => 'm1' }, session)
    expect(sent.first['chats'].map { |c| c.values_at('chat_id', 'title') }).to eq([[past, 'the harbor'], [nil, nil]])
    expect(sent.to_s).not_to include(gone)
    page.send(:handle_ws_history_readings, nil, { 'mid' => 'm9' }, session)
    expect(sent.size).to eq(1)
  end

  it 'gives a log only the length of what was found or read, on every path that logs a tool result' do
    stub_const('CONFIG', { 'HISTORY_IN_CHATS' => 'true' })
    helper = Class.new { include BaseVendorHelper }.new
    given = [host.history_search(query: 'harbor', workbench: caller_of), host.history_read(number: 1, workbench: caller_of)]
    given.each do |text|
      expect(text).to include('harbor')
      expect(helper.workbench_loggable(text)).to eq("[past chats, #{text.length} characters]")
      expect(helper.workbench_loggable({ 'content' => [{ 'text' => text }] }).to_s).not_to include('harbor')
    end
    lines = Dir.glob(File.expand_path('../../../lib/monadic/adapters/**/*.rb', __dir__)).flat_map { |f| File.readlines(f) }
               .select { |line| line.match?(/(ExtraLogger|DebugHelper|STDERR|puts)/) && line.match?(/\#\{[^}]*\b(function_return|tool_return)\b/) }
    expect(lines).not_to be_empty
    expect(lines.reject { |line| line.include?('workbench_loggable(') || line.match?(/_return[^}]*\.(length|size|class)/) }).to eq([])
  end

  it 'keeps the references with the chat, and only what a reference is' do
    record = { 'chat_id' => past, 'first' => 1, 'last' => 2 }
    session[:messages] = [{ 'role' => 'user', 'text' => 'hi' },
                          { 'role' => 'assistant', 'text' => 'ok', 'history_readings' => [record.merge('title' => 'the harbor'), { 'chat_id' => '../x' }] }]
    messages = Monadic::History::Serializer.payload(session)['messages']
    expect(messages.last['history_readings']).to eq([record])
    expect(messages.first).not_to have_key('history_readings')
  end

  it 'forgets the permission and the searches of a chat that was removed' do
    allow_by_chip
    host.history_search(query: 'harbor', workbench: caller_of)
    consent.forget(chat)
    Monadic::History::Recall.forget(chat)
    expect(consent.allowed?(chat)).to be(false)
    stub_const('CONFIG', { 'HISTORY_IN_CHATS' => 'true' })
    expect(host.history_read(number: 1, workbench: caller_of('req_after'))).to start_with('❌')
  end

  it 'takes any item of a reply that is not text, thinking or a function call as text from outside' do
    outside = Monadic::History::OutsideText
    allow(outside).to receive(:current).and_return('req_x')
    [nil, 'message', 'reasoning', 'function_call'].each { |type| outside.after_item(type) }
    expect(outside.read?('req_x')).to be(false)
    outside.after_item('any_other_call')
    expect(outside.read?('req_x')).to be(true)
  end

  it 'takes what every tool that asks before running code gives as text from outside' do
    outside = Monadic::History::OutsideText
    allow(outside).to receive(:current) { @reply }
    names = Monadic::CodeRunConsent::GROUPS.flat_map { |group| MonadicSharedTools::Registry.tools_for(group.to_sym).map(&:name) }
    expect(names).to include('run_code', 'run_bash_command', 'parallel_run_code')
    missed = names.reject do |name|
      @reply = "req_#{name}"
      outside.after_tool(name)
      outside.read?(@reply)
    end
    expect(missed).to eq([])
  end

  it 'knows every tool that searches or fetches, of all providers, as one that reads text from outside' do
    root = File.expand_path('../../..', __dir__)
    names = Dir.glob(File.join(root, '{lib,apps}/**/*.{rb,mdsl}')).reject { |f| f.include?('/mcp/') }.flat_map do |f|
      File.read(f).scan(/(?:\bname: ?|"name" => |define_tool\(? ?)"([a-z_]+)"/).flatten
    end.uniq
    own = %w[history_search library_search monadic_search_library search_manual fetch_text_from_file fetch_text_from_office
             fetch_text_from_pdf add_search web_search]
    outside = Monadic::History::OutsideText
    seen = names.grep(/(?<!re)search|fetch/).reject { |n| own.include?(n) }
    expect(seen).to include('mistral_web_search', 'deepseek_fetch', 'gemini_web_search', 'tavily_search')
    missed = seen.reject do |name|
      outside.clear!
      allow(outside).to receive(:current).and_return('req_x')
      outside.after_tool(name)
      outside.read?('req_x')
    end
    expect(missed).to eq([])
  end
end

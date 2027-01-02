# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'securerandom'
require_relative '../../../lib/monadic/workspace'
require_relative '../../../lib/monadic/utils/websocket'
require_relative '../../../lib/monadic/utils/container_dependencies'
require_relative '../../../lib/monadic/utils/privacy/presidio_backend'

# The history as the WebSocket handlers write it: through the sync of the
# tab's state, the Privacy Filter toggle and a change of app.
RSpec.describe 'What the handlers write to the history' do
  let(:dir) { Dir.mktmpdir('history-wiring') }
  let(:store) { Monadic::History::Store.new(File.join(dir, 'history.sqlite3')) }
  let(:tab) { "tab-#{SecureRandom.hex(4)}" }
  let(:marker) { "MARK#{SecureRandom.hex(16)}" }
  let(:host) do
    Class.new do
      include WebSocketHelper
      def sent
        @sent ||= []
      end

      def send_to_client(_connection, payload)
        sent << payload
      end
    end.new
  end

  around do |example|
    saved = ENV['MONADIC_HISTORY']
    ENV['MONADIC_HISTORY'] = 'true'
    example.run
  ensure
    store.close
    FileUtils.rm_rf(dir)
    saved ? ENV['MONADIC_HISTORY'] = saved : ENV.delete('MONADIC_HISTORY')
    opened.each { |id, generation| WebSocketHelper.unregister_live_session(id, generation) }
    Thread.current[:websocket_session_id] = nil
    Thread.current[:rack_session] = nil
  end

  before do
    allow(Monadic::History::Store).to receive(:default).and_return(store)
    allow(WebSocketHelper).to receive(:send_to_session)
    allow(Monadic::Utils::ContainerDependencies).to receive(:ensure_services_async)
    Thread.current[:websocket_session_id] = tab
  end

  let(:opened) { [] }

  # The chat open in a tab of its own, as a connection registers it.
  def open_in_tab(session)
    id = "tab-#{SecureRandom.hex(4)}"
    WebSocketHelper.register_live_session(id, session, 1)
    opened << [id, 1]
    id
  end

  def chat_session(text, generation:)
    {
      chat_id: Monadic::Workspace::Ids.generate(:chat), _ws_generation: generation,
      messages: [{ 'mid' => 'm1', 'role' => 'user', 'text' => text }],
      parameters: { 'app_name' => 'ChatOpenAI', 'model' => 'gpt-x' }
    }
  end

  # Two connections of the tab, as a reconnect makes them: the second one
  # claims the tab's state after the first.
  def connect_twice
    [WebSocketHelper.claim_session_state(tab), WebSocketHelper.claim_session_state(tab)]
  end

  def sync(session)
    Thread.current[:rack_session] = session
    host.sync_session_state!
  end

  def stored_bytes
    Dir.glob(File.join(dir, '*')).map { |f| File.binread(f) }.join
  end

  { 'delete' => %w[mids], 'erase' => %w[erased] }.each do |action, (answer)|
    it "keeps a confirmed #{action} through late terminal saves and history resume" do
      generation = WebSocketHelper.claim_session_state(tab)
      sess = chat_session('keep', generation: generation)
      sess[:_history_write] = Mutex.new
      sess[:messages].first['app_name'] = 'ChatOpenAI'
      sess[:messages].first['request_id'] = 'one'
      reply = { 'mid' => 'reply', 'role' => 'assistant', 'text' => marker, 'app_name' => 'ChatOpenAI', 'reply_to' => 'other' }
      sess[:messages] << reply
      WebSocketHelper.register_live_session(tab, sess, generation)
      opened << [tab, generation]
      sync(sess)
      owner = WebSocketHelper.sts_caller(sess, tab: tab, request_id: SecureRandom.hex(12))
      allow(host).to receive(:check_past_messages).and_return({})
      allow(Monadic::Workbench::Channel).to receive(:changed)
      host.handle_delete_message(nil, { 'message' => 'DELETE_PLAN', 'mid' => 'reply' })
      obj = { 'message' => 'DELETE_APPLY', 'action' => action, 'scope' => 'message', 'mid' => 'reply', 'plan' => host.sent.last.fetch('plan') }
      allow(store).to receive(:owner).and_raise(IOError)
      host.handle_delete_message(nil, obj)
      expect(host.sent.last).to include('reason' => 'refused')
      expect(store.get(sess[:chat_id])['payload']['messages'].last['text']).to eq(marker)
      allow(store).to receive(:owner).and_call_original
      host.handle_delete_message(nil, obj)
      expect(host.sent.last).to include('ok' => true)
      expect(host.sent.last[answer].map { |m| m.is_a?(Hash) ? m['mid'] : m }).to eq(['reply'])
      Monadic::Workbench::Terminal.on_late_run.call(owner)
      left = action == 'erase' ? ['keep', Monadic::Workspace::ErasedText::TEXT] : ['keep']
      expect(WebSocketHelper.fetch_session_state(tab)[:messages].map { |m| m['text'] }).to eq(left)
      expect(store.get(sess[:chat_id]).to_json).not_to include(marker)
      restored = {}
      host.send(:put_history_chat, restored, sess[:chat_id], store.get(sess[:chat_id])['payload'])
      expect(restored[:messages].map { |m| m['text'] }).to eq(left)
    end
  end

  it 'does not let a connection that a newer one replaced write its older copy' do
    first, second = connect_twice
    newer = chat_session('newer text', generation: second)
    older = newer.merge(_ws_generation: first, messages: [{ 'mid' => 'm1', 'role' => 'user', 'text' => marker }])
    sync(newer)
    sync(older)
    expect(store.get(newer[:chat_id])['payload']['messages'].map { |m| m['text'] }).to eq(['newer text'])
    expect(stored_bytes).not_to include(marker)
  end

  # The newer connection is in another chat (a Reset), so the store has no
  # row of the older one's chat to compare with: the tab's state says no.
  it 'does not let a replaced connection bring back the chat the tab has left' do
    first, second = connect_twice
    sync(chat_session('the chat the tab is in now', generation: second))
    left = chat_session(marker, generation: first)
    sync(left)
    expect(store.get(left[:chat_id])).to be_nil
    expect(stored_bytes).not_to include(marker)
  end

  it 'does not carry a chat into the next app' do
    session = chat_session(marker, generation: 1)
    sync(session)
    host.send(:handle_ws_reset, session)
    host.send(:handle_ws_update_params, nil, { 'params' => { 'app_name' => 'ChatClaude' } }, session)
    session[:messages] << { 'mid' => 'm2', 'role' => 'user', 'text' => 'first words in the new app' }
    sync(session)

    texts = store.list.map { |row| store.get(row['chat_id'])['payload']['messages'].map { |m| m['text'] } }
    expect(texts).to contain_exactly([marker], ['first words in the new app'])
  end

  describe 'the list, names and removal' do
    it 'lists headings and whether a chat is open, and finds a chat by its words' do
      session = chat_session("plan the trip to #{marker}", generation: 1)
      sync(session)
      allow(WebSocketHelper).to receive(:live_chat_ids).and_return([session[:chat_id]])

      host.send(:handle_ws_history_list, nil, { 'query' => marker })
      reply = host.sent.last
      expect(reply['items'].map { |i| i['chat_id'] }).to eq([session[:chat_id]])
      expect(reply['items'].first).to include('open' => true, 'heading_first' => "plan the trip to #{marker}")
      expect(reply['items'].first.keys).not_to include('payload', 'search_text')

      host.send(:handle_ws_history_list, nil, { 'query' => '%' })
      expect(host.sent.last['items']).to eq([])
    end

    it 'names a chat, and removes it (with its workbench) only when no tab has it open' do
      session = chat_session(marker, generation: 1)
      sync(session)
      host.send(:handle_ws_history_rename, nil, { 'chat_id' => session[:chat_id], 'title' => "  My\ntrip  " })
      expect(store.list.first['title_user']).to eq('My trip')

      # The chat's workbench, with a picture sent with a message.
      workbench = Monadic::Workbench::Store.new(Dir.mktmpdir('history-wiring-workbench'))
      allow(Monadic::Workbench::Store).to receive(:default).and_return(workbench)
      picture = File.join(workbench.chat_dir(session[:chat_id], make: true), 'pictures', "p_#{'a' * 20}.png")
      FileUtils.mkdir_p(File.dirname(picture))
      File.write(picture, 'PNG')

      open_tab = open_in_tab(session)
      host.send(:handle_ws_history_delete, nil, { 'chat_id' => session[:chat_id] })
      expect(host.sent.last).to include('success' => false, 'error' => 'history_chat_open')
      expect(File.exist?(picture)).to be(true)

      WebSocketHelper.unregister_live_session(open_tab, 1)
      host.send(:handle_ws_history_delete, nil, { 'chat_id' => session[:chat_id] })
      expect(host.sent.last).to include('success' => true)
      expect(File.directory?(workbench.chat_dir(session[:chat_id]))).to be(false)
      FileUtils.rm_rf(workbench.root)
      store.close
      expect(stored_bytes).not_to include(marker)
    end

    it 'names the folder a removed chat had in the shared folder, and leaves it there' do
      data = Dir.mktmpdir('history-wiring-data')
      allow(Monadic::Utils::Environment).to receive(:data_path).and_return(data)
      ledger = Monadic::Workspace::Ledger.new(File.join(dir, 'ledger.json'))
      allow(Monadic::Workspace::Ledger).to receive(:default).and_return(ledger)
      with_folder = chat_session('a chat with files', generation: 1).tap { |c| sync(c) }
      without = chat_session('a chat with none', generation: 1).tap { |c| sync(c) }
      folder = Monadic::Workspace::Folders.ensure_for_chat!(with_folder[:chat_id], app_name: 'ChatOpenAI')

      host.send(:handle_ws_history_delete, nil, { 'chat_id' => without[:chat_id] })
      expect(host.sent.last).to include('success' => true)
      expect(host.sent.last).not_to have_key('folders')

      host.send(:handle_ws_history_delete, nil, { 'chat_ids' => [with_folder[:chat_id]] })
      expect(host.sent.last).to include('success' => true, 'folders' => [folder[:relative_dir]])
      expect(host.sent.last['root_id']).to eq(Monadic::Workspace::SharedFolder.root_id)
      expect(File.directory?(folder[:path])).to be(true)
    ensure
      FileUtils.rm_rf(data) if data
    end

    it 'names the folders of chats before they are removed, and changes nothing' do
      data = Dir.mktmpdir('history-wiring-data')
      allow(Monadic::Utils::Environment).to receive(:data_path).and_return(data)
      ledger = Monadic::Workspace::Ledger.new(File.join(dir, 'ledger.json'))
      allow(Monadic::Workspace::Ledger).to receive(:default).and_return(ledger)
      with_folder = chat_session('a chat with files', generation: 1).tap { |c| sync(c) }
      without = chat_session('a chat with none', generation: 1).tap { |c| sync(c) }
      folder = Monadic::Workspace::Folders.ensure_for_chat!(with_folder[:chat_id], app_name: 'ChatOpenAI')

      host.send(:handle_ws_history_folders, nil,
                { 'chat_ids' => [with_folder[:chat_id], without[:chat_id], '../history.sqlite3'] })
      expect(host.sent.last).to include('type' => 'history_folders', 'success' => true,
                                        'chat_ids' => [with_folder[:chat_id], without[:chat_id]],
                                        'folders' => [folder[:relative_dir]])
      expect(host.sent.last['root_id']).to eq(Monadic::Workspace::SharedFolder.root_id)
      expect(File.directory?(folder[:path])).to be(true)
      expect(Monadic::History::Store.default.get(with_folder[:chat_id])).not_to be_nil

      host.send(:handle_ws_history_folders, nil, { 'chat_ids' => [without[:chat_id]] })
      expect(host.sent.last).to include('success' => true, 'folders' => [])

      # As many chats as one removal takes, and no more.
      others = Array.new(WebSocketHelper::HISTORY_DELETE_MAX) { Monadic::Workspace::Ids.generate(:chat) }
      host.send(:handle_ws_history_folders, nil, { 'chat_ids' => others + [with_folder[:chat_id]] })
      expect(host.sent.last['chat_ids']).to eq(others)
      expect(host.sent.last['folders']).to eq([])
    ensure
      FileUtils.rm_rf(data) if data
    end

    it 'names no folder of a chat that was not removed, and none that is not a real folder' do
      data = Dir.mktmpdir('history-wiring-data')
      allow(Monadic::Utils::Environment).to receive(:data_path).and_return(data)
      ledger = Monadic::Workspace::Ledger.new(File.join(dir, 'ledger.json'))
      allow(Monadic::Workspace::Ledger).to receive(:default).and_return(ledger)
      folder_of = ->(chat) { Monadic::Workspace::Folders.ensure_for_chat!(chat[:chat_id], app_name: 'ChatOpenAI') }

      # Open in a tab: not removed.
      open = chat_session('a chat open in a tab', generation: 1).tap { |c| sync(c) }
      folder_of.call(open)
      open_in_tab(open)
      # Not in the history (nothing to remove), with a folder of its own.
      unkept = chat_session('a chat the history does not hold', generation: 1)
      folder_of.call(unkept)
      host.send(:handle_ws_history_delete, nil, { 'chat_ids' => [open[:chat_id], unkept[:chat_id]] })
      expect(host.sent.last['failed'].keys).to eq([open[:chat_id]])
      expect(host.sent.last).not_to have_key('folders')
      host.send(:handle_ws_history_delete, nil, { 'chat_id' => open[:chat_id] })
      expect(host.sent.last).to include('success' => false)
      expect(host.sent.last).not_to have_key('folders')

      # Removed, but its folder is gone, or a link stands in its place.
      gone = chat_session('a chat whose folder is gone', generation: 1).tap { |c| sync(c) }
      FileUtils.rm_rf(folder_of.call(gone)[:path])
      linked = chat_session('a chat whose folder is a link', generation: 1).tap { |c| sync(c) }
      place = folder_of.call(linked)[:path]
      elsewhere = Dir.mktmpdir('history-wiring-elsewhere')
      FileUtils.rm_rf(place)
      File.symlink(elsewhere, place)
      host.send(:handle_ws_history_delete, nil, { 'chat_ids' => [gone[:chat_id], linked[:chat_id]] })
      expect(host.sent.last).to include('success' => true, 'chat_ids' => [gone[:chat_id], linked[:chat_id]])
      expect(host.sent.last).not_to have_key('folders')
    ensure
      FileUtils.rm_rf([data, elsewhere].compact)
    end

    it 'takes only chat ids this server issues' do
      host.send(:handle_ws_history_delete, nil, { 'chat_id' => '../history.sqlite3' })
      expect(host.sent.last).to include('success' => false, 'error' => 'history_not_found')
    end

    it 'tells the chat shown in the asking tab from one open in another window' do
      here = chat_session('shown here', generation: 1)
      sync(here)
      elsewhere = chat_session('shown elsewhere', generation: 1)
      sync(elsewhere)
      allow(WebSocketHelper).to receive(:live_chat_ids).and_return([elsewhere[:chat_id]])

      host.send(:handle_ws_history_list, nil, {}, here)
      items = host.sent.last['items'].to_h { |i| [i['chat_id'], i.slice('open', 'here')] }
      expect(items[here[:chat_id]]).to eq('open' => true, 'here' => true)
      expect(items[elsewhere[:chat_id]]).to eq('open' => true, 'here' => false)
    end

    it 'narrows the list by app and by how long a chat was not used, and names the apps kept' do
      now = Time.now
      old = chat_session('an old chat', generation: 1)
      allow(Time).to receive(:now).and_return(now - (40 * 86_400))
      sync(old)
      recent = chat_session('a recent chat', generation: 1)
      recent[:parameters] = { 'app_name' => 'ChatClaude', 'model' => 'claude-x' }
      allow(Time).to receive(:now).and_return(now)
      sync(recent)

      host.send(:handle_ws_history_list, nil, { 'unused_days' => 30 })
      expect(host.sent.last['items'].map { |i| i['chat_id'] }).to eq([old[:chat_id]])
      expect(host.sent.last).to include('unused_days' => 30, 'apps' => %w[ChatClaude ChatOpenAI])

      host.send(:handle_ws_history_list, nil, { 'app' => 'ChatClaude' })
      expect(host.sent.last['items'].map { |i| i['chat_id'] }).to eq([recent[:chat_id]])

      host.send(:handle_ws_history_list, nil, { 'unused_days' => 12 })
      expect(host.sent.last['unused_days']).to be_nil
      expect(host.sent.last['items'].size).to eq(2)
    end

    it 'removes several chats at once, leaving one open in a window' do
      kept = Array.new(3) { |i| chat_session("chat #{i} #{marker}", generation: 1).tap { |c| sync(c) } }
      open_tab = open_in_tab(kept.last)

      host.send(:handle_ws_history_delete, nil, { 'chat_ids' => kept.map { |c| c[:chat_id] } + ['../x'] })
      reply = host.sent.last
      expect(reply['chat_ids']).to match_array(kept.first(2).map { |c| c[:chat_id] })
      expect(reply['failed']).to eq(kept.last[:chat_id] => 'history_chat_open', '../x' => 'history_not_found')
      expect(store.list.map { |r| r['chat_id'] }).to eq([kept.last[:chat_id]])
      WebSocketHelper.unregister_live_session(open_tab, 1)
    end

    it 'keeps the order of the list when a chat is saved again with no new message' do
      first = chat_session('first chat', generation: 1)
      sync(first)
      later = chat_session('later chat', generation: 1).merge(chat_id: Monadic::Workspace::Ids.generate(:chat))
      allow(Time).to receive(:now).and_return(Time.now + 60)
      sync(later)
      allow(Time).to receive(:now).and_return(Time.now + 120)
      sync(first)
      expect(store.list.map { |r| r['chat_id'] }).to eq([later[:chat_id], first[:chat_id]])
    end
  end

  describe 'resuming a chat' do
    before do
      allow(host).to receive(:prepare_apps_data).and_return({})
      stub_const('APPS', { 'ChatOpenAI' => double(settings: { 'provider' => 'openai' }) })
      allow(MonadicDSL::BuiltInApps).to receive(:include?) { |name| name == 'ChatOpenAI' }
    end

    def resume_in(other_tab, session, chat_id)
      Thread.current[:websocket_session_id] = other_tab
      Thread.current[:rack_session] = session
      obj = { 'chat_id' => chat_id }
      host.send(:handle_ws_history_resume, nil, obj, session, host.send(:history_resume_refusal, obj, session))
      host.sent.last
    end

    def empty_tab_session(other_tab)
      { chat_id: Monadic::Workspace::Ids.generate(:chat), _ws_generation: WebSocketHelper.claim_session_state(other_tab),
        messages: [], parameters: {} }
    end

    it 'continues the chat under its id in another tab, which then is the only one to write it' do
      kept = chat_session(marker, generation: 1)
      sync(kept)
      other_tab = "tab-#{SecureRandom.hex(4)}"
      generation = WebSocketHelper.claim_session_state(other_tab)
      here = { chat_id: Monadic::Workspace::Ids.generate(:chat), _ws_generation: generation,
               messages: [], parameters: { 'ui_language' => 'ja' }, gemini3_last_image: 'left.png' }

      expect(resume_in(other_tab, here, kept[:chat_id])).to include('success' => true)
      expect(here[:chat_id]).to eq(kept[:chat_id])
      expect(here[:messages].map { |m| m['text'] }).to eq([marker])
      expect(here[:parameters]).to include('app_name' => 'ChatOpenAI', 'ui_language' => 'ja', 'auto_speech' => false)
      expect(here).not_to have_key(:gemini3_last_image)

      Thread.current[:websocket_session_id] = tab
      kept[:messages] << { 'mid' => 'm2', 'role' => 'user', 'text' => 'from the old tab' }
      sync(kept)
      expect(store.get(kept[:chat_id])['payload']['messages'].map { |m| m['text'] }).to eq([marker])
      Thread.current[:websocket_session_id] = other_tab
      here[:messages] << { 'mid' => 'm3', 'role' => 'user', 'text' => 'from the new tab' }
      sync(here)
      expect(store.get(kept[:chat_id])['payload']['messages'].map { |m| m['text'] }).to eq([marker, 'from the new tab'])
    end

    # What the page is sent of a chat taken up from the history.
    def shown_again(kept)
      other_tab = "tab-#{SecureRandom.hex(4)}"
      expect(resume_in(other_tab, empty_tab_session(other_tab), kept[:chat_id])).to include('success' => true)
      of = ->(type) { host.sent.reverse.find { |m| m['type'] == type }['content'] }
      [of.call('past_messages'), of.call('parameters')]
    end

    it 'shows a reply that was stopped with its mark, and no other reply' do
      kept = chat_session(marker, generation: 1)
      kept[:messages] << { 'mid' => 'm2', 'role' => 'assistant', 'text' => 'Half of', 'interrupted' => true }
      kept[:messages] << { 'mid' => 'm3', 'role' => 'user', 'text' => 'Go on' }
      kept[:messages] << { 'mid' => 'm4', 'role' => 'assistant', 'text' => 'The rest' }
      sync(kept)
      messages, = shown_again(kept)
      expect(messages.to_h { |m| [m['mid'], m['interrupted']] }).to eq('m1' => nil, 'm2' => true, 'm3' => nil, 'm4' => nil)
    end

    it 'opens a chat of the typed Language Practice in Chat, with all its messages' do
      kept = chat_session(marker, generation: 1)
      kept[:parameters]['app_name'] = 'LanguagePracticeOpenAI'
      kept[:messages].each { |m| m['app_name'] = 'LanguagePracticeOpenAI' }
      kept[:messages] << { 'mid' => 'm2', 'role' => 'assistant', 'text' => 'Good.', 'app_name' => 'LanguagePracticeOpenAI' }
      sync(kept)
      messages, parameters = shown_again(kept)
      expect(parameters['app_name']).to eq('ChatOpenAI')
      expect(messages.map { |m| m['text'] }).to eq([marker, 'Good.'])
    end

    it 'leaves the kept chat of an app that is gone as it was until something is said in it' do
      kept = chat_session(marker, generation: 1)
      kept[:parameters]['app_name'] = 'GoneOpenAI'
      kept[:messages].each { |m| m['app_name'] = 'GoneOpenAI' }
      sync(kept)
      row = -> { store.get(kept[:chat_id])['payload'] }
      before = row.call
      other_tab = "tab-#{SecureRandom.hex(4)}"
      here = empty_tab_session(other_tab)
      expect(resume_in(other_tab, here, kept[:chat_id])).to include('success' => true)
      expect(here[:parameters]['app_name']).to eq('ChatOpenAI')
      sync(here)
      expect(row.call).to eq(before)

      here[:messages] << { 'mid' => 'm2', 'role' => 'user', 'text' => 'Go on', 'app_name' => 'ChatOpenAI' }
      sync(here)
      expect(row.call['parameters']['app_name']).to eq('ChatOpenAI')
      expect(row.call['messages'].last['text']).to eq('Go on')
    end

    it 'keeps the chat of the tab when another cannot be settled' do
      kept = chat_session(marker, generation: 1)
      sync(kept)
      other_tab = "tab-#{SecureRandom.hex(4)}"
      here = empty_tab_session(other_tab)
      here[:messages] << { 'mid' => 'h1', 'role' => 'user', 'text' => 'words here', 'app_name' => 'ChatOpenAI' }
      before = [here[:chat_id], here[:messages].map(&:dup)]
      allow(Monadic::ChatOrigin).to receive(:settle!).and_raise('a fault')
      expect(resume_in(other_tab, here, kept[:chat_id])['success']).not_to be(true)
      expect([here[:chat_id], here[:messages]]).to eq(before)
    end

    # What fails while a chat is opened: before the tab's chat is touched, and after.
    { Monadic::ChatOrigin => :settle!, Monadic::Workbench::Terminal => :replace_from_messages! }.each do |owner, step|
      it "leaves the kept chat as it was when opening it fails at #{step}, also once the tab is back, and opens it the next time" do
        kept = chat_session(marker, generation: 1)
        kept[:parameters]['app_name'] = 'GoneOpenAI'
        kept[:messages].each { |m| m['app_name'] = 'GoneOpenAI' }
        kept[:monadic_state] = { 'GoneOpenAI' => { 'topic' => { 'data' => 'kept', 'version' => 1, 'updated_at' => '2026-01-01T00:00:00Z' } } }
        sync(kept)
        row = -> { store.get(kept[:chat_id])&.fetch('payload') }
        before = row.call
        expect(before).to have_key('monadic_state')
        other_tab = "tab-#{SecureRandom.hex(4)}"
        here = empty_tab_session(other_tab)
        allow(owner).to receive(step).and_raise('a fault')
        expect(resume_in(other_tab, here, kept[:chat_id])['success']).not_to be(true)
        sync(here)
        expect([here[:chat_id] == kept[:chat_id], row.call]).to eq([false, before])

        allow(owner).to receive(step).and_call_original
        expect(resume_in(other_tab, here, kept[:chat_id])).to include('success' => true)
        here[:messages] << { 'mid' => 'm2', 'role' => 'user', 'text' => 'Go on', 'app_name' => 'ChatOpenAI' }
        sync(here)
        expect(row.call['messages'].last['text']).to eq('Go on')
        expect(row.call['monadic_state']).to eq(before['monadic_state'])
      end
    end

    it 'takes the chat from the tab that had it: work begun for it before is no longer admitted' do
      kept = chat_session(marker, generation: 1)
      sync(kept)
      chats = Monadic::Workspace::Chats
      before = chats.epoch(kept[:chat_id])
      other_tab = "tab-#{SecureRandom.hex(4)}"
      here = empty_tab_session(other_tab)

      expect(resume_in(other_tab, here, kept[:chat_id])).to include('success' => true)
      expect(chats.admit_in_epoch(kept[:chat_id], before) { :ran }).to be_nil
      expect(chats.admit_in_epoch(kept[:chat_id], chats.epoch(kept[:chat_id])) { :ran }).to eq(:ran)
    end

    it 'keeps the chat a tab continued after no tab kept it, when the chat is let go of late' do
      kept = chat_session(marker, generation: 1)
      sync(kept)
      chats = Monadic::Workspace::Chats
      let_go = chats.epoch(kept[:chat_id]) # when no tab kept it
      other_tab = "tab-#{SecureRandom.hex(4)}"
      here = empty_tab_session(other_tab)
      expect(resume_in(other_tab, here, kept[:chat_id])).to include('success' => true)
      continued = chats.epoch(kept[:chat_id])

      expect(chats.renew_epoch!(kept[:chat_id], from: let_go)).to be(false)
      expect(chats.epoch(kept[:chat_id])).to eq(continued)
    end

    it 'replaces a chat with words in it without asking' do
      kept = chat_session('kept', generation: 1)
      sync(kept)
      other_tab = "tab-#{SecureRandom.hex(4)}"
      here = { chat_id: Monadic::Workspace::Ids.generate(:chat), _ws_generation: WebSocketHelper.claim_session_state(other_tab),
               messages: [{ 'role' => 'user', 'text' => 'words here' }], parameters: {} }
      expect(resume_in(other_tab, here, kept[:chat_id])).to include('success' => true)
      expect(here[:messages].map { |m| m['text'] }).to eq(['kept'])
    end

    it 'does not resume a chat open in another tab, or touch the chat here' do
      kept = chat_session(marker, generation: 1)
      sync(kept)
      open_in_tab(kept)
      here = { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [{ 'role' => 'user', 'text' => 'mine' }],
               parameters: { 'app_name' => 'ChatClaude' } }
      expect(resume_in("tab-#{SecureRandom.hex(4)}", here, kept[:chat_id])).to include('success' => false, 'error' => 'history_chat_open')
      expect(here[:messages].map { |m| m['text'] }).to eq(['mine'])
    end

    # Between the check and taking the chat, the tab stops what runs for its
    # current chat; another tab cannot take the chat meanwhile, nor remove it.
    it 'lets only one tab take a chat, and removes none while it is being taken' do
      kept = chat_session(marker, generation: 1)
      sync(kept)
      tab_a = "tab-#{SecureRandom.hex(4)}"
      tab_b = "tab-#{SecureRandom.hex(4)}"
      a = empty_tab_session(tab_a)
      b = empty_tab_session(tab_b)
      obj = { 'chat_id' => kept[:chat_id] }

      refusal_a = host.send(:history_resume_refusal, obj, a)
      expect(refusal_a).to be_nil
      expect(host.send(:history_resume_refusal, obj, b)).to eq('history_chat_open')
      host.send(:handle_ws_history_delete, nil, obj)
      expect(host.sent.last).to include('success' => false, 'error' => 'history_chat_open')

      Thread.current[:websocket_session_id] = tab_a
      host.send(:handle_ws_history_resume, nil, obj, a, refusal_a)
      expect(host.sent.last).to include('success' => true)
      expect(store.get(kept[:chat_id])['owner_tab']).to eq(tab_a)
    end

    it 'names the chat asked about when continuing it fails, and only the kind of failure' do
      kept = chat_session(marker, generation: 1)
      sync(kept)
      other_tab = "tab-#{SecureRandom.hex(4)}"
      here = empty_tab_session(other_tab)
      allow(host).to receive(:put_history_chat).and_raise(RuntimeError, "words of #{marker}")
      reply = resume_in(other_tab, here, kept[:chat_id])
      expect(reply).to eq('type' => 'history_resumed', 'success' => false, 'error' => 'history_failed',
                          'chat_id' => kept[:chat_id])
      expect(reply.to_s).not_to include(marker)
    end

    it 'does not take a chat that is not kept, so what runs here goes on' do
      here = empty_tab_session(tab)
      missing = { 'chat_id' => Monadic::Workspace::Ids.generate(:chat) }
      expect(host.send(:history_resume_refusal, missing, here)).to eq('history_not_found')
      expect(WebSocketHelper.reserve_chat(missing['chat_id'])).to be(true)
      WebSocketHelper.release_chat(missing['chat_id'])
    end

    # The tab a chat was taken from neither brings it back on reconnecting
    # nor removes what the new tab keeps of it.
    it 'leaves a chat with the tab that took it' do
      kept = chat_session(marker, generation: 1)
      sync(kept)
      expect(host.send(:history_taken_elsewhere?, kept[:chat_id], tab)).to be(false)
      other_tab = "tab-#{SecureRandom.hex(4)}"
      expect(resume_in(other_tab, empty_tab_session(other_tab), kept[:chat_id])).to include('success' => true)
      expect(host.send(:history_taken_elsewhere?, kept[:chat_id], tab)).to be(true)
      expect(host.send(:history_taken_elsewhere?, kept[:chat_id], other_tab)).to be(false)

      Thread.current[:websocket_session_id] = tab
      kept[:messages] = []
      sync(kept)
      expect(store.get(kept[:chat_id])).to include('owner_tab' => other_tab)
      kept[:messages] = [{ 'mid' => 'm9', 'role' => 'user', 'text' => 'from the old tab' }]
      sync(kept)
      expect(store.get(kept[:chat_id])).to include('owner_tab' => other_tab)
      expect(store.get(kept[:chat_id])['payload']['messages'].map { |m| m['text'] }).to eq([marker])
    end

    it 'writes a removed text after a late terminal save that was under way' do
      generation = WebSocketHelper.claim_session_state(tab)
      sess = chat_session('keep', generation: generation)
      sess[:_history_write] = Mutex.new
      sess[:messages].first['app_name'] = 'ChatOpenAI'
      reply = { 'mid' => 'reply', 'role' => 'assistant', 'text' => marker, 'app_name' => 'ChatOpenAI' }
      sess[:messages] << reply
      WebSocketHelper.register_live_session(tab, sess, generation)
      opened << [tab, generation]
      allow(host).to receive(:check_past_messages).and_return({})
      allow(Monadic::Workbench::Channel).to receive(:changed)
      owner = WebSocketHelper.sts_caller(sess, tab: tab, request_id: SecureRandom.hex(12))
      Monadic::Workbench::Terminal.seal(sess, owner.request_id, reply)
      Thread.current[:rack_session] = sess
      host.handle_delete_message(nil, { 'message' => 'DELETE_PLAN', 'mid' => 'reply' })
      plan = host.sent.last.fetch('plan')

      entered = Queue.new
      main = Thread.current
      allow(store).to receive(:save).and_wrap_original do |original, *args, **kw|
        unless Thread.current == main
          entered << true
          sleep 0.3
        end
        original.call(*args, **kw)
      end
      late = Thread.new do
        Monadic::Workbench::Terminal.record(owner, tool: 'run_code', input: 'x', folder: '', output: 'late output')
      end
      entered.pop
      host.handle_delete_message(nil, { 'message' => 'DELETE_APPLY', 'mid' => 'reply', 'action' => 'erase', 'scope' => 'message', 'plan' => plan })
      late.join
      expect(host.sent.last).to include('ok' => true)
      expect(store.get(sess[:chat_id])['payload'].to_json).not_to include(marker, 'late output')
    end

    it 'keeps the history lock of the connection when the chat is replaced' do
      lock = Mutex.new
      sess = chat_session('old', generation: 1).merge(_history_write: lock)
      expect(Monadic::Workspace::Chats.chat_state(sess)).not_to have_key(:_history_write)
      Monadic::Workspace::Chats.clear_chat_state!(sess)
      expect(sess[:_history_write]).to equal(lock)
    end
  end
end

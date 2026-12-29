# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/utils/websocket'
require_relative '../../../lib/monadic/shared_tools/python_execution'
require_relative '../../../lib/monadic/workbench/caller'
require_relative '../../../lib/monadic/utils/websocket/message_editor'
require_relative '../../../lib/monadic/utils/websocket/privacy_handler'
require_relative '../../../lib/monadic/utils/websocket/taint_handler'
require_relative '../../../lib/monadic/library/turn_segmenter'
require_relative '../../../lib/monadic/adapters/base_vendor_helper'

RSpec.describe Monadic::Workbench::Terminal, 'saved runs' do
  let(:terminal) { described_class }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:request) { SecureRandom.hex(12) }
  let(:source) do
    Monadic::Workbench::Caller.new(chat_id: chat, epoch: Monadic::Workspace::Chats.epoch(chat), request_id: request)
  end
  let(:sentinel) { SecureRandom.hex(18) }
  let(:run) { { 'tool' => 'run_code', 'input' => 'print(1)', 'output' => sentinel, 'seq' => 1 } }
  let(:reply) { { 'role' => 'assistant', 'text' => 'Done', 'mid' => 'a', 'workbench_runs' => [run] } }
  let(:session) do
    { chat_id: chat, parameters: {}, messages: [{ 'role' => 'user', 'mid' => 'u', 'text' => 'Go' }, reply] }
  end
  let(:socket) { Class.new { include WebSocketHelper }.new }
  let(:history) { Monadic::History::Store.default }

  before do
    allow(Monadic::Workbench::Channel).to receive(:changed)
    allow(Monadic::History).to receive(:enabled?).and_return(true)
  end

  after do
    terminal.forget(chat)
    Monadic::Utils::Privacy::Taint::LOCK.synchronize { Monadic::Utils::Privacy::Taint::CHATS.delete(chat) }
  end

  def record(output, owner = source)
    terminal.record(owner, tool: 'run_code', input: 'x', folder: '', output: output)
  end

  def export(options = {})
    answer = nil
    allow(socket).to receive(:send_to_client) { |_, data| answer = data }
    socket.send(:handle_ws_privacy_export, nil, session, options)
    expect(answer['type']).to eq('privacy_export_data')
    JSON.parse(Base64.strict_decode64(answer.fetch('content_base64')))
  end

  it 'accepts only flat run fields and clips each part' do
    raw = run.merge('id' => 'old', 'asker' => {}, 'request_id' => request, 'other' => 1,
                    'input' => 'i' * 16_001, 'output' => 'o' * 32_001, 'command' => 'c' * 201,
                    'at' => 'bad', 'folder' => 'f' * 600)
    valid = terminal.clean_runs([nil, 1, run.merge('input' => []), run.merge('tool' => 'other'),
                                 run.merge('output' => {}), raw, run.merge('output' => "x\n" * 401)])
    expect(valid.size).to eq(2)
    expect(valid.first).to eq('tool' => 'run_code', 'seq' => 1, 'command' => 'c' * 200,
                              'input' => 'i' * 16_000, 'output' => 'o' * 32_000,
                              'folder' => 'f' * terminal::FOLDER_CHARS, 'truncated' => true, 'input_truncated' => true)
    expect(valid.last['output']).to eq("x\n" * 400)
    expect(terminal.clean_runs(valid)).to eq(valid)
  end

  it 'bounds an imported chat, repairs duplicate ids and removes controls and secrets' do
    stub_const('CONFIG', { 'SPEC_API_KEY' => sentinel })
    reply['mid'] = 'u'
    reply['workbench_installed'] = 'true'
    reply['workbench_runs'] = Array.new(10_000) { |i| run.merge('seq' => i + 1, 'output' => i.to_s) }
    reply['workbench_runs'].last.merge!('output' => "\e[31mred\a#{sentinel}", 'input' => 'a' * 20_000)
    terminal.replace_from_messages!(session)
    expect(reply['mid']).not_to eq('u')
    expect(reply).not_to have_key('workbench_installed')
    expect(reply['workbench_runs'].size).to eq(50)
    expect(reply['workbench_runs_omitted']).to eq(9950)
    expect(terminal.runs(chat).last['output']).to eq('red[redacted]')
    expect(terminal.runs(chat).last['input'].size).to eq(16_000)
  end

  it 'redacts a newly known secret on export and history reopen and expires old marks' do
    terminal.replace_from_messages!(session)
    old = terminal.runs(chat).first['id']
    Monadic::History.record(session)
    expect(export.to_json).to include(sentinel)
    stub_const('CONFIG', { 'SPEC_API_KEY' => sentinel })
    expect(export.to_json).not_to include(sentinel)
    session[:messages] = history.get(chat)['payload']['messages']
    terminal.replace_from_messages!(session)
    expect(terminal.run(chat, old)).to be_nil
    expect(terminal.runs(chat).first['output']).to eq('[redacted]')
  end

  it 'keeps only known installation managers through history, export, import and display' do
    run.merge!('tool' => 'lib_installer', 'packager' => 'apt')
    session[:parameters]['app_name'] = 'ChatOpenAI'
    session[:messages].each { |m| m['app_name'] = 'ChatOpenAI' }
    Monadic::History.record(session)
    restored = {}
    socket.send(:put_history_chat, restored, chat, history.get(chat)['payload'])
    [restored[:messages], export.fetch('messages')].each do |messages|
      terminal.normalize!(messages)
      saved = messages.last.fetch('workbench_runs').first
      expect(terminal.shown(saved)['packager']).to eq('apt')
    end
    [nil, 'unknown'].each do |value|
      expect(terminal.clean_runs([run.merge('packager' => value)]).first).not_to have_key('packager')
    end
  end

  it 'plans from restored history and exported attempts but not from masked messages' do
    session[:parameters]['app_name'] = 'ChatOpenAI'
    reply['workbench_installed'] = true
    session[:messages] << { 'role' => 'user', 'mid' => 'last', 'text' => 'Next' }
    session[:messages].each { |m| m['app_name'] = 'ChatOpenAI' }
    Monadic::History.record(session)
    restored = {}
    socket.send(:put_history_chat, restored, chat, history.get(chat)['payload'])
    range = Monadic::Workspace::TurnRange
    expect(range.plan(restored, 'a')[:restricted]).to be(true)
    [export, export('include_terminal' => false), export('content' => 'masked')].each_with_index do |file, index|
      messages = file.fetch('messages')
      terminal.normalize!(messages)
      expect(range.plan(session.merge(messages: messages), 'a')[:restricted]).to eq(index.zero?)
    end
  end

  it 'excludes terminal data when masked, disabled or tainted even with stale messages' do
    reply.merge!('workbench_installed' => true, 'workbench_runs_omitted' => 2)
    expect(export['messages'].last).to include('workbench_runs_omitted' => 2)
    expect(export('content' => 'masked').to_json).not_to include('workbench_runs', sentinel)
    expect(export('include_terminal' => false).to_json).not_to include('workbench_runs', sentinel)
    Monadic::Utils::Privacy::Taint.taint!(session)
    expect(export('include_terminal' => true).to_json).not_to include('workbench_runs', sentinel)
    expect(reply['workbench_runs']).not_to be_empty
  end

  it 'keeps runs inside the encrypted payload and out of its header' do
    passphrase = SecureRandom.hex(20)
    envelope = export('encrypt' => true, 'passphrase' => passphrase)
    plain = Monadic::Utils::Privacy::ExportCipher.decrypt(envelope: envelope, passphrase: passphrase)
    expect(plain).to include(sentinel)
    expect(envelope.fetch('header').to_json).not_to include('workbench_runs', 'run_code', sentinel)
    terminal.strip_messages!([reply])
    expected = socket.send(:privacy_export_header, '', session[:messages])
    expect(envelope['header'].except('created_at')).to eq(expected.except('created_at'))
  end

  it 'removes runs from messages, history and memory when hiding starts' do
    terminal.replace_from_messages!(session)
    record('pending')
    Monadic::History.record(session)
    expect(history.get(chat).to_json).to include(sentinel)
    allow(socket).to receive(:stop_reading_and_dictation)
    socket.send(:taint_chat!, nil, session)
    expect(history.get(chat)).to be_nil
    expect(record('late')).to be(false)
    terminal.seal(session, request, reply)
    expect(session[:messages].to_json).not_to include('workbench_runs')
    expect(terminal.runs(chat)).to be_empty
  end

  it 'strips all three fields on a tainted import' do
    reply.merge!(workbench_installed: true, workbench_runs_omitted: 2)
    Monadic::Utils::Privacy::Taint.taint!(session)
    terminal.replace_from_messages!(session)
    expect(reply.keys & terminal::KEYS).to be_empty
    expect(terminal.runs(chat)).to be_empty
  end

  %w[delete erase edit].each do |action|
    it "clears runs and marks on reply #{action} while another request runs" do
      terminal.replace_from_messages!(session)
      old = terminal.runs(chat).first['id']
      record('pending')
      Monadic::History.record(session)
      previous = Thread.current[:rack_session]
      Thread.current[:rack_session] = session
      session[:parameters]['app_name'] = 'ChatOpenAI'
      session[:messages].each { |m| m['app_name'] = 'ChatOpenAI' }
      allow(WebSocketHelper).to receive(:while_live).and_yield
      allow(socket).to receive(:sync_session_state!) { Monadic::History.record(session) }
      allow(socket).to receive(:send_or_broadcast)
      allow(socket).to receive(:check_past_messages).and_return({})
      allow(socket).to receive(:prepare_filtered_messages).and_return([])
      allow(socket).to receive(:update_message_status_after_edit)
      allow(Monadic::TurnState::Notes).to receive(:refresh)
      plan = Monadic::Workspace::TurnRange.plan(session, 'a')
      apply = { 'message' => 'DELETE_APPLY', 'action' => action, 'scope' => 'turn', 'plan' => plan[:plan] }
      apply = { 'content' => 'Updated' } if action == 'edit'
      socket.send("handle_#{action == 'edit' ? 'edit' : 'delete'}_message", nil, { 'mid' => 'a' }.merge(apply))
      expect(history.get(chat).to_json).not_to include(sentinel)
      expect(terminal.run(chat, old)).to be_nil
      expect(terminal.runs(chat).map { |item| item['output'] }).to eq(['pending'])
    ensure
      Thread.current[:rack_session] = previous
    end
  end

  it 'keeps stored output out of provider and page messages without changing the reply' do
    helper = Class.new { include BaseVendorHelper }.new
    expect(helper.send(:model_facing_context, [reply]).to_json).not_to include(sentinel)
    expect(terminal.page([reply]).to_json).not_to include(sentinel)
    expect(reply.to_json).to include(sentinel)
  end

  it 'indexes only conversational text for history search and library turns' do
    payload = Monadic::History::Serializer.payload(session)
    expect(payload.to_json).to include(sentinel)
    expect(Monadic::History::Serializer.search_text(payload)).to eq("Go\nDone")
    turns = Monadic::Library::TurnSegmenter.segment(payload)
    expect(turns.map { |turn| turn[:text] }).to eq(%w[Go Done])
    expect(turns.to_json).not_to include(sentinel)
  end

  it 'counts pending and chat drops once and retains install attempts through export and import' do
    reply.delete('workbench_runs')
    terminal.installing(source)
    51.times { |i| record(i.to_s) }
    terminal.seal(session, request, reply)
    expect(reply['workbench_runs_omitted']).to eq(1)
    next_reply = { 'role' => 'assistant', 'mid' => 'b', 'text' => 'Next' }
    session[:messages] << next_reply
    owner = source.dup
    owner.request_id = SecureRandom.hex(12)
    4.times { record('y' * 32_000, owner) }
    expect(terminal.runs(chat).size).to eq(3)
    terminal.seal(session, owner.request_id, next_reply)
    expect(reply).not_to have_key('workbench_runs')
    session[:messages] = export['messages']
    terminal.replace_from_messages!(session)
    expect(session[:messages][1]).to include('workbench_installed' => true, 'workbench_runs_omitted' => 51)
    expect(session[:messages].last['workbench_runs_omitted']).to eq(1)
    expect(terminal.runs(chat).size).to eq(3)
  end

  it 'keeps open requests across cache eviction and rejects closed and stale work' do
    reply.delete('workbench_runs')
    record('kept')
    others = Array.new(terminal::CHATS + 1) { Monadic::Workspace::Ids.generate(:chat) }
    others.each { |id| terminal.replace_from_messages!({ chat_id: id, messages: [] }) }
    terminal.seal(session, request, reply)
    expect(reply['workbench_runs'].first['output']).to eq('kept')
    expect(record('late')).to be(false)
    other = source.dup
    other.request_id = SecureRandom.hex(12)
    record('cancelled', other)
    terminal.close(other.request_id)
    expect(record('late', other)).to be(false)
    other.request_id = SecureRandom.hex(12)
    record('stale', other)
    Monadic::Workspace::Chats.renew_epoch!(chat)
    terminal.replace_from_messages!(session)
    expect(record('old', other)).to be(false)
    expect(terminal.runs(chat).size).to eq(1)
  ensure
    others&.each { |id| terminal.forget(id) }
  end

  it 'folds live fragments in record order and preserves surviving marks until reconnect' do
    reply.merge!('workbench_runs_omitted' => 1, 'workbench_runs' => [run.merge('seq' => 2)])
    fragment = reply.merge('mid' => 'b', 'workbench_installed' => true, 'workbench_runs' => [run])
    session[:messages] << fragment
    terminal.replace_from_messages!(session)
    ids = terminal.runs(chat).map { |item| item['id'] }
    terminal.fold!(reply, session[:messages].pop)
    terminal.changed!(session)
    expect(terminal.runs(chat).map { |item| item['id'] }).to eq(ids)
    expect(terminal.runs(chat).map { |item| item['mid'] }.uniq).to eq(['a'])
    terminal.replace_from_messages!(session)
    expect(terminal.runs(chat).map { |item| item['seq'] }).to eq([1, 2])
    expect(reply).to include('workbench_installed' => true, 'workbench_runs_omitted' => 2)
    allow(terminal).to receive(:available_for_session?).and_return(true)
    expect(terminal.past(session, 'u')['runs']).to be_empty
    expect(terminal.past(session, 'a')['runs'].size).to eq(2)
    expect(terminal.past(session, 'missing')).to be_nil
    terminal.strip_messages!([reply])
    terminal.changed!(session)
    expect(terminal.runs(chat)).to be_empty
  end

  it 'keeps only the latest suffix when requests finish in reverse order' do
    reply.delete('workbench_runs')
    record('old')
    other = source.dup
    other.request_id = SecureRandom.hex(12)
    next_reply = reply.merge('mid' => 'next')
    session[:messages].insert(1, next_reply)
    4.times { record('x' * 32_000, other) }
    terminal.seal(session, other.request_id, next_reply)
    terminal.seal(session, request, reply)
    expect(reply['workbench_runs_omitted']).to eq(1)
    expect(terminal.runs(chat).map { |item| item['seq'] }).to eq([3, 4, 5])
  end

  it 'adds a late Live run to its original card and syncs the tab and history' do
    session[:_ws_generation] = 1
    reply.delete('workbench_runs')
    tab = SecureRandom.hex(10)
    owner = WebSocketHelper.sts_caller(session, tab: tab, request_id: request)
    allow(WebSocketHelper).to receive(:update_session_state).and_return(true)
    terminal.seal(session, request, reply)
    session[:messages] << { 'role' => 'assistant', 'mid' => 'next', 'text' => 'Next' }
    expect(Thread.new { record(sentinel, owner) }.value).to be(true)
    expect(reply.fetch('workbench_runs').first['output']).to eq(sentinel)
    expect(session[:messages].last).not_to have_key('workbench_runs')
    expect(terminal.runs(chat).first['mid']).to eq('a')
    allow(terminal).to receive(:available_for_session?).and_return(true)
    expect(terminal.view(session, chat)['runs'].map { |item| item['mid'] }).to eq(['a'])
    expect(Monadic::Workbench::Channel).to have_received(:changed).with(chat)
    expect(WebSocketHelper).to have_received(:update_session_state).with(tab, hash_including(generation: 1))
    expect(history.get(chat)['payload']['messages'][1]['workbench_runs']).to eq(reply['workbench_runs'])
    terminal.changed!(session, edited: reply)
    expect(record('after edit', owner)).to be(false)
    expect(terminal.runs(chat)).to be_empty
  end

  it 'adds no late run to a card whose text was removed' do
    session[:_ws_generation] = 1
    owner = WebSocketHelper.sts_caller(session, tab: SecureRandom.hex(10), request_id: request)
    terminal.seal(session, request, reply)
    reply.replace(Monadic::Workspace::ErasedText.of(reply))
    expect(record(sentinel, owner)).to be(false)
    expect(session[:messages].to_json).not_to include(sentinel)
  end

  it 'closes every late target of a deleted range before reusing its ids' do
    session[:_ws_generation] = 1
    owners = %w[a b].map do |mid|
      owner = WebSocketHelper.sts_caller(session, tab: 'tab', request_id: mid)
      msg = { 'role' => 'assistant', 'mid' => mid }
      session[:messages] << msg
      terminal.seal(session, mid, msg)
      owner
    end
    removed = session[:messages].pop(2)
    terminal.changed!(session, removed: removed)
    session[:messages].concat(removed)
    owners.each { |owner| expect(record('late', owner)).to be(false) }
  end

  it 'routes late output to the surviving Live card after a fold' do
    reply.delete('workbench_runs')
    other = reply.merge('mid' => 'fragment')
    session[:messages] << other
    source.session = session
    terminal.seal(session, request, other)
    terminal.fold_reply!(session, reply, other)
    session[:messages].pop
    terminal.changed!(session)
    expect(record('late')).to be(true)
    expect(terminal.runs(chat).map { |item| item['mid'] }).to eq(['a'])
    expect(reply['workbench_runs'].first['output']).to eq('late')
  end

  it 'keeps a sealed reply when finish_reply closes the request and refuses a request with no card' do
    reply.delete('workbench_runs')
    source.session = session
    record('first')
    terminal.seal(session, request, reply)
    allow(socket).to receive(:send_or_broadcast)
    socket.send(:finish_reply, request, 'done', 'tab')
    expect(record('second')).to be(true)
    expect(reply['workbench_runs'].map { |item| item['output'] }).to eq(%w[first second])
    source.request_id = SecureRandom.hex(12)
    terminal.close(source.request_id)
    expect(record('without a card')).to be(false)
    expect(terminal.runs(chat).size).to eq(2)
  end

  it 'keeps the install attempt when recording its output raises' do
    reply.delete('workbench_runs')
    tool = Class.new { include MonadicSharedTools::PythonExecution }.new
    allow(Monadic::Workspace::Packages).to receive(:with_env).and_yield('VIRTUAL_ENV' => 'chat/py')
    allow(tool).to receive(:send_command).and_return('done')
    allow(terminal).to receive(:record).and_raise(IOError)
    expect { tool.lib_installer(command: 'example', workbench: source) }.to raise_error(IOError)
    terminal.seal(session, request, reply)
    expect(reply['workbench_installed']).to be(true)
    expect(reply).not_to have_key('workbench_runs')
  end

  it 'normalizes under the epoch and terminal locks and leaves absent message ids alone' do
    session[:messages].unshift('role' => 'system', 'text' => 'Prompt')
    allow(terminal).to receive(:normalize!).and_wrap_original do |original, messages|
      expect(Monadic::Workspace::Chats::EPOCHS_LOCK.owned?).to be(true)
      expect(terminal.instance_variable_get(:@lock).owned?).to be(true)
      original.call(messages)
    end
    2.times { terminal.replace_from_messages!(session) }
    expect(session[:messages].first).not_to have_key('mid')
  end

  it 'strips a reply under both locks after a seal has passed its permission check' do
    reply.delete('workbench_runs')
    record('pending')
    started = Queue.new
    proceed = Queue.new
    allow(terminal).to receive(:attach).and_wrap_original do |original, *args|
      started << true
      proceed.pop
      original.call(*args)
    end
    allow(terminal).to receive(:strip_messages!).and_wrap_original do |original, messages|
      expect(Monadic::Workspace::Chats::EPOCHS_LOCK.owned?).to be(true)
      expect(terminal.instance_variable_get(:@lock).owned?).to be(true)
      original.call(messages)
    end
    allow(socket).to receive(:stop_reading_and_dictation)
    allow(Monadic::Utils::Privacy::Taint).to receive(:taint!).and_wrap_original do |original, sess|
      original.call(sess).tap { proceed << true }
    end
    worker = Thread.new { terminal.seal(session, request, reply) }
    Timeout.timeout(5) { started.pop }
    socket.send(:taint_chat!, nil, session)
    worker.value
    expect(reply).not_to have_key('workbench_runs')
    expect(terminal.runs(chat)).to be_empty
  ensure
    proceed << true
    worker&.join
  end

  it 'opens the terminal for a card with runs and no desk record' do
    allow(terminal).to receive(:available_for_session?).and_return(true)
    terminal.replace_from_messages!(session)
    view = Monadic::Workbench::Channel.turn_view(session, mid: 'a', tab: 'tab', generation: 1, live: ->(_) { 1 })
    expect(view).to include('status' => 'ok', 'front' => 'terminal', 'items' => [])
    expect(view.dig('terminal', 'runs', 0, 'output_lines')).to eq([sentinel])
  end

  it 'removes pending output when a request ends without a reply' do
    expect(record(sentinel)).to be(true)
    expect(terminal.runs(chat).map { |item| item['output'] }).to eq([sentinel])
    terminal.close(request)
    expect(terminal.runs(chat)).to be_empty
  end

  it 'rejects a late run when another chat has a reply with the same id' do
    reply.delete('workbench_runs')
    source.session = session
    terminal.seal(session, request, reply)
    other = Monadic::Workspace::Ids.generate(:chat)
    replacement = reply.merge('text' => 'Another chat')
    session[:chat_id] = other
    session[:messages] = [replacement]

    expect(record(sentinel)).to be(false)
    expect(replacement).not_to have_key('workbench_runs')
    expect(terminal.runs(other)).to be_empty
  ensure
    terminal.forget(other)
  end

  it 'restores runs only from replies when a file also gives a user message terminal fields' do
    user = session[:messages].first
    user.merge!('workbench_runs' => [run.merge('output' => 'from user')],
                'workbench_runs_omitted' => 1, 'workbench_installed' => true)

    expect(terminal.fields(user)).to eq('workbench_installed' => true)
    terminal.replace_from_messages!(session)
    expect(user.keys & terminal::FIELDS).to eq(['workbench_installed'])
    expect(terminal.runs(chat).map { |item| item['output'] }).to eq([sentinel])
  end

  it 'round trips a prompt attempt privately through history and import' do
    user = session[:messages].first
    user['workbench_installed'] = true
    Monadic::History.record(session)
    restored = {}
    socket.send(:put_history_chat, restored, chat, history.get(chat)['payload'])
    expect(restored[:messages].first).to include('workbench_installed' => true)
    expect(export('content' => 'masked').to_json).not_to include('workbench_installed')
    expect(export('include_terminal' => false).to_json).not_to include('workbench_installed')
    session[:messages] = export.fetch('messages')
    terminal.replace_from_messages!(session)
    expect(session[:messages].first).to include('workbench_installed' => true)
    helper = Class.new { include BaseVendorHelper }.new
    expect(helper.send(:model_facing_context, session[:messages]).to_json).not_to include('workbench_installed')
    expect(terminal.page(session[:messages]).to_json).not_to include('workbench_installed')
  end

  it 'restores old conversations with no terminal fields' do
    terminal.strip_messages!(session[:messages])
    terminal.replace_from_messages!(session)
    expect(terminal.runs(chat)).to be_empty
  end
end

# frozen_string_literal: true

require 'spec_helper'
require 'base64'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'securerandom'
require_relative '../../../lib/monadic/workspace'
require_relative '../../../lib/monadic/utils/websocket'
require_relative '../../../lib/monadic/utils/container_dependencies'
require_relative '../../support/app_probe'

# A chat's word table comes back with the chat: from a file it was saved to,
# or from the history, which keeps a table that hides no word (a chat that
# hides a word is not kept) and takes back the table of an older row.
RSpec.describe 'A chat word table kept with the chat' do
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:table_class) { Monadic::Utils::Privacy::WordTable }
  let(:refused) { Monadic::Utils::Privacy::Outbound::Refused }
  let(:ids) { Monadic::Workspace::Ids }
  let(:dir) { Dir.mktmpdir('word-table-kept') }
  let(:store) { Monadic::History::Store.new(File.join(dir, 'history.sqlite3')) }
  let(:word) { 'Ada Lovelace' }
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
    Thread.current[:websocket_session_id] = nil
    Thread.current[:rack_session] = nil
    words::LOCK.synchronize { words::TABLES.clear }
  end

  before do
    allow(Monadic::History::Store).to receive(:default).and_return(store)
    allow(WebSocketHelper).to receive(:send_to_session)
    allow(Monadic::Utils::ContainerDependencies).to receive(:ensure_services_async)
    allow(host).to receive(:prepare_apps_data).and_return({})
  end

  def chat(text: "About #{word}.")
    { chat_id: ids.generate(:chat), _ws_generation: 1,
      messages: [{ 'mid' => 'm1', 'role' => 'user', 'text' => text }],
      parameters: { 'app_name' => 'ChatOpenAI', 'model' => 'gpt-x' } }
  end

  def marked_chat(*hidden)
    session = chat
    table = words.start!(session)
    hidden.each { |w| table.confirm!(w, 'PERSON') }
    [session, table]
  end

  def forget_tables
    words::LOCK.synchronize { words::TABLES.clear }
  end

  def payload_of(session)
    store.get(session[:chat_id])['payload']
  end

  def resume(chat_id)
    tab = "tab-#{SecureRandom.hex(4)}"
    session = { chat_id: ids.generate(:chat), _ws_generation: WebSocketHelper.claim_session_state(tab),
                messages: [], parameters: {} }
    Thread.current[:websocket_session_id] = tab
    Thread.current[:rack_session] = session
    obj = { 'chat_id' => chat_id }
    host.send(:handle_ws_history_resume, nil, obj, session, host.send(:history_resume_refusal, obj, session))
    expect(host.sent.last).to include('type' => 'history_resumed', 'success' => true)
    session
  end

  def export(session, **options)
    host.send(:handle_ws_privacy_export, :conn, session, { 'encrypt' => false, 'content' => 'restored' }.merge(options.transform_keys(&:to_s)))
    host.sent.last
  end

  def file_of(reply)
    expect(reply['type']).to eq('privacy_export_data')
    JSON.parse(Base64.strict_decode64(reply['content_base64']))
  end

  describe 'in the history' do
    let(:taint) { Monadic::Utils::Privacy::Taint }

    # A row an earlier version kept for a chat that hid words: the chat with
    # the table it had.
    def older_row(session, word_table)
      payload = Monadic::History::Serializer.payload(session).merge('word_table' => word_table)
      store.save(session[:chat_id], payload)
    end

    it 'writes nothing for a chat whose table hides a word' do
      session, = marked_chat(word)

      expect(Monadic::History.record(session, store: store)).to be_nil
      expect(store.get(session[:chat_id])).to be_nil
    end

    it 'writes nothing for a chat whose table hides a word, also from a copy of its session made before the table began' do
      session, = marked_chat(word)
      copy = session.reject { |key, _| key == words::MARK_KEY }

      expect(Monadic::History.record(copy, store: store)).to be_nil
      expect(store.get(session[:chat_id])).to be_nil
    end

    it 'writes nothing for a chat that lost its table before it was ever saved' do
      session, = marked_chat(word)
      forget_tables

      expect(Monadic::History.record(session, store: store)).to be_nil
      expect(store.get(session[:chat_id])).to be_nil
    end

    it 'leaves an older row that hides words as it was at a later save with no table held' do
      session, table = marked_chat(word)
      older_row(session, table.to_h)
      saved = payload_of(session)
      forget_tables

      expect(Monadic::History.record(session, store: store)).to be_nil
      expect(payload_of(session)).to eq(saved)
    end

    it 'takes back an older row that hides words with its table, and the chat is closed' do
      session, table = marked_chat(word)
      placeholder = table.apply(word)
      older_row(session, table.to_h)
      forget_tables

      resumed = resume(session[:chat_id])

      expect(words.table(resumed).apply("Hi #{word}")).to eq("Hi #{placeholder}")
      expect(taint.tainted?(resumed)).to be(true)
      expect(Monadic::History.record(resumed, store: store)).to be_nil
    end

    it 'takes back the placeholders given and the numbers used of an older row, not only the active words' do
      session, table = marked_chat(word, 'Grace Hopper')
      table.disable!('Grace Hopper')
      before = table.to_h
      older_row(session, before)
      forget_tables

      expect(words.table(resume(session[:chat_id])).to_h).to eq(before)
    end

    it 'prefers the table held for the chat to the one an older row saved' do
      session, table = marked_chat(word)
      older_row(session, table.to_h)
      table.confirm!('Grace Hopper', 'PERSON')

      expect(words.active_of(resume(session[:chat_id]))).to contain_exactly(word, 'Grace Hopper')
    end

    it 'sends nothing for a resumed older row whose saved table cannot be read, and the chat is closed' do
      session, = marked_chat(word)
      older_row(session, { 'schema' => 99 })
      forget_tables

      resumed = resume(session[:chat_id])

      expect(words.marked?(resumed)).to be(true)
      expect { words.table(resumed) }.to raise_error(refused)
      expect(taint.tainted?(resumed)).to be(true)
    end

    it 'keeps the mark of an older row whose table is null, also through a save from a copy without the mark' do
      session, = marked_chat(word)
      older_row(session, nil)
      forget_tables

      Monadic::History.record(session.reject { |key, _| key == words::MARK_KEY }, store: store)
      expect(payload_of(session)).to have_key('word_table')

      store.save(session[:chat_id], payload_of(session).merge('word_table' => nil))
      resumed = resume(session[:chat_id])

      expect(words.marked?(resumed)).to be(true)
      expect { words.table(resumed) }.to raise_error(refused)
    end

    it 'keeps the mark of a chat whose table has no word yet' do
      session, = marked_chat
      Monadic::History.record(session, store: store)
      forget_tables

      resumed = resume(session[:chat_id])

      expect(words.marked?(resumed)).to be(true)
      expect(words.table(resumed).active_words).to be_empty
    end

    it 'keeps a table that only leaves words as they are, and the chat taken back is not closed' do
      session, table = marked_chat
      table.keep!(word)
      Monadic::History.record(session, store: store)
      forget_tables

      resumed = resume(session[:chat_id])

      expect(words.table(resumed).kept_words).to eq([word])
      expect(taint.tainted?(resumed)).to be(false)
    end

    it 'saves a table that only leaves words as they are as it is when the save is written, not when it was begun' do
      session, table = marked_chat
      table.keep!(word)
      allow(store).to receive(:save).and_wrap_original do |original, *args, **options|
        table.keep!('Grace Hopper')
        original.call(*args, **options)
      end

      Monadic::History.record(session, store: store)

      expect(payload_of(session)['word_table']['kept']).to contain_exactly(word, 'Grace Hopper')
    end

    context 'with a known secret' do
      let(:secret) { 'known-secret-value' }

      before { allow(Monadic::Utils::SecretRedactor).to receive(:secret_values).and_return([secret]) }

      it 'leaves out a word left as it is that holds it, and the table stays readable' do
        session, table = marked_chat
        table.keep!("kept-#{secret}")
        table.keep!('Grace Hopper')
        Monadic::History.record(session, store: store)

        expect(JSON.generate(payload_of(session))).not_to include(secret)
        forget_tables
        expect(words.table(resume(session[:chat_id])).kept_words).to eq(['Grace Hopper'])
      end
    end

    it 'adds nothing for a chat that does not hide its words with a table' do
      session = chat
      Monadic::History.record(session, store: store)

      expect(payload_of(session)).not_to have_key('word_table')
      expect(words.marked?(resume(session[:chat_id]))).to be(false)
    end
  end

  describe 'in a file' do
    def import(file)
      imported = { messages: [{ 'role' => 'user', 'text' => "About #{word}." }], parameters: { 'app_name' => 'ChatOpenAI' } }
      table = words.file_table(file)
      imported[:word_table] = table if table
      tab = "tab-#{SecureRandom.hex(4)}"
      token = WebSocketHelper.stage_import(tab, imported)
      session = { chat_id: ids.generate(:chat), _ws_generation: WebSocketHelper.claim_session_state(tab),
                  messages: [], parameters: {} }
      Thread.current[:websocket_session_id] = tab
      Thread.current[:rack_session] = session
      host.send(:handle_ws_import_apply, nil, { 'token' => token }, session, WebSocketHelper.take_import(tab, token))
      expect(host.sent.last).to include('type' => 'import_result', 'success' => true)
      session
    end

    it 'carries the table in a restored file, and the imported chat hides its words with a table of its own' do
      session, table = marked_chat(word)
      placeholder = table.apply(word)

      imported = import(file_of(export(session)))

      expect(imported[:chat_id]).not_to eq(session[:chat_id])
      expect(imported).not_to have_key(:word_table)
      expect(words.table(imported).apply(word)).to eq(placeholder)
      words.table(imported).confirm!('Grace Hopper', 'PERSON')
      expect(table.active_words.map { |e| e[:word] }).to eq([word])
    end

    it 'carries the mark of a chat with an empty table' do
      session, = marked_chat
      imported = import(file_of(export(session)))

      expect(words.table(imported).active_words).to be_empty
    end

    it 'carries the table inside an encrypted restored file' do
      session, = marked_chat(word)
      reply = export(session, encrypt: true, passphrase: 'a passphrase for the file')
      envelope = JSON.parse(Base64.strict_decode64(reply['content_base64']))

      plain = Monadic::Utils::Privacy::ExportCipher.decrypt(envelope: envelope, passphrase: 'a passphrase for the file')

      expect(JSON.parse(plain)['word_table']['active'].map { |e| e['word'] }).to eq([word])
      expect(reply['content_base64']).not_to include(Base64.strict_encode64(word))
    end

    it 'masks a shared file with the active words, and carries no table' do
      session, table = marked_chat(word)
      table.confirm!('Grace Hopper', 'PERSON')
      table.disable!('Grace Hopper')

      raw = Base64.strict_decode64(export(session, content: 'masked')['content_base64'])

      expect(raw).not_to include(word)
      expect(raw).not_to include('Grace Hopper')
      file = JSON.parse(raw)
      expect(file).not_to have_key('word_table')
      expect(file['messages'].first['text']).to eq("About #{table.apply(word)}.")
      expect(words.marked?(import(file))).to be(false)
    end

    it 'writes no file for a chat whose table is not here' do
      session, = marked_chat(word)
      forget_tables

      %w[restored masked].each do |content|
        expect(export(session, content: content)).to include('type' => 'privacy_export_error', 'error' => 'export_failed')
      end
    end

    it 'refuses a file whose table cannot be read' do
      expect { words.file_table({ 'word_table' => { 'schema' => 1, 'mapping' => 'x' } }) }
        .to raise_error(table_class::Invalid)
      expect { words.file_table({ 'word_table' => {} }) }.to raise_error(table_class::Invalid)
    end

    it 'refuses a file that holds a table and the words of an earlier version' do
      data = table_class.new.to_h

      expect { words.file_table({ 'word_table' => data }, registry: { '<<PERSON_1>>' => word }) }
        .to raise_error(table_class::Invalid, /two ways/)
      expect { words.file_table({ 'word_table' => data }, terms: [{ text: word, type: 'PERSON' }]) }
        .to raise_error(table_class::Invalid, /two ways/)
    end

    it 'refuses words of an earlier version that are not readable, also beside a table' do
      [['Ada'], 'Ada', 7, nil].each do |registry|
        expect { words.file_table({}, registry: registry) }.to raise_error(table_class::Invalid)
        expect { words.file_table({ 'word_table' => table_class.new.to_h }, registry: registry) }
          .to raise_error(table_class::Invalid)
      end
    end

    it 'tells the page the table of the imported chat before the result' do
      session, = marked_chat(word)
      import(file_of(export(session)))

      types = host.sent.map { |m| m['type'] }
      expect(types.rindex('word_table')).to eq(types.rindex('import_result') - 1)
      expect(host.sent[types.rindex('word_table')]['active'].map { |e| e['word'] }).to eq([word])
    end

    it 'reads nothing from a file without a table or words' do
      expect(words.file_table({ 'messages' => [] })).to be_nil
    end

    context 'with the words of an earlier version' do
      let(:table) do
        table_class.from_h(words.file_table({}, registry: { '<<PERSON_3>>' => word, '<<LOCATION_1>>' => 'Paris' },
                                                terms: [{ text: 'Grace Hopper', type: 'PERSON' }]))
      end

      it 'hides the words of the registry and the terms alike' do
        expect(table.active_words.map { |e| e[:word] }).to contain_exactly(word, 'Paris', 'Grace Hopper')
        expect(table.snapshot.raw("#{word}, Paris, Grace Hopper")).not_to include(word, 'Paris', 'Grace Hopper')
      end

      it 'keeps each placeholder, so what the file says with it reads back' do
        expect(table.snapshot.restore('<<PERSON_3>> in <<LOCATION_1>>')).to eq("#{word} in Paris")
      end

      it 'gives a new word a number above those of the file' do
        expect(table.active_words.find { |e| e[:word] == 'Grace Hopper' }[:id]).to eq('PERSON_4')
      end

      it 'takes the type of a word given in both' do
        found = table_class.from_h(words.file_table({}, registry: { '<<PERSON_1>>' => word }, terms: [{ text: word, type: 'ORGANIZATION' }]))

        expect(found.active_words.map { |e| [e[:word], e[:type]] }).to eq([[word, 'ORGANIZATION']])
        expect(found.snapshot.restore('<<PERSON_1>>')).to eq(word)
      end

      it 'refuses what a table cannot hold, and does not drop it' do
        [{ 'PERSON_1' => word }, { '<<person_1>>' => word }, { '<<PERSON_1>>' => 'a<<b' }, { '<<PERSON_1>>' => 7 },
         { '<<PERSON_1>>' => word, '<<PERSON_2>>' => word }].each do |registry|
          expect { words.file_table({}, registry: registry) }.to raise_error(table_class::Invalid)
        end
        too_many = (1..(table_class::MAX_WORDS + 1)).to_h { |n| ["<<PERSON_#{n}>>", "word #{n}"] }
        expect { words.file_table({}, registry: too_many) }.to raise_error(table_class::Invalid)
      end
    end

    # The /load route of the app, booted in a child process with its own HOME
    # as the other route specs are.
    it 'is staged for the tab by the import route, which refuses a table it cannot read and says whether the chat is tainted' do
      probe = <<~'RUBY'
        require "rack"
        require "rack/mock_request"
        require "json"
        app, = Rack::Builder.parse_file("config.ru")
        table = Monadic::Utils::Privacy::WordTable.new
        table.confirm!("Ada Lovelace", "PERSON")
        base = { "parameters" => { "app_name" => "ChatOpenAI" }, "messages" => [{ "role" => "user", "text" => "hello", "mid" => "m1" }] }
        post = lambda do |file|
          body = "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"c.json\"\r\n" \
                 "Content-Type: application/json\r\n\r\n#{file.to_json}\r\n" \
                 "--B\r\nContent-Disposition: form-data; name=\"tab_id\"\r\n\r\ntab-probe\r\n--B--\r\n"
          JSON.parse(Rack::MockRequest.new(app).post("http://localhost:4567/load", input: body,
                                                     "CONTENT_TYPE" => "multipart/form-data; boundary=B",
                                                     "HTTP_HOST" => "localhost:4567", "HTTP_ORIGIN" => "http://localhost:4567").body)
        end
        staged = post.call(base.merge("word_table" => table.to_h))
        imported = WebSocketHelper.take_import("tab-probe", staged["import_token"])
        broken = post.call(base.merge("word_table" => { "schema" => 99 }))
        mixed = post.call(base.merge("word_table" => table.to_h, "terms" => [{ "text" => "Grace Hopper", "type" => "PERSON" }]))
        older_file = post.call(base.merge("registry" => { "<<PERSON_2>>" => "Grace Hopper" }, "terms" => [{ "text" => "Paris", "type" => "LOCATION" }]))
        older = WebSocketHelper.take_import("tab-probe", older_file["import_token"])
        plain = post.call(base)
        plain_staged = WebSocketHelper.take_import("tab-probe", plain["import_token"])
        runs = (1..51).map { |seq| { "seq" => seq, "tool" => "run_code", "input" => "x", "output" => seq.to_s } }
        reply = { "role" => "assistant", "text" => "done", "mid" => "m2", "workbench_runs" => runs }
        loaded = post.call(base.merge("messages" => base["messages"] + [reply]))
        staged_runs = WebSocketHelper.take_import("tab-probe", loaded.fetch("import_token"))
        summary = lambda do |msg|
          [msg.fetch("workbench_runs_omitted"), msg.fetch("workbench_runs").map { |run| run.fetch("seq") }]
        end
        before_apply = summary.call(staged_runs[:messages].last)
        host = Class.new do
          include WebSocketHelper
          def stop_speech_for_new_chat(*) = nil
          def send_chat_to_page(*) = nil
          def send_word_table(*) = nil
          def sync_session_state! = nil
          def send_to_client(_, result) = result.fetch("success") || raise("import failed")
        end.new
        sess = { messages: [], parameters: {} }
        host.send(:handle_ws_import_apply, nil, { "token" => loaded["import_token"] }, sess, staged_runs)
        after_apply = summary.call(sess[:messages].last)
        tainted_file = post.call(base.merge("tainted" => true))
        tainted = WebSocketHelper.take_import("tab-probe", tainted_file["import_token"])
        bad_registry = post.call(base.merge("registry" => ["Ada Lovelace"]))
        puts({ "words" => imported[:word_table]["active"].map { |e| e["word"] }, "broken" => broken, "mixed" => mixed,
               "older" => older[:word_table]["active"].map { |e| e["word"] }, "older_count" => older_file["older_words"],
               "older_keys" => [older.key?(:_privacy_session_enabled), (older[:monadic_state] || {}).key?(:privacy)],
               "runs" => [before_apply, after_apply],
               "plain_count" => plain["older_words"], "bad_registry" => bad_registry,
               "tainted" => [tainted[:tainted], plain_staged.key?(:tainted), imported[:tainted], older[:tainted]] }.to_json)
      RUBY
      root = File.expand_path('../../..', __dir__)
      out = Dir.mktmpdir('word-table-load') do |home|
        stdout, stderr, status = Open3.capture3({ 'HOME' => home }, RbConfig.ruby, '-r', AppProbe::AS_THE_APP, '-e', probe, chdir: root)
        raise "probe failed: #{stderr.lines.last(15).join}" unless status.success?

        JSON.parse(stdout.lines.last)
      end

      expect(out['words']).to eq([word])
      expect(out['broken'].to_s).to include('word table could not be read')
      expect(out['mixed'].to_s).to include('two ways')
      expect(out['older']).to contain_exactly('Grace Hopper', 'Paris')
      expect(out['older_count']).to eq(2)
      expect(out['older_keys']).to eq([false, false])
      expect(out['runs']).to eq([[1, (2..51).to_a]] * 2)
      expect(out['plain_count']).to eq(0)
      expect(out['bad_registry'].to_s).to include('word table could not be read')
      # A file that says it is of a tainted chat, or that hides words, makes
      # a tainted chat; a file without either does not.
      expect(out['tainted']).to eq([true, false, true, true])
    end
  end
end

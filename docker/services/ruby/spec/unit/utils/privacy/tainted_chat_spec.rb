# frozen_string_literal: true

require 'spec_helper'
require 'base64'
require 'json'
require 'securerandom'
require 'tmpdir'
require_relative '../../../../lib/monadic/workspace'
require_relative '../../../../lib/monadic/utils/websocket'
require_relative '../../../../lib/monadic/workspace/chat_request_scope'
require_relative '../../../../lib/monadic/shared_tools/registry'

# Each way out of a chat refuses a tainted chat (Privacy::Taint) and takes a
# clean one.
RSpec.describe 'A tainted chat at each way out' do
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:ids) { Monadic::Workspace::Ids }
  let(:host) do
    Class.new do
      include WebSocketHelper
      def sent
        @sent ||= []
      end

      def errors
        @errors ||= []
      end

      def send_to_client(_connection, payload)
        sent << payload
      end

      def send_error(content, *_rest)
        errors << content
      end
    end.new
  end

  def chat
    { chat_id: ids.generate(:chat), _ws_generation: 1, messages: [], parameters: { 'app_name' => 'TextApp' } }
  end

  def tainted_chat
    chat.tap { |session| tainting.call(session) }
  end

  after do
    words::LOCK.synchronize { words::TABLES.clear }
    taint::LOCK.synchronize { taint::CHATS.clear }
    Thread.current[:rack_session] = nil
    Thread.current[:websocket_session_id] = nil
  end

  # A chat is closed whether it was labelled when a word was first hidden,
  # or only hides a word in its table (a chat taken back from an older
  # history row).
  {
    'labelled' => ->(session) { Monadic::Utils::Privacy::Taint.taint!(session) },
    'hiding a word without the label' =>
      ->(session) { Monadic::Utils::Privacy::Words.start!(session).confirm!('Zebulon Quartzfield', 'PERSON') }
  }.each do |how, make|
    context "(#{how})" do
      let(:tainting) { make }

      describe 'the history' do
        let(:store) { instance_double(Monadic::History::Store, save: 1, clear: true) }

        around do |example|
          saved = ENV['MONADIC_HISTORY']
          ENV['MONADIC_HISTORY'] = 'true'
          example.run
        ensure
          saved ? ENV['MONADIC_HISTORY'] = saved : ENV.delete('MONADIC_HISTORY')
        end

        def with_message(session)
          session[:messages] << { 'mid' => 'm1', 'role' => 'user', 'text' => 'hello' }
          session
        end

        it 'writes nothing of a tainted chat' do
          expect(Monadic::History.record(with_message(tainted_chat), store: store)).to be_nil
          expect(store).not_to have_received(:save)
        end

        it 'writes a clean chat' do
          expect(Monadic::History.record(with_message(chat), store: store)).to eq(1)
        end

        it 'says when the store did not take it' do
          allow(store).to receive(:save).and_return(nil)
          expect(Monadic::History.record(with_message(chat), store: store)).to eq(:taken)
        end
      end

      describe 'the chat folder' do
        it 'is not made for a tainted chat' do
          expect { Monadic::Workspace::Folders.ensure_for_chat!(tainted_chat[:chat_id], app_name: 'Chat', ledger: nil) }
            .to raise_error(Monadic::Workspace::Folders::Unavailable)
        end
      end

      describe 'the work screen' do
        let(:dir) { Dir.mktmpdir('tainted-workbench') }
        let(:store) { Monadic::Workbench::Store.new(dir) }

        after { FileUtils.rm_rf(dir) }

        it 'makes no folder for a tainted chat, and makes one for a clean chat' do
          tainted = tainted_chat[:chat_id]
          clean = chat[:chat_id]

          expect { store.chat_dir(tainted, make: true) }.to raise_error(Monadic::Workbench::Store::Unavailable)
          expect(File.directory?(store.chat_dir(tainted))).to be(false)
          expect(File.directory?(store.chat_dir(clean, make: true))).to be(true)
        end

        it 'has no board for a tainted chat' do
          chat_id = tainted_chat[:chat_id]

          expect { Monadic::Workbench::Board.for(chat_id, store: store) }.to raise_error(Monadic::Workbench::Board::Refused)
          expect(Monadic::Workbench::Board.existing(chat_id, store: store)).to be_nil
        end

        it 'records no turn of a tainted chat' do
          expect(Monadic::Workbench::TurnRecords).not_to receive(:write)

          Monadic::Workbench::Board.begin_reply(tainted_chat[:chat_id], ids.generate(:request))
        end

        it 'refuses what the page asks of it for a tainted chat, without an answer, and takes it for a clean chat' do
          session = tainted_chat
          %w[WORK_SCREEN_TOKEN WORKBENCH_VIEW WORKBENCH_OPEN WORKBENCH_ACTION LIBRARY_FROM_WORKBENCH JUPYTER_OPEN].each do |message|
            expect(host.send(:refused_for_taint?, session, message)).to be(true), message
            expect(host.send(:refused_for_taint?, chat, message)).to be(false), message
          end
          expect(host.errors).to be_empty
        end
      end

      describe 'speech' do
        it 'refuses what the page asks for a tainted chat and says so' do
          %w[TTS PLAY_TTS].each do |message|
            expect(host.send(:refused_for_taint?, tainted_chat, message)).to be(true)
            expect(host.send(:refused_for_taint?, chat, message)).to be(false)
          end
          expect(host.errors).to eq([taint::PAGE_ERROR] * 2)
        end

        it 'never refuses stopping' do
          %w[STOP_TTS AUDIO_ABORT STS_STOP CANCEL RESET].each do |message|
            expect(host.send(:refused_for_taint?, tainted_chat, message)).to be(false), message
          end
        end

        it 'reads nothing of a tainted chat aloud' do
          session = tainted_chat
          expect(host).not_to receive(:start_single_tts_request)
          expect(host).not_to receive(:start_openai_speech)
          expect(host).not_to receive(:wait_for_answer)
          Thread.current[:rack_session] = session

          host.send(:handle_ws_tts, nil, { 'provider' => 'openai', 'text' => 'hello' }, session)
          host.send(:handle_ws_play_tts, nil, { 'tts_provider' => 'openai', 'text' => 'hello' }, session, nil)
          host.start_tts_playback(text: 'hello', provider: 'openai', voice: 'v', speed: 1.0, response_format: 'mp3',
                                  language: 'en')
        end

        it 'reads a clean chat aloud' do
          Thread.current[:rack_session] = chat

          expect(host.send(:speech_closed?)).to be(false)
          expect(host.send(:speech_closed?, tainted_chat)).to be(true)
        end
      end

      describe 'voice input' do
        let(:audio) { { 'content' => Base64.strict_encode64('audio'), 'stt_model' => 'a-model' } }

        it 'takes none for a tainted chat' do
          Thread.current[:rack_session] = tainted_chat
          expect(host).not_to receive(:process_transcription)
          expect(host).not_to receive(:ensure_realtime_stt_state!)

          host.handle_audio_message(nil, audio)
          host.handle_audio_chunk(nil, { 'content' => 'x' })
          host.handle_audio_commit(nil, {})

          expect(host.errors).to eq([taint::PAGE_ERROR] * 2)
          expect(host.send(:refused_for_taint?, tainted_chat, 'AUDIO')).to be(true)
          expect(host.send(:refused_for_taint?, tainted_chat, 'AUDIO_CHUNK')).to be(true)
          expect(host.errors.size).to eq(3)
        end

        it 'takes it for a clean chat' do
          Thread.current[:rack_session] = chat
          expect(host).to receive(:process_transcription)

          host.handle_audio_message(nil, audio)
        end
      end

      describe 'Live Conversation' do
        it 'is closed for a tainted chat, even without a word table' do
          expect(host.send(:sts_privacy_active?, tainted_chat)).to be(true)
          expect(host.send(:sts_privacy_active?, chat)).to be(false)
        end
      end

      describe 'the Library' do
        it 'refuses a record of a tainted chat, even without a word table' do
          host.send(:handle_ws_library_conversation_draft, nil, {}, tainted_chat)

          expect(host.sent.last).to include('type' => 'library_conversation_draft', 'error' => 'hides_words')
        end
      end

      describe 'the tools offered' do
        let(:closed) do
          %i[file_operations workbench documents python_execution parallel_python_execution].flat_map do |group|
            MonadicSharedTools::Registry.tools_for(group).map(&:name)
          end
        end
        let(:tools) { (closed + ['other_tool']).map { |name| { 'type' => 'function', 'function' => { 'name' => name } } } }

        before { allow(Monadic::Library::InChats).to receive(:on?).and_return(false) }

        def offered(session, settings = {})
          Monadic::Utils::ProgressiveToolManager.visible_tools(app_name: 'TextApp', session: session, app_settings: settings,
                                                               default_tools: tools).map { |t| t['function']['name'] }
        end

        it 'leaves out the files, work screen, document and run tools for a tainted chat' do
          expect(offered(tainted_chat)).to eq(['other_tool'])
          progressive = { 'progressive_tools' => { 'always_visible' => tools.map { |t| t['function']['name'] } } }
          expect(offered(tainted_chat, progressive)).to eq(['other_tool'])
        end

        it 'offers them to a clean chat' do
          expect(offered(chat)).to match_array(closed + ['other_tool'])
        end
      end

      describe 'the notes the app keeps' do
        let(:keeper) { Monadic::TurnState::Keeper }
        let(:user) { { 'mid' => 'u1', 'text' => 'hello' } }
        let(:reply) { { 'mid' => 'r1', 'app_name' => 'TextApp' } }

        before do
          Thread.current[:websocket_session_id] = 'tab-notes'
          allow(keeper).to receive(:enqueue)
          allow(keeper).to receive(:start)
        end

        it 'keeps none for a tainted chat' do
          host.keep_notes(tainted_chat, user, reply, { model: 'm', text: 'hello' }, 'reply')

          expect(keeper).not_to have_received(:enqueue)
        end

        it 'keeps them for a clean chat' do
          host.keep_notes(chat, user, reply, { model: 'm', text: 'hello' }, 'reply')

          expect(keeper).to have_received(:enqueue)
        end

        it 'makes no page of a tainted chat' do
          app = double(state_notes: { key: 'notes' })
          allow(Monadic::TurnState::Notes).to receive(:declaring_app).and_return(app)
          expect(Monadic::Workspace::Folders).not_to receive(:ensure!)

          expect(Monadic::TurnState::Notes.refresh(tainted_chat, show: true)).to be_nil
        end
      end

      describe 'uploads' do
        let(:tabs) { {} }
        let(:states) { {} }
        let(:scope) do
          Monadic::Workspace::ChatRequestScope.new(->(_env) { [200, {}, ['ok']] }, paths: ['/attachments'],
                                                                                    session_lookup: ->(id) { tabs[id] },
                                                                                    state_lookup: ->(id) { states[id] })
        end

        def post(tab_id)
          scope.call('REQUEST_METHOD' => 'POST', 'PATH_INFO' => '/attachments', 'QUERY_STRING' => "tab_id=#{tab_id}")
        end

        it "refuses one from a tainted chat's tab, live or away, and takes one from a clean chat's" do
          tabs['tab-tainted'] = tainted_chat
          tabs['tab-clean'] = chat
          chat_id = ids.generate(:chat)
          states['tab-away'] = { chat_id: chat_id, chat_state: { taint::SESSION_KEY => chat_id } }

          %w[tab-tainted tab-away].each do |tab|
            status, _headers, body = post(tab)
            expect(status).to eq(409)
            expect(JSON.parse(body.first)).to include('reason' => 'chat_tainted')
          end
          expect(post('tab-clean').first).to eq(200)
        end

        it "keeps the chat closed as the tab's saved state tells it" do
          saved = WebSocketHelper.class_variable_get(:@@session_state)
          WebSocketHelper.class_variable_set(:@@session_state, {})
          session = tainted_chat
          WebSocketHelper.update_session_state('tab-saved', messages: [], parameters: {}, chat_id: session[:chat_id],
                                                            chat_state: Monadic::Workspace::Chats.chat_state(session))
          taint::LOCK.synchronize { taint::CHATS.clear }

          state = WebSocketHelper.fetch_http_session_state('tab-saved')

          expect(taint.tainted?(state[:chat_state].merge(chat_id: state[:chat_id]))).to be(true)
        ensure
          WebSocketHelper.class_variable_set(:@@session_state, saved)
        end
      end

      describe 'a file' do
        let(:dir) { Dir.mktmpdir('tainted-file') }
        let(:history) { Monadic::History::Store.new(File.join(dir, 'history.sqlite3')) }

        before do
          allow(Monadic::History::Store).to receive(:default).and_return(history)
          allow(WebSocketHelper).to receive(:send_to_session)
          allow(host).to receive(:prepare_apps_data).and_return({})
          allow(host).to receive(:sync_session_state!)
        end

        after do
          history.close
          FileUtils.rm_rf(dir)
        end

        def with_words(session)
          session[:messages] << { 'mid' => 'm1', 'role' => 'user', 'text' => 'About Ada.' }
          words.start!(session).confirm!('Ada', 'PERSON')
          session
        end

        def export(session, **options)
          host.send(:handle_ws_privacy_export, :conn, session,
                    { 'encrypt' => false, 'content' => 'restored' }.merge(options.transform_keys(&:to_s)))
          reply = host.sent.last
          expect(reply['type']).to eq('privacy_export_data')
          raw = Base64.strict_decode64(reply['content_base64'])
          return JSON.parse(raw) unless options[:encrypt]

          JSON.parse(Monadic::Utils::Privacy::ExportCipher.decrypt(envelope: JSON.parse(raw), passphrase: options[:passphrase]))
        end

        def import(imported)
          tab = "tab-#{SecureRandom.hex(4)}"
          token = WebSocketHelper.stage_import(tab, imported)
          session = chat.merge(_ws_generation: WebSocketHelper.claim_session_state(tab))
          Thread.current[:websocket_session_id] = tab
          Thread.current[:rack_session] = session
          host.send(:handle_ws_import_apply, nil, { 'token' => token }, session, WebSocketHelper.take_import(tab, token))
          expect(host.sent.last).to include('type' => 'import_result', 'success' => true)
          session
        end

        it 'of a tainted chat says so, masked, restored or encrypted' do
          session = with_words(tainted_chat)

          expect(export(session)['tainted']).to be(true)
          expect(export(session, content: 'masked')['tainted']).to be(true)
          expect(export(session, encrypt: true, passphrase: 'a passphrase for the file')['tainted']).to be(true)
        end

        it 'of a clean chat does not' do
          session = chat
          session[:messages] << { 'mid' => 'm1', 'role' => 'user', 'text' => 'hello' }

          expect(export(session)).not_to have_key('tainted')
          expect(export(session, content: 'masked')).not_to have_key('tainted')
        end

        it 'that says so makes a tainted chat, without a word table too, and keeps none of its images' do
          expect(Monadic::Workbench::Sent).not_to receive(:keep!)

          session = import({ messages: [{ 'role' => 'user', 'text' => 'About <<PERSON_1>>.' }],
                             parameters: { 'app_name' => 'TextApp' }, tainted: true,
                             sent_images: { 'a' * 64 => { bytes: 'x', content_type: 'image/png' } } })

          expect(taint.tainted?(session)).to be(true)
          expect(words.marked?(session)).to be(false)
          expect(session).not_to have_key(:tainted)
          expect(host.sent.reverse.find { |m| m['type'] == 'word_table' }).to include('tainted' => true)
        end

        it 'that does not makes a clean chat' do
          session = import({ messages: [{ 'role' => 'user', 'text' => 'hello' }], parameters: { 'app_name' => 'TextApp' } })

          expect(taint.tainted?(session)).to be(false)
        end
      end
    end
  end
end

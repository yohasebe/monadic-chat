# frozen_string_literal: true

require 'spec_helper'
require 'timeout'
require 'async'
require 'async/queue'
require 'json'
require_relative '../../../../lib/monadic/utils/websocket'

# Live conversations held by Monadic::LiveBridge, from the page's messages
# to the provider's socket, which is always a fake.
RSpec.describe 'A live conversation with no turns' do
  own = Monadic::OwnInstructions
  span_key = WebSocketHelper::STS_SPAN
  chat_key = Monadic::Workspace::Chats::SESSION_KEY

  conn_class = Class.new do
    attr_reader :writes

    def initialize
      @inbox = Async::Queue.new
      @writes = []
    end

    def push(event) = @inbox.enqueue(event.to_json)
    def drop = @inbox.enqueue(nil)
    def read = @inbox.dequeue
    def write(body) = @writes << body
    def flush; end
    def close; end
    def sent = @writes.map { |body| JSON.parse(body) }
    def types = sent.map { |event| event['type'] }
  end

  let(:sent) { [] }
  let(:logged) { [] }
  let(:conns) { [] }
  let(:addresses) { [] }

  let(:harness) do
    msgs = sent
    Class.new do
      include WebSocketHelper
      attr_accessor :session
      public :handle_sts_start, :handle_sts_stop, :handle_sts_initiate, :handle_sts_audio_chunk,
             :handle_sts_audio_commit, :teardown_sts_session, :sts_provider_for, :sts_live?

      define_method(:send_or_broadcast) { |json, _sid| msgs << (json.is_a?(String) ? JSON.parse(json) : json) }
      def get_session_params = session[:parameters]
      def sync_session_state!; end
      def detect_language(_text) = 'en'
    end.new
  end

  audio = ["\x01\x02\x03\x04"].pack('m0')

  def wait_until
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    until yield
      raise 'wait_until timed out' if Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > 2

      sleep 0.002
    end
  end

  def start(obj = {})
    harness.handle_sts_start(nil, { 'chat_model' => 'gpt-live-1.2', 'span' => 'one' }.merge(obj))
  end

  # A conversation the provider said it started.
  def begun(obj = {})
    before = conns.size
    told = notices.count { |n| n['state'] == 'started' }
    start(obj)
    wait_until { conns.size > before && conns.last.types.include?('session.start') }
    conns.last.push('type' => 'session.started', 'session' => { 'id' => 's', 'store' => false, 'model' => 'gpt-live-1.2' })
    wait_until { bridge&.open? && notices.count { |n| n['state'] == 'started' } > told }
    conns.last
  end

  def bridge = WebSocketHelper.sts_live_of(harness.session)

  def closed(conn = conns.last, seconds: 3)
    conn.push('type' => 'session.closed', 'reason' => 'close_requested', 'usage' => { 'seconds' => seconds })
  end

  def notices = sent.select { |m| m['type'] == 'sts_session' }.map { |m| m.slice('state', 'span') }
  def errors = sent.select { |m| m['type'] == 'error' }.map { |m| m['content'] }
  def say(conn, speaker, text, start_ms, end_ms)
    conn.push('type' => "session.#{speaker == :user ? 'input' : 'output'}_transcript.delta", 'delta' => text,
              'start_ms' => start_ms, 'end_ms' => end_ms)
  end

  around { |example| Timeout.timeout(10) { example.run } }

  before do
    taking = Struct.new(:settings).new({ 'allow_own_instructions' => true, 'initial_prompt' => 'The app prompt.' })
    stub_const('CONFIG', { 'OPENAI_API_KEY' => 'sk-test-Dunmoor' })
    stub_const('APPS', { 'Live' => taking, 'Plain' => Struct.new(:settings).new({ 'initial_prompt' => 'Plain prompt.' }) })
    harness.session = { parameters: { 'app_name' => 'Live', 'model' => 'gpt-live-1.2', 'sts_tools' => true,
                                      'conversation_language' => 'ja', 'initial_prompt' => 'The app prompt.' },
                        messages: [{ 'role' => 'system', 'text' => 'The app prompt.' }], chat_key => 'chat-1' }
    allow(Thread.current).to receive(:[]).and_call_original
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |*args, &block| logged << (block ? block.call : args.first).to_s }
    allow(Async::WebSocket::Client).to receive(:connect) do |endpoint, **_options|
      addresses << endpoint.url.to_s
      conns << conn_class.new
      conns.last
    end
    allow(Monadic::LiveResponses).to receive(:forget)
    # None of the other providers' connection is to be touched.
    %i[run_sts_bridge! sts_connect_and_run build_sts_session_update_payload send_sts_session_update
       sts_append_tools_guidance sts_writer_loop sts_reader_loop].each do |name|
      allow(harness).to receive(name) { raise "#{name} was called for a live conversation" }
    end
  end

  it 'has its own entry in the table of providers, and is not held as an OpenAI realtime model' do
    expect(WebSocketHelper::STS_PROVIDER_PROFILES).to have_key('openai_live')
    expect(harness.sts_provider_for('gpt-live-1.2')).to eq('openai_live')
    expect(harness.sts_live?('gpt-live-1.2')).to be(true)
    expect(harness.sts_live?('gpt-realtime-2.1')).to be(false)
    expect(WebSocketHelper::STS_PROVIDER_PROFILES['openai_live'][:url]).to eq('wss://api.openai.com/v1/live/sessions')
  end

  it 'opens at a Start, with the instructions of the conversation and that there are no tools' do
    harness.session[:parameters]['sts_tools'] = false
    Async do
      conn = begun(own::KEY => 'Answer in one sentence.')
      first = conn.sent.first
      language = Monadic::Utils::LanguageConfig.system_prompt_for_language('ja').to_s.strip
      expect(first['session']['instructions'])
        .to eq(["The app prompt.\n\n#{own::HEADING}\n\nAnswer in one sentence.", language,
                Monadic::LiveBridge::WITHOUT_TOOLS].reject(&:empty?).join("\n\n"))
      expect(first['session'].keys).to contain_exactly('model', 'instructions', 'audio', 'store', 'delegation')
      expect(first['session']['model']).to eq('gpt-live-1.2')
      expect(first['session']['delegation']).to eq('type' => 'client')
      expect(addresses).to eq(['wss://api.openai.com/v1/live/sessions'])
      expect(notices).to eq([{ 'state' => 'accepted', 'span' => 'one' }, { 'state' => 'started', 'span' => 'one' }])
      harness.handle_sts_stop(nil, {})
      closed
    end
  end

  it "begins in the language of the interface when the conversation's language is automatic" do
    harness.session[:parameters].merge!('conversation_language' => 'auto', 'ui_language' => 'ja')
    Async do
      conn = begun
      expect(conn.sent.first['session']['instructions'])
        .to include('Default to Japanese when there is no prior user message')
      harness.handle_sts_stop(nil, {})
      closed
    end
  end

  it 'tells a conversation of a practice app its two languages, and another app none' do
    [[{ 'language_practice' => true }, true], [{}, false]].each do |settings, told|
      stub_const('APPS', { 'Live' => Struct.new(:settings).new(settings) })
      Async do
        instructions = begun.sent.first['session']['instructions']
        expect(instructions.include?('LANGUAGES: The language being practised')).to be(told)
        harness.handle_sts_stop(nil, {})
        closed
      end
    end
  end

  it 'opens nothing at audio alone, before a Start or after a Stop' do
    Async do
      harness.handle_sts_audio_chunk(nil, { 'content' => audio, 'chat_model' => 'gpt-live-1.2' })
      expect(conns).to eq([])
      expect(harness.session[:_sts]).to be_nil

      conn = begun
      harness.handle_sts_audio_chunk(nil, { 'content' => audio })
      wait_until { conn.types.include?('session.input_audio.append') }
      harness.handle_sts_stop(nil, {})
      closed
      3.times { harness.handle_sts_audio_chunk(nil, { 'content' => audio, 'chat_model' => 'gpt-live-1.2' }) }
      harness.handle_sts_audio_commit(nil, {})
      harness.handle_sts_initiate(nil, { 'chat_model' => 'gpt-live-1.2', 'span' => 'greeting' })
      sleep 0.02
    end
    expect(conns.size).to eq(1)
    expect(conns.first.types.uniq).to eq(%w[session.start session.input_audio.append session.close])
    expect(conns.first.types.count('session.close')).to eq(1)
    expect(harness.session[:_sts]).to be_nil
    expect(harness.session[span_key]).to be_nil
    expect(errors).to eq([])
  end

  it 'opens nothing at audio alone in an app that takes no instructions of the user' do
    harness.session[:parameters].merge!('app_name' => 'Plain', 'initial_prompt' => 'Plain prompt.')
    Async do
      harness.handle_sts_audio_chunk(nil, { 'content' => audio, 'chat_model' => 'gpt-live-1.2' })
      harness.handle_sts_audio_chunk(nil, { 'content' => audio })
      sleep 0.02
    end
    expect(conns).to eq([])
    expect(harness.session[:_sts]).to be_nil
  end

  it 'keeps its bridge when a Start of the same name comes with another model' do
    Async do
      begun
      live = bridge
      start('chat_model' => 'gpt-realtime-2.1')
      sleep 0.02
      expect(bridge).to equal(live)
      expect(harness.session[:_sts].keys).not_to include(:cmd_queue)
      harness.handle_sts_stop(nil, {})
      closed
    end
    expect(conns.size).to eq(1)
  end

  it 'ends a conversation begun with another model when the model becomes this one, and tells the page' do
    allow(harness).to receive(:run_sts_bridge!) { sleep }
    Async do |task|
      harness.session[:parameters]['model'] = 'gpt-realtime-2.1'
      start('chat_model' => 'gpt-realtime-2.1')
      expect(harness.session[:_sts][:provider]).to eq('openai')
      harness.session[:parameters]['model'] = 'gpt-live-1.2'
      harness.teardown_sts_session(harness.session, keep_span: true)
      expect(harness.session[span_key]).not_to be_nil
      harness.handle_sts_audio_chunk(nil, { 'content' => audio })
      harness.handle_sts_audio_chunk(nil, { 'content' => audio })
      task.children.each(&:stop)
    end
    expect(conns).to eq([])
    expect(harness.session[span_key]).to be_nil
    expect(harness.session[:_sts]).to be_nil
    expect(notices).to eq([{ 'state' => 'accepted', 'span' => 'one' }, { 'state' => 'stopped', 'span' => 'one' }])
  end

  it 'takes no word of a commit for an error while the conversation goes on' do
    Async do
      begun
      harness.handle_sts_audio_commit(nil, {})
      harness.handle_sts_stop(nil, {})
      closed
    end
    expect(errors).to eq([])
  end

  it 'makes cards of what the two said, the rest at the Stop, and tells the page once that it stopped' do
    Async do
      conn = begun(own::KEY => 'Answer in one sentence.')
      say(conn, :assistant, 'It is sunny.', 3000, 4000)
      say(conn, :user, 'How is the weather?', 2000, 2800)
      say(conn, :user, 'And tomorrow?', 9000, 9500)
      wait_until { sent.count { |m| m['type'] == 'stt_partial' } == 2 }
      harness.handle_sts_stop(nil, {})
      say(conn, :user, 'Too late', 12_000, 12_400)
      closed
    end
    talk = harness.session[:messages].drop(1)
    expect(talk.map { |m| [m['role'], m['text']] })
      .to eq([['user', 'How is the weather?'], ['assistant', 'It is sunny.'], ['user', 'And tomorrow?']])
    expect(talk.select { |m| m['role'] == 'user' }.map { |m| m[own::KEY] }.uniq).to eq(['Answer in one sentence.'])
    expect(talk.map { |m| m['app_name'] }.uniq).to eq(['Live'])
    expect(sent.count { |m| m['type'] == 'html' }).to eq(3)
    expect(sent.each_cons(2).filter_map { |m, after| after['content'] if m['event'] == 'speech_stopped' })
      .to eq(['How is the weather?', 'And tomorrow?'])
    expect(notices.last(2)).to eq([{ 'state' => 'started', 'span' => 'one' }, { 'state' => 'stopped', 'span' => 'one' }])
    expect(notices.count { |n| n['state'] == 'stopped' }).to eq(1)
    expect(conns.first.types.count('session.close')).to eq(1)
    expect(harness.session[:_sts]).to be_nil
    expect(harness.session[span_key]).to be_nil
  end

  it 'puts how loud and how long the user spoke on their message, in an app that shows it' do
    loud = [([16_000, -16_000] * 12_000).pack('s<*')].pack('m0')
    [{ 'user_speech_display' => 'waveform' }, {}].each do |settings|
      allow(harness).to receive(:sts_app_settings).and_return(settings)
      Async do
        conn = begun
        harness.handle_sts_audio_chunk(nil, { 'content' => loud })
        say(conn, :user, 'Guten Morgen', 0, 1000)
        wait_until { sent.any? { |m| m['type'] == 'stt_partial' } }
        harness.handle_sts_stop(nil, {})
        closed
      end
      card = sent.reverse.find { |m| m['type'] == 'html' }['content']
      expect(card['text']).to eq('Guten Morgen')
      expect(card['spoken']).to eq(settings.empty? ? nil : { 'levels' => [9] * 10, 'seconds' => 1.0 })
      sent.clear
    end
  end

  it 'ends the conversation when it is taken down, tells the page, and is not made again' do
    Async do
      conn = begun
      say(conn, :user, 'Half a sentence', 0, 500)
      wait_until { sent.any? { |m| m['type'] == 'stt_partial' } }
      harness.teardown_sts_session(harness.session, keep_span: true)
      harness.teardown_sts_session(harness.session, keep_span: true)
      expect(harness.session[:_sts]).to be_nil
      expect(harness.session[span_key]).to be_nil
      harness.handle_sts_audio_chunk(nil, { 'content' => audio, 'chat_model' => 'gpt-live-1.2' })
      closed
    end
    expect(notices.count { |n| n == { 'state' => 'stopped', 'span' => 'one' } }).to eq(1)
    expect(conns.first.types).to eq(%w[session.start session.close])
    expect(harness.session[:messages].size).to eq(1)
    expect(conns.size).to eq(1)
  end

  it 'lets the end of an earlier conversation leave a later one alone' do
    Async do
      first = begun
      harness.teardown_sts_session(harness.session)
      second = begun('span' => 'two')
      closed(first)
      sleep 0.02
      expect(bridge&.open?).to be(true)
      expect(harness.session[span_key][:name]).to eq('two')
      harness.handle_sts_stop(nil, {})
      closed(second)
    end
    expect(notices).to eq([{ 'state' => 'accepted', 'span' => 'one' }, { 'state' => 'started', 'span' => 'one' },
                           { 'state' => 'stopped', 'span' => 'one' }, { 'state' => 'accepted', 'span' => 'two' },
                           { 'state' => 'started', 'span' => 'two' }, { 'state' => 'stopped', 'span' => 'two' }])
  end

  it 'makes no card in a chat the session went on from' do
    Async do
      conn = begun
      say(conn, :user, 'For the first chat', 0, 500)
      wait_until { sent.any? { |m| m['type'] == 'stt_partial' } }
      harness.session[chat_key] = 'chat-2'
      harness.handle_sts_stop(nil, {})
      closed
    end
    expect(harness.session[:messages].size).to eq(1)
    expect(sent.count { |m| m['type'] == 'html' }).to eq(0)
  end

  it 'tells the page why a conversation ended by itself, and ends it' do
    Async do
      conn = begun
      conn.drop
      wait_until { harness.session[:_sts].nil? }
      harness.handle_sts_audio_chunk(nil, { 'content' => audio })
    end
    expect(errors).to eq(['Live conversation: the connection was lost.'])
    expect(notices.last).to eq('state' => 'stopped', 'span' => 'one')
    expect(sent.last).to include('reason' => 'connection_lost')
    expect(harness.session[span_key]).to be_nil
    expect(conns.size).to eq(1)
  end

  it "tells a refusal by the provider's code and not by its text" do
    Async do
      start
      wait_until { conns.any? && conns.last.types.include?('session.start') }
      conns.last.push('type' => 'error', 'error' => { 'code' => 'model_not_found', 'message' => 'Marrowfen echoed' })
      closed
      wait_until { harness.session[:_sts].nil? }
    end
    expect(errors).to eq(['Live conversation: the provider did not start the session (model_not_found).'])
    expect(sent.to_json).not_to include('Marrowfen')
  end

  describe 'in a chat that has turns already' do
    earlier = [{ 'role' => 'user', 'text' => 'Where is Ashcombe?' },
               { 'role' => 'assistant', 'text' => 'In the north.' },
               { 'role' => 'assistant', 'text' => 'A search card.', 'type' => 'search' },
               { 'role' => 'user', 'text' => '  ' },
               { 'role' => 'user', 'text' => 'And Brackenhall?', 'images' => [{ 'data' => 'SWxsdW1icmE=' }] }].freeze

    def given(conn) = conn.sent.first['session']['input']
    def message(role, text)
      { 'type' => 'message', 'role' => role,
        'content' => [{ 'type' => role == 'user' ? 'input_text' : 'output_text', 'text' => text }] }
    end

    before { harness.session[:parameters]['context_size'] = 100 }

    it "begins with the texts of the user's and the assistant's cards, in their order, and greets nobody again" do
      harness.session[:messages].concat(earlier.map(&:dup))
      Async do
        conn = begun('greet' => true)
        expect(given(conn)).to eq([message('user', 'Where is Ashcombe?'), message('assistant', 'In the north.'),
                                   message('user', 'And Brackenhall?')])
        expect(conn.writes.first).not_to include('SWxsdW1icmE=', 'A search card.', 'The app prompt.\n\nThe app prompt.')
        harness.handle_sts_stop(nil, {})
        closed
      end
      expect(logged).to include('[Live session=] history given=3 left out=0')
    end

    it 'gives the window of a live session: the first message and the last of the context size' do
      harness.session[:messages].concat(earlier.map(&:dup))
      harness.session[:parameters]['context_size'] = 1
      Async do
        conn = begun
        expect(given(conn)).to eq([message('user', 'And Brackenhall?')])
        harness.handle_sts_stop(nil, {})
        closed
      end
      harness.session[:parameters]['context_size'] = 0
      Async do
        conn = begun('span' => 'two')
        expect(conn.sent.first['session']).not_to have_key('input')
        harness.handle_sts_stop(nil, {})
        closed
      end
    end

    it 'gives the latest that the provider takes, and says how many were left out by their number alone' do
      limit = Monadic::LiveBridge::INPUT_MESSAGES
      (limit + 5).times { |n| harness.session[:messages] << { 'role' => n.even? ? 'user' : 'assistant', 'text' => "Fernhollow #{n}" } }
      harness.session[:parameters]['context_size'] = 500
      Async do
        conn = begun('greet' => true)
        expect(given(conn).size).to eq(limit)
        expect(given(conn).last).to eq(message('user', "Fernhollow #{limit + 4}"))
        expect(given(conn).first).to eq(message('assistant', 'Fernhollow 5'))
        harness.handle_sts_stop(nil, {})
        closed
      end
      expect(logged).to include("[Live session=] history given=#{limit} left out=5")
      expect(logged.grep(/history given/).join).not_to include('Fernhollow')
    end

    it 'opens nothing in a chat that hides words, whatever was said in it' do
      harness.session[:messages].concat(earlier.map(&:dup))
      allow(Monadic::Utils::Privacy::Taint).to receive(:allows?).with(harness.session, :live_conversation).and_return(false)
      allow(harness).to receive(:send_to_client)
      allow(harness).to receive(:notify_sts_privacy_blocked)
      Async do
        harness.send(:route_sts_control, nil, harness.session, { 'message' => 'STS_START', 'chat_model' => 'gpt-live-1.2', 'span' => 'one' },
                     handler: :handle_sts_start)
      end
      expect(conns).to eq([])
      expect(harness.session[:_sts]).to be_nil
    end
  end

  it 'asks for a greeting when the Start asks for one, in words of its own and none of the user' do
    Async do
      conn = begun('greet' => true)
      expect(conn.sent.first['session']['input']).to eq(
        [{ 'type' => 'message', 'role' => 'developer',
           'content' => [{ 'type' => 'input_text', 'text' => WebSocketHelper::STS_LIVE_GREETING }] }]
      )
      expect(WebSocketHelper::STS_LIVE_GREETING).to be_frozen
      harness.handle_sts_stop(nil, {})
      conn.push('type' => 'session.closed', 'usage' => { 'seconds' => 1 })
      wait_until { bridge.finished? }
    end
  end

  it 'asks for no greeting when the Start asks for none' do
    Async do
      conn = begun('greet' => false)
      expect(conn.sent.first['session']).not_to have_key('input')
      harness.handle_sts_stop(nil, {})
      conn.push('type' => 'session.closed', 'usage' => { 'seconds' => 1 })
      wait_until { bridge.finished? }
    end
  end

  it 'begins nothing with instructions too long for the provider, and cuts none' do
    harness.session[:messages].first['text'] = 'a' * 60_000
    Async { start }
    expect(conns).to eq([])
    expect(errors).to eq([WebSocketHelper::STS_LIVE_TOO_LONG])
    expect(harness.session[span_key]).to be_nil
  end

  it 'begins nothing without the key' do
    stub_const('CONFIG', {})
    Async { start }
    expect(conns).to eq([])
    expect(errors).to eq(['OPENAI_API_KEY is not configured'])
  end

  it 'writes what was said to the log by its start alone, and no instructions, audio or key' do
    Async do
      conn = begun(own::KEY => 'Quillmarsh instructions.')
      harness.handle_sts_audio_chunk(nil, { 'content' => audio })
      say(conn, :user, "Tarnwick #{'x' * 400} Brindlecove", 0, 500)
      wait_until { sent.any? { |m| m['type'] == 'stt_partial' } }
      conn.push('type' => 'session.started', 'session' => { 'instructions' => 'Quillmarsh instructions.', 'store' => false })
      harness.handle_sts_stop(nil, {})
      closed
    end
    text = logged.join("\n")
    %w[Quillmarsh Brindlecove Dunmoor].each { |word| expect(text).not_to include(word) }
    expect(text).not_to include(audio)
    expect(text).to include('user said: Tarnwick')
    expect(text).to include('(421 characters)')
    expect(text).to include('"instructions" => "(24 characters)"').or include('"instructions"=>"(24 characters)"')
  end

  describe 'with the tools on' do
    live = WebSocketHelper::STS_LIVE_TOOLS

    before do
      stub_const('Monadic::LiveBridge::TICK', 0.01)
      allow(SystemDefaults).to receive(:get_default_model).with('openai').and_return('backend-model')
    end

    def called(conn, call_id, name, arguments = '{}', id: 'item_1')
      conn.push('type' => 'response.event', 'delegation_id' => id,
                'event' => { 'type' => 'response.output_item.done',
                             'item' => { 'type' => 'function_call', 'call_id' => call_id, 'name' => name, 'arguments' => arguments } })
    end

    def output_of(conn, call_id)
      wait_until { conn.sent.any? { |e| e['type'] == 'response.item.create' && e['item']['call_id'] == call_id } }
      conn.sent.find { |e| e['type'] == 'response.item.create' && e['item']['call_id'] == call_id }['item']['output']
    end

    def finish
      harness.handle_sts_stop(nil, {})
      closed
    end

    it 'offers tools that read, and those that work on the work screen, and none that asks the user or goes on behind' do
      expect(live).to eq(%w[get_current_time search_web library_list look_at_workbench write_section put_on_workbench
                            point_at_workbench draw_on_whiteboard open_in_browser scroll_browser browser_history])
      live.each { |name| expect([name, WebSocketHelper::STS_TOOLS.fetch(name)[:background]]).to eq([name, nil]) }
      expect(WebSocketHelper::STS_IMAGE_PROVIDERS).not_to include(WebSocketHelper::STS_LIVE)
    end

    it 'asks for a backend with the default model of a chat, what the conversation is told, and those tools' do
      allow(Monadic::WebSearchSetting).to receive(:on?).and_return(true)
      allow(Monadic::Utils::ProgressiveToolManager).to receive(:work_screen_available?).and_return(true)
      Async do
        conn = begun(own::KEY => 'Answer in one sentence.')
        session = conn.sent.first['session']
        backend = session['delegation']['responses']
        names = backend['tools'].map { |tool| tool['name'] }
        expect(session.keys).to contain_exactly('model', 'instructions', 'audio', 'store', 'delegation')
        expect(session['delegation'].keys).to eq(%w[type responses])
        expect(session['delegation']['type']).to eq('responses')
        expect(backend.keys).to contain_exactly('model', 'instructions', 'tools', 'tool_choice', 'parallel_tool_calls')
        expect(backend['model']).to eq('backend-model')
        expect(names).to include('get_current_time', 'look_at_workbench', 'search_web')
        expect(names - live).to eq([])
        expect(backend['tools'].map(&:keys).uniq).to eq([%w[type name description parameters strict]])
        expect(backend['tools'].map { |tool| tool['strict'] }.uniq).to eq([false])
        expect(backend['tools'].first['description']).to eq(WebSocketHelper::STS_TOOLS[names.first][:description])
        told = "The app prompt.\n\n#{own::HEADING}\n\nAnswer in one sentence."
        expect(backend['instructions']).to start_with(told)
        expect(backend['instructions']).to include(WebSocketHelper::STS_LIVE_BACKEND, WebSocketHelper::STS_TOOLS_GUIDANCE)
        desk = harness.send(:sts_workbench_guidance, names)
        expect(desk).to include('open_in_browser', 'write_section')
        expect(desk).not_to match(/press|run_code/)
        expect(backend['instructions']).to end_with(desk)
        expect(session['instructions']).to start_with(told)
        expect(session['instructions']).to end_with(format(Monadic::LiveBridge::WITH_TOOLS, names.join(', ')))
        expect(session['instructions']).not_to include(Monadic::LiveBridge::WITHOUT_TOOLS)
        finish
      end
    end

    it 'asks for none where the app offers none of them, or no model is set for the backend' do
      allow(Monadic::OnlyTools).to receive(:for_session).and_return(%w[run_code])
      Async do
        conn = begun
        expect(conn.sent.first['session']['delegation']).to eq('type' => 'client')
        expect(conn.sent.first['session']['instructions']).to end_with(Monadic::LiveBridge::WITHOUT_TOOLS)
        called(conn, 'call_1', 'get_current_time')
        say(conn, :user, 'Hello', 0, 400)
        wait_until { sent.any? { |m| m['type'] == 'stt_partial' } }
        expect(conn.types).not_to include('response.item.create')
        finish
      end
    end

    it "tells the user's date and how far their clock is from UTC" do
      zone = ENV['TZ']
      ENV['TZ'] = 'Asia/Tokyo'
      allow(Time).to receive(:now).and_return(Time.utc(2026, 1, 1, 22, 30).localtime)
      told = WebSocketHelper::STS_TOOLS.fetch('get_current_time')[:call].call({}, {})
      expect(told).to eq('Current date and time: 2026-01-02 07:30:00 JST (UTC+09:00, Friday)')
    ensure
      ENV['TZ'] = zone
    end

    it 'asks for none where no model is set for the backend' do
      allow(SystemDefaults).to receive(:get_default_model).with('openai').and_return(nil)
      Async do
        conn = begun
        expect(conn.sent.first['session']['delegation']).to eq('type' => 'client')
        expect(conn.sent.first['session']['instructions']).to end_with(Monadic::LiveBridge::WITHOUT_TOOLS)
        finish
      end
    end

    it "runs a call of the backend's as a live session's tool is run, and gives its result back" do
      Async do
        conn = begun
        called(conn, 'call_1', 'get_current_time')
        expect(output_of(conn, 'call_1')).to start_with('Current date and time: ')
        conn.push('type' => 'response.event', 'delegation_id' => 'item_1', 'event' => { 'type' => 'response.completed' })
        wait_until { conn.types.include?('response.create') }
        expect(sent.select { |m| m['type'] == 'sts_tool_call' }.map { |m| m.slice('name', 'status', 'call_id') })
          .to eq([{ 'name' => 'get_current_time', 'status' => 'running', 'call_id' => 'call_1' },
                  { 'name' => 'get_current_time', 'status' => 'done', 'call_id' => 'call_1' }])
        finish
      end
    end

    it 'runs no tool that the conversation was not offered, and none closed for the chat since' do
      closed_now = []
      allow(Monadic::Utils::ProgressiveToolManager).to receive(:withheld_tool_names) { closed_now }
      Async do
        conn = begun
        %w[run_code ask_to_run_code press_in_browser library_search nothing_known].each_with_index do |name, n|
          called(conn, "call_#{n}", name)
          expect(output_of(conn, "call_#{n}")).to eq("❌ Unknown tool: #{name}")
        end
        closed_now << 'get_current_time'
        called(conn, 'call_time', 'get_current_time')
        expect(output_of(conn, 'call_time')).to eq('❌ Unknown tool: get_current_time')
        finish
      end
    end

    describe 'tools that work on the work screen' do
      chat = Monadic::Workspace::Ids.generate(:chat)
      connections = Monadic::Consent::Connections
      made = Monadic::Workbench::Made
      folder = "#{Monadic::Workspace::Folders::ROOT_DIRNAME}/#{chat}"

      let(:gates) { Hash.new { |all, name| all[name] = Thread::Queue.new } }
      let(:ran) { [] }
      let(:trashed) { [] }
      let(:on_line) { [true] }

      before do
        WebSocketHelper::Replies.reset!
        allow(Thread.current).to receive(:[]).with(:websocket_session_id).and_return('tab-1')
        harness.session[chat_key] = chat
        harness.session[:_ws_generation] = 4
        harness.session[:parameters]['context_size'] = 10
        allow(connections).to receive(:live?) { |connection, id| on_line.last && [connection.tab, connection.generation, id] == ['tab-1', 4, chat] }
        allow(Monadic::Workbench::Board).to receive(:note_turn)
        allow(Monadic::Workbench::Focus).to receive(:after_tool)
        allow(Monadic::Workspace::StoppedReplies).to receive(:record)
        allow(Monadic::Workbench::Shown).to receive(:running?) { |id| WebSocketHelper::Replies.find(id)&.phase == :running }
        allow(made).to receive(:close) { |id| trashed << [id, made.seal(id)] }
        # Writes the file named in its arguments; one named slow waits first.
        writes = lambda do |args, _session, context|
          ran << [args['name'], Monadic::Workspace::ChatScope.current&.chat_id]
          begin
            gates[args['name']].pop if args['name'].start_with?('slow')
          ensure
            # One that is stopped still writes a little later.
            sleep 0.05 if args['name'].start_with?('slow')
            made.add(context[:workbench].request_id, "#{folder}/#{args['name']}.md", chat_id: chat)
          end
          "Wrote #{args['name']}."
        end
        table = WebSocketHelper::STS_TOOLS.merge(
          'write_section' => WebSocketHelper::STS_TOOLS['write_section'].merge(call: writes)
        )
        allow(WebSocketHelper).to receive(:sts_tools_for).and_return(table)
        allow(harness).to receive(:detect_language).and_return('en')
      end

      after { WebSocketHelper::Replies.reset! }

      def write(conn, call_id, name, id: 'item_1')
        called(conn, call_id, 'write_section', { 'name' => name }.to_json, id: id)
      end

      def cards(role) = harness.session[:messages].select { |m| m['role'] == role }
      def files(message) = Array(message['workbench_made']).map { |path| File.basename(path.is_a?(Hash) ? path['path'] : path, '.md') }
      def replies = WebSocketHelper::Replies.instance_variable_get(:@handles)

      def speak(conn, speaker, text, from)
        before = harness.session[:messages].size
        say(conn, speaker, text, from, from + 200)
        other = speaker == :user ? :assistant : :user
        say(conn, other, '...', from + 9000, from + 9100)
        allow(bridge.instance_variable_get(:@transcript)).to receive(:take).and_wrap_original do |give, now|
          give.call(now + 3600)
        end
        wait_until { harness.session[:messages].size > before }
      end

      it "gives what a tool made to the assistant's card that comes after it, and ends the request" do
        Async do
          conn = begun
          speak(conn, :user, 'Write the list.', 0)
          write(conn, 'call_1', 'list')
          expect(output_of(conn, 'call_1')).to eq('Wrote list.')
          wait_until { bridge && harness.session[:_sts][:works]['item_1'][:threads].empty? }
          speak(conn, :assistant, 'It is written.', 20_000)
          card = cards('assistant').last
          expect(files(card)).to eq(['list'])
          expect(cards('user').first['request_id']).to eq(card['reply_to'])
          wait_until { replies.empty? }
          write(conn, 'call_2', 'more')
          output_of(conn, 'call_2')
          wait_until { harness.session[:_sts][:works]['item_1'][:threads].empty? }
          speak(conn, :assistant, 'And more.', 40_000)
          expect(files(cards('assistant').last)).to eq(['more'])
          finish
        end
        expect(ran).to eq([['list', chat], ['more', chat]])
        expect(trashed.flat_map(&:last)).to eq([])
      end

      it 'keeps the records from a card that comes while the tool runs' do
        Async do
          conn = begun
          write(conn, 'call_1', 'slow_a')
          wait_until { ran.any? }
          speak(conn, :assistant, 'I am writing it now.', 0)
          expect(cards('assistant').last).not_to have_key('workbench_made')
          gates['slow_a'] << true
          expect(output_of(conn, 'call_1')).to eq('Wrote slow_a.')
          wait_until { harness.session[:_sts][:works]['item_1'][:threads].empty? }
          speak(conn, :assistant, 'Done.', 20_000)
          expect(files(cards('assistant').last)).to eq(['slow_a'])
          finish
        end
      end

      it "gives what no card took to the last card of the assistant's when the conversation ends in its chat" do
        allow(harness).to receive(:sts_merge_conversation_fragments!).and_return(false)
        Async do
          conn = begun
          speak(conn, :assistant, 'Hello.', 0)
          write(conn, 'call_1', 'late')
          output_of(conn, 'call_1')
          wait_until { harness.session[:_sts][:works]['item_1'][:threads].empty? }
          finish
        end
        expect(files(cards('assistant').last)).to eq(['late'])
        expect(sent.select { |m| m['type'] == 'sts_card_text' }.map { |m| m['mid'] }).to include(cards('assistant').last['mid'])
        expect(trashed.flat_map(&:last)).to eq([])
      end

      it 'stops the tool that runs, not what took its call, and clears away what it wrote once it ended' do
        Async do
          conn = begun
          speak(conn, :assistant, 'Hello.', 0)
          write(conn, 'call_1', 'slow_a')
          wait_until { ran.any? }
          state = harness.session[:_sts]
          threads = state[:works]['item_1'][:threads].dup
          request = state[:works]['item_1'][:request_id]
          expect(threads).not_to include(Thread.current)
          finish
          wait_until { trashed.any? && replies.empty? }
          expect(threads.map(&:alive?)).to eq([false])
          expect(trashed).to eq([[request, ["#{folder}/slow_a.md"]]])
          expect(replies).to be_empty
          expect(cards('assistant').last).not_to have_key('workbench_made')
        end
        expect(Monadic::Workspace::StoppedReplies).to have_received(:record).once
      end

      it 'ends the request that was being opened as the conversation ended, and runs no tool' do
        allow(Monadic::Workbench::Board).to receive(:note_turn) do
          WebSocketHelper.teardown_sts_session_for(harness.session)
        end
        Async do
          conn = begun
          speak(conn, :user, 'Write the list.', 0)
          expect(harness.session[:_sts]).not_to be_nil
          write(conn, 'call_1', 'list')
          wait_until { trashed.any? && replies.empty? }
          expect(replies).to be_empty
        end
        expect(ran).to eq([])
        expect(trashed.map(&:last)).to eq([[]])
        expect(WebSocketHelper::Replies.pending_for?(chat)).to be(false)
      end

      it 'does the same where the connection was lost: what is done goes to the last card, what runs is stopped' do
        Async do
          conn = begun
          speak(conn, :assistant, 'Hello.', 0)
          write(conn, 'call_1', 'late')
          output_of(conn, 'call_1')
          write(conn, 'call_2', 'slow_a', id: 'item_2')
          wait_until { ran.size == 2 }
          threads = harness.session[:_sts][:works]['item_2'][:threads].dup
          conn.drop
          wait_until { trashed.any? }
          expect(threads.map(&:alive?)).to eq([false])
        end
        expect(files(cards('assistant').last)).to eq(['late'])
        expect(trashed.flat_map(&:last)).to eq(["#{folder}/slow_a.md"])
      end

      it 'stops every tool of a request that runs' do
        Async do
          conn = begun
          write(conn, 'call_1', 'slow_a')
          write(conn, 'call_2', 'slow_b')
          wait_until { ran.size == 2 }
          threads = harness.session[:_sts][:works]['item_1'][:threads].dup
          finish
          wait_until { trashed.any? }
          expect(threads.map(&:alive?)).to eq([false, false])
        end
        expect(trashed.size).to eq(1)
        expect(trashed.first.last).to contain_exactly("#{folder}/slow_a.md", "#{folder}/slow_b.md")
      end

      it "ties the user's card that comes later to the request of the work it began" do
        Async do
          conn = begun
          write(conn, 'call_1', 'list')
          output_of(conn, 'call_1')
          request = harness.session[:_sts][:works]['item_1'][:request_id]
          speak(conn, :user, 'Write the list.', 0)
          expect(cards('user').last['request_id']).to eq(request)
          speak(conn, :user, 'And another thing.', 20_000)
          expect(cards('user').last).not_to have_key('request_id')
          finish
        end
      end

      it 'gives nothing to a card of the chat the session went on to, stopped there' do
        other = { 'role' => 'assistant', 'text' => 'Of another chat.' }
        Async do
          conn = begun
          write(conn, 'call_1', 'left')
          output_of(conn, 'call_1')
          wait_until { harness.session[:_sts][:works]['item_1'][:threads].empty? }
          harness.session[chat_key] = Monadic::Workspace::Ids.generate(:chat)
          harness.session[:messages] = [{ 'role' => 'system', 'text' => 'x' }, other]
          finish
        end
        expect(other.keys).to eq(%w[role text])
        expect(trashed.flat_map(&:last)).to eq(["#{folder}/left.md"])
      end

      it 'puts what was made in the trash, and on no card, once the session went on to another chat' do
        Async do
          conn = begun
          speak(conn, :assistant, 'Hello.', 0)
          write(conn, 'call_1', 'left')
          output_of(conn, 'call_1')
          wait_until { harness.session[:_sts][:works]['item_1'][:threads].empty? }
          other = { 'role' => 'assistant', 'text' => 'Of another chat.' }
          harness.session[chat_key] = Monadic::Workspace::Ids.generate(:chat)
          harness.session[:messages] = [other]
          harness.teardown_sts_session(harness.session)
          closed(conn)
          expect(other.keys).to eq(%w[role text])
        end
        expect(trashed.flat_map(&:last)).to eq(["#{folder}/left.md"])
      end

      it 'does not run one whose connection is gone or whose conversation changed before it began' do
        Async do
          conn = begun
          on_line << false
          write(conn, 'call_1', 'gone')
          expect(output_of(conn, 'call_1')).to eq(WebSocketHelper::STS_LIVE_MOVED)
          state = harness.session[:_sts]
          on_line << true
          answers = []
          finish
          harness.sts_live_run(harness.session, state,
                               { delegation: 'item_9', call_id: 'call_9', name: 'write_section', arguments: { 'name' => 'after' }, round: 1 },
                               ->(text, _image = nil) { answers << text }, 'tab-1')
          expect(answers).to eq([WebSocketHelper::STS_LIVE_MOVED])
          expect(state[:works]['item_9']).not_to have_key(:request_id)
        end
        expect(ran).to eq([])
      end

      it 'works in a chat that was made after the conversation began' do
        harness.session.delete(chat_key)
        Async do
          conn = begun
          harness.session[chat_key] = chat
          write(conn, 'call_1', 'first')
          expect(output_of(conn, 'call_1')).to eq('Wrote first.')
          finish
        end
        expect(ran).to eq([['first', chat]])
      end
    end

    describe "the backend's responses, deleted once the conversation is over" do
      {
        'a Stop' => lambda { |conn|
          harness.handle_sts_stop(nil, {})
          closed(conn)
        },
        'another chat' => lambda { |conn|
          harness.teardown_sts_session(harness.session)
          closed(conn)
        },
        'its time' => lambda { |conn|
          bridge.instance_variable_get(:@limits)[:total] = 0
          wait_until { conn.types.include?('session.close') }
          closed(conn)
        },
        'a lost connection' => ->(conn) { conn.drop },
        'the provider' => ->(conn) { closed(conn) }
      }.each do |how, ending|
        it "are given to be deleted once, ended by #{how}" do
          Async do
            conn = begun
            conn.push('type' => 'response.event', 'delegation_id' => 'item_1',
                      'event' => { 'type' => 'response.created', 'response' => { 'id' => 'resp_Corvane' } })
            conn.push('type' => 'session.usage.updated', 'usage' => { 'seconds' => 2 })
            held = bridge
            wait_until { held.seconds == 2 }
            expect(Monadic::LiveResponses).not_to have_received(:forget)
            instance_exec(conn, &ending)
            wait_until { held.finished? }
          end
          expect(Monadic::LiveResponses).to have_received(:forget)
            .with({ 'resp_Corvane' => false }, api_key: 'sk-test-Dunmoor', tag: anything).once
        end
      end
    end

    it 'runs no tool once the user switched the tools off' do
      allow(harness).to receive(:sts_execute_tool_safely).and_return('ran')
      Async do
        conn = begun
        called(conn, 'call_1', 'get_current_time')
        expect(output_of(conn, 'call_1')).to eq('ran')
        harness.session[:parameters]['sts_tools'] = false
        called(conn, 'call_2', 'get_current_time')
        expect(output_of(conn, 'call_2')).to eq(WebSocketHelper::STS_LIVE_TOOLS_OFF)
        finish
      end
      expect(harness).to have_received(:sts_execute_tool_safely).once
    end

    describe 'a look at the work screen' do
      picture = 'data:image/png;base64,SWxsdW1icmE='

      before do
        allow(Thread.current).to receive(:[]).with(:websocket_session_id).and_return('tab-1')
        allow(WebSocketHelper).to receive(:sts_view).with(harness.session, tab: 'tab-1').and_return(['notes.md'])
      end

      def looks(vision:)
        asked = []
        front = ['whiteboard']
        allow(Monadic::Utils::ModelSpec).to receive(:get_model_property).and_call_original
        allow(Monadic::Utils::ModelSpec).to receive(:get_model_property).with('backend-model', 'vision_capability').and_return(vision)
        allow(WebSocketHelper).to receive(:sts_attention).with(harness.session, tab: 'tab-1') { front.first }
        allow(WebSocketHelper).to receive(:sts_look_at_workbench) do |_args, _session, **how|
          asked << how.values_at(:provider, :tab, :attention, :view, :images)
          { output: 'A page about Ravenscar.', image: how[:images] ? { data_url: yield, caption: 'The whiteboard.' } : nil }
        end
        [asked, front]
      end

      it 'reads what the user has in front when the call comes, and gives its picture after its text and before the backend goes on' do
        asked, front = looks(vision: true) { picture }
        Async do
          conn = begun
          called(conn, 'call_1', 'look_at_workbench')
          expect(output_of(conn, 'call_1')).to eq('A page about Ravenscar.')
          wait_until { conn.types.include?('response.create') }
          made = conn.sent.select { |e| e['type'].start_with?('response.') }.map { |e| e.except('event_id') }
          expect(made).to eq(
            [{ 'type' => 'response.item.create',
               'item' => { 'type' => 'function_call_output', 'call_id' => 'call_1', 'output' => 'A page about Ravenscar.' } },
             { 'type' => 'response.item.create',
               'item' => { 'type' => 'message', 'role' => 'user',
                           'content' => [{ 'type' => 'input_text', 'text' => 'The whiteboard.' },
                                         { 'type' => 'input_image', 'image_url' => picture }] } },
             { 'type' => 'response.create' }]
          )
          front[0] = 'browser'
          called(conn, 'call_2', 'look_at_workbench')
          output_of(conn, 'call_2')
          finish
        end
        expect(asked).to eq([[WebSocketHelper::STS_LIVE, 'tab-1', 'whiteboard', ['notes.md'], true],
                             [WebSocketHelper::STS_LIVE, 'tab-1', 'browser', ['notes.md'], true]])
        expect(logged.join("\n")).not_to include('SWxsdW1icmE=')
        expect(logged).to include('[Live session=tab-1] tool result name=look_at_workbench output=(23 characters) image=(34 characters)')
      end

      [false, nil].each do |vision|
        it "asks for no picture where the backend's model takes none (#{vision.inspect})" do
          asked, = looks(vision: vision) { picture }
          Async do
            conn = begun
            called(conn, 'call_1', 'look_at_workbench')
            expect(output_of(conn, 'call_1')).to eq('A page about Ravenscar.')
            wait_until { conn.types.include?('response.create') }
            expect(conn.types.count('response.item.create')).to eq(1)
            finish
          end
          expect(asked.map(&:last)).to eq([false])
        end
      end

      it 'asks a look for a picture as its caller says, and by the provider where the caller says nothing' do
        allow(WebSocketHelper).to receive(:sts_look_at_workbench).and_call_original
        asked = []
        allow(Monadic::Workbench::Look).to receive(:run) do |_caller, **how|
          asked << how[:images]
          'Seen.'
        end
        [['openai', nil], ['openai', false], [WebSocketHelper::STS_LIVE, nil], [WebSocketHelper::STS_LIVE, true]].each do |provider, images|
          WebSocketHelper.sts_look_at_workbench({}, harness.session, tab: 'tab-1', provider: provider, images: images)
        end
        expect(asked).to eq([true, false, false, true])
      end

      it 'gives nothing that is no image, or is too large' do
        stub_const('Monadic::LiveBridge::IMAGE', 40)
        urls = ['https://example.com/a.png', 'data:text/html;base64,SWxsdW1icmE=', "#{picture}#{'A' * 8}", picture]
        looks(vision: true) { urls.shift }
        Async do
          conn = begun
          4.times do |n|
            called(conn, "call_#{n}", 'look_at_workbench', '{}', id: "item_#{n}")
            output_of(conn, "call_#{n}")
          end
          wait_until { conn.types.count('response.create') == 4 }
          expect(conn.sent.select { |e| e.dig('item', 'type') == 'message' }.map { |e| e['item']['content'][1]['image_url'] }).to eq([picture])
          finish
        end
      end
    end

    it 'stops a request that goes round too many times, and one that calls the same again and again' do
      rounds = WebSocketHelper::STS_TOOL_ROUNDS
      Async do
        conn = begun
        (rounds + 1).times do |n|
          called(conn, "call_#{n}", 'get_current_time', JSON.generate('n' => n))
          output_of(conn, "call_#{n}")
          wait_until { conn.types.count('response.create') == n + 1 }
          conn.push('type' => 'response.event', 'delegation_id' => 'item_1', 'event' => { 'type' => 'response.completed' })
        end
        expect(output_of(conn, "call_#{rounds - 1}")).to start_with('Current date and time: ')
        expect(output_of(conn, "call_#{rounds}")).to include("limit of #{rounds} rounds")
        ErrorPatternDetector::REPEAT_LIMIT.times { |n| called(conn, "again_#{n}", 'get_current_time', '{}', id: 'item_2') }
        expect(output_of(conn, "again_#{ErrorPatternDetector::REPEAT_LIMIT - 1}")).to include('was already called')
        expect(output_of(conn, 'again_0')).to start_with('Current date and time: ')
        finish
      end
    end

    it 'counts a round of several calls as one round' do
      rounds = WebSocketHelper::STS_TOOL_ROUNDS
      Async do
        conn = begun
        (rounds / 2 + 1).times do |n|
          2.times { |m| called(conn, "call_#{n}_#{m}", 'get_current_time', JSON.generate('n' => [n, m])) }
          2.times { |m| expect(output_of(conn, "call_#{n}_#{m}")).to start_with('Current date and time: ') }
          wait_until { conn.types.count('response.create') == n + 1 }
        end
        finish
      end
    end

    it 'answers for a call whose run failed, so that the backend can go on' do
      allow(harness).to receive(:sts_execute_tool_safely).and_raise('Wendlebury')
      Async do
        conn = begun
        called(conn, 'call_1', 'get_current_time')
        expect(output_of(conn, 'call_1')).to eq(Monadic::LiveBridge::NOT_RUN)
        wait_until { conn.types.include?('response.create') }
        finish
      end
    end

    it 'gives a tool the session of the conversation, in a thread of its own' do
      seen = []
      entry = WebSocketHelper::STS_TOOLS['get_current_time'].merge(call: lambda { |_args, session|
        seen << [session[chat_key], Thread.current == Thread.main]
        'Noon.'
      })
      allow(WebSocketHelper).to receive(:sts_tools_for).and_return('get_current_time' => entry)
      Async do
        conn = begun
        called(conn, 'call_1', 'get_current_time')
        expect(output_of(conn, 'call_1')).to eq('Noon.')
        finish
      end
      expect(seen).to eq([['chat-1', false]])
    end

    it 'tells the page why a conversation ended whose tools the provider did not take' do
      Async do
        conn = begun
        conn.push('type' => 'error', 'error' => { 'code' => 'responses_validation_failed', 'message' => 'Bad.' })
        wait_until { conn.types.include?('session.close') }
        closed
        wait_until { harness.session[:_sts].nil? }
      end
      expect(errors).to eq(['Live conversation: the provider did not take the tools, so the session was closed (responses_validation_failed).'])
    end
  end

  describe 'with Meta' do
    let(:model) { 'muse-realtime-voice-1.0' }

    before do
      stub_const('CONFIG', { 'META_API_KEY' => 'key-Dunmoor' })
      harness.session[:parameters]['model'] = model
      allow(Monadic::WebSearchSetting).to receive(:on?).and_return(true)
    end

    def opened(obj = {})
      start({ 'chat_model' => model }.merge(obj))
      wait_until { conns.last&.sent&.any? }
      conns.last.push('type' => 'session.created', 'message' => { 'type' => 'session.created', 'session' => { 'model' => model } })
      wait_until { bridge&.open? }
      conns.last.sent.first
    end

    it 'is held by its own bridge, with the work done by this side' do
      harness.session[:parameters]['sts_voice'] = 'lamp'
      harness.session[:parameters]['context_size'] = 100
      harness.session[:messages] << { 'role' => 'user', 'text' => 'Earlier.' }
      Async do
        first = opened
        expect(bridge).to be_a(Monadic::MetaLiveBridge)
        expect(addresses).to eq(['wss://api.meta.ai/v1/voice/realtime'])
        expect(first['model']).to eq(model)
        expect(first['session']['delegation']).to eq('type' => 'CLIENT')
        expect(first['session']['delegation_instructions']).to include('look_at_workbench', 'web_search')
        expect(first['session']['preseeded_history']).to eq([{ 'role' => 'user', 'text' => 'Earlier.' }])
        expect(first.dig('session', 'audio', 'output', 'voice')).to eq('lamp')
        expect(harness.session[:_sts][:offered_tool_names] - WebSocketHelper::STS_LIVE_TOOLS).to eq([])
        harness.handle_sts_stop(nil, {})
        wait_until { notices.last == { 'state' => 'stopped', 'span' => 'one' } }
      end.wait
      expect(logged.join).not_to include('Dunmoor')
      expect(Monadic::LiveResponses).not_to have_received(:forget)
    end

    it 'asks before each request whether the tools are still on' do
      Async do
        opened
        on = bridge.instance_variable_get(:@tools_on)
        expect(on.call).to be(true)
        harness.session[:parameters]['sts_tools'] = false
        expect(on.call).to be(false)
        harness.handle_sts_stop(nil, {})
      end.wait
    end

    it "is given the app's silence before a turn ends, as the nearest the provider takes" do
      allow(harness).to receive(:sts_app_settings).and_return({ sts_vad_silence_ms: 1000 })
      Async do
        first = opened
        expect(first.dig('session', 'audio', 'input', 'turn_detection', 'vad_settings', 'endpointing_delay_ms')).to eq(1000)
        harness.handle_sts_stop(nil, {})
      end.wait
    end

    it 'hands no work over while its tools are off, and takes no voice that is not its own' do
      harness.session[:parameters].merge!('sts_tools' => false, 'sts_voice' => 'alloy-9')
      Async do
        first = opened
        expect(first['session'].keys).not_to include('delegation', 'delegation_instructions')
        expect(first.dig('session', 'audio', 'output', 'voice')).to eq('jade')
        harness.handle_sts_stop(nil, {})
      end.wait
    end

    it 'searches the web only while the setting allows it' do
      allow(Monadic::WebSearchSetting).to receive(:on?).and_return(false)
      Async do
        expect(opened['session']['delegation_instructions']).not_to include('web_search')
        harness.handle_sts_stop(nil, {})
      end.wait
    end
  end
end

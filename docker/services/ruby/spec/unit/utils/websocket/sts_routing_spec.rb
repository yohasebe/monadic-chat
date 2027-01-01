# frozen_string_literal: true

require 'spec_helper'
require 'json'
require_relative '../../../../lib/monadic/utils/websocket'
require_relative '../../../../lib/monadic/utils/container_dependencies'

# Unit tests for the STS (speech-to-speech) audio routing decision in
# WebSocketHelper (websocket.rb). The STS bridge itself
# (lib/monadic/utils/websocket/sts_stream_handler.rb) is implemented by a
# parallel workstream; these specs stub the pinned interface names
# (sts_session_capable?, handle_sts_audio_chunk/commit/abort) and pin the
# three routing decisions plus the once-per-session privacy error:
#
#   1. :stt             — model is not STS-capable → legacy handlers
#   2. :sts             — model is STS-capable, the chat hides no words → STS handlers
#   3. :privacy_blocked — model is STS-capable AND the chat hides words
#                         → one error message per session, no audio routed
RSpec.describe "WebSocketHelper STS audio routing" do
  # Host including the helper with recording stubs for the pinned STS
  # interface (the real handler module does not exist yet).
  let(:host) do
    Class.new do
      include WebSocketHelper

      attr_reader :calls

      def initialize(sts_capable:)
        @sts_capable = sts_capable
        @calls = []
      end

      def sts_session_capable?(_session, _obj = nil)
        @sts_capable
      end

      def handle_sts_audio_chunk(_connection, _obj)
        @calls << :handle_sts_audio_chunk
      end

      def handle_sts_audio_commit(_connection, _obj)
        @calls << :handle_sts_audio_commit
      end

      def handle_sts_audio_abort(_connection, _obj)
        @calls << :handle_sts_audio_abort
      end

      def handle_sts_initiate(_connection, _obj)
        @calls << :handle_sts_initiate
      end
    end
  end

  # Fake connection capturing frames written by send_to_client.
  let(:writes) { [] }
  let(:connection) do
    c = Object.new
    writes_ref = writes
    c.define_singleton_method(:write) { |body| writes_ref << body }
    c.define_singleton_method(:flush) { nil }
    c
  end

  let(:obj) { { "message" => "AUDIO_CHUNK", "audio" => "AAAA" } }

  def make_session(hides_words:, app_name: "VoiceChatOpenAI")
    { parameters: { "app_name" => app_name } }.tap do |session|
      next unless hides_words

      Monadic::Workspace::Chats.start_new!(session)
      Monadic::Utils::Privacy::Words.start!(session)
    end
  end

  after do
    words = Monadic::Utils::Privacy::Words
    words::LOCK.synchronize { words::TABLES.clear }
  end

  describe "non-STS-capable model" do
    it "routes AUDIO_CHUNK to the legacy handler" do
      h = host.new(sts_capable: false)
      allow(h).to receive(:handle_audio_chunk) { h.calls << :handle_audio_chunk }
      h.send(:route_audio_event, connection, make_session(hides_words: false), obj,
             sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)
      expect(h.calls).to eq([:handle_audio_chunk])
      expect(writes).to be_empty
    end

    it "never emits the error in a chat that hides words" do
      h = host.new(sts_capable: false)
      allow(h).to receive(:handle_audio_chunk) { h.calls << :handle_audio_chunk }
      h.send(:route_audio_event, connection, make_session(hides_words: true), obj,
             sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)
      expect(h.calls).to eq([:handle_audio_chunk])
      expect(writes).to be_empty
    end
  end

  describe "STS-capable model in a chat that hides no words" do
    it "routes AUDIO_CHUNK to the STS handler" do
      h = host.new(sts_capable: true)
      h.send(:route_audio_event, connection, make_session(hides_words: false), obj,
             sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)
      expect(h.calls).to eq([:handle_sts_audio_chunk])
    end

    it "routes AUDIO_COMMIT to the STS handler" do
      h = host.new(sts_capable: true)
      h.send(:route_audio_event, connection, make_session(hides_words: false), obj,
             sts_handler: :handle_sts_audio_commit, fallback: :handle_audio_commit)
      expect(h.calls).to eq([:handle_sts_audio_commit])
    end

    it "routes AUDIO_ABORT to the STS handler" do
      h = host.new(sts_capable: true)
      h.send(:route_audio_event, connection, make_session(hides_words: false), obj,
             sts_handler: :handle_sts_audio_abort, fallback: :handle_audio_abort)
      expect(h.calls).to eq([:handle_sts_audio_abort])
    end
  end

  describe "STS-capable model named with another app than the chat's" do
    let(:host_instance) { host.new(sts_capable: true) }
    let(:session) { make_session(hides_words: false).merge(messages: [{ "role" => "user", "text" => "hi", "app_name" => "VoiceChatOpenAI" }]) }

    it "opens and feeds no conversation, and shows the chat again on a Start" do
      stub_const("APPS", { "VoiceChatOpenAI" => double, "LiveConversationOpenAI" => double })
      allow(host_instance).to receive(:send_chat_to_page)
      allow(host_instance).to receive(:handle_sts_start) { host_instance.calls << :handle_sts_start }
      named = { "app_name" => "LiveConversationOpenAI" }
      3.times do
        host_instance.send(:route_audio_event, connection, session, obj.merge(named),
                           sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)
      end
      expect(writes).to be_empty
      host_instance.send(:route_sts_control, connection, session, { "message" => "STS_START" }.merge(named), handler: :handle_sts_start)
      expect(host_instance.calls).to be_empty
      expect(writes.join).to include("chat_of_another_app")
      expect(host_instance).to have_received(:send_chat_to_page).once

      own = { "app_name" => "VoiceChatOpenAI" }
      allow(Monadic::SecondOpinion::Targets).to receive(:own).and_return("openai")
      host_instance.send(:route_audio_event, connection, session, obj.merge(own, "chat_model" => "grok-voice"),
                         sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)
      expect(host_instance.calls).to be_empty
      host_instance.send(:route_audio_event, connection, session, obj.merge(own),
                         sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)
      expect(host_instance.calls).to eq([:handle_sts_audio_chunk])
    end
  end

  describe "a Start that comes without the settings of its app" do
    let(:host_instance) { host.new(sts_capable: true) }

    it "begins nothing, with nothing said or the chat's app gone either" do
      stub_const("APPS", { "VoiceChatOpenAI" => double(settings: {}), "LiveConversationOpenAI" => double(settings: {}) })
      allow(host_instance).to receive(:send_chat_to_page)
      allow(host_instance).to receive(:handle_sts_start) { host_instance.calls << :handle_sts_start }
      [["VoiceChatOpenAI", []], ["Gone", [{ "role" => "user", "text" => "hi", "app_name" => "Gone" }]]].each do |app, messages|
        session = { parameters: { "app_name" => app, "sts_tools" => true }, messages: messages }
        start = { "message" => "STS_START", "app_name" => "LiveConversationOpenAI" }
        host_instance.send(:route_sts_control, connection, session, start, handler: :handle_sts_start)
        expect(host_instance.calls).to be_empty
        session[:parameters] = { "app_name" => "LiveConversationOpenAI" }
        host_instance.send(:route_sts_control, connection, session, start, handler: :handle_sts_start)
        expect(host_instance.calls.shift).to eq(:handle_sts_start)
      end
    end
  end

  describe "STS-capable model in a chat that hides words" do
    it "blocks routing and sends a single explanatory error" do
      h = host.new(sts_capable: true)
      session = make_session(hides_words: true)
      h.send(:route_audio_event, connection, session, obj,
             sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)

      expect(h.calls).to be_empty
      expect(writes.size).to eq(1)
      payload = JSON.parse(writes.first)
      expect(payload["type"]).to eq("error")
      expect(payload["content"]).to match(/hides its words/i)
      expect(payload["content"]).to match(/speech-to-speech/i)
    end

    it "sends the error only once per session across repeated chunks" do
      h = host.new(sts_capable: true)
      session = make_session(hides_words: true)
      3.times do
        h.send(:route_audio_event, connection, session, obj,
               sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)
      end
      expect(writes.size).to eq(1)
      expect(h.calls).to be_empty
    end

    it "blocks COMMIT and ABORT the same way" do
      h = host.new(sts_capable: true)
      session = make_session(hides_words: true)
      h.send(:route_audio_event, connection, session, obj,
             sts_handler: :handle_sts_audio_commit, fallback: :handle_audio_commit)
      h.send(:route_audio_event, connection, session, obj,
             sts_handler: :handle_sts_audio_abort, fallback: :handle_audio_abort)
      expect(h.calls).to be_empty
      # First event emits the error; the second is suppressed by the flag.
      expect(writes.size).to eq(1)
    end

    it "allows STS again in a fresh session (flag is per-session)" do
      h = host.new(sts_capable: true)
      h.send(:route_audio_event, connection, make_session(hides_words: true), obj,
             sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)
      h.send(:route_audio_event, connection, make_session(hides_words: false), obj,
             sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)
      expect(h.calls).to eq([:handle_sts_audio_chunk])
      expect(writes.size).to eq(1)
    end
  end

  describe "STS-capable model in a chat that hides its words with a word table" do
    let(:words) { Monadic::Utils::Privacy::Words }

    after { words::LOCK.synchronize { words::TABLES.clear } }

    # A table with no word in it yet keeps the voice closed too.
    def table_session
      make_session(hides_words: false).tap do |session|
        Monadic::Workspace::Chats.start_new!(session)
        words.start!(session)
      end
    end

    it "blocks the audio and says why" do
      h = host.new(sts_capable: true)
      h.send(:route_audio_event, connection, table_session, obj,
             sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)

      expect(h.calls).to be_empty
      payload = JSON.parse(writes.first)
      expect(payload["type"]).to eq("error")
      expect(payload["content"]).to match(/hides its words/)
      expect(payload["content"]).not_to match(/Privacy Filter/)
    end

    it "does not start a session either" do
      h = host.new(sts_capable: true)
      h.define_singleton_method(:handle_sts_start) { |_c, _o| calls << :handle_sts_start }
      h.send(:route_sts_control, connection, table_session, { "message" => "STS_START", "span" => "a1" }, handler: :handle_sts_start)

      expect(h.calls).to be_empty
      expect(writes.map { |w| JSON.parse(w) }.map { |p| p.slice("type", "state", "span") })
        .to eq([{ "type" => "error" }, { "type" => "sts_session", "state" => "stopped", "span" => "a1" }])
    end

    # Each way a chat is closed to the voice, for each message that could
    # open a conversation.
    closed = {
      "a table with no word in it" => ->(session) { Monadic::Utils::Privacy::Words.start!(session) },
      "a table that cannot be read" => ->(session) { Monadic::Utils::Privacy::Words.restore!(session, "not a table") },
      "a label and no table" => ->(session) { Monadic::Utils::Privacy::Taint.taint!(session) }
    }
    closed.each do |name, close|
      it "opens nothing for a Start, an Initiate or audio in a chat with #{name}" do
        taint = Monadic::Utils::Privacy::Taint
        session = make_session(hides_words: false)
        Monadic::Workspace::Chats.start_new!(session)
        close.call(session)
        h = host.new(sts_capable: true)
        h.define_singleton_method(:handle_sts_start) { |_c, _o| calls << :handle_sts_start }

        h.send(:route_sts_control, connection, session, { "message" => "STS_START" }, handler: :handle_sts_start)
        h.send(:route_sts_control, connection, session, { "message" => "STS_INITIATE" }, handler: :handle_sts_initiate)
        h.send(:route_audio_event, connection, session, obj,
               sts_handler: :handle_sts_audio_chunk, fallback: :handle_audio_chunk)

        expect(h.calls).to be_empty
      ensure
        taint::LOCK.synchronize { taint::CHATS.clear }
      end
    end
  end

  # UPDATE_PARAMS must tear the STS bridge down when app/model/voice
  # changes; otherwise the old bridge holds its upstream socket and
  # semaphore slot until the WebSocket closes.
  describe "UPDATE_PARAMS STS bridge teardown" do
    let(:plain_host) do
      Class.new do
        include WebSocketHelper
      end.new
    end

    def sts_fake_state
      {
        cmd_queue: Async::Queue.new,
        ready: Async::Condition.new,
        bridge_task: double(:bridge_task, stop: nil)
      }
    end

    def call_update_params(h, session, params)
      allow(h).to receive(:sync_session_state!)
      allow(h).to receive(:send_or_broadcast)
      h.send(:handle_ws_update_params, nil, { "params" => params }, session)
    end

    def sts_session_with_bridge(model: "gpt-realtime-2.1")
      { parameters: { "app_name" => "VoiceChatOpenAI", "model" => model },
        _sts: sts_fake_state }
    end

    it "tears the bridge down when the model changes" do
      session = sts_session_with_bridge
      call_update_params(plain_host, session, { "model" => "gpt-5.6-terra" })
      expect(session[:_sts]).to be_nil
    end

    it "tears the bridge down when the voice changes (bridge pins voice at creation)" do
      session = sts_session_with_bridge
      call_update_params(plain_host, session, { "tts_voice" => "nova" })
      expect(session[:_sts]).to be_nil
    end

    it "tears the bridge down when the app changes (instructions change)" do
      allow(Monadic::Utils::ContainerDependencies).to receive(:ensure_services_async)
      session = sts_session_with_bridge
      call_update_params(plain_host, session, { "app_name" => "ChatOpenAI" })
      expect(session[:_sts]).to be_nil
    end

    it "keeps the bridge when the update touches none of app/model/voice" do
      session = sts_session_with_bridge
      state = session[:_sts]
      call_update_params(plain_host, session, { "some_other" => "x" })
      expect(session[:_sts]).to equal(state)
    end

    it "no-ops when no bridge exists" do
      session = { parameters: { "app_name" => "VoiceChatOpenAI", "model" => "gpt-realtime-2.1" } }
      expect { call_update_params(plain_host, session, { "model" => "gpt-5.6-terra" }) }.not_to raise_error
    end
  end

  # Defense in depth: an STS realtime model must never reach the normal
  # chat-completions pipeline (raw provider 404). handle_ws_streaming
  # answers with a friendly error before doing any work.
  describe "normal-pipeline STS model guard (handle_ws_streaming)" do
    let(:plain_host) do
      Class.new do
        include WebSocketHelper
      end.new
    end

    it "rejects an STS model with a friendly error and does not start a turn" do
      h = plain_host
      broadcasts = []
      allow(h).to receive(:send_or_broadcast) { |msg, *_| broadcasts << JSON.parse(msg) }

      session = { parameters: {}, messages: [] }
      result = h.send(:handle_ws_streaming, nil,
                      { "message" => "hello", "model" => "gpt-realtime-2.1" }, session, nil)

      expect(result).to be_nil
      expect(broadcasts.length).to eq(1)
      expect(broadcasts.first["type"]).to eq("error")
      expect(broadcasts.first["content"]).to include("voice-only")
      expect(session[:messages]).to be_empty
    end

    it "does not guard a normal chat model (guard is a no-op for non-STS models)" do
      h = plain_host
      broadcasts = []
      allow(h).to receive(:send_or_broadcast) { |msg, *_| broadcasts << JSON.parse(msg) }
      # Stop right after the guard: the rest of the pipeline is out of scope
      # here, so make the first downstream step explode into a sentinel.
      allow(h).to receive(:initialize_token_counting) { raise StopIteration }

      session = { parameters: {}, messages: [] }
      expect do
        h.send(:handle_ws_streaming, nil,
               { "message" => "hello", "model" => "gpt-5.6-terra" }, session, nil)
      end.to raise_error(StopIteration)
      expect(broadcasts).to be_empty
    end
  end

  # STS_INITIATE routing: capability + privacy gates, ignored outside STS.
  describe "STS control routing (route_sts_control)" do
    it "routes to handle_sts_initiate in an STS session" do
      h = host.new(sts_capable: true)
      h.send(:route_sts_control, connection, make_session(hides_words: false), obj, handler: :handle_sts_initiate)
      expect(h.calls).to eq([:handle_sts_initiate])
    end

    it "is ignored outside STS sessions (no call, no error)" do
      h = host.new(sts_capable: false)
      expect do
        h.send(:route_sts_control, connection, make_session(hides_words: false), obj, handler: :handle_sts_initiate)
      end.not_to raise_error
      expect(h.calls).to be_empty
      expect(writes).to be_empty
    end

    it "says a Start that names its conversation stopped, outside STS sessions" do
      h = host.new(sts_capable: false)
      h.send(:route_sts_control, connection, make_session(hides_words: false),
             { "message" => "STS_START", "span" => "a1" }, handler: :handle_sts_initiate)
      expect(h.calls).to be_empty
      expect(writes.map { |w| JSON.parse(w) }).to eq([{ "type" => "sts_session", "state" => "stopped", "span" => "a1" }])
    end

    it "emits the notice instead of initiating in a chat that hides words" do
      h = host.new(sts_capable: true)
      h.send(:route_sts_control, connection, make_session(hides_words: true), obj, handler: :handle_sts_initiate)
      expect(h.calls).to be_empty
      expect(writes.map { |w| JSON.parse(w)["type"] }).to eq(%w[error sts_session])
    end
  end
end

# The chat_model hint on inbound audio messages. Routing from session
# parameters alone races the client's UPDATE_PARAMS broadcast (silently
# dropped while the socket is not OPEN or a suppression window is active):
# in that state the session still holds the previous chat model, every chunk
# routes to the legacy STT bridge, and the user's STT model — possibly a
# non-OpenAI one — gets sent to the OpenAI realtime endpoint. Observed live
# as "Realtime STT: Invalid value: 'coh...026'".
RSpec.describe 'sts_session_capable? chat_model hint' do
  let(:harness) do
    Class.new do
      include WebSocketHelper
      public :sts_session_capable?
    end.new
  end

  before do
    allow(Monadic::Utils::ModelSpec).to receive(:supports_speech_to_speech?) do |model|
      model == 'gpt-realtime-2.1'
    end
  end

  it 'routes to STS on the hint even when the session copy is stale' do
    session = { parameters: { 'model' => 'gpt-5.6-terra' } }
    obj = { 'chat_model' => 'gpt-realtime-2.1' }

    expect(harness.sts_session_capable?(session, obj)).to be true
  end

  it 'capability-checks the hint rather than trusting it' do
    session = { parameters: { 'model' => 'gpt-5.6-terra' } }
    obj = { 'chat_model' => 'gpt-5.6-terra' }

    expect(harness.sts_session_capable?(session, obj)).to be false
  end

  it 'falls back to session parameters when no hint is present' do
    session = { parameters: { 'model' => 'gpt-realtime-2.1' } }

    expect(harness.sts_session_capable?(session, {})).to be true
    expect(harness.sts_session_capable?(session)).to be true
  end

  it 'ignores a blank hint' do
    session = { parameters: { 'model' => 'gpt-realtime-2.1' } }

    expect(harness.sts_session_capable?(session, { 'chat_model' => ' ' })).to be true
  end

  # Production Rack sessions (SecureSessionHash) are not Hash subclasses but
  # do support []. The gate must duck-type — an is_a?(Hash) check passes every
  # plain-Hash spec fixture while silently disabling the feature in
  # production.
  it 'reads a Hash-like session object that is not a Hash' do
    session_like = Class.new do
      def initialize(params) = @params = params
      def [](key) = key.to_s == 'parameters' || key == :parameters ? @params : nil
    end.new({ 'model' => 'gpt-realtime-2.1' })

    expect(harness.sts_session_capable?(session_like)).to be true
  end

  it 'returns false for a session that does not respond to []' do
    expect(harness.sts_session_capable?(nil)).to be false
    expect(harness.sts_session_capable?(:not_a_session)).to be false
  end
end

# STS_START / STS_STOP routing (Live Conversation session lifecycle).
RSpec.describe 'STS_START / STS_STOP routing' do
  let(:calls) { [] }

  let(:harness) do
    made = calls
    Class.new do
      include WebSocketHelper
      public :route_sts_control
      attr_accessor :session

      define_method(:handle_sts_start) { |_c, obj| made << [:start, obj['greet']] }
      define_method(:handle_sts_stop)  { |_c, _o| made << [:stop] }
      define_method(:notify_sts_privacy_blocked) { |_c, _s| made << [:privacy_blocked] }
      def sts_privacy_active?(_s) = false
    end.new
  end

  before do
    allow(Monadic::Utils::ModelSpec).to receive(:supports_speech_to_speech?) do |m|
      m == 'gpt-realtime-2.1'
    end
  end

  it 'routes STS_START with the greet flag when the session is capable' do
    harness.session = { parameters: { 'model' => 'gpt-realtime-2.1' } }
    harness.route_sts_control(nil, harness.session,
                              { 'message' => 'STS_START', 'greet' => true,
                                'chat_model' => 'gpt-realtime-2.1' },
                              handler: :handle_sts_start)

    expect(calls).to eq([[:start, true]])
  end

  it 'ignores STS_START outside STS sessions' do
    harness.session = { parameters: { 'model' => 'gpt-5.6-terra' } }
    expect {
      harness.route_sts_control(nil, harness.session,
                                { 'message' => 'STS_START' }, handler: :handle_sts_start)
    }.not_to raise_error
    expect(calls).to be_empty
  end

  # Stopping must always work: it is routed WITHOUT the capability gate
  # (websocket.rb calls handle_sts_stop directly) and is a no-op without a
  # bridge — pinned in the handler specs. Here we pin the routing shape.
  it 'STS_STOP is dispatched without a capability gate' do
    src = File.read(File.expand_path('../../../../lib/monadic/utils/websocket.rb', __dir__))
    stop_case = src[/when "STS_STOP".*?when "/m]
    expect(stop_case).to include('handle_sts_stop(connection, obj)')
    expect(stop_case).not_to include('route_sts_control')
  end
end

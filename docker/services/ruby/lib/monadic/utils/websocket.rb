# frozen_string_literal: true

require 'timeout'
require 'net/http'
require 'uri'
require 'async'
require 'async/queue'
require 'async/websocket/adapters/rack'
require 'twitter_cldr'
require_relative 'error_formatter'
require_relative 'browser_access'
require_relative 'socket_proof'
require_relative '../workspace/chats'
require_relative '../workspace'
require_relative '../history'
require_relative '../agents/ai_user_agent'
require_relative 'boolean_parser'
require_relative 'extra_logger'
require_relative 'ssl_configuration'
require_relative 'string_utils'
require_relative '../shared_tools/monadic_session_state'
require_relative '../work_screen'
require_relative '../work_screen/app_versions'

# Load WebSocket sub-modules
require_relative 'websocket/connection_manager'
require_relative 'websocket/app_data'
require_relative 'websocket/tts_handler'
require_relative 'websocket/message_editor'
require_relative 'websocket/common_ground_handler'
require_relative 'websocket/audio_handler'
require_relative 'websocket/audio_stream_handler'
require_relative 'websocket/workbench_handler'
require_relative 'websocket/jupyter_handler'
require_relative 'websocket/library_handler'
require_relative 'websocket/reply_state'
require_relative 'websocket/stopped_answer'
require_relative 'websocket/reply_handle'
require_relative 'websocket/reply_speech'
require_relative 'websocket/streaming_handler'
require_relative 'websocket/html_handler'
require_relative 'websocket/misc_handlers'
require_relative 'websocket/privacy_handler'
require_relative 'websocket/word_table_handler'
require_relative 'websocket/taint_handler'
require_relative 'websocket/shown_chat_handler'
require_relative 'websocket/notes_keeper'
require_relative 'websocket/history_handler'
require_relative 'websocket/sts_stream_handler'
require_relative 'websocket/sts_live_handler'

Monadic::Utils::SSLConfiguration.configure! if defined?(Monadic::Utils::SSLConfiguration)

module WebSocketHelper
  include AIUserAgent
  include Monadic::SharedTools::MonadicSessionState

  # Access Rack session from thread-local storage in WebSocket context
  # This is necessary because WebSocket connections don't use the normal HTTP request/response cycle
  def session
    Thread.current[:rack_session] || (defined?(super) ? super : {})
  end

  # Safe session parameter access that handles both symbol and string keys
  # This ensures compatibility between import (uses :parameters) and runtime (uses "parameters")
  def get_session_params
    session[:parameters] || session["parameters"] || {}
  end

  # Returns :stale when a newer connection has the tab: nothing is saved.
  def sync_session_state!
    session_id = Thread.current[:websocket_session_id]
    return unless session_id

    params = get_session_params || {}
    Monadic::Utils::ExtraLogger.log { "[sync_session_state!] Session synced: #{session_id}" }

    WebSocketHelper.history_write(session) do
      next :stale unless WebSocketHelper.save_tab_state(session_id, session, params)

      record_history
    end
  end

  # Serialize the snapshot and its write with late terminal results.
  def self.history_write(sess, &block)
    lock = sess[:_history_write]
    lock ? lock.synchronize(&block) : yield
  end

  # A tool can finish on a thread with no tab of its own.
  def self.save_tab_state(session_id, session, params)
    update_session_state(
      session_id,
      messages: session[:messages] || [],
      parameters: params,
      chat_id: session[Monadic::Workspace::Chats::SESSION_KEY],
      chat_state: Monadic::Workspace::Chats.chat_state(session),
      generation: session[:_ws_generation]
    )
  end

  # The chat a connection goes on with. One that could not be settled is only
  # shown, and the connection stays.
  private def settle_tab_chat(session)
    Monadic::ChatOrigin.settle!(session, from: :tab)
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[WebSocket] the chat was not settled: #{e.class}" }
  end

  # A run added after its card was sent uses the same generation check
  # as the card before writing either the tab's state or the history.
  Monadic::Workbench::Terminal.on_late_run = lambda do |caller|
    sess = caller.session
    next unless caller.tab && sess[:chat_id] == caller.chat_id && sess[:_ws_generation] == caller.generation
    WebSocketHelper.history_write(sess) do
      next unless sess[:chat_id] == caller.chat_id && WebSocketHelper.save_tab_state(caller.tab, sess, sess[:parameters] || {})

      Monadic::History.record(sess, tab: caller.tab)
    end
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[History] terminal run not saved: #{e.class}" }
  end

  # Whether the history gives the chat to another tab (it was resumed there).
  def history_taken_elsewhere?(chat_id, tab, on_error: false)
    return false unless chat_id && Monadic::History.enabled?

    owner = Monadic::History::Store.default.owner(chat_id)
    !owner.nil? && owner != tab
  rescue StandardError
    on_error
  end

  # Keeps the chat in the conversation history (when that is on). A failure
  # is logged by its kind only, never with the conversation, and does not
  # stop the chat; it returns :unsaved.
  def record_history
    Monadic::History.record(session, tab: Thread.current[:websocket_session_id])
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[History] not saved: #{e.class}" }
    :unsaved
  end

  # Sentence segmentation using TwitterCLDR (faster and better RTL support than PragmaticSegmenter)
  # Returns an array of sentence strings
  def self.segment_sentences(text)
    return [] if text.nil? || text.empty?

    # Note: Must use .to_a before .map because the enumerator yields strings when iterated directly,
    # but returns [text, start_pos, end_pos] arrays when converted to array first
    TwitterCldr::Segmentation::BreakIterator.new(:en).each_sentence(text).to_a.map do |segment|
      # TwitterCLDR returns [text, start_pos, end_pos], extract just the text
      segment[0].strip
    end.reject(&:empty?)
  end

  def websocket_handler(env)
    # Falcon/Async handles the event loop automatically
    handle_websocket_connection(env)
  end

  # session is the connection's own: a new one, with nothing of the
  # cookie's session in it.
  def handle_websocket_connection(env, session: {})
    # The connection proves who opened it with its first message
    # (SocketProof); nothing below is done for one that does not. Messages
    # are not compressed: a compressed message is read with the ones before
    # it, so one that went missing would leave every later one unreadable.
    # A connection whose browser's credential goes is closed after what is
    # being written to it, apart from the request that pushed it out.
    close = lambda do |connection|
      Async { WebSocketHelper.close_connection(connection, Monadic::Utils::SocketProof::REFUSED, "not let in") }
    end
    say = ->(connection, text) { WebSocketHelper.write_to(connection, text) }
    Monadic::Utils::SocketProof.open(env, Monadic::Utils::BrowserAccess.shared, close: close, say: say) do |connection, proof|
      session[:version] ||= Monadic::VERSION
      session[:docker] = Monadic::Utils::Environment.in_container? unless session.key?(:docker)

      # Generate or retrieve session ID with tab isolation
      # Extract tab_id from query parameters for tab-specific session management
      query_params = Rack::Utils.parse_query(env["QUERY_STRING"])
      tab_id = query_params["tab_id"]

      ws_session_id = nil

      # If we have a tab_id, use it as part of the session identifier
      # This ensures each tab has its own isolated session
      if tab_id && !tab_id.empty?
        # Use tab_id as the session identifier directly
        # This ensures complete isolation between tabs
        ws_session_id = tab_id
      else
        # A connection without a tab id (none of the page's own) is a
        # session of its own.
        ws_session_id = SecureRandom.uuid
      end

      Monadic::Utils::ExtraLogger.log { "[WebSocket] Session initialized: #{ws_session_id} (tab_id: #{tab_id || 'none'})" }

      WebSocketHelper.add_connection_with_session(connection, ws_session_id)

      Thread.current[:websocket_session_id] = ws_session_id
      Thread.current[:rack_session] = session
      # What this connection starts (threads and fibers included) is done for
      # this chat.
      Monadic::Workspace::ChatScope.for_chat(session)
      # This connection's generation; writes from a connection it replaced
      # are ignored from now on.
      session[:_ws_generation] = WebSocketHelper.claim_session_state(ws_session_id)
      session[:_history_write] = Mutex.new

      # Tab isolation: a chat belongs to its tab, and the tab keeps it
      # between connections. The cookie's session is shared by every tab
      # and is not updated by this connection after it opens, so nothing of
      # a chat is taken from it: whatever it holds beyond the connection's
      # own keys is dropped first.
      Monadic::Workspace::Chats.clear_chat_state!(session)
      session[:messages] = []
      session[:parameters] = {}

      # Then restore saved state if it exists (for page refresh/reconnection).
      # A chat another tab took from the history while this one was away
      # goes on there: this tab starts a new chat instead of a stale copy.
      saved_state = WebSocketHelper.fetch_session_state(ws_session_id)
      saved_state = nil if saved_state && history_taken_elsewhere?(saved_state[:chat_id], ws_session_id)
      if saved_state
        session[:messages] = saved_state[:messages] if saved_state[:messages]
        if saved_state[:parameters]
          session[:parameters] ||= {}
          saved_state[:parameters].each do |key, value|
            session[:parameters][key] = value
          end
        end
      end

      # Reconnecting the same tab continues its chat, with what the chat
      # had besides its messages (tool results, the Session Context, the
      # privacy registry); anything else starts one.
      if saved_state && Monadic::Workspace::Ids.valid?(:chat, saved_state[:chat_id])
        (saved_state[:chat_state] || {}).each { |key, value| session[key] = value }
      end
      Monadic::ChatApp.name!(session)
      Monadic::Workspace::Chats.resume!(session, saved_state && saved_state[:chat_id])
      settle_tab_chat(session)
      Monadic::Workbench::Terminal.replace_from_messages!(session)
      sync_session_state!
      WebSocketHelper.register_live_session(ws_session_id, session, session[:_ws_generation], connection: connection)

      Monadic::Utils::ExtraLogger.log { "[WebSocket] Session state: #{saved_state ? 'restored' : 'new'} (#{ws_session_id})" }

      queue = Queue.new
      thread = nil
      # An AI User suggestion being written: kept apart from the reply, so
      # that what waits for the reply (HTML, PLAY_TTS) does not wait for it.
      suggestion = nil

      # Send initial load message immediately after connection
      handle_load_message(connection)
      send_workbench_view(connection, session, initial: true)
      send_word_table(connection, session) if chat_token(session)

      begin
        while message_data = connection.read
          begin
            obj = JSON.parse(message_data)
            obj = BooleanParser.parse_hash(obj)
          rescue JSON::ParserError => e
            DebugHelper.debug("Invalid JSON in WebSocket message: #{message_data.to_s.bytesize} bytes", category: :websocket, level: :error)
            send_to_client(connection, { "type" => "error", "content" => "invalid_message_format" })
            next
          end

          msg = obj["message"] || ""

          # Debug logging for all messages when EXTRA_LOGGING is enabled
          if msg == "UPDATE_LANGUAGE"
            Monadic::Utils::ExtraLogger.log { "WebSocket received UPDATE_LANGUAGE message\n  Full obj: #{obj.inspect}" }
          end

      # The chat the tab is in before the message: when the message puts the
      # tab in another one, the page is told the words of the chat it is in
      # after it.
      chat_before = chat_token(session)
      chat_id_before = session[Monadic::Workspace::Chats::SESSION_KEY]

      # A chat that hides words takes no speech, voice input or work screen.
      next if refused_for_taint?(session, msg)
      # One that is only shown takes nothing but what reads it or leaves it.
      next if refused_while_shown?(connection, session, obj)

      case msg
      when "TTS"
          handle_ws_tts(connection, obj, session)
        when "CANCEL"
          stop_reply_work(thread, keep: true)
          thread = nil
          stop_reply_work(suggestion)
          suggestion = nil
          drop_queued_replies(queue)

          handle_ws_cancel(Thread.current[:websocket_session_id])
        when "LIBRARY_LIST"
          handle_ws_library_list(connection, obj, session)
        when "LIBRARY_DELETE"
          handle_ws_library_delete(connection, obj, session)
        when "LIBRARY_RENAME"
          handle_ws_library_rename(connection, obj, session)
        when "LIBRARY_GET_CONVERSATION"
          handle_ws_library_get_conversation(connection, obj, session)
        when "CHECK_TOKEN"
          handle_ws_check_token(connection, obj, session)
        when "PING"
          # Send PONG only to the connection that sent PING (connection-specific keepalive)
          send_to_client(connection, { "type" => "pong" })
        when "WORK_SCREEN_TOKEN"
          # The pass for this tab's work screen socket (Monadic::WorkScreen)
          token = Monadic::WorkScreen::Tokens.issue(ws_session_id, session[:_ws_generation])
          send_to_client(connection, { "type" => "work_screen_token", "token" => token })
        when "WORKBENCH_VIEW"
          send_workbench_view(connection, session)
        when "WORKBENCH_ACTION"
          handle_ws_workbench_action(connection, obj, session)
        when "WORKBENCH_DOWNLOAD"
          handle_ws_workbench_download(connection, obj, session)
        when "WORKBENCH_PICTURE"
          handle_ws_workbench_picture(connection, obj, session)
        when "WORKBENCH_SENT_IMAGE"
          handle_ws_workbench_sent_image(connection, obj, session)
        when "LIBRARY_CONVERSATION_DRAFT"
          handle_ws_library_conversation_draft(connection, obj, session)
        when "LIBRARY_FROM_WORKBENCH"
          handle_ws_library_from_workbench(connection, obj, session)
        when "WORKBENCH_OPEN"
          handle_ws_workbench_open(connection, obj, session)
        when "WORKBENCH_OPEN_LIBRARY"
          handle_ws_workbench_open_library(connection, obj, session)
        when "WORKBENCH_VERSIONS"
          handle_ws_workbench_versions(connection, obj, session)
        when "WORKBENCH_OPEN_ATTACHMENT"
          handle_ws_workbench_open_attachment(connection, obj, session)
        when "WORKBENCH_OPEN_URL"
          handle_ws_workbench_open_url(connection, obj, session)
        when "WORKBENCH_APP"
          handle_ws_workbench_app(connection, obj, session)
        when "WORKBENCH_BROWSER"
          handle_ws_workbench_browser(connection, session)
        when "WORKBENCH_PAGE_TEXT"
          handle_ws_workbench_page_text(connection, obj, session)
        when "WORKBENCH_WHITEBOARD_NEW", "WORKBENCH_WHITEBOARD_SAVE"
          handle_ws_workbench_whiteboard(connection, obj, session)
        when "WORKBENCH_WHITEBOARD_IMAGE"
          handle_ws_workbench_whiteboard_image(connection, obj, session)
        when "WORKBENCH_WHITEBOARD_RESTORE"
          handle_ws_workbench_whiteboard_restore(connection, obj, session)
        when "WORKBENCH_BOOKMARK_OPEN"
          handle_ws_workbench_bookmark_open(connection, obj, session)
        when "WORKBENCH_TURN_VIEW"
          handle_ws_workbench_turn_view(connection, obj, session)
        when "JUPYTER_OPEN"
          handle_ws_jupyter_open(connection, obj, session)
        when "WORKBENCH_SELECT"
          handle_ws_workbench_select(connection, obj, session)
        when "WORKBENCH_IN_VIEW"
          handle_ws_workbench_in_view(obj, session)
        when "WORKBENCH_SHOW", "WORKBENCH_SHOW_REMOVE"
          # Sent by a page from before "Show to the assistant" was taken
          # out: dropped here, never taken as a message to answer.
          next
        when "RESET"
          # A reply still being written belongs to the chat being reset. It
          # is stopped as Cancel stops it, before the session is cleared:
          # otherwise its tools could finish later and write their results
          # (the last image, a gallery) into the next chat's session.
          stop_running_reply(thread, queue)
          thread = nil
          stop_running_reply(suggestion, nil)
          suggestion = nil
          handle_ws_reset(session)
          # The page's work screen follows the tab into its new chat.
          send_workbench_view(connection, session)
          send_common_ground(session, ws_session_id, fresh: true)
        when "LOAD"
          # Store ui_language in session parameters if provided
          if obj["ui_language"]
            session[:parameters] ||= {}
            session[:parameters]["ui_language"] = obj["ui_language"]
          end
          # LOAD re-derives the UI from the canon; a live STS bridge across
          # that is incoherent (and its merge span may predate the reload).
          # Every legitimate LOAD sender has already ended the conversation
          # client-side, so this is a no-op there — it exists for the import
          # / stray-tab paths.
          teardown_sts_session(session)
          # A page loaded again shows no Ask chip: the chat's offers go.
          by = [ws_session_id, session[:_ws_generation]]
          Monadic::SecondOpinion.decline(session, by: by)
          Monadic::BrowserPress.decline(session[Monadic::Workspace::Chats::SESSION_KEY], session[:messages], by: by)
          Monadic::CodeRunConsent.decline(session[Monadic::Workspace::Chats::SESSION_KEY], by: by)
          Monadic::HistoryConsent.decline(session[Monadic::Workspace::Chats::SESSION_KEY], by: by)
          handle_load_message(connection)
        when "OFFER_DECLINE"
          handle_ws_offer_decline(obj, session, ws_session_id)
        when "DELETE", "DELETE_PLAN", "DELETE_APPLY"
          handle_delete_message(connection, obj, thread: thread, queue: queue, suggestion: suggestion)
        when "COMMON_GROUND"
          handle_common_ground_press(connection, obj, thread: thread, queue: queue)
        when "EDIT"
          handle_edit_message(connection, obj, thread: thread, queue: queue)
        when "UPDATE_MCP_CONFIG"
          # The app's alone: a browser the app let in does not change it.
          handle_mcp_config_update(connection, obj) if proof.role == :app
        when "AI_USER_QUERY"
          suggestion = handle_ws_ai_user_query(connection, obj, session, thread, suggestion) || suggestion
        when "HTML"
          handle_ws_html(connection, obj, session, thread, queue)
        when "UPDATE_PARAMS"
          # Another app starts a new chat: a reply still being written for
          # the previous one is stopped first, as on Reset.
          change = Monadic::ChatApp.change(session, obj["params"])
          new_chat = change == :new_chat
          if new_chat
            stop_running_reply(thread, queue)
            thread = nil
            stop_running_reply(suggestion, nil)
            suggestion = nil
          end
          handle_ws_update_params(connection, obj, session, change)
          send_workbench_view(connection, session) if new_chat
          send_common_ground(session, ws_session_id, fresh: true) if new_chat
        when "IMPORT_APPLY"
          # A conversation read from a file replaces this tab's chat: what
          # is running for the current one is stopped first, as on Reset,
          # but only once the import is there to take (a stale or foreign
          # token leaves the chat alone).
          imported = WebSocketHelper.take_import(ws_session_id, obj["token"])
          if imported
            stop_running_reply(thread, queue)
            thread = nil
            stop_running_reply(suggestion, nil)
            suggestion = nil
          end
          handle_ws_import_apply(connection, obj, session, imported)
          send_workbench_view(connection, session) if imported
        when "HISTORY_LIST"
          handle_ws_history_list(connection, obj, session)
        when "HISTORY_READINGS"
          handle_ws_history_readings(connection, obj, session)
        when "HISTORY_RENAME"
          handle_ws_history_rename(connection, obj)
        when "HISTORY_FOLDERS"
          handle_ws_history_folders(connection, obj)
        when "HISTORY_DELETE"
          handle_ws_history_delete(connection, obj)
        when "HISTORY_RESUME"
          # A chat from the history replaces this tab's chat: what runs for
          # the current one is stopped first, as for an import, but only
          # when that chat can be resumed here.
          refusal = history_resume_refusal(obj, session)
          begin
            if refusal.nil?
              stop_running_reply(thread, queue)
              thread = nil
              stop_running_reply(suggestion, nil)
              suggestion = nil
            end
            handle_ws_history_resume(connection, obj, session, refusal)
            send_workbench_view(connection, session) if refusal.nil?
          ensure
            WebSocketHelper.release_chat(obj['chat_id'].to_s) if refusal.nil?
          end
        when "SYSTEM_PROMPT"
          handle_ws_system_prompt(connection, obj, session)
        when "SAMPLE"
          if Monadic::ChatApp.change(session, obj) == :refused
            refuse_other_app(connection, session, { "not_accepted" => true })
          else
            handle_ws_sample(connection, obj, session)
          end
        when "AUDIO"
          handle_audio_message(connection, obj)
        when "AUDIO_CHUNK"
          route_audio_event(connection, session, obj,
                            sts_handler: :handle_sts_audio_chunk,
                            fallback: :handle_audio_chunk)
        when "AUDIO_COMMIT"
          route_audio_event(connection, session, obj,
                            sts_handler: :handle_sts_audio_commit,
                            fallback: :handle_audio_commit)
        when "AUDIO_ABORT"
          route_audio_event(connection, session, obj,
                            sts_handler: :handle_sts_audio_abort,
                            fallback: :handle_audio_abort)
        when "STS_START"
          # Live Conversation session start (greet flag decides whether the
          # assistant opens the conversation). Same gates as the audio path.
          route_sts_control(connection, session, obj, handler: :handle_sts_start)
        when "STS_STOP"
          # Explicit stop: finalize the in-flight turn and tear the bridge
          # down. No capability gate — stopping must always work, and it is
          # a no-op when no bridge exists.
          handle_sts_stop(connection, obj)
        when "BROWSER_PRESS_LIVE"
          # The answer to the question above the browser about a button the
          # AI of a live conversation offered to press.
          handle_browser_press_live(connection, obj)
        when "CODE_RUN_LIVE"
          # The answer to the question near a live conversation's controls
          # about running code in the chat.
          handle_code_run_live(connection, obj)
        when "STS_INITIATE"
          # Legacy alias for STS_START with greet (kept honored).
          route_sts_control(connection, session, obj, handler: :handle_sts_initiate)
        when "UPDATE_LANGUAGE"
          handle_ws_update_language(connection, obj, session)
        when "STOP_TTS"
          handle_ws_stop_tts(connection, obj, session)
        when "PLAY_TTS"
          handle_ws_play_tts(connection, obj, session, thread)
        when "PRIVACY_EXPORT_ESTIMATE"
          handle_ws_privacy_export_estimate(connection, session)
        when "PRIVACY_EXPORT"
          handle_ws_privacy_export(connection, session, obj)
        when "WORDS_FIND"
          handle_ws_words_find(connection, session, obj)
        when "WORDS_CHANGE"
          handle_ws_words_change(connection, session, obj)
        when "PRIVACY_TOGGLE", "PRIVACY_REGISTRY", "VERIFY_CONFIDENCE"
          handle_ws_page_out_of_date(connection)
        else # fragment
          # One answer at a time: a send that arrives while one is running
          # is not accepted (busy: the page gives the text and attachments
          # back and leaves the running answer as it is).
          if reply_busy?(thread)
            send_error("answer_still_running", ws_session_id, { "not_accepted" => true, "busy" => true })
            next
          end
          next if first_reply_refused?(connection, obj, session)

          if Monadic::ChatApp.change(session, obj) == :refused
            refuse_other_app(connection, session, { "not_accepted" => true })
            next
          end
          obj = Monadic::ChatApp.message(session, obj)

          # A message that is not accepted (attachments that do not check
          # out, a privacy or voice-only refusal) starts no thread; the
          # answer already running stays the one Cancel and Reset stop.
          started = handle_ws_streaming(connection, obj, session, queue)
          thread = started if started
        end
        if chat_token(session) != chat_before
          send_word_table(connection, session)
          # The chat the tab left keeps no second opinion or press offer.
          if chat_id_before
            Monadic::SecondOpinion::Offers.decline(chat_id_before, of: Monadic::Consent::Connections.of(ws_session_id, session[:_ws_generation]))
          end
          Monadic::BrowserPress.decline(chat_id_before, of: [ws_session_id, session[:_ws_generation]])
          Monadic::CodeRunConsent.decline(chat_id_before, of: [ws_session_id, session[:_ws_generation]])
          Monadic::HistoryConsent.decline(chat_id_before, of: [ws_session_id, session[:_ws_generation]])
        end
      end # end while
    end

    rescue StandardError => e
      Monadic::Utils::ExtraLogger.log { "[WebSocket] Error in message loop: #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}" }
    ensure
      # Tear down any live STS bridge so the upstream OpenAI socket does not
      # outlive the client connection (the STT bridge dies with its writer;
      # the STS bridge is long-lived by design, so it needs an explicit stop).
      teardown_sts_session(session) if session
      # What the work screen was asked through this connection is not taken.
      Monadic::Workbench::Capture.revoke_tab(ws_session_id, generation: session[:_ws_generation]) if session

      WebSocketHelper.remove_connection_with_session(connection, ws_session_id)
      WebSocketHelper.unregister_live_session(ws_session_id, session[:_ws_generation]) if session
      Monadic::Workbench::Channel.connection_closed(ws_session_id, session[:_ws_generation], session) if session
      # Nothing stays staged for a tab with no connection left (a newer
      # connection of the same tab keeps what was staged for it).
      WebSocketHelper.drop_imports(ws_session_id) unless WebSocketHelper.live_session(ws_session_id)

      # What this connection was running ends before its session is saved:
      # its tokens go, the answer is stopped and waited for until its worker
      # ended it, then the suggestion, then answers it had not taken.
      Replies.forget_tokens(ws_session_id, session[:_ws_generation]) if session
      stop_reply_work(thread, ws_session_id)
      stop_reply_work(suggestion, ws_session_id)
      drop_queued_replies(queue, ws_session_id)

      Monadic::Utils::ExtraLogger.log { "[WebSocket] Connection closed for session #{ws_session_id}" }

      sync_session_state!

      Thread.current[:websocket_session_id] = nil
      Thread.current[:rack_session] = nil
      Monadic::Workspace::ChatScope.for_chat(nil)
    end
  end

  # Send a JSON message to a specific session, or broadcast to all if no session ID.
  # This centralizes the common pattern of session-targeted vs global delivery.
  def send_or_broadcast(message, session_id = Thread.current[:websocket_session_id])
    if session_id
      WebSocketHelper.send_to_session(message, session_id)
    else
      WebSocketHelper.broadcast_to_all(message)
    end
  end

  # After the reply threads are stopped: speech still being made for the
  # reply stops too (it starts when the text is done), and the browser is told.
  def handle_ws_cancel(ws_session_id)
    stop_tts_threads("CANCEL") if respond_to?(:stop_tts_threads, true)

    cancel_message = { "type" => "cancel" }.to_json
    if ws_session_id
      WebSocketHelper.send_to_session(cancel_message, ws_session_id)
    else
      WebSocketHelper.broadcast_to_all(cancel_message)
    end
  end

  # The ONE way to deliver an error to the client. Provider error text carries
  # account identifiers (xAI names the team UUID, Google the project number,
  # OpenAI the organization), and an error shown in the chat is saved with the
  # conversation and travels with any export — so the identifiers are scrubbed
  # here, once, instead of at every call site. The EXTRA_LOGGING trace records
  # the scrubbed text too.
  #
  # Building `{"type" => "error"}` inline elsewhere bypasses this and is pinned
  # against by spec/unit/utils/websocket/error_send_boundary_spec.rb.
  # content is usually a message string, but some callers send a structured
  # payload (an i18n key plus details), so scrubbing walks strings wherever
  # they sit rather than stringifying the whole thing.
  def send_error(content, session_id = Thread.current[:websocket_session_id], extra = {})
    scrubbed = scrub_error_content(content)
    if scrubbed != content
      Monadic::Utils::ExtraLogger.log { "[WebSocket] error text scrubbed before delivery: #{scrubbed.inspect}" }
    end
    payload = { "type" => "error", "content" => scrubbed }.merge(extra)
    send_or_broadcast(payload.to_json, session_id)
  end

  def scrub_error_content(content)
    case content
    when String then Monadic::Utils::ErrorFormatter.scrub_identifiers(content)
    when Hash then content.transform_values { |v| scrub_error_content(v) }
    when Array then content.map { |v| scrub_error_content(v) }
    else content
    end
  end

  # The pre-session delivery path (no session id yet). Error payloads get the
  # same scrubbing as send_error — this is the second and last way an error
  # reaches the client, so both are covered without touching call sites.
  def send_to_client(connection, message_hash)
    if message_hash.is_a?(Hash) && message_hash["type"] == "error"
      message_hash = message_hash.merge("content" => scrub_error_content(message_hash["content"]))
    end
    WebSocketHelper.write_to(connection, message_hash.to_json)
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[WebSocket] Error sending to client: #{e.message}" }
  end

  # --- STS (speech-to-speech) audio routing ---------------------------------

  # Route one inbound audio control message (AUDIO_CHUNK / AUDIO_COMMIT /
  # AUDIO_ABORT) to either the STS bridge or the legacy realtime-STT
  # handlers, based on route_audio_mode.
  private def route_audio_event(connection, session, obj, sts_handler:, fallback:)
    case route_audio_mode(session, obj)
    when :sts
      # Sound of a page that shows another app opens no conversation in
      # this chat; the Start was answered.
      return if live_refused?(session, obj)

      send(sts_handler, connection, obj)
    when :privacy_blocked
      notify_sts_privacy_blocked(connection, session)
    else
      send(fallback, connection, obj)
    end
  end

  # Route an STS control message (STS_START / STS_INITIATE). Same capability
  # + privacy gates as the audio path; silently ignored outside STS sessions
  # (a stray client should not crash anything).
  private def route_sts_control(connection, session, obj, handler:)
    unless sts_session_capable?(session, obj)
      Monadic::Utils::ExtraLogger.log do
        "[WebSocket] #{obj['message']} ignored (session is not STS-capable)"
      end
      # A Start that names its conversation is answered: the page has its
      # microphone open for it.
      name = WebSocketHelper.sts_span_name(obj)
      send_to_client(connection, WebSocketHelper.sts_session_notice("stopped", name)) if name
      return
    end

    if live_refused?(session, obj)
      send_to_client(connection, WebSocketHelper.sts_session_notice("stopped", WebSocketHelper.sts_span_name(obj)))
      refuse_other_app(connection, session, {})
    elsif sts_privacy_active?(session)
      notify_sts_privacy_blocked(connection, session)
      # The page has its microphone open by now: the conversation did not start.
      send_to_client(connection, WebSocketHelper.sts_session_notice("stopped", WebSocketHelper.sts_span_name(obj)))
    else
      send(handler, connection, obj)
    end
  end

  # Whether a live conversation is asked for with another app than the
  # session's, or with a model of another provider than the app's. The page
  # sends its settings right before a Start: without them the conversation
  # would have the prompt, the voice and the tools of another app.
  private def live_refused?(session, obj)
    return true unless ["", Monadic::ChatApp.of(session)].include?(obj["app_name"].to_s)

    model = obj["chat_model"].to_s
    model = session.dig(:parameters, "model").to_s if model.strip.empty?
    !Monadic::ChatApp.live_provider?(session, sts_provider_for(model))
  end

  # Decide where inbound voice audio goes for this session. Shared by all
  # three audio dispatch branches.
  #
  # Returns one of:
  #   :sts             — current model has the supports_speech_to_speech
  #                      capability; audio goes to the STS bridge
  #   :privacy_blocked — model is STS-capable but the chat hides words;
  #                      the conversation would be sent as written
  #   :stt             — default realtime-STT transcription path
  # `obj` (the inbound audio message) may carry a `chat_model` routing hint.
  # Deciding from session parameters alone races the client's UPDATE_PARAMS
  # broadcast, which is dropped silently while the socket is not OPEN or a
  # suppression window is active — the hint makes the decision input
  # deterministic. The hint is still capability-checked against model_spec,
  # so a client cannot switch pipelines with an arbitrary value.
  private def route_audio_mode(session, obj = nil)
    return :stt unless sts_session_capable?(session, obj)

    sts_privacy_active?(session) ? :privacy_blocked : :sts
  end

  # Speech-to-speech gets the conversation as written, so a chat that hides
  # its words keeps it closed.
  private def sts_privacy_active?(session)
    return false unless session.respond_to?(:[])

    !Monadic::Utils::Privacy::Taint.allows?(session, :live_conversation)
  end

  # Notify the user that STS is unavailable in a chat that hides its words.
  # Sent only once per session (tracked via :_sts_privacy_notice_sent) so a
  # stream of AUDIO_CHUNKs does not spam one error per chunk.
  private def notify_sts_privacy_blocked(connection, session)
    return if session[:_sts_privacy_notice_sent]

    session[:_sts_privacy_notice_sent] = true
    reason = "is unavailable in a conversation that hides its words. " \
             "Start a new conversation or choose a model without speech-to-speech support to use voice input."
    send_to_client(connection, {
      "type" => "error",
      "content" => "Speech-to-speech mode sends raw audio directly to the provider and #{reason}"
    })
  end

  # Handle MCP configuration update
  def handle_mcp_config_update(connection, obj)
    # Update configuration
    CONFIG["MCP_SERVER_ENABLED"] = obj["enabled"] # Keep as boolean
    CONFIG["MCP_SERVER_PORT"] = obj["port"] if obj["port"]

    # Write updated config to file (optional - depends on persistence requirements)
    # This would require implementing a save_config method

    # Send updated MCP server status
    if defined?(Monadic::MCP::Server)
      mcp_status = Monadic::MCP::Server.status
      send_to_client(connection, { "type" => "mcp_status", "content" => mcp_status })
    end

    send_to_client(connection, { "type" => "info", "content" => "MCP configuration updated" })
  end
end

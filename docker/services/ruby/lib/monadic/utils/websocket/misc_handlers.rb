# frozen_string_literal: true

# Miscellaneous WebSocket message handlers.
# Handles: CHECK_TOKEN, AI_USER_QUERY, UPDATE_PARAMS, SYSTEM_PROMPT,
# SAMPLE, UPDATE_LANGUAGE, and RESET messages.

require_relative '../../turn_state/notes'
require_relative '../../workbench/sent'
require_relative '../privacy/taint'
require_relative '../../own_instructions'
require_relative '../../chat_app'

module WebSocketHelper
  private def handle_ws_check_token(connection, obj, session)
    # Store ui_language in session parameters if provided
    if obj["ui_language"]
      session[:parameters] ||= {}
      session[:parameters]["ui_language"] = obj["ui_language"]
    end

    Monadic::Utils::ExtraLogger.log { "CHECK_TOKEN handler started" }

    if CONFIG["ERROR"].to_s == "true"
      send_to_client(connection, { "type" => "error", "content" => "Error reading ~/monadic/config/env" })
    else
      token = CONFIG["OPENAI_API_KEY"]

      Monadic::Utils::ExtraLogger.log { "CHECK_TOKEN: token present=#{!token.nil?}" }

      res = nil
      begin
        res = check_api_key(token) if token

        Monadic::Utils::ExtraLogger.log { "CHECK_TOKEN: res=#{res.inspect}\nCHECK_TOKEN: res.is_a?(Hash)=#{res.is_a?(Hash)}, res.key?('type')=#{res.is_a?(Hash) && res.key?('type')}" }

        if token && res.is_a?(Hash) && res.key?("type")
          if res["type"] == "error"
            Monadic::Utils::ExtraLogger.log { "CHECK_TOKEN: Sending token_not_verified (error)" }
            send_to_client(connection, { "type" => "token_not_verified", "token" => "", "content" => "" })
          else
            Monadic::Utils::ExtraLogger.log { "CHECK_TOKEN: Sending token_verified (success)" }
            # The key itself never goes to the page, whole or in part.
            send_to_client(connection, { "type" => "token_verified",
                      "content" => res["content"],
                      # "models" => res["models"],
                      "ai_user_initial_prompt" => MonadicApp::AI_USER_INITIAL_PROMPT })
            Monadic::Utils::ExtraLogger.log { "CHECK_TOKEN: token_verified message sent" }
          end
        else
          Monadic::Utils::ExtraLogger.log { "CHECK_TOKEN: Sending token_not_verified (invalid response)" }
          send_to_client(connection, { "type" => "token_not_verified", "token" => "", "content" => "" })
        end
      rescue StandardError => e
        Monadic::Utils::ExtraLogger.log { "CHECK_TOKEN: Exception caught - #{e.class}: #{e.message}" }
        send_to_client(connection, { "type" => "open_ai_api_error", "token" => "", "content" => "" })
      end
    end

    # Keys left unset because 1Password could not be read (locked when the
    # server started, for one): the page says which, by name only.
    unresolved = Monadic::Utils::SecretReferences.unresolved_at_load
    send_to_client(connection, { "type" => "secret_references_unresolved", "keys" => unresolved }) unless unresolved.empty?
  end

  # The suggestion is written in a thread of its own, returned to the read
  # loop: Reset and Cancel stop it as they stop a reply (run in the loop, it
  # held both back until it was done), and nothing in the loop waits for it.
  # Every notice carries the request id the page sent, errors included, so
  # the page can tell a suggestion it has given up from the one it awaits.
  # A request while another suggestion is being written is refused.
  private def handle_ws_ai_user_query(connection, obj, session, reply, suggestion = nil)
    # Get session ID for targeted broadcasting
    ws_session_id = Thread.current[:websocket_session_id]
    request_id = obj.dig("contents", "request_id")
    notice = ->(fields) { send_or_broadcast(fields.merge("request_id" => request_id).to_json, ws_session_id) }

    # Check if there are enough messages for AI User to work with
    if session[:messages].nil? || session[:messages].size < 2
      notice.call("type" => "ai_user_error", "content" => "ai_user_requires_conversation")
      return nil
    end
    if suggestion&.alive?
      notice.call("type" => "ai_user_error", "content" => "ai_user_busy")
      return nil
    end

    params = obj["contents"]["params"].to_h
    if params["ai_user_provider"].to_s.empty?
      send_to_client(connection, { "type" => "ai_user_error", "content" => "ai_user_requires_provider", "request_id" => request_id })
      return nil
    end
    if Monadic::ChatApp.change(session, params) == :refused
      # To the connection that asked alone: another one of the tab can wait
      # for a request of the same id.
      refuse_other_app(connection, session, { "type" => "ai_user_error", "request_id" => request_id })
      return nil
    end
    rack_session = Thread.current[:rack_session]
    # Counted with the answers the page waits for (reply_state.rb), under an
    # id of the server's own (the page's ids start again on each load).
    state_id = "ai_user:#{SecureRandom.hex(8)}"
    reply_running(state_id, ws_session_id)

    worker = Thread.new do
      Thread.current[:websocket_session_id] = ws_session_id
      Thread.current[:rack_session] = rack_session
      given = false
      # A reply still being written comes first, recorded (waited for here,
      # not in the read loop, so a Reset or Cancel meanwhile is still taken).
      # Nothing is suggested for an answer that was cancelled.
      if (answer = reply && reply[:reply_handle])
        answer.wait_ended
        next if answer.cancelled?
      else
        reply&.join
      end
      given = write_ai_user_suggestion(session, params, notice)
    ensure
      finish_reply(state_id, given ? "done" : "no_reply", ws_session_id)
    end
    worker[:reply_request_id] = state_id
    worker
  end

  private def write_ai_user_suggestion(session, params, notice)
    notice.call("type" => "ai_user_started")

    # The chat this suggestion is for: after a Reset or app switch it would
    # land in the next chat's input box, so nothing is sent.
    chat_at_start = session[Monadic::Workspace::Chats::SESSION_KEY]

    result = process_ai_user(session, params)
    if session[Monadic::Workspace::Chats::SESSION_KEY] != chat_at_start
      nil
    elsif result["type"] == "error"
      notice.call("type" => "ai_user_error", "content" => result["content"].to_s)
      false
    else
      notice.call("type" => "ai_user", "content" => result["content"])
      notice.call("type" => "ai_user_finished", "content" => result["content"])
      true
    end
  rescue StandardError => e
    notice.call("type" => "ai_user_error", "content" => "AI User error: #{e.message}")
    false
  end

  # A conversation read from a file (POST /load staged it for this tab)
  # replaces the tab's chat. The reply and suggestion were stopped by the
  # caller; speech is stopped here, then the chat starts anew with the
  # imported one in it, and the page is sent what it shows.
  private def handle_ws_import_apply(connection, obj, session, imported)
    ws_session_id = Thread.current[:websocket_session_id]
    token = obj["token"].to_s
    unless imported
      send_to_client(connection, { "type" => "import_result", "token" => token, "success" => false,
                                   "error" => "The conversation to import was not found. Please import the file again." })
      return
    end

    # Before anything of the tab's chat is touched
    Monadic::ChatOrigin.settle!(imported, from: :file)
    Monadic::OwnInstructions.restore!(imported[:parameters], imported[:messages])

    stop_speech_for_new_chat(connection, session, "Import")

    # The page's language belongs to the tab, not to the file.
    ui_language = session[:parameters] && session[:parameters]["ui_language"]
    session[:messages].clear
    session[:parameters].clear
    Monadic::Workspace::Chats.begin_new!(session)
    Monadic::Utils::Privacy::Words.restore!(session, imported.delete(:word_table))
    # A tainted chat keeps no files: the file's images are not kept.
    tainted = imported.delete(:tainted) == true
    Monadic::Utils::Privacy::Taint.taint!(session) if tainted
    sent_images = imported.delete(:sent_images)
    imported.each { |key, value| session[key] = value }
    Monadic::Workbench::Terminal.replace_from_messages!(session)
    keep_imported_sent_images(session, sent_images) unless tainted
    # The app state is made from the file's messages and base.
    Monadic::TurnState.changed!(session[Monadic::Workspace::Chats::SESSION_KEY]) if defined?(Monadic::TurnState)
    session[:parameters]["ui_language"] ||= ui_language if ui_language
    sync_session_state!

    send_chat_to_page(connection, session)
    # The page is told of the file's words on the result: its table is there by then.
    send_word_table(connection, session)
    send_to_client(connection, { "type" => "import_result", "token" => token, "success" => true })
    Monadic::Utils::ExtraLogger.log { "[Import] Tab #{ws_session_id} took #{session[:messages].size} messages" }
  rescue StandardError => e
    send_to_client(connection, { "type" => "import_result", "token" => token, "success" => false,
                                 "error" => "The import could not be finished: #{e.message}" })
    Monadic::Utils::ExtraLogger.log { "[Import] Failed: #{e.class}: #{e.message}" }
  end

  # The images of the work screen the file held for what its messages name
  # as sent, put in the new chat's folder (Workbench::Sent), checked when
  # the file was read. One that cannot be kept is left out; its record
  # stays.
  private def keep_imported_sent_images(session, images)
    return if images.nil? || images.empty?

    sent = Monadic::Workbench::Sent
    chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
    app_name = session[:parameters] && session[:parameters]["app_name"]
    images.each do |sha256, image|
      kept = sent.keep!(chat_id, image[:bytes], image[:content_type], app_name: app_name)
      sent.done(chat_id, [kept])
    rescue Monadic::Workbench::Sent::Refused => e
      Monadic::Utils::ExtraLogger.log { "[Import] An image was not kept: #{e.class}" }
      next sha256
    end
  end

  # Speech of the chat being replaced (Live Conversation, reading aloud,
  # dictation) stops before another chat is put in its place.
  private def stop_speech_for_new_chat(connection, session, reason)
    if WebSocketHelper.sts_going?(session)
      span = WebSocketHelper.sts_span_of(session)
      teardown_sts_session(session)
      send_to_client(connection, WebSocketHelper.sts_session_notice("stopped", span))
    end
    stop_reading_and_dictation(connection, session, reason)
  end

  # Reading aloud and dictation stop.
  private def stop_reading_and_dictation(connection, session, reason)
    send_to_client(connection, { "type" => "cancel" }) if respond_to?(:stop_tts_threads, true) && stop_tts_threads(reason)
    handle_audio_abort(nil, nil) if session[:_realtime_stt] && respond_to?(:handle_audio_abort, true)
  end

  # The chat the session is in and its epoch, as the page matches them.
  private def chat_token(session)
    chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
    chat_id && "#{chat_id}.#{Monadic::Workspace::Chats.epoch(chat_id)}"
  end

  # What the page shows of the chat now in the session (an imported or a
  # resumed one), in the order it applies them; the pauses let it build the
  # app list before the parameters select from it.
  # again: the chat the page had already, after something of it was refused;
  # why, when no error told it.
  private def send_chat_to_page(connection, session, again: false)
    Monadic::ChatApp.name!(session)
    apps_data = prepare_apps_data(session[:parameters]["ui_language"], session: session)
    app_name = session[:parameters]["app_name"]
    shown = Monadic::Workspace::TurnRange.of(session, app_name)
    send_to_client(connection, { "type" => "apps", "content" => apps_data, "version" => session[:version], "docker" => session[:docker], "from_import" => true }) unless apps_data.empty?
    sleep(0.2)
    send_to_client(connection, chat_settings(session).merge("from_import" => true)) unless session[:parameters].empty?
    sleep(0.05)
    send_to_client(connection, Monadic::Workspace::TurnRange.history(shown).merge({ "from_import" => true, "again" => again || nil }.compact))
    # The app's state, as its notes page keeps it.
    Monadic::TurnState::Notes.refresh(session, show: true, tab: Thread.current[:websocket_session_id])
    send_common_ground(session, Thread.current[:websocket_session_id], fresh: true)
  end

  # The page's settings or message name another app than the chat's: nothing
  # of them is taken, and the connection that asked is shown the chat the
  # session holds.
  private def refuse_other_app(connection, session, error = nil)
    send_to_client(connection, { "type" => "error", "content" => "chat_of_another_app" }.merge(error)) if error
    Monadic::Utils::ExtraLogger.log { "[WebSocket] another app was named: the chat of #{session.dig(:parameters, 'app_name')} is kept" }
    send_chat_to_page(connection, session, again: error ? true : "chat_of_another_app")
  end

  # change: what Monadic::ChatApp says of these settings.
  private def handle_ws_update_params(connection, obj, session, change = Monadic::ChatApp.change(session, obj["params"]))
    incoming = obj["params"]
    unless incoming.is_a?(Hash)
      send_to_client(connection, { "type" => "error", "content" => "invalid_parameters" })
      return
    end

    session[:parameters] ||= {}

    return refuse_other_app(connection, session) if change == :refused

    incoming = Monadic::ChatApp.settings(incoming.transform_keys(&:to_s))

    new_chat = change == :new_chat
    current_app = session[:parameters]["app_name"]
    new_app = incoming["app_name"]&.to_s
    if new_chat
      # Switching apps starts a new chat, even when nothing was sent yet
      # (the client sends RESET only when there are messages). What the
      # previous app's chat left in the session is dropped with it: the
      # Session Context, the privacy registry, pipelines memoized for that
      # app, the toggle (the frontend re-negotiates it via PRIVACY_TOGGLE),
      # and tool results such as the last image or notebook. The messages go
      # too (the page clears them when the app changes): the new chat must
      # not start with the previous one's words, Private or not.
      session[:messages] = []
      Monadic::OwnInstructions::KEYS.each { |key| session[:parameters].delete(key) }
      Monadic::Workspace::Chats.begin_new!(session)
      Monadic::Utils::ExtraLogger.log { "[WebSocket] App changed from #{current_app} to #{new_app} - context reset" }
    end

    # On-demand container startup: when the user selects an app that needs
    # Python / Selenium / Privacy, make sure the target container is running
    # before they send their first message. (Qdrant + embeddings are base
    # services and start with the app.) Modern UI flows select apps entirely
    # via WebSocket (UPDATE_PARAMS), so the HTTP redirect route is never
    # hit. The helper is idempotent and runs in a background thread so the
    # parameter broadcast is not delayed by docker compose latency.
    if new_app && new_app != current_app
      Monadic::Utils::ContainerDependencies.ensure_services_async(new_app, reason: "UPDATE_PARAMS")
    end

    sanitized = {}
    incoming.each do |key, value|
      next if key.nil?
      normalized_key = key.to_s
      next if ["message", "images", "audio", "tts_request", "ws_session_id"].include?(normalized_key)
      # The user's own instructions are a message's, not a setting's.
      next if normalized_key == Monadic::OwnInstructions::KEY
      next if normalized_key == "conversation_language" && !Monadic::Utils::LanguageConfig.chosen?(value)
      sanitized[normalized_key] = value
    end

    sanitized["app_name"] = sanitized["app_name"].to_s if sanitized.key?("app_name")
    # In an app that takes the user's own instructions the prompt is the
    # app's, not a setting of the page.
    sanitized = Monadic::OwnInstructions.settings_of(sanitized, sanitized["app_name"] || current_app)
    if new_app && new_app != current_app && Monadic::OwnInstructions.allowed?(new_app)
      sanitized["initial_prompt"] = Monadic::Utils::AppNames.prompt_of(new_app).to_s
    end

    # STS bridge lifecycle: the bridge pins model/voice/instructions at
    # creation time, so a change in any of them (or leaving the STS model
    # entirely) must tear it down. Otherwise the old bridge keeps its
    # upstream socket and semaphore slot until the WebSocket closes
    # (STS_MAX_CONCURRENT tabs would exhaust the cap). The bridge is
    # rebuilt lazily on the next AUDIO_CHUNK with the new params.
    sts_bridge_stale =
      new_chat ||
      (sanitized.key?("model") && session[:parameters]["model"] != sanitized["model"]) ||
      (sanitized.key?("tts_voice") && session[:parameters]["tts_voice"] != sanitized["tts_voice"])

    session[:parameters].merge!(sanitized)

    if sts_bridge_stale && session[:_sts]
      Monadic::Utils::ExtraLogger.log do
        "[WebSocket] Params changed (app/model/voice) - tearing down STS bridge " \
        "(rebuilt on next audio input)"
      end
      # Another app ends the conversation; another model or voice does not.
      teardown_sts_session(session, keep_span: !new_chat)
    end
    WebSocketHelper.sts_switch_tools_for(session) if sanitized.key?("sts_tools")

    sync_session_state!

    # Get session ID for targeted broadcasting
    ws_session_id = Thread.current[:websocket_session_id]

    begin
      param_message = {
        "type" => "parameters",
        "content" => session[:parameters],
        "from_param_update" => true
      }.to_json
      send_or_broadcast(param_message, ws_session_id)
    rescue StandardError => e
      DebugHelper.debug("Parameter broadcast failed: #{e.message}", category: :websocket, level: :error) if defined?(DebugHelper)
    end
  end

  private def handle_ws_system_prompt(connection, obj, session)
    return refuse_other_app(connection, session, {}) if Monadic::ChatApp.change(session, obj) == :refused

    text = obj["content"] || ""

    # Initialize runtime settings for this session
    session[:runtime_settings] ||= {
      language: "auto",
      language_updated_at: nil
    }

    # Store conversation language preference in runtime settings (not in system prompt)
    conversation_language = obj["conversation_language"]
    session[:runtime_settings][:language] = conversation_language || "auto"

    Monadic::Utils::ExtraLogger.log { "SYSTEM_PROMPT: Set language to #{session[:runtime_settings][:language]}\n  Full runtime_settings: #{session[:runtime_settings].inspect}" }

    # Don't add language to the stored system prompt
    # It will be injected dynamically during API calls
    # Note: Math rendering prompts are now handled by SystemPromptInjector

    params = get_session_params
    # In an app that takes the user's own instructions, the prompt a chat
    # begins with is the app's, whatever the page sent, and is put once;
    # the instructions the page sent are the ones a new chat begins with.
    own = Monadic::OwnInstructions
    chat_params = session[:parameters] ||= {}
    app_name = own.app_of(obj, chat_params)
    if own.allowed?(app_name)
      messages = session[:messages] ||= []
      return if messages.first.is_a?(Hash) && messages.first["role"] == "system" && !messages.first["text"].to_s.strip.empty?
      if own.refused?(obj, app_name)
        return send_error(own::REFUSED, Thread.current[:websocket_session_id], { "not_accepted" => true })
      end

      new_chat = messages.empty?
      own.base!(session, app_name)
      if new_chat
        chat_params["app_name"] ||= app_name
        begun_with = own.settled(obj, chat_params)
        own.keep!(chat_params, begun_with)
        messages.first[own::KEY] = begun_with if begun_with
      end
      sync_session_state!
      return
    end
    new_data = { "mid" => SecureRandom.hex(4),
                 "role" => "system",
                 "text" => text,
                 "app_name" => params["app_name"],
                 "active" => true }
    # Initial prompt is added to messages but not shown as the first message
    # WebSocketHelper.broadcast_to_all({ "type" => "html", "content" => new_data }.to_json)
    session[:messages] << new_data
    sync_session_state!
  end

  private def handle_ws_sample(connection, obj, session)
    # Get session ID for targeted broadcasting
    ws_session_id = Thread.current[:websocket_session_id]

    begin
      text = obj["content"]
      images = obj["images"]
      # Generate a unique message ID
      message_id = SecureRandom.hex(4)

      # A system message may not hold a word the chat hides.
      if text.is_a?(String)
        if obj["role"] == "system" && hidden_word_in_system_text?(text, session)
          send_error(SYSTEM_TEXT_MARKED, ws_session_id, { "not_accepted" => true })
          return
        end
      end

      # Attachments go only with a user message, checked as for a sent
      # one; the answers to later messages of this chat may then use them.
      attachment_refs = nil
      if obj.key?("attachments") && !Array(obj["attachments"]).empty?
        unless obj["role"] == "user"
          send_error("Files can be attached only to a user message.", ws_session_id, { "not_accepted" => true })
          return
        end
        begin
          attachment_refs = Monadic::Workspace::Attachments.refs_for_message!(
            chat_id: session[Monadic::Workspace::Chats::SESSION_KEY], refs: obj["attachments"]
          )
        rescue Monadic::Workspace::Attachments::Unusable => e
          send_error(e.message, ws_session_id, { "not_accepted" => true })
          return
        end
      end

      params = get_session_params
      # Create message data
      new_data = {
        "mid" => message_id,
        "role" => obj["role"],
        "text" => text,
        "app_name" => params["app_name"],
        "active" => true
      }

      # Add images if present
      new_data["images"] = images if images
      # A user sample is recorded like a sent message: with a request of its
      # own and the snapshot of what it was sent with.
      if obj["role"] == "user"
        new_data.merge!(user_turn_fields(request_id: Monadic::Workspace::Ids.generate(:request),
                                         chat_id: session[Monadic::Workspace::Chats::SESSION_KEY],
                                         app_name: params["app_name"], attachment_refs: attachment_refs))
      end

      # First add to session
      session[:messages] << new_data
      sync_session_state!

      if obj["role"] == "user" && text.is_a?(String) && !text.empty?
        require_relative '../privacy/language_detector'
        Monadic::Utils::Privacy::LanguageDetector.detect_and_lock!(text, session)
      end

      # Send text content; the client handles rendering. The display_sample
      # message carries both text and role info.
      if obj["role"] == "user"
        badge = "<span class='text-secondary'><i class='fas fa-face-smile'></i></span> <span class='fw-bold fs-6 user-color'>User</span>"
      elsif obj["role"] == "assistant"
        badge = "<span class='text-secondary'><i class='fas fa-robot'></i></span> <span class='fw-bold fs-6 assistant-color'>Assistant</span>"
      else # system
        badge = "<span class='text-secondary'><i class='fas fa-bars'></i></span> <span class='fw-bold fs-6 system-color'>System</span>"
      end

      # Send a dedicated message for immediate display
      sample = Monadic::Workspace::TurnRange.html(session, new_data)
      display_message = {
        "type" => "display_sample",
        "turn_number" => sample["turn_number"],
        "content" => {
          "mid" => message_id,
          "role" => obj["role"],
          "text" => text,
          "badge" => badge,
          "attachments" => new_data["attachments"]
        }.compact
      }.to_json
      send_or_broadcast(display_message, ws_session_id)

      # Also send HTML message for session history
      send_or_broadcast(sample.to_json, ws_session_id)

      # Add a success response to confirm message was processed
      success_message = { "type" => "sample_success", "role" => obj["role"] }.to_json
      send_or_broadcast(success_message, ws_session_id)
    rescue StandardError => e
      # Log the error
      puts "Error processing SAMPLE message: #{e.message}"
      puts e.backtrace

      # Inform the client
      send_error("error_processing_sample", ws_session_id)
    end
  end

  private def handle_ws_update_language(connection, obj, session)
    # Get session ID for targeted broadcasting
    ws_session_id = Thread.current[:websocket_session_id]

    # Handle language change during session
    old_language = session[:runtime_settings][:language] if session[:runtime_settings]
    new_language = obj["new_language"]
    return unless Monadic::Utils::LanguageConfig.chosen?(new_language)

    session[:parameters]["conversation_language"] = new_language if session[:parameters]

    # Initialize runtime_settings if not exists
    session[:runtime_settings] ||= {
      language: "auto",
      language_updated_at: nil
    }

    if old_language != new_language
      session[:runtime_settings][:language] = new_language
      session[:runtime_settings][:language_updated_at] = Time.now

      Monadic::Utils::ExtraLogger.log { "UPDATE_LANGUAGE: #{old_language} -> #{new_language}\n  Runtime settings: #{session[:runtime_settings].inspect}" }

      # Notify client of successful update
      language_name = if new_language == "auto"
                        "Automatic"
                      else
                        Monadic::Utils::LanguageConfig::LANGUAGES[new_language][:english]
                      end

      language_updated_message = {
        "type" => "language_updated",
        "language" => new_language,
        "language_name" => language_name,
        "text_direction" => Monadic::Utils::LanguageConfig.text_direction(new_language)
      }.to_json
      send_or_broadcast(language_updated_message, ws_session_id)
    end
  end

  # Seconds for a stopped reply's own clean-up: stopping a command it runs
  # (Monadic::Shell::STOP_TIMEOUT plus the group's grace) fits within it. An
  # answer still stopping past it is noted (ReplyHandle#wait_ended).
  REPLY_STOP_WAIT = 15

  # Stops a reply that is still being written, waits briefly for its clean-up
  # (closing connections, stopping commands it started) and drops what it
  # queued. The page gets the same notice as for Cancel, which gives it its
  # controls back without touching the input box.
  private def stop_running_reply(thread, queue)
    # An answer is cancelled and waited for until its worker ended it (the
    # wait has no limit: what comes next in the chat must not overlap with
    # what it still writes; a stop past REPLY_STOP_WAIT is noted).
    if (handle = thread && thread[:reply_handle])
      running = !handle.ended?
      Replies.stop_and_settle(handle)
      drop_queued_replies(queue)
      send_or_broadcast({ "type" => "cancel" }.to_json, Thread.current[:websocket_session_id]) if running
      return
    end

    drop_queued_replies(queue)
    if thread&.alive?
      thread.kill
      thread.join(REPLY_STOP_WAIT)
      drop_queued_replies(queue)
      send_or_broadcast({ "type" => "cancel" }.to_json, Thread.current[:websocket_session_id])
    end
    # Also an answer whose thread was stopped before it ran.
    stop_reply_work(thread)
  end

  private def handle_ws_reset(session)
    # A live speech-to-speech bridge must not survive Reset: it would keep
    # the upstream socket (and billing) alive against a cleared canon, and
    # keep speaking into a conversation that no longer exists.
    if WebSocketHelper.sts_going?(session)
      span = WebSocketHelper.sts_span_of(session)
      teardown_sts_session(session)
      send_or_broadcast(WebSocketHelper.sts_session_notice("stopped", span).to_json,
                        Thread.current[:websocket_session_id])
    end
    # Speech still being made for the old chat is stopped, not played into the
    # new one; the page gets the Cancel notice so its indicator does not stay on.
    if respond_to?(:stop_tts_threads, true) && stop_tts_threads("Reset")
      send_or_broadcast({ "type" => "cancel" }.to_json, Thread.current[:websocket_session_id])
    end
    # Dictation still being transcribed belongs to the old chat's input.
    handle_audio_abort(nil, nil) if session[:_realtime_stt] && respond_to?(:handle_audio_abort, true)
    session[:messages].clear
    session[:parameters].clear
    # Reset starts a new chat: what the previous chat left in the session
    # (tool results such as the last image, the Session Context, the privacy
    # registry and toggle, cached pipelines) is dropped, and files made from
    # now on go to a new folder while the previous chat's folder stays.
    Monadic::Workspace::Chats.begin_new!(session)
    sync_session_state!
  end

  # The user set an offer aside on its reply (OFFER_DECLINE: its kind and
  # its id): that offer only, waiting on its reply, by the connection it
  # was made on. Nothing is sent or answered; the reply keeps "declined".
  private def handle_ws_offer_decline(obj, session, ws_session_id)
    by = [ws_session_id, session[:_ws_generation]]
    chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
    set_aside = case obj["kind"]
                when "second_opinion" then Monadic::SecondOpinion.decline(session, chat_id, by: by, id: obj["offer_id"])
                when "browser_press"
                  Monadic::BrowserPress.decline(chat_id, session[:messages], by: by, of: by, id: obj["offer_id"])
                when "code_run" then Monadic::CodeRunConsent.decline(chat_id, by: by, of: by, id: obj["offer_id"])
                when "history" then Monadic::HistoryConsent.decline(chat_id, by: by, of: by, id: obj["offer_id"])
                end
    sync_session_state! if set_aside
    set_aside
  end
end

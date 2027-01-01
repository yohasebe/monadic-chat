# frozen_string_literal: true

require_relative '../../workspace'
require_relative '../../own_instructions'
require_relative '../../common_ground'
require_relative '../privacy/outbound'
require_relative '../../second_opinion'
require_relative '../../browser_press'
require_relative '../../code_run_consent'
require_relative '../../history_consent'
require_relative '../../workbench/channel'
require_relative '../../workbench/observation'
require_relative '../../workbench/picture'
require_relative '../../workbench/browser_marks'
require_relative '../../workbench/selection'

require_relative '../tts_provider'

# Streaming query handler for WebSocket connections.
# Handles the main LLM streaming flow: fragment processing, realtime TTS
# buffering, post-completion TTS, response parsing, and context extraction.
#
# Also includes token counting and message analysis utilities used
# during streaming.

require_relative '../tts_marker_vocabulary'
require_relative '../tts_instruction_extractor'

module WebSocketHelper
  # The reply to the user's message begins with what the chat agreed on,
  # in an app that keeps it: turn_settings with it, or as they are.
  def common_ground_begins(session, turn_settings, request_id, chat_id, message, extras:)
    return turn_settings unless Monadic::CommonGround.kept_in?(message["app_name"])

    shown = Monadic::CommonGround::Prompt.shown(session[:messages], words_hidden_in(session))
    Monadic::CommonGround::Reply.begin!(request_id, chat_id: chat_id, message: message, shown: shown.map(&:entry),
                                                    messages: session[:messages], extras: extras)
    # A proposal the user did not answer ends with this message.
    send_common_ground(session, Thread.current[:websocket_session_id])
    turn_settings.with(common_ground: shown)
  end

  # Background thread for token counting using native tokenizer.
  # @param text [String] Text to count tokens for
  # @param encoding_name [String] Encoding name (default: o200k_base)
  # @return [Thread, nil] The counting thread, or nil if text is empty
  def initialize_token_counting(text, encoding_name = "o200k_base")
    # Return immediately if no text
    return nil if text.nil? || text.empty?

    # Store in thread local variable to avoid creating too many threads
    Thread.current[:token_count_in_progress] = true

    # Use Thread.new with lower priority to avoid impacting TTS
    Thread.new do
      result = nil
      begin
        # Add a small delay to prioritize TTS thread startup if running concurrently
        sleep 0.05 if Thread.list.any? { |t| t[:type] == :tts }

        # Set thread type for identification
        Thread.current[:type] = :token_counter

        # Do the actual token counting - uses the caching mechanism in Tokenizer
        result = MonadicApp::TOKENIZER.count_tokens(text, encoding_name)

        # Store for later use in check_past_messages
        Thread.current[:token_count_result] = result
      rescue StandardError => e
        # Log token counting errors for debugging
        if defined?(logger) && logger && CONFIG["EXTRA_LOGGING"]
          logger.warn "Token counting error: #{e.message}"
        end
        # Continue without blocking the operation
      ensure
        Thread.current[:token_count_in_progress] = false
      end

      # Thread's return value
      result
    end
  end

  # Check if the total tokens of past messages is less than max_tokens in obj.
  # Token count is calculated using tiktoken_ruby (native Rust binding).
  # @param obj [Hash] Parameters including max_input_tokens, context_size, app_name
  # @return [Hash] Token count statistics and message status
  def check_past_messages(obj)
    # filter out any messages of type "search"
    # Filter messages by current app_name to prevent cross-app conversation leakage
    current_app_name = obj["app_name"] || session.dig("parameters", "app_name") || session.dig(:parameters, "app_name")
    messages = session[:messages].filter { |m| m["type"] != "search" && Monadic::Workspace::TurnRange.of_app?(m, current_app_name) }

    res = false
    max_input_tokens = obj["max_input_tokens"].to_i
    context_size = obj["context_size"].to_i
    tokenizer_available = true

    # Default to o200k_base encoding for GPT models
    encoding_name = "o200k_base"

    begin
      # A message that carries its full text in "original_text" (a shortened
      # copy in "text") gets the full text back before it is counted.
      messages.each do |m|
        next unless m["original_text"]

        m["text"] = m.delete("original_text")
        m["tokens"] = nil
      end

      # Batch process messages that need token counting to reduce HTTP requests
      messages_to_count = []
      messages.each do |m|
        # Skip messages that already have token counts
        next if m["tokens"]

        # If this is the most recent message and we have precounted tokens, use them
        if m == messages.last && defined?(Thread.current[:token_count_result]) && Thread.current[:token_count_result]
          m["tokens"] = Thread.current[:token_count_result]
        else
          # Otherwise add to batch for counting
          messages_to_count << m
        end

        # A message counted for the first time starts active. A counted one
        # keeps the flag the provider helper set when it chose the history.
        m["active"] = true
      end

      # Now process any messages that still need token counts
      messages_to_count.each do |m|
        m["tokens"] = MonadicApp::TOKENIZER.count_tokens(m["text"], encoding_name)
      end

      # Filter active messages and calculate total token count
      active_messages = messages.select { |m| m["active"] }.reverse
      total_tokens = active_messages.sum { |m| m["tokens"] || 0 }

      # Remove oldest messages until total token count and message count are within limits
      until active_messages.empty? || total_tokens <= max_input_tokens
        last_message = active_messages.pop
        last_message["active"] = false
        total_tokens -= last_message["tokens"] || 0
        res = true
        break if context_size.positive? && active_messages.size <= context_size
      end

      # Inactive messages keep their whole text: providers choose what to
      # send, and the browser, exports and reloads show the whole message.

      # Calculate total token counts for different roles
      count_total_system_tokens = messages.filter { |m| m["role"] == "system" }.sum { |m| m["tokens"] || 0 }
      count_total_input_tokens = messages.filter { |m| m["role"] == "user" }.sum { |m| m["tokens"] || 0 }
      count_total_output_tokens = messages.filter { |m| m["role"] == "assistant" }.sum { |m| m["tokens"] || 0 }
      count_active_tokens = active_messages.sum { |m| m["tokens"] || 0 }
      count_all_tokens = messages.sum { |m| m["tokens"] || 0 }
    rescue StandardError => e
      STDERR.puts "Error in token counting: #{e.message}"
      tokenizer_available = false
    end

    # Return information about the state of the messages array
    res = { changed: res,
            count_total_system_tokens: count_total_system_tokens,
            count_total_input_tokens: count_total_input_tokens,
            count_total_output_tokens: count_total_output_tokens,
            count_total_active_tokens: count_active_tokens,
            count_all_tokens: count_all_tokens,
            count_messages: messages.size,
            count_active_messages: active_messages.size,
            encoding_name: encoding_name }
    res[:error] = "Error: Token count not available" unless tokenizer_available
    res
  end

  # Main streaming handler — processes LLM API responses with realtime TTS,
  # fragment buffering, post-completion TTS, and context extraction.
  # @return [Thread] The streaming thread (returned for orchestrator control)
  # The fields a user message gets when it is accepted: its request, the
  # attachments it was sent with, and a snapshot of what it was sent with,
  # fixed then (the values of input controls come with them later). A sent
  # message and a user sample are recorded alike.
  private def user_turn_fields(request_id:, chat_id:, app_name:, attachment_refs:)
    refs = Array(attachment_refs)
    fields = { "request_id" => request_id }
    fields["attachments"] = refs unless refs.empty?
    fields["request_snapshot"] = {
      "request_id" => request_id,
      "chat_id" => chat_id,
      "app_name" => app_name,
      "sent_at" => Time.now.utc.iso8601,
      "input_values" => {},
      "attachments" => refs
    }
    fields
  end

  # A user message about to be kept (message) under request_id, with the
  # offer id it came with (second_opinion_accept, or nil): the chat's second
  # opinion offer is accepted or taken away (SecondOpinion.receive). The
  # only place an acceptance is read: tool results, AI User suggestions,
  # imported chats and the MCP server never reach it.
  private def second_opinion_received(session, chat_id, offer_id, request_id, message)
    offer_id = nil unless offer_id.is_a?(String)
    Monadic::SecondOpinion.receive(session, chat_id: chat_id, offer_id: offer_id, request_id: request_id, message: message,
                                            tab: Thread.current[:websocket_session_id], generation: session[:_ws_generation])
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[SecondOpinion] The offer was not checked: #{e.class}" }
    Monadic::SecondOpinion.decline(session, chat_id, by: [Thread.current[:websocket_session_id], session[:_ws_generation]])
    nil
  end

  # Given a tool's name, whether the app of session's chat has it and it is
  # not closed for the chat now.
  private def tools_the_chat_may_run(session)
    closed = Monadic::Utils::ProgressiveToolManager.closed_tool_names(session)
    params = session[:parameters]
    app = defined?(APPS) && params.respond_to?(:[]) ? APPS[(params["app_name"] || params[:app_name]).to_s] : nil
    settings = app.respond_to?(:settings) ? app.settings : nil
    tools = settings.respond_to?(:[]) ? (settings[:tools] || settings["tools"]) : nil
    has = Monadic::Utils::ToolDispatchGuard.offered_names(tools || [])
    ->(tool) { has.include?(tool.to_s) && !closed.include?(tool.to_s) }
  end


  # A user message about to be kept (message) under request_id, with the
  # offer id it came with (code_run_accept, or nil): the chat's offer to
  # run code is accepted, allowing the chat, or taken away
  # (CodeRunConsent.receive).
  private def code_run_received(session, chat_id, offer_id, request_id, message)
    Monadic::CodeRunConsent.receive(session, chat_id: chat_id, offer_id: offer_id, request_id: request_id,
                                             message: message, tab: Thread.current[:websocket_session_id],
                                             generation: session[:_ws_generation])
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[CodeRunConsent] The offer was not checked: #{e.class}" }
    Monadic::CodeRunConsent.decline(chat_id, by: [Thread.current[:websocket_session_id], session[:_ws_generation]])
    nil
  end

  # The same for the past chats (history_accept, HistoryConsent.receive).
  private def history_received(session, chat_id, offer_id, request_id, message)
    Monadic::HistoryConsent.receive(session, chat_id: chat_id, offer_id: offer_id, request_id: request_id,
                                             message: message, tab: Thread.current[:websocket_session_id],
                                             generation: session[:_ws_generation])
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[HistoryConsent] The offer was not checked: #{e.class}" }
    Monadic::HistoryConsent.decline(chat_id, by: [Thread.current[:websocket_session_id], session[:_ws_generation]])
    nil
  end

  # A user message about to be kept (message) under request_id, with the
  # offer id it came with (browser_press_accept, or nil): the chat's offer
  # to press a button of its browser is accepted or taken away
  # (BrowserPress.receive). The only place an acceptance is read, as for a
  # second opinion.
  private def browser_press_received(session, chat_id, offer_id, request_id, message)
    offered = !Monadic::Utils::ProgressiveToolManager.closed_tool_names(session).include?(Monadic::BrowserPress::PRESS)
    Monadic::BrowserPress.receive(session, chat_id: chat_id, offer_id: offer_id, request_id: request_id,
                                           message: message, offered: offered,
                                           tab: Thread.current[:websocket_session_id], generation: session[:_ws_generation])
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[BrowserPress] The offer was not checked: #{e.class}" }
    Monadic::BrowserPress.decline(chat_id, session[:messages], by: [Thread.current[:websocket_session_id], session[:_ws_generation]])
    nil
  end

  # What the model is told of the work screen with a message the user sent
  # from this connection (Workbench::Observation), or nil. A failure here
  # never keeps the message from being sent.
  # attention: what the page sent of the tab it had in front
  # (workbench_attention; sent: whether it sent the field).
  private def workbench_observation(session, chat_id, request_id, reported, attention, sent:)
    return nil unless Monadic::Workspace::Ids.valid?(:chat, chat_id)

    Monadic::Workbench::Observation.for_request(
      chat_id: chat_id, tab: Thread.current[:websocket_session_id], generation: session[:_ws_generation],
      request_id: request_id, reported: reported, desk: Monadic::Workbench::Desk.for_session(session),
      attention: attention, attention_sent: sent, tools: Monadic::Workbench::Desk.offered_file_tools(session)
    )
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] No observation for the message: #{e.class}: #{e.message}" }
    nil
  end

  # The pictures of the work screen the user sent with a message
  # (Workbench::Picture), checked and not yet kept (they are kept once the
  # message is accepted): the marked items' (marked, up to
  # Picture::PER_MESSAGE), or else the selected item's unmarked one for a
  # model that cannot look at the work screen itself (single). None for an
  # app that makes images (a picture is no material of its), for a model
  # known to take no images, or when the board does not have what the page
  # pictured, nor the selected item's for an app whose desk leaves files
  # out (Workbench::Desk). A failure here never keeps the message from being sent.
  # browser: the marks on the browser's frozen frame (BrowserMarks), whose
  # picture comes after the others, while a message takes one more.
  private def workbench_pictures(session, obj, chat_id, request_id, marked, single, browser = nil)
    return [] unless Monadic::Workspace::Ids.valid?(:chat, chat_id)

    app_settings = defined?(APPS) && APPS[obj["app_name"]] ? APPS[obj["app_name"]].settings : {}
    return [] if app_settings["image_generation"].to_s == "true"

    model = Monadic::TurnSettings.accepted(obj, session[:parameters]).model
    return [] if model && !Monadic::Utils::ModelSpec.vision_capability?(model)

    connection = { tab: Thread.current[:websocket_session_id], generation: session[:_ws_generation] }
    desk = Monadic::Workbench::Desk.for_app(obj["app_name"])
    if marked || browser
      pictures = marked ? Monadic::Workbench::Picture.accept_marked(marked, chat_id: chat_id, request_id: request_id, **connection) : []
      return pictures unless browser && pictures.size < Monadic::Workbench::Picture::PER_MESSAGE

      return pictures + [workbench_browser_picture(browser, chat_id, request_id, connection, pictures.size + 1, desk)].compact
    end
    return [] unless single && desk[:files]

    provider = Monadic::Workbench::Look::Availability.transport_of(app_settings["provider"] || app_settings[:provider])
    unmarked = Monadic::Workbench::Look::Availability.by_message?(provider: provider, model: model)
    [Monadic::Workbench::Picture.accept(single, chat_id: chat_id, request_id: request_id, unmarked: unmarked, **connection)]
  rescue Monadic::Workbench::Picture::Refused => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Pictures not taken: #{e.reason}" }
    []
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Pictures not taken: #{e.class}" }
    []
  end

  # The picture of the browser's frozen frame with the user's marks, or nil
  # (only why is logged).
  private def workbench_browser_picture(data, chat_id, request_id, connection, position, desk)
    Monadic::Workbench::BrowserMarks.accept(data, chat_id: chat_id, request_id: request_id, position: position, desk: desk,
                                                  **connection)
  rescue Monadic::Workbench::BrowserMarks::Refused => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Browser marks not taken: #{e.reason}" }
    nil
  end

  # The erasures the page sent ([{ item_id, version, targets: [[mark id,
  # rev]] }]), in their checked form (the board checks the items).
  private def workbench_erased(list)
    return [] unless list.is_a?(Array)

    list.first(Monadic::Workbench::Board::ITEM_LIMIT).filter_map do |erase|
      next unless erase.is_a?(Hash) && erase["item_id"].is_a?(String) && erase["version"].is_a?(String)

      targets = Array(erase["targets"]).select do |pair|
        pair.is_a?(Array) && pair.size == 2 && pair[0].is_a?(String) && pair[0].match?(Monadic::Workbench::Marks::ID) &&
          pair[1].is_a?(Integer) && pair[1].between?(0, Monadic::Workbench::Picture::REV_LIMIT)
      end.first(Monadic::Workbench::Marks::SHOWN_LIMIT)
      # The drawings erased, by the digests the user saw.
      drawings = Array(erase["drawings"]).select { |digest| digest.is_a?(String) && digest.match?(Monadic::Workbench::Drawings::DIGEST) }
                                         .first(Monadic::Workbench::Marks::SHOWN_LIMIT)
      next if targets.empty? && drawings.empty?

      { "item_id" => erase["item_id"][0, 64], "version" => erase["version"][0, 128], "targets" => targets, "drawings" => drawings }
    end
  end

  # The pictures kept, now that the message is accepted; one that cannot be
  # kept does not go with it.
  private def kept_workbench_pictures(pictures)
    pictures.select do |picture|
      picture.keep!
      true
    rescue StandardError => e
      Monadic::Utils::ExtraLogger.log { "[Workbench] Picture not kept: #{e.class}" }
      false
    end
  end

  # The text the user selected in the work screen, sent with a message, as
  # taken (Workbench::Selection), or nil when it is not taken (any model
  # takes text). Only the reason is logged, never the text.
  private def workbench_selection(session, chat_id, request_id, data)
    return nil unless Monadic::Workspace::Ids.valid?(:chat, chat_id)

    Monadic::Workbench::Selection.accept(data, chat_id: chat_id, request_id: request_id,
                                               tab: Thread.current[:websocket_session_id],
                                               generation: session[:_ws_generation], session: session)
  rescue Monadic::Workbench::Selection::Refused => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Selection not taken: #{e.reason}" }
    nil
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Selection not taken: #{e.class}" }
    nil
  end

  # The work screen's turn changes; a failure here never keeps the reply
  # from running. attention: the tab the page sent as the one the user had
  # in front (kept with their turn's record whatever the app's desk tells
  # the model).
  private def desk_turn_begins(chat_id, request_id, marks = nil, attention: nil)
    Monadic::Workbench::Board.begin_reply(chat_id, request_id, marks: marks,
                                                               attention: Monadic::Workbench::Attention.area_of(attention))
    Monadic::Workbench::Channel.changed(chat_id)
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] The turn was not begun on the work screen: #{e.class}" }
  end

  private def handle_ws_streaming(connection, obj, session, queue)
    # Get session ID for targeted broadcasting throughout streaming
    ws_session_id = Thread.current[:websocket_session_id]

    # The chat this turn belongs to. A Reset or app switch while it runs
    # starts another chat (Workspace::Chats); what this turn produces is
    # then dropped rather than delivered into, and recorded in, the new one.
    chat_at_start = session[Monadic::Workspace::Chats::SESSION_KEY]
    chat_changed = -> { session[Monadic::Workspace::Chats::SESSION_KEY] != chat_at_start }

    # Replies of this chat stopped before (also for another connection of
    # the tab) are marked on their messages before anything is built from
    # them; they are kept with the chat as it is next saved.
    Monadic::Workspace::StoppedReplies.apply!(session)
    # What a reply stopped before its end left is not this one's.
    Monadic::Utils::TtsTextExtractor.reply_begins(session)

    # The attachments sent with this message, checked against the ledger,
    # and the request the answer runs under: which attachments its tools
    # may take by id (these, and those of earlier messages of this chat).
    # They belong to this message only, so they are kept out of the
    # session's parameters.
    attachment_refs = nil
    if obj.key?("attachments")
      begin
        attachment_refs = Monadic::Workspace::Attachments.refs_for_message!(chat_id: chat_at_start, refs: obj.delete("attachments"))
      rescue Monadic::Workspace::Attachments::Unusable => e
        # not_accepted: the page keeps the earlier messages and gives the
        # text and the attachments back for another try.
        send_error(e.message, ws_session_id, { "not_accepted" => true })
        return nil
      end
    end
    earlier_ids = Array(session[:messages]).flat_map do |m|
      m["role"] == "user" ? Array(m["attachments"]).map { |a| a["attachment_id"] } : []
    end
    # What the page said it shows on the work screen comes with the message
    # (workbench_range): it goes into what the model is told with a message
    # the user sent, and is never kept with the chat's parameters.
    reported_range = obj.delete("workbench_range")
    # The tab of the work screen the user had in front (workbench_attention):
    # the same, fixed with the message.
    attention_sent = obj.key?("workbench_attention")
    sent_attention = obj.delete("workbench_attention")
    # What a page from before "Show to the assistant" was taken out may
    # still send with a message: dropped, never kept with the chat's
    # parameters nor taken as part of the message.
    obj.delete("workbench_shown")
    # The picture of the work screen the page took when the user sent
    # (workbench_picture): taken below for this message only, never kept
    # with the chat's parameters.
    sent_picture = obj.delete("workbench_picture")
    # The pictures of the items the user marked (workbench_pictures): the same.
    sent_pictures = obj.delete("workbench_pictures")
    # The marks on the browser's frame the user froze (workbench_browser_marks):
    # numbers only; the picture is the server's own frame.
    sent_browser_marks = obj.delete("workbench_browser_marks")
    # The marks the user erased since the last message (workbench_erase):
    # recorded with this message's turn, never kept with the parameters.
    erased_marks = workbench_erased(obj.delete("workbench_erase"))
    # The text the user selected in the work screen to send with it
    # (workbench_selection): the same.
    sent_selection = obj.delete("workbench_selection")
    obj.delete("workbench_made")
    Monadic::Workbench::Terminal::KEYS.each { |key| obj.delete(key) }
    obj.delete("workbench_revisions")
    obj.delete("state_changes")
    obj.delete("ground_changes")
    obj.delete("text_rev")
    # The second opinion the user agreed to by pressing Ask on the reply
    # (second_opinion_accept, an offer's id): read here only, for this
    # message, and never kept with the chat's parameters.
    second_opinion_accept = obj.delete("second_opinion_accept")
    # The button the user let the AI press, by pressing the chip on the
    # reply (browser_press_accept, an offer's id): the same.
    browser_press_accept = obj.delete(Monadic::BrowserPress::FIELD)
    # Running code, which the user allowed by pressing the chip on the
    # reply (code_run_accept, an offer's id): the same.
    code_run_accept = obj.delete(Monadic::CodeRunConsent::FIELD)
    # The past chats, which the user allowed the same way.
    history_accept = obj.delete(Monadic::HistoryConsent::FIELD)
    # A field no page sends any more: dropped, so that it is not kept with
    # the chat's parameters.
    obj.delete("tool_offer_accept")
    # One message agrees to one thing: a message that names more than one
    # offer agrees to none.
    if [second_opinion_accept, browser_press_accept, code_run_accept, history_accept].compact.size > 1
      second_opinion_accept = browser_press_accept = code_run_accept = history_accept = nil
    end
    # Own instructions that cannot be taken (not a text, or over the
    # limit): the message is not accepted, and nothing of it is kept.
    if Monadic::OwnInstructions.refused?(obj, Monadic::OwnInstructions.app_of(obj, session[:parameters]))
      send_error(Monadic::OwnInstructions::REFUSED, ws_session_id, { "not_accepted" => true })
      return nil
    end
    request_id = Monadic::Workspace::Ids.generate(:request)
    # The user's own message: text, or attached files only (video or audio
    # as attachments, images and PDFs as images).
    user_sent = !obj["message"].to_s.empty? || !Array(attachment_refs).empty? || !Array(obj["images"]).empty?
    pictures = if user_sent && (sent_pictures || sent_picture || sent_browser_marks)
                 workbench_pictures(session, obj, chat_at_start, request_id, sent_pictures, sent_picture, sent_browser_marks)
               else
                 []
               end
    # The frame the tab froze goes with this message or not at all.
    Monadic::WorkScreen::Freeze.release(ws_session_id)
    selection = user_sent && sent_selection ? workbench_selection(session, chat_at_start, request_id, sent_selection) : nil
    # The settings the message was sent with, read before they are merged
    # into the session's parameters.
    turn_settings = Monadic::TurnSettings.accepted(obj, session[:parameters])

    # A chat read from the history or a file, and one a new connection goes
    # on with, says its language only with its messages.
    language = Monadic::Utils::LanguageConfig.settled(obj, session[:parameters])
    obj["conversation_language"] = language

    answered_in = Monadic::OwnInstructions.app_of(obj, session[:parameters])
    taken = Monadic::OwnInstructions.settings_of(obj, answered_in)

    # Guard: STS realtime models are voice-only — they have no chat
    # completions endpoint, so any normal-pipeline entry that still routes
    # one here (typed text, initiate_from_assistant, AI User, import
    # continuation, ...) would die on a raw provider 404. Answer with a
    # friendly error instead. One server-side guard covers all entries.
    # Derived via the session gate (single-point rule: sts_session_capable?
    # is the one server-side reader of the capability; the invariant test
    # fails on any new direct read of the flag).
    if sts_session_capable?({ parameters: session[:parameters].merge(taken) })
      send_error("This model is voice-only (speech-to-speech). " \
                 "Please use the microphone to talk with it.", ws_session_id, { "not_accepted" => true })
      return nil
    end

    Monadic::ChatApp.continue!(session, answered_in)
    session[:parameters].merge!(taken)
    (session[:runtime_settings] ||= {})[:language] = language

    # The message is accepted: the user's own instructions it is answered
    # with are the ones a next message is sent with, until it names
    # others, and its chat begins with the app's prompt.
    Monadic::OwnInstructions.keep!(session[:parameters], turn_settings.own_instructions)
    Monadic::OwnInstructions.base!(session, answered_in)

    # Start background token counting for the user message immediately
    message_text = obj["message"].to_s
    # A message of attached files only (video or audio, or images and
    # PDFs) is recorded too, under its request.
    if user_sent
      unless message_text.empty?
        # Use o200k_base encoding for most LLMs
        token_count_thread = initialize_token_counting(message_text, "o200k_base")
        Thread.current[:token_count_thread] = token_count_thread
      end

      # Add user message to session for context extraction
      params = get_session_params
      user_message_data = {
        "mid" => SecureRandom.hex(4),
        "role" => "user",
        "text" => message_text,
        "app_name" => params["app_name"],
        "active" => true
      }.merge(user_turn_fields(request_id: request_id, chat_id: chat_at_start,
                               app_name: params["app_name"], attachment_refs: attachment_refs))
      own_instructions = turn_settings.own_instructions
      user_message_data[Monadic::OwnInstructions::KEY] = own_instructions if own_instructions
      pictures = kept_workbench_pictures(pictures)
      user_message_data["workbench_pictures"] = pictures.map(&:reference) unless pictures.empty?
      user_message_data["workbench_selection"] = selection.reference if selection
      # The chat's second opinion offer is accepted by this message, or
      # taken away, before the message's request is built.
      second_opinion_received(session, chat_at_start, second_opinion_accept, request_id, user_message_data)
      browser_press_received(session, chat_at_start, browser_press_accept, request_id, user_message_data)
      code_run_received(session, chat_at_start, code_run_accept, request_id, user_message_data)
      history_received(session, chat_at_start, history_accept, request_id, user_message_data)
      session[:messages] << user_message_data
      turn_settings = common_ground_begins(session, turn_settings, request_id, chat_at_start, user_message_data,
                                           extras: [pictures, obj["images"], attachment_refs].any? { |list| !Array(list).empty? } || !selection.nil?)
      # What the browser shows is a page's text, not the user's.
      Monadic::History::OutsideText.note(request_id) if pictures.any? { |picture| picture.kind == "browser" }
      sync_session_state!
      # The model this request is sent with, for the notes kept after its
      # reply (Monadic::TurnState::Keeper).
      Monadic::TurnState::Keeper.sent_with(request_id, params["model"], message_text)

      # Auto-detect: lock the session language (for finding words to hide)
      # from the user's actual typed text.
      # No-op when conversation_language != "auto" or already locked.
      require_relative '../privacy/language_detector'
      Monadic::Utils::Privacy::LanguageDetector.detect_and_lock!(message_text, session)
    else
      # A turn the user did not send takes the chat's offers away.
      by = [Thread.current[:websocket_session_id], session[:_ws_generation]]
      Monadic::SecondOpinion.decline(session, chat_at_start, by: by)
      Monadic::BrowserPress.decline(chat_at_start, session[:messages], by: by)
      Monadic::CodeRunConsent.decline(chat_at_start, by: by)
      Monadic::HistoryConsent.decline(chat_at_start, by: by)
    end

    # Extract TTS parameters if auto_speech is enabled
    # Convert string "true" to boolean true for compatibility
    obj["auto_speech"] = true if obj["auto_speech"] == "true"
    # A chat that hides words is not read aloud.
    obj["auto_speech"] = false if speech_closed?(session)

    if obj["auto_speech"]
      provider = obj["tts_provider"]
      voice = case Monadic::Utils::TtsProvider.provider_of(provider)
              when "elevenlabs" then obj["elevenlabs_tts_voice"]
              when "gemini" then provider == "gemini" ? obj["tts_voice"] : obj["gemini_tts_voice"]
              when "mistral" then obj["mistral_tts_voice"]
              when "xai" then obj["grok_tts_voice"]
              else obj["tts_voice"]
              end
      speed = obj["tts_speed"]
      response_format = "aac"
      model = if defined?(Monadic::Utils::ModelSpec)
                Monadic::Utils::ModelSpec.default_tts_model("openai")
              end
      language = obj["conversation_language"] || "auto"
    end

    # The page is told that this answer is running and, when no answer comes
    # (an error, Cancel, Reset, a closed connection), that it ended without
    # one. An answer that comes ends when it is recorded (html_handler).
    # The answer's handle (who ends it, and how it is stopped) and the token
    # its page can stop it with by HTTP while the read loop waits for it
    # (ReplyCancelServer), sent to this connection only.
    handle, token = Replies.open(request_id: request_id, chat_id: chat_at_start, tab: ws_session_id,
                                 generation: session[:_ws_generation])
    # From here until the reply ends (finish_reply), the user does not
    # operate the chat's browser: an operation is ended, and what was
    # pressed is let go before any tool of the reply acts.
    MonadicSharedTools::BrowserOperator.reply_begins(chat_at_start, request_id)
    Monadic::WorkScreen::AppVersions.begins(session, chat_at_start, request_id)
    # No frame of the chat's browser stays frozen while a reply runs.
    Monadic::WorkScreen::Freeze.clear_chat(chat_at_start)
    reply_running(request_id, ws_session_id)
    # The user's turn ends on the work screen and the reply's opens (its
    # end is the reply's end, finish_reply).
    desk_turn_begins(chat_at_start, request_id, { pictures: pictures, erased: user_sent ? erased_marks : [] },
                     attention: user_sent ? sent_attention : nil)
    # The request this answer runs under. What the model is told of the
    # work screen is read after the user's turn ended there.
    observation = if user_sent
                    workbench_observation(session, chat_at_start, request_id, reported_range, sent_attention,
                                          sent: attention_sent)
                  end
    request_context = Monadic::Workspace::RequestContext.new(
      chat_id: chat_at_start, request_id: request_id,
      attachment_ids: earlier_ids + Array(attachment_refs).map { |a| a["attachment_id"] },
      tab: ws_session_id, generation: session[:_ws_generation],
      observation: observation,
      settings: turn_settings, parameters: session[:parameters],
      pictures: pictures, selection: selection
    )
    give_reply_token(ws_session_id, session[:_ws_generation], chat_at_start, request_id, token) if token
    replied = false

    thread = Thread.new do
      # Nothing is done for an answer cancelled before it began.
      next unless handle.begin!

      # Set thread type for identification
      Thread.current[:type] = :tts
      # The request this answer runs under, fixed for all of it.
      Monadic::Workspace::RequestContext.enter(request_context)

      # If we have a token counting thread, wait for it to complete and save result
      if defined?(token_count_thread) && token_count_thread
        begin
          # Don't wait forever, time out after 2 seconds
          Timeout.timeout(2) do
            token_count_result = token_count_thread.value
            if token_count_result
              Thread.current[:token_count_result] = token_count_result
            end
          end
        rescue Timeout::Error
          # Log timeout and continue without precounted tokens
          if defined?(logger) && logger && CONFIG["EXTRA_LOGGING"]
            logger.warn "Token counting timeout - continuing without precount"
          end
        rescue StandardError => e
          # Log error but continue operation
          if defined?(logger) && logger && CONFIG["EXTRA_LOGGING"]
            logger.warn "Token counting error in WebSocket handler: #{e.message}"
          end
        end
      end

      # The provider may have filled in the card's mid after the send.
      reported_error = false
      reply_error = lambda do |content|
        reported_error = true
        send_error(content, ws_session_id, { "reply_request_id" => request_id, "failed_mid" => user_message_data&.[]("mid") })
      end
      buffer = []
      # What the chat's words in buffer were hidden with, for a stop.
      hidden_with = nil
      cutoff = false
      reading = ReplySpeech.new
      earlier_speech = nil
      speech_over = -> { reading.stopped? || chat_changed.call }

      # Save the original auto_speech value before it might be overwritten
      # This will be used for final segment processing after streaming completes
      original_auto_speech = obj["auto_speech"]

      app_name = obj["app_name"]
      app_obj = APPS[app_name]

      unless app_obj
        # A chat of an app that is not loaded (removed, or of a provider not
        # offered) is continued with an app the menu offers.
        error_msg = "The app '#{app_name}' is not available. Choose an app in the menu to continue."
        puts "[ERROR] #{error_msg}"
        reply_error.call(error_msg)
        next
      end

      # Expressive Speech instruction-mode streaming hold-back state.
      # With an instruction-capable TTS provider the LLM prefixes the reply
      # with a `<<TTS:...>>` directive block. We buffer fragments on the
      # server until either (a) a complete sentinel arrives — then forward
      # only the remainder, or (b) the accumulated prefix can no longer be
      # the start of a sentinel — then forward everything accumulated.
      # Once decided, subsequent fragments pass through unchanged.
      sentinel_hold_back_active =
        (original_auto_speech == true || original_auto_speech == "true") &&
        Monadic::Utils::TtsMarkerVocabulary.instruction_capable?(obj["tts_provider"])
      sentinel_state = sentinel_hold_back_active ? :scanning : :passthrough
      sentinel_held = +""
      sentinel_later = false

      # A piece of the text for the page. A paragraph that ended is parted from
      # the next one when that comes: until then there is no empty line.
      paragraph_ended = false
      show = lambda do |piece|
        content = piece["content"].to_s
        if paragraph_ended && !content.strip.empty?
          paragraph_ended = false
          piece = piece.merge("content" => "\n\n#{content.lstrip}") unless piece["is_first"]
        end
        send_or_broadcast(piece.to_json, ws_session_id)
      end

      # Show Thinking off (the user's toggle, or the app's default where the
      # model has no toggle): the model's thinking is not sent to the page
      # as it streams, as it is not attached to the reply.
      thinking_hidden = request_context.settings.show_thinking == false

      prev_texts_for_tts = []
      ErrorPatternDetector.begin_turn(session)
      responses = app_obj.api_request("user", session) do |fragment|
        next if thinking_hidden && %w[thinking reasoning].include?(fragment["type"])

        next if chat_changed.call

        hidden_with = Monadic::Utils::Privacy::Words.current_snapshot || hidden_with

        # DEBUG: Log all fragment arrivals
        Monadic::Utils::ExtraLogger.log { "[DEBUG] Fragment arrived: type='#{fragment["type"]}', auto_speech=#{obj["auto_speech"]}, cutoff=#{cutoff}" }

        if fragment["type"] == "error"
          error_content = fragment["content"] || fragment.to_s
          reply_error.call(error_content)
          break
        elsif fragment["type"] == "tool_says"
          # A tool that takes a while is about to run: what its call says to the
          # user is shown, unless the model wrote it itself, and what was
          # written so far is read now.
          if (said = reading.say(buffer.join, fragment["content"]))
            buffer << said
            show.call({ "type" => "fragment", "content" => said.rstrip })
            paragraph_ended = true
          end

          if [true, "true"].include?(original_auto_speech) &&
             (text = reading.take_early(buffer.join, limit: auto_tts_max_bytes))
            stop_tts_threads("a new answer") unless earlier_speech
            @reply_speech = reading
            style = reading.style if Monadic::Utils::TtsMarkerVocabulary.instruction_capable?(provider)
            earlier_speech = start_reply_speech(handle, after: earlier_speech, over: speech_over) do
              start_tts_playback(text: text, provider: provider, voice: voice, speed: speed,
                                 response_format: response_format, language: language, ws_session_id: ws_session_id,
                                 instructions: style, reply_speech: request_id, reply_continues: true)
            end
          end
        elsif fragment["type"] == "clear_fragments"
          # Clear server-side buffers before post-tool response streaming
          # This prevents pre-tool text from being concatenated with post-tool response
          buffer.clear
          reading.restart
          paragraph_ended = false

          # Send clear_fragments to frontend to clear the UI temp-card
          clear_msg = { "type" => "clear_fragments" }.to_json
          send_or_broadcast(clear_msg, ws_session_id)

          Monadic::Utils::ExtraLogger.log { "[DEBUG] clear_fragments: server buffers cleared, message sent to frontend" }
        elsif fragment["type"] == "fragment"
          text = fragment["content"]
          buffer << text unless text.empty? || text == "DONE"

          # Forward fragment to frontend for display. Full-text TTS is
          # synthesized once the stream completes (post-completion mode).
          #
          # Instruction-mode (openai-audio, non-Monadic): intercept the
          # leading `<<TTS:...>>` sentinel so it never flashes in the UI.
          # See the state machine set up before the streaming loop.
          if sentinel_state == :scanning
            sentinel_held << text.to_s
            consumed = Monadic::Utils::TtsInstructionExtractor.try_consume_sentinel(sentinel_held)
            if consumed
              _instructions, remainder = consumed
              sentinel_state = :passthrough
              sentinel_held = +""
              # One written after a tool ends the paragraph before it.
              remainder = "\n\n#{remainder}" if sentinel_later
              next if remainder.nil? || remainder.empty?
              forward_fragment = fragment.dup
              forward_fragment["content"] = remainder
              show.call(forward_fragment)
            elsif Monadic::Utils::TtsInstructionExtractor.possibly_sentinel_start?(sentinel_held)
              # Still could grow into a sentinel — keep holding back.
              next
            else
              # Definitely not a sentinel — flush what we buffered in one shot.
              sentinel_state = :passthrough
              flush_fragment = fragment.dup
              flush_fragment["content"] = sentinel_held
              sentinel_held = +""
              show.call(flush_fragment)
            end
          else
            show.call(fragment)
          end
        else
          if %w[user html].include?(fragment["type"])
            number = Monadic::Workspace::TurnRange.number_for(session, fragment["content"])
            fragment = fragment.merge("turn_number" => number) if number
          end
          Monadic::Utils::ExtraLogger.log { "[WebSocket] Forwarding fragment type='#{fragment["type"]}' to frontend" }
          send_or_broadcast(fragment.to_json, ws_session_id)

          # The reply can begin again, with a directive, after a tool.
          if fragment["type"] == "tool_executing" && sentinel_state == :passthrough && sentinel_hold_back_active
            sentinel_state = :scanning
            sentinel_later = buffer.any?
            buffer << "\n\n" if sentinel_later
          end
        end
        sleep 0.001  # Reduced from 0.01 for faster streaming
      end

      # Safety valve: if the stream ended while we were still scanning for a
      # sentinel (e.g., the LLM forgot the wrapper, or the response was very
      # short), flush the held-back characters so the user sees their text.
      if sentinel_state == :scanning && !sentinel_held.empty? && !chat_changed.call
        show.call({ "type" => "fragment", "content" => sentinel_held })
        sentinel_held = +""
        sentinel_state = :passthrough
      end

      if chat_changed.call
        # Still end the turn on the page, which has moved on to the new chat.
        send_or_broadcast({ "type" => "streaming_complete" }.to_json, ws_session_id)
        Thread.exit
      end

      Thread.exit if !responses || responses.empty?

      # Post-completion TTS processing: synthesize the full response after the
      # streaming loop finishes. Use original_auto_speech (saved before the
      # loop) because obj may have been overwritten mid-stream. auto_speech can
      # arrive as boolean true or string "true" from the client.
      auto_speech_enabled = original_auto_speech == true || original_auto_speech == "true"

      # Check for tts_target extracted text (for apps like Voice Interpreter)
      # Taken once: a text a reply left is not spoken, or shown, with a
      # later one. The model may begin it with the speech directive, as it
      # begins a reply: the directive is taken off what is spoken and shown.
      tts_text_from_target, target_instructions =
        Monadic::Utils::TtsInstructionExtractor.extract(session.delete(:tts_text))
      tts_text_from_target = nil if tts_text_from_target.to_s.strip.empty?
      # A mark that the tool ended the reply is the reply's own, too.
      session.delete(:tts_reply_ended)

      # TTS is allowed if auto_speech is enabled, not cutoff, and not realtime mode
      # The actual text source is determined later:
      # - If tts_text_from_target exists (tool was called), use that
      # - Otherwise, fall back to buffer.join (works for all apps)
      #
      # NOTE: The server auto-triggers TTS here. The client should NOT also click
      # the Play button to avoid duplicate audio playback. The client-side code
      # in websocket.js has been updated to skip playButton.click() when Auto TTS
      # is expected (server will send audio automatically).
      tts_allowed = auto_speech_enabled && !cutoff

      Monadic::Utils::ExtraLogger.log { "[DEBUG] POST-COMPLETION MODE conditions:\n[DEBUG]   original_auto_speech=#{original_auto_speech.inspect}, auto_speech_enabled=#{auto_speech_enabled.inspect}\n[DEBUG]   cutoff=#{cutoff.inspect}\n[DEBUG]   tts_text_from_target=#{tts_text_from_target ? 'present' : 'nil'}\n[DEBUG]   tts_allowed=#{tts_allowed.inspect}" }

      if tts_allowed
        # Speech of an answer before this one ends; this answer's own (read
        # before a tool) goes on, and the rest follows it.
        stop_tts_threads("a new answer") unless earlier_speech

        # Get TTS text: prefer tts_target extraction (from session[:tts_text]) over full buffer
        # This allows apps to specify a specific tool parameter for TTS instead of the full response
        text = tts_text_from_target || reading.take_rest(buffer.join)
        text = Monadic::Workbench::Offer.spoken(text, session.dig(:parameters, "ui_language"))

        Monadic::Utils::ExtraLogger.log { "[DEBUG] POST-COMPLETION TTS: Using #{tts_text_from_target ? 'tts_target extracted text' : 'buffer.join'}" }

        # Expressive Speech instruction-mode extraction: when the active TTS
        # provider takes a speaking style apart from the text (OpenAI's
        # audio model, Gemini), peel the directive from the LLM output
        # and pass it through to tts_api_request. The extractor is nil-safe
        # — when the LLM did not emit a directive (e.g., first-turn
        # conservative response) it returns [text, nil] and the TTS call
        # just runs in plain mode.
        #
        # A text from a tool parameter had its directive taken off above;
        # it is passed on when the provider takes one.
        tts_instructions = nil
        capable = Monadic::Utils::TtsMarkerVocabulary.instruction_capable?(provider)
        if tts_text_from_target
          tts_instructions = target_instructions if capable
        elsif capable
          tts_instructions = reading.style
          if CONFIG["EXTRA_LOGGING"] && tts_instructions.nil?
            Monadic::Utils::ExtraLogger.log { "[ExpressiveSpeech] instruction-capable parse returned no directive; falling back to plain TTS (provider=#{provider})" }
          end
        end

        # Only process if there's actual text
        if text.strip != ""
          start_reply_speech(handle, after: earlier_speech, over: speech_over) do
            start_tts_playback(
              text: text,
              provider: provider,
              voice: voice,
              speed: speed,
              response_format: response_format,
              language: language,
              ws_session_id: ws_session_id,
              instructions: tts_instructions,
              reply_speech: request_id,
              max_bytes: auto_tts_max_bytes - reading.early_bytes
            )
          end
        elsif earlier_speech
          # Nothing is left to read: what was read before the tool was all.
          start_reply_speech(handle, after: earlier_speech, over: speech_over) do
            done = speech_frame({ "type" => "tts_complete", "total_segments" => 0 }, request_id)
            send_or_broadcast(done.to_json, ws_session_id)
            nil
          end
        end
      end

      Monadic::Utils::ExtraLogger.log { "[DEBUG] Processing #{responses&.length || 0} responses\n[DEBUG] responses.nil?=#{responses.nil?}, responses.empty?=#{responses&.empty?}" }

      # What the answer made, put in the queue all at once below.
      answers = []
      responses.each do |response|
        # if response is not a hash, skip with error message
        unless response.is_a?(Hash)
          STDERR.puts "Invalid API response format: #{response.class}"
          next
        end

        if response.key?("type") && response["type"] == "error"
          # Extract error message if available, otherwise use the full response
          error_content = if response.key?("content") && !response["content"].to_s.empty?
                           response["content"].to_s
                         else
                           "API Error: " + response.to_s
                         end
          reply_error.call(error_content)
        else
          # Debug logging for response structure (only with EXTRA_LOGGING)
          Monadic::Utils::ExtraLogger.log { "WebSocket response structure:\nResponse class: #{response.class}\nResponse keys: #{response.is_a?(Hash) ? response.keys.inspect : 'N/A'}\nHas choices?: #{response.is_a?(Hash) ? response.key?("choices") : 'N/A'}\nResponse: #{Monadic::Utils::ExtraLogger.head(response.inspect)}" }

          # Check for content in standard format or responses API format
          raw_content = nil

          # Try standard format first
          raw_content = response.dig("choices", 0, "message", "content")

          # If not found, try responses API format
          if raw_content.nil? && response["output"]
            Monadic::Utils::ExtraLogger.log { "Trying responses API format. Output items: #{response["output"].length}" }

            # Look for message type in output array
            response["output"].each do |item|
              Monadic::Utils::ExtraLogger.log { "Output item type: #{item["type"]}, has content?: #{item.key?("content")}" }

              if item["type"] == "message" && item["content"]
                # Extract text from content array
                if item["content"].is_a?(Array)
                  item["content"].each do |content_item|
                    # Handle both "text" and "output_text" types
                    if (content_item["type"] == "text" || content_item["type"] == "output_text") && content_item["text"]
                      raw_content ||= ""
                      raw_content += content_item["text"]
                    end
                  end
                elsif item["content"].is_a?(String)
                  raw_content = item["content"]
                end
              end
            end

            Monadic::Utils::ExtraLogger.log { "Extracted content length: #{raw_content&.length || 0}" }
          end

          # If still no content found
          if raw_content.nil?
            Monadic::Utils::ExtraLogger.log { "ERROR: Content not found. Response structure: #{Monadic::Utils::ExtraLogger.head(response.inspect)}" }
            reply_error.call("content_not_found")
            break
          end
          # A reply that ended with the tool whose parameter is the text
          # to speak, and no text of its own: that text is the reply.
          raw_content = tts_text_from_target if raw_content.to_s.strip.empty? && tts_text_from_target
          # A chat with a word table: its placeholders put back.
          if Monadic::Utils::Privacy::Words.marked?(session)
            raw_content = Monadic::Utils::Privacy::Words.restore_reply(response, raw_content)
          end
          raw_content = reading.with_said(raw_content)
          response.dig("choices", 0, "message")["content"] = with_local_paths(raw_content)
          # Vocabulary: ship the token -> resolved-path map so the frontend can
          # decorate ${TOKEN}s in the rendered card (incl. inside markdown code),
          # show the resolved path on hover, and open it in the file explorer on
          # click. Independent of privacy; no-op when an app opts out of
          # vocabulary (`vocabulary false`).
          #
          # Build-if-absent: the pipeline is otherwise created lazily only in
          # the tool-call path (substitution_pipeline_for), so pure-text turns
          # and providers that did not invoke a tool this turn would ship no map
          # and tokens would render literally. WebSocketHelper does not mix in
          # BaseVendorHelper, so we call the shared builder module method here.
          if (vocabulary_map = vocabulary_map_of(session))
            response["choices"][0]["message"]["vocabulary_map"] = vocabulary_map
          end

          # Note: TTS for Session State apps is handled via tts_target feature
          # which extracts text from tool parameters (e.g., save_response message)
          # and stores it in session[:tts_text], processed earlier in the pipeline

          # The chat travels with the response: a Reset after this point but
          # before the page asks for it must not land it in the new chat.
          response["_chat_id"] = chat_at_start if response.is_a?(Hash)
          response["_request_id"] = request_id if response.is_a?(Hash)
          # So do its settings: the reply is shown and counted with them.
          response["_settings"] = request_context.settings if response.is_a?(Hash)
          answers << response unless chat_changed.call
        end
      end

      # All of what it made goes to the queue as one, unless the answer was
      # cancelled first (then none of it). Nothing made: it ends without one.
      unless answers.empty?
        Thread.handle_interrupt(Object => :never) do
          replied = handle.answer! do
            queue.push({ "_answer" => true, "_request_id" => request_id, "_chat_id" => chat_at_start,
                         "responses" => answers })
          end
        end
      end

      Monadic::Utils::ExtraLogger.log { "[DEBUG] Finished processing responses loop" }

      # Send streaming complete message after all responses are processed (session-targeted)
      Monadic::Utils::ExtraLogger.log { "[DEBUG] About to send streaming_complete for session: #{ws_session_id}" }
      streaming_complete = { "type" => "streaming_complete" }.to_json
      send_or_broadcast(streaming_complete, ws_session_id)
      Monadic::Utils::ExtraLogger.log { "[DEBUG] streaming_complete sent successfully" }

      # The worker stays until its answer is taken to be recorded (the HTML
      # handler ends it then) or is cancelled (it ends it itself, below).
      handle.await_handoff if replied
    rescue StandardError
      if reply_error && !reported_error && !replied && !handle.cancelled? && !chat_changed.call
        ending_step("error") { reply_error.call("something_went_wrong") }
      end
      raise
    ensure
      # Whatever stopped it (an error, Cancel, a stop), the end is the
      # worker's unless its answer was taken to be recorded; once begun,
      # the end is given whole.
      Thread.handle_interrupt(Object => :never) do
        if handle.worker_owns_end!
          if buffer && handle.keep?
            ending_step("stopped answer") do
              keep_stopped_answer(connection, obj, session, handle, answers: (answers if replied), text: buffer.join,
                                                                    hidden_with: hidden_with, settings: request_context.settings)
            end
          end
          finish_reply(request_id, "no_reply", ws_session_id, handle: handle, rack: session)
        end
      end
    end
    thread[:reply_request_id] = request_id
    thread[:reply_handle] = handle
    handle.attach(thread)
    thread  # return the thread for the orchestrator
  ensure
    # When the worker was not made (it ends the request otherwise), an
    # answer accepted ends here without one.
    if thread.nil? && handle
      finish_reply(request_id, "no_reply", ws_session_id, handle: handle, rack: session)
    end
    # A worker made and not yet attached (an error came between): the
    # answer is cancelled first, so the worker ends at its gate and gives
    # the end itself, never beginning.
    if thread && handle && !handle.attached?
      Replies.cancel(handle)
      handle.attach(thread)
    end
  end

  # The token the page stops an answer with by HTTP, given to the
  # connection the answer runs for only (never another tab's or a later
  # connection's).
  private def give_reply_token(tab, generation, chat_id, request_id, token)
    WebSocketHelper.send_to_connection(tab, generation,
                                       { "type" => "reply_cancel", "request_id" => request_id, "token" => token }.to_json,
                                       chat_id: chat_id)
  rescue StandardError
    nil
  end

  # Speech for an answer, started with the answer: held by its handle so a
  # Cancel stops it, and not started at all once the answer was cancelled.
  # The thread that starts it waits until it is held, and is never killed
  # (it may be writing to the page) nor waited for: it keeps the speech it
  # made where a stop finds it, then stops that speech itself when the
  # answer was cancelled meanwhile. Speech after another of the same answer
  # (after: its starter, as returned here) waits until that one was sent, and
  # is not started when it is over by then (over: the user stopped the
  # reading, or the chat changed). A thread takes the interrupt mask of the
  # one that makes it, so the starter lifts it: the speech it makes can be
  # stopped.
  private def start_reply_speech(handle, after: nil, over: nil)
    starter = nil
    Thread.handle_interrupt(Object => :never) do
      gate = Queue.new
      starter = Thread.new do
        Thread.handle_interrupt(Object => :immediate) do
          next unless gate.pop

          if after
            after.join
            before = after[:tts_thread]
            before.join if before.is_a?(Thread)
          end
          next if handle.cancelled? || over&.call

          Thread.current[:tts_thread] = yield
          Replies.stop_speech(Thread.current[:tts_thread]) if handle.cancelled?
        rescue StandardError => e
          Monadic::Utils::ExtraLogger.log { "[TTS] speech for an answer was not started: #{e.class}" }
        end
      end
      gate << handle.adopt(starter)
    rescue StandardError => e
      gate << false
      Monadic::Utils::ExtraLogger.log { "[TTS] speech for an answer was not started: #{e.class}" }
    end
    starter
  end
end

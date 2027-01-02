# frozen_string_literal: true

require_relative '../../chat_origin'

# A chat that is only shown (Monadic::ChatOrigin) on the tab's WebSocket: the
# messages of the page it takes. Every one that is not named here is refused.
module WebSocketHelper
  # What reads the chat, stops something, or leaves the chat for another.
  TAKEN_WHILE_SHOWN = %w[
    PING CHECK_TOKEN LOAD RESET CANCEL IMPORT_APPLY
    STOP_TTS AUDIO_ABORT STS_STOP OFFER_DECLINE HTML
    HISTORY_LIST HISTORY_READINGS HISTORY_RENAME HISTORY_FOLDERS HISTORY_DELETE HISTORY_RESUME
    LIBRARY_LIST LIBRARY_DELETE LIBRARY_RENAME LIBRARY_GET_CONVERSATION LIBRARY_CONVERSATION_DRAFT LIBRARY_FROM_WORKBENCH
    PRIVACY_EXPORT PRIVACY_EXPORT_ESTIMATE PRIVACY_TOGGLE PRIVACY_REGISTRY VERIFY_CONFIDENCE
    WORK_SCREEN_TOKEN JUPYTER_OPEN UPDATE_MCP_CONFIG
    WORKBENCH_VIEW WORKBENCH_ACTION WORKBENCH_DOWNLOAD WORKBENCH_PICTURE WORKBENCH_SENT_IMAGE WORKBENCH_OPEN
    WORKBENCH_OPEN_LIBRARY WORKBENCH_OPEN_ATTACHMENT WORKBENCH_OPEN_URL WORKBENCH_VERSIONS WORKBENCH_APP
    WORKBENCH_BROWSER WORKBENCH_PAGE_TEXT WORKBENCH_WHITEBOARD_NEW WORKBENCH_WHITEBOARD_SAVE WORKBENCH_WHITEBOARD_IMAGE
    WORKBENCH_WHITEBOARD_RESTORE WORKBENCH_BOOKMARK_OPEN WORKBENCH_TURN_VIEW WORKBENCH_SELECT WORKBENCH_IN_VIEW
    WORKBENCH_SHOW WORKBENCH_SHOW_REMOVE
  ].freeze

  # Refused without telling the page: it sends them by itself.
  SILENT_WHILE_SHOWN = %w[UPDATE_PARAMS UPDATE_LANGUAGE SYSTEM_PROMPT AUDIO_CHUNK].freeze

  private def refused_while_shown?(connection, session, obj)
    message = obj['message'].to_s
    return false if TAKEN_WHILE_SHOWN.include?(message) || Monadic::ChatOrigin.goes_on?(session)

    Monadic::Utils::ExtraLogger.log { "[WebSocket] refused: the chat of #{session.dig(:parameters, 'app_name')} is only shown" }
    return true if SILENT_WHILE_SHOWN.include?(message)

    if %w[STS_START STS_INITIATE].include?(message)
      send_to_client(connection, WebSocketHelper.sts_session_notice('stopped', WebSocketHelper.sts_span_name(obj)))
    end
    if message == 'AI_USER_QUERY'
      send_to_client(connection, { 'type' => 'ai_user_error', 'content' => 'chat_only_shown', 'request_id' => obj.dig('contents', 'request_id') })
    else
      send_to_client(connection, { 'type' => 'error', 'content' => 'chat_only_shown', 'not_accepted' => true })
    end
    true
  end
end

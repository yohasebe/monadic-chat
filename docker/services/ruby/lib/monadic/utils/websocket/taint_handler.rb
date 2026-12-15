# frozen_string_literal: true

require_relative '../privacy/taint'
require_relative '../../history/store'
require_relative '../../workbench/retention'

# A tainted chat (Monadic::Utils::Privacy::Taint) on the tab's WebSocket:
# the messages that reach a sink it closes are refused, and the moment the
# chat is tainted.
module WebSocketHelper
  # The sink each message of the page reaches. Stopping (STOP_TTS,
  # AUDIO_ABORT, STS_STOP) is never refused.
  TAINT_MESSAGE_SINKS = {
    'TTS' => :speech,
    'PLAY_TTS' => :speech,
    'AUDIO' => :voice_input,
    'AUDIO_CHUNK' => :voice_input,
    'AUDIO_COMMIT' => :voice_input,
    'WORK_SCREEN_TOKEN' => :work_screen,
    'LIBRARY_FROM_WORKBENCH' => :work_screen,
    'JUPYTER_OPEN' => :work_screen
  }.freeze

  # Refused without telling the page (Taint::PAGE_ERROR comes once per
  # recording, on its commit, not for each piece of it).
  TAINT_SILENT_MESSAGES = %w[AUDIO_CHUNK].freeze

  def self.taint_sink_of(message)
    return :work_screen if message.to_s.start_with?('WORKBENCH_')

    TAINT_MESSAGE_SINKS[message.to_s]
  end

  # Whether the message is refused for the session's chat. A refused
  # request for speech or voice input is answered with an error the page
  # shows; one for the work screen is dropped (the page has none).
  private def refused_for_taint?(session, message)
    sink = WebSocketHelper.taint_sink_of(message)
    return false if sink.nil? || Monadic::Utils::Privacy::Taint.allows?(session, sink)

    unless sink == :work_screen || TAINT_SILENT_MESSAGES.include?(message.to_s)
      send_error(Monadic::Utils::Privacy::Taint::PAGE_ERROR, Thread.current[:websocket_session_id])
    end
    true
  end

  # The chat hides its first word: it is tainted from here on. Its row and
  # its work screen leave the history (with a tombstone, as when the user
  # removes the chat from it), and speech and Live Conversation stop. Does
  # nothing for a chat tainted already.
  private def taint_chat!(connection, session)
    taint = Monadic::Utils::Privacy::Taint
    return false unless taint.taint!(session)

    chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
    Monadic::Workbench::Terminal.replace_from_messages!(session, fresh: false)
    discard_tainted_chat(chat_id)
    # Live Conversation was stopped when the word was taken
    # (stop_live_conversation_for_words).
    stop_reading_and_dictation(connection, session, 'Taint')
    true
  end

  private def discard_tainted_chat(chat_id)
    Monadic::History::Store.default.delete(chat_id) if Monadic::History.enabled?
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Taint] The chat's history row was not removed: #{e.class}" }
  ensure
    begin
      Monadic::Workbench::Retention.discard(chat_id)
    rescue StandardError => e
      Monadic::Utils::ExtraLogger.log { "[Taint] The chat's work screen was not removed: #{e.class}" }
    end
  end
end

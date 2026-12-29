# frozen_string_literal: true

require_relative '../../common_ground'

# What a chat agreed on (Monadic::CommonGround), as its page shows it: the
# list sent whenever it may have changed, and the buttons on it.
module WebSocketHelper
  # Sends the page of session's chat what holds now, in an app that keeps
  # it. fresh: the page shows another chat now, and is told also when its
  # app keeps nothing.
  def send_common_ground(session, tab, fresh: false)
    kept = Monadic::CommonGround.kept_in?(session.dig(:parameters, "app_name"))
    return unless kept || fresh

    content = Monadic::CommonGround::View.of(session[:messages], words_hidden_in(session)) if kept
    send_or_broadcast({ "type" => "common_ground", "content" => content }.to_json, tab)
  end

  # What replaces the words the chat hides, or nil when it hides none. When
  # its words cannot be read, no entry can be given to the AI.
  def words_hidden_in(session)
    table = Monadic::Utils::Privacy::Words.table(session)
    snapshot = table&.snapshot
    snapshot && ->(text) { snapshot.raw(text) }
  rescue Monadic::Utils::Privacy::Outbound::Refused => e
    ->(_text) { raise e }
  end

  # A button: obj has "op", "target" and the "version" of the list it was
  # pressed on. The page is told how it went (reason with ok: it holds, but
  # the history could not be written) and, either way, what holds.
  def handle_common_ground_press(connection, obj, thread: nil, queue: nil)
    rack = Thread.current[:rack_session]
    tab = Thread.current[:websocket_session_id]
    result = common_ground_press(rack, tab, obj, thread, queue)
    saved = result == :ok ? sync_session_state! : nil
    result = :refused if saved == :stale
    result = :elsewhere if saved == :taken
    send_to_client(connection, { "type" => "common_ground_result", "request" => obj["request"], "ok" => result == :ok,
                                 "reason" => (result == :ok ? (saved.to_s if saved == :unsaved) : result.to_s) }.compact)
    send_common_ground(rack, tab) unless %i[stale taken].include?(saved)
  end

  def common_ground_press(rack, tab, obj, thread, queue)
    return :refused unless Monadic::CommonGround.kept_in?(rack.dig(:parameters, "app_name"))
    return :busy if card_change_busy?(rack, thread, queue)

    chat = rack[Monadic::Workspace::Chats::SESSION_KEY]
    return :refused if history_taken_elsewhere?(chat, tab, on_error: true)

    result = NOTES_APPLY_LOCK.synchronize do
      WebSocketHelper.while_live(tab, rack[:_ws_generation], chat) do
        next :busy if card_change_busy?(rack, thread, queue)

        Monadic::CommonGround::View.press(rack[:messages], obj["op"], obj["target"], obj["version"], words_hidden_in(rack))
      end
    end
    result || :refused
  end
end

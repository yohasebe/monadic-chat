# frozen_string_literal: true

# Message editing and deletion handlers for WebSocket connections.
# Handles message deletion, editing, turn pair finding,
# HTML generation, and status updates after edits.

require_relative '../../workspace/turn_range'
require_relative '../../workspace/erased_text'
require_relative '../../workspace/folders'
require_relative '../../workspace/chats'
require_relative '../../workbench/board'
require_relative '../../workbench/channel'
require_relative '../../workbench/made'
require_relative '../../workbench/draw'
require_relative '../../workbench/turn_trash'
require_relative '../../workbench/picture'
require_relative '../../workbench/sent'
require_relative '../../workbench/revision'
require_relative '../../workbench/document'
require_relative '../../turn_state'
require_relative '../../second_opinion'
require_relative '../../browser_press'
require_relative '../../code_run_consent'
require_relative '../../history_consent'
require_relative '../../common_ground'
require_relative '../../turn_state/notes'

module WebSocketHelper
  MADE_FROM_TEXT = ["original_text", "tokens", "html", "thinking", "spoken",
                    Monadic::SecondOpinion::STATE_KEY, Monadic::SecondOpinion::RESULT_KEY].freeze

  def card_change_busy?(rack, thread, queue)
    WebSocketHelper.sts_going?(rack) || reply_busy?(thread) || (queue && !queue.empty?) || Replies.pending_for?(rack[:chat_id])
  end

  # The connection reads one request at a time. An open chat cannot be
  # reserved for another tab. Check the connection again after the history
  # lookup and digest, neither of which belongs under the shared lock.
  def with_card_plan(rack, mid, thread, queue)
    tab = Thread.current[:websocket_session_id]
    chat = rack[:chat_id]
    generation = rack[:_ws_generation]
    return :busy if card_change_busy?(rack, thread, queue)
    return :refused if history_taken_elsewhere?(chat, tab, on_error: true)

    range = Monadic::Workspace::TurnRange
    app = range.app_of(rack)
    messages = rack[:messages].dup
    plan = range.plan(rack, mid)
    return :changed unless plan

    # The notes' lock first, as the notes keeper takes the two.
    result = NOTES_APPLY_LOCK.synchronize do
      WebSocketHelper.while_live(tab, generation, chat) do
        next :busy if card_change_busy?(rack, thread, queue)
        next :changed unless app == range.app_of(rack) && messages == rack[:messages]

        yield(plan)
      end
    end
    result || :refused
  end

  # action: "delete" (the cards) or "erase" (their texts, the cards stay).
  # suggestion: the thread writing a message for the user from the chat, if
  # one runs: a text is not removed under it.
  def handle_delete_message(connection, obj, thread: nil, queue: nil, suggestion: nil)
    rack = Thread.current[:rack_session]
    tab = Thread.current[:websocket_session_id]
    planning = obj["message"] == "DELETE_PLAN"
    applying = obj["message"] == "DELETE_APPLY"
    response = { "request" => obj["request"], "mid" => obj["mid"],
                 "type" => planning ? "delete_plan" : "delete_result" }
    removed = nil
    erased = nil
    action = applying ? obj["action"] : "delete"
    result = with_card_plan(rack, obj["mid"], thread, queue) do |plan|
      next :changed if obj["withdraw"] && !Monadic::Workspace::TurnRange.withdrawable?(plan, obj["request_id"])

      if planning
        response["plan"] = plan[:plan]
        response["options"] = Monadic::Workspace::TurnRange.options(plan)
        response["restricted"] = plan[:restricted]
        next :ok
      end

      next :changed if applying && plan[:plan] != obj["plan"]

      cards = plan[:choices].dig(action.to_s, applying ? obj["scope"].to_s : "message")
      next :refused unless cards && !(obj["withdraw"] && action != "delete")

      if action == "erase"
        next :busy if suggestion&.alive?

        erased = erase_cards(cards)
        Monadic::CommonGround.erased!(rack[:messages], cards.map { |card| card["mid"] })
        next :ok
      end

      ids = cards.to_h { |card| [card["mid"], true] }
      removed = []
      kept = []
      rack[:messages].each do |card|
        if ids.key?(card["mid"])
          removed << [card, kept.size]
        else
          kept << card
        end
      end
      rack[:messages].replace(kept)
      response["mids"] = ids.keys
      :ok
    end

    if removed
      finish_deletion(rack, removed, obj["keep_drawn"] == true, tab)
      range = Monadic::Workspace::TurnRange
      response["turn_numbers"] = range.numbers(range.visible(rack[:messages], range.app_of(rack))) if applying
    end
    if erased
      if finish_erasure(rack, erased, tab)
        # As the page is given them when it is loaded.
        response["erased"] = Monadic::Workspace::TurnRange.history(erased.map(&:first))["content"]
        response["unsaved"] = true if history_holds_text?(rack[:chat_id], erased.map { |card, *| card["mid"] })
      else
        result = :refused
      end
    end
    if planning || applying
      response["ok"] = result == :ok
      response["reason"] = result.to_s unless response["ok"]
      send_to_client(connection, response)
    elsif result != :ok
      send_or_broadcast({ "type" => "delete_refused", "mid" => obj["mid"] }.to_json, tab)
    end
  end

  # Takes the text out of each card, in the card itself (whatever else holds
  # it reads the same). Returns the cards with the pictures they went with.
  def erase_cards(cards)
    cards.map do |card|
      pictures = Monadic::Workbench::Picture.references_of(card).filter_map { |ref| ref["id"] }
      card.replace(Monadic::Workspace::ErasedText.of(card))
      [card, pictures]
    end
  end

  # Whether the saved chat still has a text of mids: its save failed, or was
  # not taken.
  def history_holds_text?(chat_id, mids)
    return false unless Monadic::History.enabled?

    saved = Monadic::History::Store.default.get(chat_id)
    Array(saved && saved["payload"]["messages"]).any? { |m| mids.include?(m["mid"]) && !Monadic::Workspace::ErasedText.erased?(m) }
  rescue StandardError
    true
  end

  # What was made from the erased texts, or waits to use them, goes too.
  # What the cards changed (files, drawings, state) stays. Returns false
  # when a newer connection took the tab meanwhile, with the texts: nothing
  # it shares with that one is touched before the tab's state is saved.
  def finish_erasure(rack_session, erased, tab)
    chat_id = rack_session[Monadic::Workspace::Chats::SESSION_KEY]
    rack_session.delete(:grok_compaction)
    return false if sync_session_state! == :stale

    erased.each { |card, *| Monadic::Workbench::Terminal.changed!(rack_session, edited: card) }
    held = rack_session[:messages].flat_map { |m| Monadic::Workbench::Picture.references_of(m).filter_map { |ref| ref["id"] } }
    (erased.flat_map(&:last) - held).uniq.each { |id| remove_picture(chat_id, id) }
    release_sent_images(rack_session)
    by = [tab, rack_session[:_ws_generation]]
    Monadic::SecondOpinion.decline(rack_session, by: by)
    Monadic::BrowserPress.decline(chat_id, rack_session[:messages], by: by)
    Monadic::CodeRunConsent.decline(chat_id, by: by)
    Monadic::HistoryConsent.decline(chat_id, by: by)
    update_message_status_after_edit
    # What was declined is saved too. A newer connection has the cards as
    # they were saved above.
    sync_session_state!
    send_common_ground(rack_session, tab)
    true
  end

  def finish_deletion(rack_session, removed, keep_drawn, ws_session_id)
    Monadic::Workbench::Terminal.changed!(rack_session, removed: removed.map(&:first))
    referenced = {}
    rack_session[:messages].each do |m|
      referenced[["user", m["request_id"]]] = true if m["request_id"]
      referenced[["agent", m["reply_to"]]] = true if m["reply_to"]
    end
    rebuild = false
    removed.reverse_each do |deleted, start|
      undo_message_marks(rack_session, deleted, ws_session_id)
      take_off_drawn(rack_session, deleted) unless keep_drawn
      later = deleted.key?(Monadic::Workbench::Made::REVISIONS_KEY) ? rack_session[:messages][start..] : []
      rebuild = true unless trash_made_files(rack_session, deleted, later).empty?
      remove_workbench_picture(rack_session, deleted)
      forget_turn_record(rack_session, deleted, referenced)
    end
    rebuild_documents(rack_session) if rebuild
    follow_application(rack_session) if rebuild
    release_sent_images(rack_session)
    Monadic::TurnState.changed!(rack_session[Monadic::Workspace::Chats::SESSION_KEY])
    Monadic::TurnState::Notes.refresh(rack_session)

    # Invalidate any Grok compaction blob: it summarized the pre-edit history,
    # so a delete makes the cached covered_count and summary stale. Dropping it
    # degrades to full-history replay (and re-compaction) on the next turn.
    rack_session.delete(:grok_compaction)

    # Check message status
    past_messages_data = check_past_messages(rack_session[:parameters])

    # Filter messages
    filtered_messages = prepare_filtered_messages

    # Update status - send to session only
    if past_messages_data[:changed]
      send_or_broadcast({ "type" => "change_status", "content" => Monadic::Workspace::TurnRange.page(filtered_messages) }.to_json, ws_session_id)
    end
    send_or_broadcast({ "type" => "info", "content" => past_messages_data }.to_json, ws_session_id)
    sync_session_state!
    send_common_ground(rack_session, ws_session_id)
  end

  # Takes out what the user's message recorded of the marks on the work
  # screen; the page is told how many marks it erased stayed erased.
  def undo_message_marks(rack_session, message, ws_session_id)
    return unless message.is_a?(Hash) && message["role"] == "user" && message["request_id"]

    chat_id = rack_session[Monadic::Workspace::Chats::SESSION_KEY]
    board = chat_id && Monadic::Workbench::Board.existing(chat_id)
    return unless board

    stayed = board.undo_marks(message["request_id"])
    send_or_broadcast({ "type" => "workbench_marks_kept_erased", "count" => stayed }.to_json, ws_session_id) if stayed.positive?
    Monadic::Workbench::Channel.changed(chat_id)
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Marks not taken out: #{e.class}" }
  end

  def remove_workbench_picture(rack_session, message)
    chat_id = rack_session[Monadic::Workspace::Chats::SESSION_KEY]
    return unless chat_id

    Monadic::Workbench::Picture.references_of(message).each { |ref| remove_picture(chat_id, ref["id"]) if ref["id"] }
  end

  def remove_picture(chat_id, id)
    Monadic::Workbench::Picture.remove(chat_id, id) if chat_id
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Picture not removed: #{e.class}" }
  end

  # A newer connection of the tab may send images this one does not know of:
  # what is left then goes when that one releases.
  def release_sent_images(rack_session)
    chat_id = rack_session[Monadic::Workspace::Chats::SESSION_KEY]
    return unless chat_id

    tab = Thread.current[:websocket_session_id]
    Monadic::Workbench::Sent.release(chat_id, Array(rack_session[:messages])) do
      WebSocketHelper.while_live(tab, rack_session[:_ws_generation], chat_id) { true }
    end
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Sent images not released: #{e.class}" }
  end

  # The application in the chat's browser is the version its project has
  # after the deletion.
  def follow_application(rack_session)
    Monadic::WorkScreen::AppVersions.follow(rack_session, tab: Thread.current[:websocket_session_id],
                                                          generation: rack_session[:_ws_generation])
  end

  # What a deleted message made in the chat's folder (workbench_made) goes
  # to the chat's trash and off the work screen, and what it changed in
  # place (its revisions) is put back as it was (Workbench::Revision);
  # later: the messages after it, whose revisions of the same things take
  # the earlier state over. Returns the paths moved or put back.
  def trash_made_files(rack_session, message, later = [])
    return [] unless message.is_a?(Hash)

    made = Monadic::Workbench::Made.clean(message["workbench_made"])
    revisions = Monadic::Workbench::Made.clean_revisions(message[Monadic::Workbench::Made::REVISIONS_KEY])
    return [] unless made || revisions

    folder = Monadic::Workspace::Folders.lookup(rack_session)
    return [] unless folder && folder[:status] == :ready

    label = Monadic::Workbench::TurnTrash.label(message["mid"])
    moved = made ? Monadic::Workbench::TurnTrash.move(folder[:relative_dir], made, label) : []
    put_back = revisions ? Monadic::Workbench::Revision.undo(folder[:relative_dir], revisions, label, later: later_revisions(later)) : []
    chat_id = rack_session[Monadic::Workspace::Chats::SESSION_KEY]
    board = !(moved + put_back).empty? && Monadic::Workbench::Board.existing(chat_id)
    Monadic::Workbench::Channel.changed(chat_id) if board && (!board.drop_files(moved).empty? || !put_back.empty?)
    moved + put_back
  rescue StandardError => e
    warn "[MessageEditor] what the deleted message made was not moved to the trash: #{e.class}"
    []
  end

  # What a deleted message drew on whiteboards (Workbench::Draw) is taken
  # off them; what else is on them stays.
  # The record of the work screen at the message's turn (the user's message:
  # its request; a reply: the request it answers) goes with it; the other
  # side's card keeps its own.
  def forget_turn_record(rack_session, message, referenced = {})
    return unless message.is_a?(Hash)

    chat_id = rack_session[Monadic::Workspace::Chats::SESSION_KEY]
    request_id, by = message['role'] == 'user' ? [message['request_id'], 'user'] : [message['reply_to'], 'agent']
    return unless chat_id && request_id

    return if referenced.key?([by, request_id])

    Monadic::Workbench::TurnRecords.delete(chat_id, request_id, by)
  end

  def take_off_drawn(rack_session, message)
    drawn = message.is_a?(Hash) && Monadic::Workbench::Draw.clean(message[Monadic::Workbench::Draw::KEY])
    chat_id = rack_session[Monadic::Workspace::Chats::SESSION_KEY]
    return unless drawn && chat_id

    Monadic::Workbench::Draw.undo(chat_id, drawn, app_name: rack_session.dig(:parameters, 'app_name').to_s)
  rescue StandardError => e
    warn "[MessageEditor] what the deleted message drew was not taken off: #{e.class}"
  end

  # The revisions the messages keep, in order, as the messages hold them
  # (a revision that takes an earlier state over is changed there).
  def later_revisions(messages)
    Array(messages).flat_map do |m|
      next [] unless m.is_a?(Hash)

      kept = Monadic::Workbench::Made.clean_revisions(m[Monadic::Workbench::Made::REVISIONS_KEY])
      m[Monadic::Workbench::Made::REVISIONS_KEY] = kept if kept
      kept || []
    end
  end

  # The documents of the chat, put together again from what is left
  # (Workbench::Document): a deleted turn's sections leave them.
  def rebuild_documents(rack_session)
    Monadic::Workbench::Document.rebuild_all(rack_session)
  rescue StandardError => e
    warn "[MessageEditor] the chat's documents were not put together again: #{e.class}"
  end

  # Handle EDIT message
  # @param connection [Async::WebSocket::Connection] WebSocket connection
  # @param obj [Hash] Parsed message object
  def handle_edit_message(connection, obj, thread: nil, queue: nil)
    # Get session ID for targeted broadcasting
    ws_session_id = Thread.current[:websocket_session_id]

    # Get session from thread context (set in handle_websocket_connection)
    rack_session = Thread.current[:rack_session] || {}

    refusal = { "not_accepted" => true, "edit_refused" => true, "mid" => obj["mid"] }
    content = obj["content"]
    edited_message = nil
    changed = false
    result = with_card_plan(rack_session, obj["mid"], thread, queue) do |plan|
      edited_message = plan[:selected]
      next :restricted unless plan[:editable]
      next :blank unless content.is_a?(String) && !content.strip.empty?
      next :hidden if edited_message["role"] == "system" && hidden_word_in_system_text?(content, rack_session)

      changed = edited_message["text"] != content
      if changed
        edited_message["text"] = content
        edited_message[Monadic::Workspace::TurnRange::EDITED_AT] = Time.now.utc.iso8601
        # Nothing made from the earlier text stays, and an offer made on
        # it, which no longer matches, is withdrawn.
        Monadic::SecondOpinion.decline(rack_session)
        MADE_FROM_TEXT.each { |key| edited_message.delete(key) }
        Monadic::CommonGround.edited!(rack_session[:messages], edited_message)
      end
      edited_message["images"] = obj["images"] if obj["images"].is_a?(Array)
      :ok
    end
    unless result == :ok
      reason = result == :hidden ? SYSTEM_TEXT_MARKED : "edit_#{result}"
      send_error(reason, ws_session_id, refusal.merge("reason" => result.to_s))
      return
    end

    edited_role = edited_message["role"]
    Monadic::Workbench::Terminal.changed!(rack_session, edited: edited_message) if changed && edited_role == "assistant"

    # Invalidate any Grok compaction blob: the edited message may already be
    # folded into the opaque summary, so the cache is now stale. Dropping it
    # degrades to full-history replay (and re-compaction) on the next turn.
    rack_session.delete(:grok_compaction)

    # Generate HTML content if needed
    html_content = generate_html_for_message(edited_message, content)

    # Create response with updated HTML for the client
    response = {
      "type" => "edit_success",
      "content" => "Message updated successfully",
      "mid" => obj["mid"],
      "role" => edited_message["role"],
      "html" => html_content,
      "edited_at" => edited_message[Monadic::Workspace::TurnRange::EDITED_AT]
    }.compact

    # Include images if they exist
    if edited_message["images"] && edited_message["images"].is_a?(Array) && !edited_message["images"].empty?
      response["images"] = edited_message["images"]
    end

    # Push the response - send to session only
    send_or_broadcast(response.to_json, ws_session_id)

    # Update message status
    update_message_status_after_edit

    sync_session_state!
    send_common_ground(rack_session, ws_session_id)
  end

  # Generate HTML content for a message
  # @param message [Hash] The message to generate HTML for
  # @param content [String] The text content
  # @return [String, nil] The HTML content or nil
  def generate_html_for_message(message, content)
    # Server-side HTML rendering disabled; client handles Markdown/Monadic rendering
    return nil
  end
  
  # Update message status after edit
  def update_message_status_after_edit
    params = get_session_params
    past_messages_data = check_past_messages(params)

    # Get session ID for targeted broadcasting
    ws_session_id = Thread.current[:websocket_session_id]

    filtered_messages = prepare_filtered_messages

    # Update status to reflect any changes (session-targeted)
    if past_messages_data[:changed]
      change_status_message = { "type" => "change_status", "content" => Monadic::Workspace::TurnRange.page(filtered_messages) }.to_json
      send_or_broadcast(change_status_message, ws_session_id)
    end

    # Send info message (session-targeted)
    info_message = { "type" => "info", "content" => past_messages_data }.to_json
    send_or_broadcast(info_message, ws_session_id)
  end

end

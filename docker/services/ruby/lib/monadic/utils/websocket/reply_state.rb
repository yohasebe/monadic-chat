# frozen_string_literal: true

# The page is told when work it waits for (an answer, an AI User suggestion)
# is running and, once, how it ended: "done" when the answer was recorded in
# the chat (or the suggestion was given), "no_reply" when it ended without
# one. The desktop app keeps the Web UI window while such work runs and
# notices its end (app/background_reply.js).
module WebSocketHelper
  REPLY_STATE_LOCK = Mutex.new
  # Request ids already ended, oldest first: an end is sent once however
  # many places reach it.
  REPLY_ENDED = {}
  REPLY_ENDED_LIMIT = 1000

  private def mark_stopped_turn(rack)
    Monadic::Workspace::StoppedReplies.apply!(rack)
  end

  private def reply_prompt(rack, request_id)
    return unless request_id

    Array(rack[:messages]).reverse_each.find do |msg|
      msg.is_a?(Hash) && msg["role"] == "user" && msg["request_id"] == request_id
    end
  end

  private def mark_install_attempt(rack, handle, epoch)
    WebSocketHelper.while_live(handle.tab, handle.generation, handle.chat_id, closing: rack) do
      Monadic::Workspace::Chats.admit_in_epoch(handle.chat_id, epoch) do
        next unless rack[:chat_id] == handle.chat_id && rack[:_ws_generation] == handle.generation
        next unless Monadic::Utils::Privacy::Taint.allows?(rack, :work_screen)

        prompt = reply_prompt(rack, handle.request_id)
        prompt[Monadic::Workbench::Terminal::INSTALLED] = true if prompt
      end
    end
  end

  private def reply_running(request_id, ws_session_id = Thread.current[:websocket_session_id])
    return unless request_id

    send_or_broadcast({ "type" => "reply_state", "state" => "running", "request_id" => request_id }.to_json,
                      ws_session_id)
  end

  private def finish_reply(request_id, outcome, ws_session_id = Thread.current[:websocket_session_id], handle: nil, rack: nil)
    return unless request_id

    first = REPLY_STATE_LOCK.synchronize do
      next false if REPLY_ENDED.key?(request_id)

      REPLY_ENDED[request_id] = true
      REPLY_ENDED.shift while REPLY_ENDED.size > REPLY_ENDED_LIMIT
      true
    end
    return handle&.end! unless first

    # Each step is tried even when one before it failed: what the request
    # holds is let go and the page is told in any case.
    ending_step("browser") do
      # The user may operate the chat's browser again once no other reply
      # of the chat runs.
      MonadicSharedTools::BrowserOperator.reply_ends(request_id) if defined?(MonadicSharedTools::BrowserOperator)
    end
    installed = false
    ending_step("terminal") do
      next unless defined?(Monadic::Workbench::Terminal)

      Monadic::Workbench::Terminal.close(request_id) do |chat, epoch|
        next unless outcome == "no_reply" && rack && handle && handle.chat_id == chat

        installed ||= mark_install_attempt(rack, handle, epoch)
      end
    end
    ending_step("prompt") do
      stopped = mark_stopped_turn(rack) if rack && handle&.cancelled?
      saved_as(rack, ws_session_id) { sync_session_state! } if installed || stopped
    end
    ending_step("shown") do
      # What it showed on the work screen and wrote there is not added to
      # later (a message that took it already has it).
      Monadic::Workbench::Shown.close(request_id) if defined?(Monadic::Workbench::Shown)
      Monadic::Workbench::Made.close(request_id) if defined?(Monadic::Workbench::Made)
      Monadic::Workbench::Draw.close(request_id) if defined?(Monadic::Workbench::Draw)
      # What it changed in its app's state and no message took is let go.
      Monadic::TurnState.close(request_id) if defined?(Monadic::TurnState)
      Monadic::CommonGround::Reply.close(request_id) if defined?(Monadic::CommonGround)
      Monadic::Workbench::Put.release(request_id) if defined?(Monadic::Workbench::Put)
      # A reply that did not finish told nothing of the work screen's changes.
      Monadic::Workbench::Observation.untold(request_id) if defined?(Monadic::Workbench::Observation)
    end
    ending_step("desk") do
      # Its turn ends on the work screen (after what it made and no message
      # took was taken off): what it placed moves down.
      if defined?(Monadic::Workbench::Board) && (chat_id = Monadic::Workbench::Board.end_reply(request_id))
        Monadic::Workbench::Channel.changed(chat_id)
      end
    end
    ending_step("capture") do
      # What it asked the work screen is not taken now.
      Monadic::Workbench::Capture.revoke_request(request_id) if defined?(Monadic::Workbench::Capture)
    end
    if outcome == "no_reply"
      # A reply that ends without its message offers nothing more: a
      # candidate it put on the workbench stops waiting (Workbench::Offer).
      ending_step("offer") { Monadic::Workbench::Offer.close(request_id) }
      # What it looked at in the work screen is said on the user's message.
      ending_step("looks") { workbench_looks_without_reply(request_id, ws_session_id) }
      # So are the images of the work screen its image edits sent.
      ending_step("edits") { workbench_edits_without_reply(request_id) }
      # And what it read from the Library.
      ending_step("readings") { library_readings_without_reply(request_id) }
      ending_step("past chats") { history_readings_without_reply(request_id) }
    end
    # A reply with its message took them already; none other takes them.
    ending_step("edits sealed") { Monadic::Workbench::EditInputs.seal(request_id) if defined?(Monadic::Workbench::EditInputs) }
    ending_step("readings sealed") { Monadic::Library::Readings.take(request_id) if defined?(Monadic::Library::Readings) }
    ending_step("past chats sealed") { Monadic::History::Readings.take(request_id) if defined?(Monadic::History::Readings) }
    # The application in the chat's browser is the version saved now, and
    # one the reply made is opened (not for a reply the user stopped). What
    # the user asks for once the page is told counts as later than this.
    ending_step("application") do
      next unless rack && handle && handle.chat_id == rack[Monadic::Workspace::Chats::SESSION_KEY]

      answer = if outcome == "done" && !handle.cancelled?
                 Array(rack[:messages]).reverse_each.find { |msg| msg.is_a?(Hash) && msg["reply_to"] == request_id }
               end
      Monadic::WorkScreen::AppVersions.follow(rack, tab: handle.tab, generation: handle.generation,
                                                    request_id: request_id, done: !answer.nil?,
                                                    made: answer&.dig("workbench_made"))
    end
    # A page may take back a failed prompt as soon as it sees this notice.
    handle&.end!
    ending_step("notice") do
      send_or_broadcast({ "type" => "reply_state", "state" => "finished", "outcome" => outcome,
                          "request_id" => request_id }.to_json, ws_session_id)
    end
  end

  private def ending_step(name)
    yield
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Reply] ending step #{name} failed: #{e.class}" }
  end

  # Stops the thread doing a piece of work and ends it, also when the thread
  # was stopped before it ran (its own ensure never runs then). An answer
  # (a thread with a ReplyHandle) is not ended here: it is cancelled and
  # waited for until its worker ended it (Replies.stop_and_settle).
  # keep: the user stopped it, and what was written stays (ReplyHandle#keep?).
  private def stop_reply_work(thread, ws_session_id = Thread.current[:websocket_session_id], keep: false)
    return unless thread

    if (handle = thread[:reply_handle])
      Replies.stop_and_settle(handle, keep: keep)
      return
    end

    thread.kill if thread.alive?
    finish_reply(thread[:reply_request_id], "no_reply", ws_session_id)
  end

  # Whether a new answer must wait (one answer at a time): an answer that
  # is being written or stopped; an answer made and not cancelled waits for
  # its HTML only.
  private def reply_busy?(thread)
    return false unless thread

    handle = thread[:reply_handle]
    handle ? handle.busy? : thread.alive?
  end

  # Refuses obj when it asks for the reply a chat begins with (it brings
  # nothing of the user's) while a reply of the chat runs already, for
  # another connection: the page was loaded again, or its tab was copied,
  # before that one ended. Only the connection that asked is told: the other
  # one, which can be of the same tab, goes on showing its reply.
  private def first_reply_refused?(connection, obj, session)
    return false unless %w[message attachments images].all? { |key| Array(obj[key]).all? { |given| given.to_s.empty? } }
    return false unless session[:chat_id] && Replies.pending_for?(session[:chat_id])

    send_to_client(connection, { "type" => "error", "content" => "answer_still_running", "not_accepted" => true })
    true
  end

  # Empties the queue of answers the page has not taken yet (Cancel, Reset,
  # another app, a closed connection): each of them ends without being
  # recorded (an answer's worker ends it once woken; it is waited for).
  private def drop_queued_replies(queue, ws_session_id = Thread.current[:websocket_session_id])
    return unless queue

    loop do
      item = queue.pop(true)
      next unless item.is_a?(Hash)

      if item["_answer"]
        handle = Replies.find(item["_request_id"])
        Replies.stop_and_settle(handle) if handle
      else
        finish_reply(item["_request_id"], "no_reply", ws_session_id)
      end
    rescue ThreadError
      break
    end
  end
end

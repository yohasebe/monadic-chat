# frozen_string_literal: true

require_relative '../live_bridge'

# The tools of a live conversation held by Monadic::LiveBridge. The session
# has no turns: each request its backend answers with tools (a delegation)
# is a work, kept under state[:works], and stands for the turn: what its
# tools made on the work screen is recorded under the work's request, and
# goes to the next card of the assistant's that comes with none of them
# running.
module WebSocketHelper
  STS_LIVE_TOOLS_OFF = "❌ The tool was not run: the user switched the tools of this conversation off."
  STS_LIVE_MOVED = "❌ The tool was not run: the conversation changed."

  # A call of the backend's is run as a live session's tool is, in a
  # thread of its own, and its result put where the bridge takes it.
  # Whether it may run is decided as it comes (not once the tools were
  # switched off), and what the user has in front on the work screen is
  # read then: the conversation has no turns that would keep it.
  def sts_live_run(sess, state, call, answer, ws_session_id)
    name = call[:name]
    return answer.call(STS_LIVE_TOOLS_OFF) unless WebSocketHelper.sts_tools_on?(sess[:parameters])

    work = sts_live_work(state, call[:delegation])
    job = { name: name, call_id: call[:call_id], parsed_arguments: call[:arguments],
            chat_id: sess[Monadic::Workspace::Chats::SESSION_KEY], generation: sess[:_ws_generation],
            attention: WebSocketHelper.sts_attention(sess, tab: ws_session_id),
            view: WebSocketHelper.sts_view(sess, tab: ws_session_id),
            images: state[:sees],
            refusal: sts_tool_refusal(work, call[:round].to_s, name, call[:arguments]) }
    records = Array(state[:offered_tool_names]).include?(name) && WebSocketHelper.sts_tools_for(sess).dig(name, :records)
    # The thread begins once the work's request knows it: what stops the
    # request stops the tool, not what took the call.
    begin_now = Thread::Queue.new
    worker = Thread.new { sts_live_tool(job, state, work, begin_now, answer, sess, ws_session_id, records) }
    over = state[:work_lock].synchronize { state[:works_over] || (work[:threads] << worker) && false }
    if over
      worker.kill
      return answer.call(STS_LIVE_MOVED)
    end
    return unless records && !job[:refusal]

    job[:request_id] = sts_live_request(sess, state, work, worker, job[:attention], ws_session_id)
    # The conversation may have ended while the request opened: nothing
    # else would end it then.
    WebSocketHelper.sts_live_stop_works(state) if state[:work_lock].synchronize { state[:works_over] }
  ensure
    begin_now&.push(true)
  end

  # The work of a delegation, kept to the end of the conversation.
  def sts_live_work(state, id)
    (state[:works] ||= {})[id] ||= { threads: [] }
  end

  # The request the work's tools record under, with the thread of the tool
  # that runs next; nil outside a chat.
  def sts_live_request(sess, state, work, worker, attention, ws_session_id)
    saved_as(sess, ws_session_id) do
      if work[:request_id]
        WebSocketHelper::Replies.find(work[:request_id])&.attach(worker)
        next work[:request_id]
      end

      last = sess[:messages].to_a.drop(state[:canon_start].to_i).last
      # What the user said is a card already, or becomes one later.
      last && last["role"] == "user" ? work[:user_msg_ref] ||= last : work[:item_id] = true
      sts_turn_request!(work, ws_session_id, attention, worker: worker)
    end
  end

  # The thread of one tool. One that works on the work screen runs only in
  # the conversation, chat and connection its call came in, and for that chat.
  def sts_live_tool(job, state, work, begin_now, answer, sess, ws_session_id, records)
    begin_now.pop
    # The chat is taken before it is checked: one that changes in between
    # is not worked in.
    Monadic::Workspace::ChatScope.for_chat(sess) if records
    if records && !sts_code_run_current?(job, state, sess, ws_session_id)
      done = STS_LIVE_MOVED
    else
      done = sts_execute_tool_safely(job, state, ws_session_id, sess)
    end
    done.is_a?(Hash) ? answer.call(done[:output], done[:image]) : answer.call(done)
  rescue StandardError
    answer.call(Monadic::LiveBridge::NOT_RUN)
  ensure
    state[:work_lock].synchronize { work[:threads].delete(Thread.current) }
  end

  # The works that recorded something no card has yet, with no tool running.
  def sts_live_works_done(state)
    state[:work_lock].synchronize do
      state[:works].to_h.values.select { |work| work[:request_id] && work[:threads].empty? }
    end
  end

  # What the works did goes to message, a card of the assistant's.
  # Returns whether there was any.
  def sts_live_give_works(state, message)
    works = sts_live_works_done(state)
    works.each { |work| sts_keep_turn_records(work, message) }
    works.any?
  end

  # A card of the user's is of the work that began before it came.
  def sts_live_note_said(state, message)
    work = state[:works].to_h.values.find { |one| one[:desk_request] && !one[:user_msg_ref] } or return
    work[:user_msg_ref] = message
    message["request_id"] = work[:desk_request]
  end

  # The conversation ends in its chat: what was done since the last card
  # goes to the last card of the assistant's in it.
  def sts_live_give_left(sess, state, ws_session_id)
    return if sts_left?(state)

    card = sess[:messages].to_a.drop(state[:canon_start].to_i).reverse.find { |m| m.is_a?(Hash) && m["role"] == "assistant" }
    return unless card && sts_live_give_works(state, card)

    sts_sync_session_state!(ws_session_id)
    sts_refresh_card(card, ws_session_id)
  end

  # The conversation is over: its tools that work on the work screen are
  # stopped, and what no card took goes to the trash of the chat it was
  # made in, once the tools of its work ended: what a tool writes after
  # the records closed would be in none.
  def self.sts_live_stop_works(state)
    works = state[:work_lock].synchronize do
      state[:works_over] = true
      state[:works].to_h.values.select { |work| work[:request_id] }.map { |work| [work, work[:threads].dup] }
    end
    works.each do |work, threads|
      next sts_drop_turn_records_for(work) if threads.empty?

      handle = Replies.find(work[:request_id])
      Replies.cancel(handle) if handle
      threads.each(&:kill)
      Thread.new do
        threads.each(&:join)
        sts_drop_turn_records_for(work)
      end
    end
  end
end

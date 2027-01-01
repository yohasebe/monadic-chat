# frozen_string_literal: true

# HTML response handler for WebSocket connections.
# Processes completed API responses: extracts thinking blocks, citations,
# ABC notation blocks, assembles final HTML message, and broadcasts to
# client.

require_relative '../tts_instruction_extractor'
require_relative '../../workspace'
require_relative '../../turn_state'
require_relative '../../turn_state/notes'
require_relative '../tts_marker_vocabulary'
require_relative '../../workbench/shown'
require_relative '../../workbench/edit_inputs'
require_relative '../../library/readings'
require_relative '../../workbench/made'
require_relative '../../workbench/draw'
require_relative '../../workbench/observation'
require_relative '../../second_opinion'
require_relative '../../browser_press'
require_relative '../../code_run_consent'
require_relative '../../history_consent'
require_relative '../../history/readings'

module WebSocketHelper
  # Maximum number of tool HTML fragments kept per response cycle.
  # Fragments beyond this limit are silently dropped (oldest first).
  MAX_TOOL_HTML_FRAGMENTS = 20

  # Regex for extracting /data/FILENAME.ext image references from HTML.
  TOOL_HTML_IMAGE_REGEX = %r{<img[^>]+src=["']/data/([\w\-. ]+\.(?:png|jpg|jpeg|gif|webp))["']}i

  # Drop gallery fragments whose images are already embedded in the LLM text.
  # Prevents duplicate chart display when a tool's enrich_with_images helper
  # appends a generated_image gallery AND the model also writes <img> tags
  # despite run_code's "Do NOT include <img> tags" instruction (app.rb L597).
  # A fragment is dropped only when ALL of its images are already in the text,
  # so fragments carrying any new image still render.
  private def dedupe_tool_html_fragments(text, fragments)
    llm_embedded = text.scan(TOOL_HTML_IMAGE_REGEX).flatten.map(&:downcase)
    return fragments if llm_embedded.empty?

    llm_embedded_set = llm_embedded.to_set
    fragments.reject do |fragment|
      next false unless fragment.include?('generated_image')
      fragment_files = fragment.scan(TOOL_HTML_IMAGE_REGEX).flatten.map(&:downcase)
      fragment_files.any? && fragment_files.all? { |f| llm_embedded_set.include?(f) }
    end
  end

  # The limits the history is counted with after a reply: those its
  # message was accepted with.
  private def past_limits(params, turn)
    return params unless turn

    params.merge("context_size" => turn.context_size, "max_input_tokens" => turn.max_input_tokens)
  end

  private def handle_ws_html(connection, obj, session, thread, queue)
    wait_for_answer(thread)
    # How each answer taken here ended, sent once after all of it is handled.
    outcomes = {}
    # The answers taken here to be recorded: their end is given here.
    taken = {}
    until queue.empty?
      answers_to_record(queue.shift, taken).each do |last_one|
        # A response made for a chat that has since been reset or left is
        # dropped, not shown in or saved to the chat the page is in now.
        owner = last_one.delete("_chat_id") if last_one.is_a?(Hash)
        request_id = last_one.delete("_request_id") if last_one.is_a?(Hash)
        turn = last_one.delete("_settings") if last_one.is_a?(Hash)
        outcomes[request_id] ||= "no_reply" if request_id
        next if owner && owner != session[Monadic::Workspace::Chats::SESSION_KEY]

        begin
          record_answer(connection, obj, session, last_one, request_id: request_id, turn: turn) do
            outcomes[request_id] = "done" if request_id
          end
        rescue StandardError => e
          STDERR.puts "Error processing request: #{e.message}"
          ws_session_id = Thread.current[:websocket_session_id]
          prompt = outcomes[request_id] == "no_reply" && reply_prompt(session, request_id)
          extra = prompt ? { "reply_request_id" => request_id, "failed_mid" => prompt["mid"] } : {}
          send_error("something_went_wrong", ws_session_id, extra)
        end
      end
    end
  ensure
    outcomes&.each { |id, outcome| finish_reply(id, outcome, handle: taken.delete(id), rack: session) }
    taken&.each_value(&:end!)
  end

  # Keeps one answer (as a provider's helper returns it) as a message of the
  # chat, with what it made, and sends the page its card; yields once it is
  # in the chat. stopped: the user stopped it, and it holds what was written
  # by then: it is marked, and offers and starts nothing more.
  private def record_answer(connection, obj, session, last_one, request_id:, turn:, stopped: false)
    content = last_one["choices"][0]

    text = content["text"] || content["message"]["content"]
    # The reply as the model wrote it, before anything is added for the
    # page (what the notes kept after the reply are made from).
    model_text = text.to_s.dup

    # Append tool HTML fragments (e.g., ABC notation from Music Tutor).
    # Tools store HTML in session[:tool_html_fragments]; the ABC block
    # extraction below will handle them through the normal pipeline.
    if session[:tool_html_fragments]
      stored_fragments = session.delete(:tool_html_fragments)
      if stored_fragments.size > MAX_TOOL_HTML_FRAGMENTS
        Monadic::Utils::ExtraLogger.log { "[WebSocket] Truncating tool_html_fragments from #{stored_fragments.size} to #{MAX_TOOL_HTML_FRAGMENTS}" }
        stored_fragments = stored_fragments.last(MAX_TOOL_HTML_FRAGMENTS)
      end

      stored_fragments = dedupe_tool_html_fragments(text.to_s, stored_fragments)
      text = text.to_s + "\n\n" + stored_fragments.join("\n\n")
    end
    # Extract thinking content uniformly from message
    thinking = content["message"]["thinking"] || content["message"]["reasoning_content"] || content["thinking"]

    # Check if text contains citation HTML that needs to be extracted
    citation_html = nil
    if text && text.include?("<div data-title='Citations'")
      # Extract citation HTML from the text
      if match = text.match(/(\n\n<div data-title='Citations'[^>]*>.*?<\/div>)/m)
        citation_html = match[1]
        # Remove citation HTML from text so it doesn't get processed by markdown
        text = text.sub(match[1], '')

        if CONFIG["EXTRA_LOGGING"]
          DebugHelper.debug("WebSocket: Extracted citation HTML from text", category: :api, level: :info)
        end
      end
    elsif CONFIG["EXTRA_LOGGING"]
      if text && text.match(/\[\d+\]/)
        DebugHelper.debug("WebSocket: Found citation references but no HTML: #{text.scan(/\[\d+\]/).join(', ')}", category: :api, level: :info)
      end
    end

    type_continue = "Press <button class='btn btn-secondary btn-sm contBtn'>continue</button> to get more results\n"
    code_truncated = "[CODE BLOCK TRUNCATED]"

    if content["finish_reason"] && content["finish_reason"] == "length"
      if text.scan(/(?:\A|\n)```/m).size.odd?
        text += "\n```\n\n> #{type_continue}\n#{code_truncated}"
      else
        text += "\n\n> #{type_continue}"
      end
    end

    if content["finish_reason"] && content["finish_reason"] == "safety"
      ws_session_id = Thread.current[:websocket_session_id]
      send_error("api_stopped_safety", ws_session_id)
    end

    # Extract ABC blocks before markdown processing (they're already HTML)
    abc_blocks = []
    text_for_markdown = text.gsub(/<div class="abc-code">.*?<\/div>/m) do |match|
      abc_blocks << match
      "\n\nABC_PLACEHOLDER_#{abc_blocks.size - 1}\n\n"
    end

    params = get_session_params

    # Server-side HTML generation is disabled — the client's
    # MarkdownRenderer handles all rendering. Keep the text in its
    # original form so ABC blocks and citations stay intact.

    # For ABC notation, keep the HTML blocks in the text
    # MarkdownRenderer will handle them properly
    final_text = text_for_markdown
    abc_blocks.each_with_index do |block, index|
      final_text = final_text.gsub("ABC_PLACEHOLDER_#{index}", block)
    end

    # Add response suffix if present
    if params["response_suffix"] && !stopped
      final_text += "\n\n" + params["response_suffix"]
    end

    # Add citation HTML back to text
    if citation_html
      final_text += citation_html
      if CONFIG["EXTRA_LOGGING"]
        DebugHelper.debug("WebSocket: Added citation HTML to final text", category: :api, level: :info)
      end
    end

    # Expressive Speech instruction-mode: strip ephemeral TTS metadata
    # from the stored message so next-turn LLM context does not carry
    # per-turn directives: the leading `<<TTS:...>>` block is removed.
    # No-op for providers without instruction-mode.
    tts_provider_for_history = params["tts_provider"] || session[:parameters]&.dig("tts_provider")
    if tts_provider_for_history &&
       Monadic::Utils::TtsMarkerVocabulary.instruction_capable?(tts_provider_for_history)
      final_text = Monadic::Utils::TtsInstructionExtractor.strip_from_history(final_text)
    end

   new_data = { "mid" => SecureRandom.hex(4),
                "role" => "assistant",
                "text" => final_text,
                "lang" => detect_language(final_text),
                "app_name" => params["app_name"],
                "active" => true } # detect_language is called only once here

    new_data["interrupted"] = true if stopped

    # What the reply made (an image placed in the chat's folder), as the
    # message keeps it (Monadic::Workbench::Record).
    made = content["message"] && Monadic::Workbench::Record.clean(content["message"][Monadic::Workbench::Offer::ARTIFACTS_KEY])
    new_data["artifacts"] = made if made
    # The message it answers (its turn's record of the work screen).
    new_data["reply_to"] = request_id if request_id

    # What the reply looked at in the work screen (Workbench::Look), as
    # the message keeps it: no bytes, no text.
    looked = workbench_looks_of_reply(session, request_id)
    new_data["workbench_looks"] = looked if looked

    # The files the reply showed on the work screen (Workbench::Shown),
    # given to this message before it is sent and kept.
    shown = request_id && Monadic::Workbench::Shown.clean(Monadic::Workbench::Shown.seal(request_id))
    new_data["workbench_shown"] = shown if shown

    # The images of the work screen its image edits sent
    # (Workbench::EditInputs), kept as sent.
    edits = request_id && Monadic::Workbench::EditInputs.clean(Monadic::Workbench::EditInputs.seal(request_id))
    new_data[Monadic::Workbench::EditInputs::KEY] = edits if edits

    # What it read from the Library (Library::Readings), with the
    # excerpts its text cites.
    readings = request_id && Monadic::Library::Readings.clean(Monadic::Library::Readings.seal(request_id, text: final_text))
    new_data[Monadic::Library::Readings::KEY] = readings if readings
    # The past chats it read (History::Readings).
    past = request_id && Monadic::History::Readings.take(request_id)&.fetch(:records)
    new_data[Monadic::History::Readings::KEY] = past if past

    # The reply finished: what happened on the work screen that its
    # request told the model of is not told again (Observation).
    Monadic::Workbench::Observation.told(request_id) if request_id

    # What the reply made in the chat's folder (Workbench::Made, the
    # image it placed among it): deleting this message moves it to the
    # chat's trash.
    made_paths = request_id && Monadic::Workbench::Made.clean(Monadic::Workbench::Made.seal(request_id))
    new_data["workbench_made"] = made_paths if made_paths
    # What it changed in place, as it was before (Workbench::Revision):
    # deleting this message puts it back.
    revisions = request_id && Monadic::Workbench::Made.clean_revisions(Monadic::Workbench::Made.seal_revisions(request_id))
    new_data[Monadic::Workbench::Made::REVISIONS_KEY] = revisions if revisions
    # What it drew on whiteboards (Workbench::Draw): deleting this
    # message takes those shapes off.
    drawn = request_id && Monadic::Workbench::Draw.clean(Monadic::Workbench::Draw.seal(request_id))
    new_data[Monadic::Workbench::Draw::KEY] = drawn if drawn
    # What it asks to change of what the chat agreed on, settled here
    # (Monadic::CommonGround::Reply). A reply the user stopped changes nothing.
    ground_changes = request_id && !stopped && Monadic::CommonGround::Reply.seal(request_id, session[:messages])
    new_data[Monadic::CommonGround::KEY] = ground_changes if ground_changes
    # What it changed in its app's state (Monadic::TurnState): deleting
    # this message takes the changes back.
    state_changes = request_id && Monadic::TurnState.seal(request_id, session)
    new_data[Monadic::TurnState::Form::STATE_CHANGES_KEY] = state_changes if state_changes

    # Forward the vocabulary token -> resolved-path map for the frontend's
    # decoration / hover / reveal-in-explorer layer.
    vocabulary_map = content["message"] && content["message"]["vocabulary_map"]
    if vocabulary_map && !vocabulary_map.empty?
      new_data["vocabulary_map"] = vocabulary_map
    end

    # Respect the user's "Show Thinking" toggle: when disabled, skip
    # attaching thinking to the final assistant card so the collapsed
    # "Thinking Process" panel doesn't render. Some providers (e.g. most
    # Ollama thinking models) generate reasoning regardless of API flags,
    # so filtering here guarantees the UI preference is honored for all
    # providers in one place.
    show_thinking_param = turn ? turn.show_thinking : params["show_thinking"]
    show_thinking_enabled = ![false, "false"].include?(show_thinking_param)
    if thinking && !thinking.to_s.strip.empty? && show_thinking_enabled
      new_data["thinking"] = thinking
      Monadic::Utils::ExtraLogger.log { "[Thinking] attached to final card (len=#{thinking.to_s.length})" }
    elsif thinking && !thinking.to_s.strip.empty?
      Monadic::Utils::ExtraLogger.log { "[Thinking] present but SKIPPED (show_thinking=#{show_thinking_param.inspect})" }
    end

    # Optional: Use provider-reported usage to set assistant tokens
    # This is disabled by default to avoid confusion and keep a
    # single source of truth (tiktoken_ruby) for token counting.
    # Enable via CONFIG["TOKEN_COUNT_SOURCE"] = "provider_only" or "hybrid".
    begin
      source = (defined?(CONFIG) && CONFIG && CONFIG["TOKEN_COUNT_SOURCE"]) ? CONFIG["TOKEN_COUNT_SOURCE"].to_s.downcase : ""
      provider_usage_enabled = %w[provider_only hybrid].include?(source)
    rescue StandardError
      provider_usage_enabled = false
    end

    if provider_usage_enabled
      usage = last_one["usage"] || last_one.dig("choices", 0, "usage")
      if usage && usage.is_a?(Hash)
        tokens = usage["output_tokens"] || usage["completion_tokens"]
        new_data["tokens"] = tokens.to_i if tokens
      end
    end

    # The second opinion of its turn (the evaluator's answer), and an
    # offer made while it was written, tied to it: the page gets the
    # Ask chip once the reply is kept.
    second_opinion_offer = second_opinion_of_reply(session, request_id, new_data) unless stopped
    # A button of the browser the AI offered to press while it was
    # written: the page gets the chip once the reply is kept.
    browser_press_offer = browser_press_of_reply(session, request_id, new_data) unless stopped
    # Running code the AI asked to be allowed while it was written.
    code_run_offer = code_run_of_reply(session, request_id, new_data) unless stopped
    history_offer = history_offer_of_reply(session, request_id, new_data) unless stopped

    # Get session ID for targeted broadcasting
    ws_session_id = Thread.current[:websocket_session_id]

    # Send HTML message (conversation content)
    html_message = Monadic::Workspace::TurnRange.html(session, new_data, pending: true)
    html_message["stopped"] = true if stopped
    html_message = html_message.to_json
    send_or_broadcast(html_message, ws_session_id)

    session[:messages] << new_data
    Monadic::Workbench::Terminal.seal(session, request_id, new_data)
    yield if block_given?
    sync_session_state!
    # An offer's id goes to the connection it was made on only; an
    # offer that could not be written there is taken away.
    { Monadic::SecondOpinion => second_opinion_offer, Monadic::BrowserPress => browser_press_offer,
      Monadic::CodeRunConsent => code_run_offer, Monadic::HistoryConsent => history_offer }.each do |offers, sent|
      next unless sent

      chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
      written = offers.deliver(chat_id, sent, session[:messages]) do |tab, generation|
        WebSocketHelper.send_to_connection(tab, generation, sent.to_json, chat_id: chat_id)
      end
      # The reply's "declined" is kept at once, as "offered" was.
      sync_session_state! unless written
    end
    # The images this chat sent passed the mark where its export nears
    # what a file may hold: the user is told, once.
    crossing = Monadic::Workbench::Sent.take_crossing(session[Monadic::Workspace::Chats::SESSION_KEY])
    send_or_broadcast({ "type" => "sent_images_near_limit", "bytes" => crossing }.to_json, ws_session_id) if crossing
    # The notes added after the reply, for an app that keeps them
    # itself (Monadic::TurnState::Keeper): the user message this reply
    # answers (its request), and the model the request was sent with.
    # A reply that removed notes adds none (Keeper.removing!).
    if request_id && !stopped && !model_text.strip.empty? && Monadic::TurnState::Keeper.keeping?(session) &&
       !Monadic::TurnState::Keeper.removed_in?(request_id)
      answered = session[:messages].reverse.find { |m| m.is_a?(Hash) && m["role"] == "user" && m["request_id"] == request_id }
      keep_notes(session, answered, new_data, Monadic::TurnState::Keeper.sent(request_id), model_text)
    end
    # The app's state, as its notes page keeps it; the page also
    # lists the files the chat's replies made.
    Monadic::TurnState::Notes.refresh(session, show: true, tab: ws_session_id) if state_changes || new_data["workbench_made"]
    workbench_reply_recorded(connection, session, new_data["mid"], request_id,
                             content["message"][Monadic::Workbench::Offer::ITEMS_KEY])
    # Filter messages by current app_name to prevent cross-app conversation leakage
    params = get_session_params
    current_app_name = obj["app_name"] || params["app_name"]
    messages = session[:messages].filter { |m| m["type"] != "search" && Monadic::Workspace::TurnRange.of_app?(m, current_app_name) }
    past_messages_data = check_past_messages(past_limits(params, turn))

    # Send status updates
    if past_messages_data[:changed]
      status_message = { "type" => "change_status", "content" => Monadic::Workspace::TurnRange.page(messages) }.to_json
      send_or_broadcast(status_message, ws_session_id)
    end

    info_message = { "type" => "info", "content" => past_messages_data }.to_json
    send_or_broadcast(info_message, ws_session_id)
    send_common_ground(session, ws_session_id)
  end

  # SecondOpinion.reply_kept for the reply new_data of request_id; a failure
  # here never keeps the reply from being shown.
  private def second_opinion_of_reply(session, request_id, new_data)
    Monadic::SecondOpinion.reply_kept(session, chat_id: session[Monadic::Workspace::Chats::SESSION_KEY],
                                               request_id: request_id, reply: new_data, messages: session[:messages])
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[SecondOpinion] The reply's offer was not kept: #{e.class}" }
    nil
  end

  # BrowserPress.reply_kept for the reply new_data of request_id; a failure
  # here never keeps the reply from being shown.
  private def browser_press_of_reply(session, request_id, new_data)
    Monadic::BrowserPress.reply_kept(chat_id: session[Monadic::Workspace::Chats::SESSION_KEY],
                                     request_id: request_id, reply: new_data)
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[BrowserPress] The reply's offer was not kept: #{e.class}" }
    nil
  end


  # CodeRunConsent.reply_kept for the reply new_data of request_id; a
  # failure here never keeps the reply from being shown.
  private def code_run_of_reply(session, request_id, new_data)
    Monadic::CodeRunConsent.reply_kept(chat_id: session[Monadic::Workspace::Chats::SESSION_KEY],
                                       request_id: request_id, reply: new_data)
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[CodeRunConsent] The reply's offer was not kept: #{e.class}" }
    nil
  end

  # HistoryConsent.reply_kept, the same.
  private def history_offer_of_reply(session, request_id, new_data)
    Monadic::HistoryConsent.reply_kept(chat_id: session[Monadic::Workspace::Chats::SESSION_KEY],
                                       request_id: request_id, reply: new_data)
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[HistoryConsent] The reply's offer was not kept: #{e.class}" }
    nil
  end

  # Waits for the answer being written (thread) to be made, as the HTML
  # handler and Play do: an answer that was cancelled is waited for until
  # it ended (what it still writes does not overlap with what comes next).
  private def wait_for_answer(thread)
    handle = thread && thread[:reply_handle]
    return thread&.join unless handle

    handle.wait_ended if handle.wait_answer == :cancelled
  end

  # The responses of a queued item to record: all that an answer made, when
  # it can still be taken to be recorded (taken, its end is then given
  # here); none when it was cancelled first (its worker ends it, and is
  # waited for).
  private def answers_to_record(item, taken)
    return [item] unless item.is_a?(Hash) && item["_answer"]

    handle = Replies.find(item["_request_id"])
    if handle&.take_for_saving
      taken[handle.request_id] = handle
      item["responses"]
    else
      handle&.wait_ended
      []
    end
  end
end

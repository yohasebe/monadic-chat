# frozen_string_literal: true

require_relative '../live_bridge'
require_relative '../meta_live_bridge'
require_relative '../live_responses'
require_relative 'sts_live_work'
require_relative '../../adapters/base_vendor_helper'

# Live conversations with a provider whose session has no turns
# (Monadic::LiveBridge), or whose work is done behind it by this side
# (Monadic::MetaLiveBridge): where a Start opens one, where the microphone's
# audio goes, how what was said becomes cards, and how one ends.
#
# The session keeps the conversation under :_sts as the other providers'
# do, with the bridge at :live. Only a Start the server took opens a
# connection; audio opens none, and one that ended is not made again.
module WebSocketHelper
  STS_LIVE = "openai_live"
  STS_META_LIVE = "meta_live"
  # The bridge of each provider held by one, and the provider whose chat
  # model does the work of its conversations.
  STS_LIVE_BRIDGES = { STS_LIVE => Monadic::LiveBridge, STS_META_LIVE => Monadic::MetaLiveBridge }.freeze
  STS_LIVE_VENDORS = { STS_LIVE => "openai", STS_META_LIVE => "meta" }.freeze

  # Why a conversation ended by itself, as the page is told. One that the
  # user stopped or that ran its time is no error.
  # What the model is asked to open the conversation with: the provider's
  # guide has it say to begin at once, and to listen after.
  STS_LIVE_GREETING =
    "Greet the user now, briefly, following your system instructions. Then pause and listen."

  STS_LIVE_ENDINGS = {
    start_timeout: "Live conversation: the provider did not answer.",
    refused: "Live conversation: the provider did not start the session",
    store: "Live conversation: the provider would keep the session, so it was closed.",
    model: "Live conversation: the provider answered with another model, so the session was closed.",
    delegation: "Live conversation: the provider would answer requests for tools in another way than asked, so the session was closed.",
    backend: "Live conversation: the provider did not take the tools, so the session was closed.",
    no_connection: "Live conversation: the provider could not be reached.",
    connection_lost: "Live conversation: the connection was lost.",
    provider: "Live conversation: the provider closed the session",
    errors: "Live conversation: the provider reported errors, so the session was closed.",
    failed: "Live conversation: the session could not be held."
  }.freeze
  STS_LIVE_TOO_LONG = "The instructions are too long for a live conversation with this model."

  # The tools a live conversation of this provider offers, of the ones a
  # live conversation has: none that asks the user or goes on behind.
  STS_LIVE_TOOLS = (%w[get_current_time search_web library_list look_at_workbench write_section put_on_workbench
                       point_at_workbench] + [Monadic::Workbench::DrawTool::NAME] +
                    %w[open_in_browser scroll_browser browser_history]).freeze
  # What the backend is told besides the conversation's instructions.
  STS_LIVE_BACKEND =
    "You are the backend of a voice conversation: a voice model speaks with the user and asks you for " \
    "what needs a tool. Call the tools the request needs, then return the facts the voice model needs, " \
    "briefly and as plain text; it decides how to say them. Say that something was done only after its " \
    "tool confirmed it, and say so plainly when a tool failed."

  def sts_live?(model)
    STS_LIVE_BRIDGES.key?(sts_provider_for(model))
  end

  # value as a log may show it: field names and lengths.
  def self.sts_live_outline(value)
    (@sts_live_outliner ||= Object.new.extend(BaseVendorHelper)).request_outline(value)
  end

  # The bridge of the session's conversation, or nil.
  def self.sts_live_of(sess)
    state = sess[:_sts]
    state.is_a?(Hash) ? state[:live] : nil
  end

  # The instructions a live conversation begins with: the conversation's
  # own, the language of the chat, and what its requests for tools are
  # answered with (names: the tools of its backend).
  def sts_live_instructions(params, span, names = [])
    policy = names.empty? ? Monadic::LiveBridge::WITHOUT_TOOLS : format(Monadic::LiveBridge::WITH_TOOLS, names.join(", "))
    [*sts_live_said(params, span), policy].map(&:strip).reject(&:empty?).join("\n\n")
  end

  # The conversation's own instructions and the language of the chat.
  def sts_live_said(params, span)
    language = (params["conversation_language"] || params[:conversation_language]).to_s
    language = "auto" if language.strip.empty?
    said_in = Monadic::Utils::LanguageConfig
              .system_prompt_for_language(language, interface: params["ui_language"] || params[:ui_language],
                                                    practice: sts_practice?)
    [sts_instructions_of(params, span).to_s, said_in.to_s]
  end

  # The tools the conversation (state) offers while its tools are on, as
  # the session's tools are offered (sts_offer_tools): name and entry.
  def sts_live_tools(state)
    tools = state[:tools_enabled] ? sts_offer_tools(state) : []
    tools = tools.select { |name, entry| STS_LIVE_TOOLS.include?(name) && !entry[:background] }
    state[:offered_tool_names] = tools.map(&:first)
    tools
  end

  # The backend of a conversation with tools, or nil: the provider's
  # default model for a chat, what the conversation is told, and the tools.
  # A tool's parameters are as a live session's are: those not required
  # may be left out (strict: false; the backend would fill every one).
  def sts_live_backend(params, span, tools, provider = STS_LIVE)
    model = SystemDefaults.get_default_model(STS_LIVE_VENDORS.fetch(provider)).to_s
    return nil if tools.empty? || model.empty?

    said = [*sts_live_said(params, span), STS_LIVE_BACKEND, STS_TOOLS_GUIDANCE, sts_workbench_guidance(tools.map(&:first))]
    { model: model, instructions: said.map(&:strip).reject(&:empty?).join("\n\n"),
      tools: tools.map do |name, entry|
        { type: "function", name: name, description: entry[:description], parameters: entry[:parameters], strict: false }
      end }
  end

  # What was said before in the chat, as the conversation is given it at
  # its start: the texts of the user's and the assistant's cards in the
  # window a live session is given (sts_history_window), the oldest first.
  def sts_live_history(sess, params)
    window = sts_history_window(sess[:messages].to_a, (params["context_size"] || params[:context_size]).to_i)
    window.filter_map do |m|
      next unless m.is_a?(Hash) && m["type"] != "search" && %w[user assistant].include?(m["role"])

      text = m["text"].to_s
      text.strip.empty? ? nil : [m["role"], text]
    end
  end

  # Opens the conversation of a Start the server took (its span is set).
  # What keeps it from beginning is told to the page, and the span ends.
  def sts_live_open(obj, params)
    sess = session
    ws_session_id = Thread.current[:websocket_session_id]
    span = sess[STS_SPAN]
    model = sts_model_of(obj, params)
    provider = sts_provider_for(model)
    kind = STS_LIVE_BRIDGES.fetch(provider)
    state = {
      provider: provider,
      model: model,
      own_instructions: span[:own],
      span: span[:name],
      canon_start: span[:canon_start],
      chat_id: sess[Monadic::Workspace::Chats::SESSION_KEY],
      tools_enabled: WebSocketHelper.sts_tools_on?(params),
      work_lock: Mutex.new
    }
    backend = sts_live_backend(params, span, sts_live_tools(state), provider)
    state[:offered_tool_names] = [] unless backend
    # An image of the work screen goes to a backend whose model takes one.
    state[:sees] = !backend.nil? && Monadic::Utils::ModelSpec.get_model_property(backend[:model], "vision_capability") == true
    searching = provider == STS_META_LIVE && !backend.nil? && Monadic::WebSearchSetting.on? &&
                Monadic::OnlyTools.for_session(sess).nil? && Monadic::Utils::ModelSpec.supports_web_search?(backend[:model])
    names = state[:offered_tool_names] + (searching ? ["web_search"] : [])
    instructions = sts_live_instructions(params, span, names)
    # A conversation gone on with is not greeted again.
    greeting = [true, "true"].include?(obj["greet"]) && sts_fresh? ? STS_LIVE_GREETING : nil
    said = sts_live_history(sess, params)
    history = kind.input_of(said, greeting: greeting)
    Monadic::Utils::ExtraLogger.log do
      "[Live session=#{ws_session_id}] history given=#{history.size} left out=#{said.size - history.size}"
    end
    if kind.too_long?(instructions)
      sess.delete(STS_SPAN)
      send_error(STS_LIVE_TOO_LONG, ws_session_id)
      send_or_broadcast(sts_session_notice("stopped", span[:name]).to_json, ws_session_id)
      return nil
    end

    state[:tell] = ->(message) { send_or_broadcast(message.to_json, ws_session_id) }
    api_key = CONFIG[STS_PROVIDER_PROFILES[provider][:api_key_env]]
    more = if provider == STS_META_LIVE
             backend&.store(:policy, format(kind::WITH_TOOLS, names.join(", ")))
             sts_live_meta(params, state[:model], backend, api_key, searching, said)
               .merge(tools_on: -> { WebSocketHelper.sts_tools_on?(sess[:parameters]) })
           else
             { forget: ->(made) { Monadic::LiveResponses.forget(made, api_key: api_key, tag: ws_session_id) } }
           end
    state[:live] = kind.new(
      model: state[:model], instructions: instructions, api_key: api_key, **more,
      greeting: greeting, history: history,
      backend: backend, run: ->(call, answer) { sts_live_run(sess, state, call, answer, ws_session_id) },
      slot: WebSocketHelper.sts_semaphore, tag: ws_session_id, outline: ->(value) { WebSocketHelper.sts_live_outline(value) },
      page: ->(message) { state[:tell].call(message["type"] == "sts_session" ? message.merge("span" => state[:span]) : message) },
      said: ->(said) { saved_as(sess, ws_session_id) { sts_live_card(state, said, ws_session_id) } },
      ended: ->(_bridge, **how) { saved_as(sess, ws_session_id) { sts_live_ended(sess, state, how, ws_session_id) } }
    )
    sess[:_sts] = state
    state[:live].start
    nil
  end

  # What the bridge to Meta is given besides: the voice, the silence that
  # ends a turn, and what does the work of the conversation.
  def sts_live_meta(params, model, backend, api_key, searching, said)
    settings = sts_app_settings.to_h
    worker = backend && Monadic::MetaLiveBackend.new(model: backend[:model], instructions: backend[:instructions],
                                                     tools: backend[:tools], api_key: api_key, web_search: searching)
    { voice: sts_voice_of(params, model, STS_META_LIVE), worker: worker, said_before: said,
      delay: settings[:sts_vad_silence_ms] || settings["sts_vad_silence_ms"] }
  end

  # A conversation left without a bridge (its model was changed to one of
  # a live bridge) ends, and the page is told. Returns nil.
  def sts_live_end_span
    span = session.delete(STS_SPAN)
    send_or_broadcast(sts_session_notice("stopped", span[:name]).to_json, Thread.current[:websocket_session_id]) if span
    nil
  end

  # What one of the two said becomes a card of the chat the conversation
  # is in, while the conversation is the session's.
  def sts_live_card(state, said, ws_session_id)
    return unless session[:_sts].equal?(state) && !sts_left?(state)

    user = said.speaker == :user
    text = said.text
    if user
      send_or_broadcast({ "type" => "sts_vad", "event" => "speech_stopped" }.to_json, ws_session_id)
      send_or_broadcast({ "type" => "stt", "content" => text, "logprob" => nil }.to_json, ws_session_id)
    end
    return if text.gsub(/[[:punct:][:space:]]/, "").empty?

    Monadic::Utils::ExtraLogger.log do
      "[Live session=#{ws_session_id}] #{said.speaker} said: #{Monadic::Utils::ExtraLogger.head(text)}"
    end
    message = { "mid" => SecureRandom.hex(4), "role" => said.speaker.to_s, "text" => text,
                "app_name" => get_session_params["app_name"], "active" => true }
    if user
      own = Monadic::OwnInstructions.clean(state[:own_instructions])
      message[Monadic::OwnInstructions::KEY] = own if own
      sts_keep_spoken(state, message)
      sts_live_note_said(state, message)
    else
      message["lang"] = detect_language(text)
      sts_live_give_works(state, message)
    end
    session[:messages] ||= []
    session[:messages] << message
    send_or_broadcast(Monadic::Workspace::TurnRange.html(session, message).to_json, ws_session_id)
    sts_sync_session_state!(ws_session_id)
  end

  # The bridge is over. One that ended by itself ends the conversation and
  # tells the page; one that was taken down left that to what took it down.
  def sts_live_ended(sess, state, how, ws_session_id)
    return unless sess[:_sts].equal?(state)

    sts_live_give_left(sess, state, ws_session_id)
    WebSocketHelper.sts_live_stop_works(state)
    sess[:_sts] = nil
    sess.delete(STS_SPAN)
    merged = sts_merge_conversation_fragments!(sess, state)
    sts_sync_session_state!(ws_session_id) if merged
    text = STS_LIVE_ENDINGS[how[:reason]]
    send_error(how[:code] ? "#{text.delete_suffix('.')} (#{how[:code]})." : "#{text.delete_suffix('.')}.", ws_session_id) if text
    WebSocketHelper.sts_live_tell_stopped(state, "merged" => merged, "reason" => how[:reason].to_s, "seconds" => how[:seconds])
  end

  # The page is told once that the conversation stopped.
  def self.sts_live_tell_stopped(state, more = {})
    return if state[:told]

    state[:told] = true
    state[:tell].call(sts_session_notice("stopped", state[:span], more.compact))
  end

  # Takes the session's live conversation down: the bridge is asked to
  # close and goes on to its end by itself, the conversation ends here,
  # and the page is told. Nothing is made again from the audio that follows.
  def self.sts_live_take_down(sess, state)
    sess[:_sts] = nil
    sess.delete(STS_SPAN)
    sts_live_stop_works(state)
    state[:live].close(:left)
    sts_live_tell_stopped(state, "merged" => false)
  end
end

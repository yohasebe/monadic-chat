# frozen_string_literal: true

require "json"

require_relative "../../utils/request_retry"
require_relative "../../utils/interaction_utils"
require_relative "../../utils/usage_normalizer"
require_relative "../../utils/error_formatter"
require_relative "../../utils/system_defaults"
require_relative "../../utils/model_spec"
require_relative "../../utils/system_prompt_injector"
require_relative "../../utils/function_call_error_handler"
require_relative "../../utils/extra_logger"
require_relative "../../workbench/offer"
require_relative "../base_vendor_helper"

# Meta Model API, over its Responses endpoint. The conversation goes whole
# with each request (store: false); the reasoning a tool call came from goes
# back encrypted with the call.
module MetaHelper
  include BaseVendorHelper
  prepend Monadic::Utils::Privacy::Words::Requests
  include InteractionUtils
  include FunctionCallErrorHandler

  # Maximum tool-call round-trips per user turn.
  MAX_FUNC_CALLS = 20
  API_ENDPOINT = "https://api.meta.ai/v1"
  WEB_SEARCH_TOOL = { "type" => "web_search" }.freeze
  ENCRYPTED_REASONING = "reasoning.encrypted_content"
  MIN_OUTPUT_TOKENS = 16

  define_timeouts "META", open: 20, read: 600, write: 120

  MAX_RETRIES = 5
  RETRY_DELAY = 1

  class << self
    attr_reader :cached_models

    def vendor_name
      "Meta"
    end

    def get_default_model
      SystemDefaults.get_default_model("meta")
    end
  end

  # Meta trains on what is sent to its contributor models. Only the models of
  # the catalog are listed or sent to, and never one of those, nor one that
  # only transcribes speech or holds a voice conversation.
  def self.offered_model?(model)
    spec = Monadic::Utils::ModelSpec
    spec.registered?(model) && model.start_with?("muse-") && !model.match?(/contributor/i) &&
      spec.get_model_property(model, "stt_capability") != true && spec.get_model_property(model, "sts_provider").nil?
  end

  define_model_lister :meta, api_key_config: "META_API_KEY", endpoint_path: "/models" do |json|
    (json["data"] || []).filter_map { |entry| entry["id"] if MetaHelper.offered_model?(entry["id"]) }
  end

  # What a stream or a whole response gave: its text, output items in order, how it ended, usage, and the error it reported.
  Answer = Struct.new(:text, :items, :finish_reason, :usage, :error, keyword_init: true) do
    def calls
      items.select { |item| item["type"] == "function_call" && item["name"] }
    end
  end

  # A single request outside a chat's turn, not streamed.
  def send_query(options, model: nil)
    options = options.transform_keys(&:to_s)
    model ||= SystemDefaults.get_default_model("meta")
    api_key = CONFIG["META_API_KEY"]
    if api_key.to_s.strip.empty?
      return Monadic::Utils::ErrorFormatter.api_key_error(provider: "Meta", env_var: "META_API_KEY")
    end

    return meta_model_error(model) unless MetaHelper.offered_model?(model)

    body = { "model" => model, "input" => meta_query_input(options), "stream" => false, "store" => false }
    body["temperature"] = options["temperature"] if options["temperature"]
    body["max_output_tokens"] = [options["max_tokens"].to_i, MIN_OUTPUT_TOKENS].max if options["max_tokens"]
    effort = meta_query_effort(model, options["reasoning_effort"])
    body["reasoning"] = { "effort" => effort } if effort

    tools = Array(options["tools"]).map { |tool| meta_function_tool(tool) }
    searching = [true, "true"].include?(options["websearch"]) && Monadic::WebSearchSetting.on? &&
                Monadic::Utils::ModelSpec.supports_web_search?(model)
    tools << WEB_SEARCH_TOOL.dup if searching
    body["tools"] = tools if tools.any?

    http = HTTP.headers(meta_headers(api_key))
    res = post_json_with_retries(http, "#{API_ENDPOINT}/responses", body,
                                 max_retries: MAX_RETRIES, retry_delay: RETRY_DELAY)
    return meta_error_text(res) unless res&.status&.success?

    parsed = JSON.parse(res.body.to_s)
    Monadic::Utils::UsageNormalizer.capture("meta", parsed)
    answer = meta_answer_of(parsed)
    return Monadic::Utils::ErrorFormatter.api_error(provider: "Meta", message: answer.error) if answer.error
    return answer.text if answer.calls.empty?

    { text: answer.text,
      tool_calls: answer.calls.map { |call| { "name" => call["name"], "args" => meta_arguments(call["arguments"]) } } }
  rescue StandardError => e
    Monadic::Utils::ErrorFormatter.api_error(provider: "Meta", message: e.message)
  end

  def api_request(role, session, call_depth: 0, &block)
    if CONFIG["META_API_KEY"].to_s.strip.empty?
      return meta_reply_error(Monadic::Utils::ErrorFormatter.api_key_error(provider: "Meta", env_var: "META_API_KEY"), &block)
    end

    obj = session[:parameters]
    start_meta_turn(session) if role == "user"
    app = obj["app_name"]
    # The settings of the message being answered, the same in every request
    # of its answer.
    turn = Monadic::TurnSettings.current(obj)
    record_meta_user_message(role, session, &block) if role != "tool"

    websearch = turn.websearch == true && Monadic::Utils::ModelSpec.supports_web_search?(turn.model)
    body = meta_request_body(turn)
    configure_meta_tools(body, app, session, websearch)
    body["input"] = build_meta_input(role, session, turn, websearch)

    headers = meta_headers(CONFIG["META_API_KEY"]).merge("Accept" => "text/event-stream")

    # Only the request is retried, so nothing before it (such as the user
    # card) is sent again, and only until part of the reply has reached the
    # browser. Each attempt sends a copy of the request body.
    sent = { replied: false }
    relay = Monadic::Utils::RequestRetry.relay(block, sent)
    attempts = 0
    begin
      execute_meta_api_call(headers, Monadic::Utils::RequestRetry.copy(body), app, session, call_depth, &relay)
    rescue HTTP::Error, HTTP::TimeoutError
      raise if attempts >= MAX_RETRIES || sent[:replied]

      attempts += 1
      sleep RETRY_DELAY
      retry
    end
  rescue HTTP::Error, HTTP::TimeoutError
    meta_reply_error(Monadic::Utils::ErrorFormatter.network_error(
                       provider: "Meta", message: "The request has timed out.", timeout: true
                     ), &block)
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Meta] Unexpected error: #{e.class}" }
    meta_reply_error(Monadic::Utils::ErrorFormatter.api_error(
                       provider: "Meta", message: "Unexpected error: #{e.message}"
                     ), &block)
  end

  # Runs the calls of one round and asks the model again with their results.
  def process_functions(app, session, tools, _context, call_depth, &block)
    obj = session[:parameters]
    results = obj["function_returns"] ||= []

    tools.each_with_index do |call, index|
      name = call.dig("function", "name")
      record_tool_call(session, name)
      block&.call({ "type" => "tool_executing", "content" => name })

      result, returned = invoke_meta_tool(app, session, call, call.dig("function", "name"), &block)
      results << result
      next unless returned.is_a?(Monadic::Workbench::Offered) && returned.for?(session)

      # An image was put on the work screen: the reply's work is done. The
      # round's other calls are not run (each gets a result), and the reply
      # ends without asking the model.
      tools[(index + 1)..].each do |skipped|
        results << { "call_id" => skipped["id"], "name" => skipped.dig("function", "name"),
                     "content" => Monadic::Workbench::Offered.not_executed }
      end
      return Monadic::Workbench::Offer.end_reply(returned, &block)
    end

    return stop_reply(session, &block) if should_stop_for_errors?(session)

    # The tool that takes the reply's text ended the reply.
    ended = Monadic::Utils::TtsTextExtractor.reply_ended(session, &block)
    return ended if ended

    api_request("tool", session, call_depth: call_depth + 1, &block)
  end

  # Reads a streamed reply and answers with it, or runs the calls it makes.
  def process_responses_api_data(app:, session:, query:, res:, call_depth:, &block)
    answer = read_meta_stream(res, query, session, &block)
    if answer.error
      Monadic::Utils::ExtraLogger.log do
        "[Meta] Error record: #{Monadic::Utils::ErrorFormatter.scrub_identifiers(answer.error)}"
      end
      return StreamRecords.error_reply("Meta", answer.error, &block)
    end

    finish_meta_answer(app, session, answer, query, call_depth, &block)
  end

  private

  def meta_headers(api_key)
    { "Content-Type" => "application/json", "Authorization" => "Bearer #{api_key}" }
  end

  def meta_reply_error(text, &block)
    res = { "type" => "error", "content" => text }
    block&.call(res)
    [res]
  end

  def meta_error_text(res)
    raw = res&.body.to_s
    parsed = begin
      JSON.parse(raw)
    rescue JSON::ParserError
      nil
    end
    message = parsed.dig("error", "message") if parsed.is_a?(Hash) && parsed["error"].is_a?(Hash)
    message = raw if message.to_s.empty?
    message = "Unknown API error" if message.empty?
    Monadic::Utils::ErrorFormatter.api_error(provider: "Meta", message: message, code: res&.status&.code)
  end

  # The input of a single request: its system text and its messages.
  def meta_query_input(options)
    system = options["system"] || options["custom_system_message"] || options["initial_prompt"]
    input = system.to_s.strip.empty? ? [] : [meta_text_item("system", system)]
    messages = options["messages"] || [{ "role" => "user", "content" => options["message"] }]
    messages.each do |msg|
      text = (msg["content"] || msg["text"]).to_s
      input << meta_text_item(msg["role"] || "user", text) unless text.strip.empty?
    end
    input
  end

  # ---- The turn ----

  def start_meta_turn(session)
    session[:call_depth_per_turn] = 0
    session[:parallel_dispatch_called] = nil
    session[:images_injected_this_turn] = Set.new
    session.delete(:model_switch_notified)
    session[:parameters].merge!("function_returns" => nil, "assistant_function_calls" => nil,
                                "earlier_tool_rounds" => nil)
  end

  def record_meta_user_message(role, session, &block)
    obj = session[:parameters]
    message = obj["message"].to_s
    return unless user_turn_to_record?(role, message, session)

    content = { "mid" => SecureRandom.hex(4), "text" => obj["message"], "html" => markdown_to_html(obj["message"]),
                "role" => role, "lang" => detect_language(message), "app_name" => obj["app_name"] }
    content["images"] = obj["images"] if obj["images"].is_a?(Array)
    res = { "type" => "user", "content" => content }
    record_user_turn!(session, res, &block)
  end

  # ---- The request ----

  def meta_request_body(turn)
    body = { "model" => turn.model, "store" => false, "stream" => true }
    body["temperature"] = turn.temperature if turn.temperature
    body["max_output_tokens"] = [turn.max_tokens, MIN_OUTPUT_TOKENS].max if turn.max_tokens
    levels = meta_effort_levels(turn.model)
    return body unless levels

    body["include"] = [ENCRYPTED_REASONING]
    effort = turn.reasoning_effort.to_s.strip
    body["reasoning"] = { "effort" => effort } if levels[:options].include?(effort)
    body
  end

  # The catalog's effort levels of a model and its default, or nil.
  def meta_effort_levels(model)
    levels = Monadic::Utils::ModelSpec.get_reasoning_effort_options(model)
    levels if levels.is_a?(Hash) && Array(levels[:options]).any?
  end

  # The effort of a single request: the one named when the model lists it,
  # the lowest for "none" (which the API refuses), otherwise the catalog's
  # default. nil for a model without levels.
  def meta_query_effort(model, value)
    levels = meta_effort_levels(model) or return
    effort = value.to_s.strip
    return effort if levels[:options].include?(effort)

    effort == "none" ? levels[:options].first : levels[:default]
  end

  # The app's tools the chat has open now, and the provider's web search.
  def configure_meta_tools(body, app, session, websearch)
    settings = APPS[app]&.settings
    manager = Monadic::Utils::ProgressiveToolManager
    tools = settings && settings["tools"]
    if tools
      tools = manager.visible_tools(app_name: app, session: session, app_settings: settings, default_tools: tools)
      tools = manager.annotate_request_tool(tools: tools, app_settings: settings, session: session, app_name: app)
    end
    tools = [] unless Monadic::Utils::ModelSpec.tool_capability?(body["model"])
    tools = Array(tools).map { |tool| meta_function_tool(tool) }
    calls = tools.any?
    tools << WEB_SEARCH_TOOL.dup if websearch
    return if tools.empty?

    body["tools"] = tools
    body["parallel_tool_calls"] = false if calls && session[:parameters]["parallel_function_calling"] == false
  end

  # A function tool in the flat shape of the Responses API. Not strict: the
  # parameters a tool leaves optional stay so.
  def meta_function_tool(tool)
    tool = JSON.parse(JSON.generate(tool))
    function = tool["function"] || tool
    { "type" => "function", "name" => function["name"], "description" => function["description"].to_s,
      "parameters" => function["parameters"] || { "type" => "object", "properties" => {} }, "strict" => false }
  end

  # The conversation as input items: the system prompt, the messages within
  # the context size, and each round of the turn's tool calls, in order,
  # with its results.
  def build_meta_input(role, session, turn, websearch)
    obj = session[:parameters]
    messages = session[:messages]
    messages.each { |msg| msg["active"] = false }
    context = [messages.first] + messages.drop(1).last(turn.context_size.to_i)
    context.each { |msg| msg["active"] = true }
    strip_inactive_image_data(session)

    context.compact!
    context = model_facing_context(context)
    input = context.map.with_index do |msg, index|
      # The first message is the system prompt.
      index.zero? && msg["role"] == "system" ? meta_system_item(msg, session, websearch) : meta_message_item(msg, session)
    end
    if input.length == 1 && input.first["role"] == "system"
      input << meta_text_item("user", Monadic::Utils::LanguageConfig.opening_request(session))
    else
      add_meta_suffix(input.last, obj["prompt_suffix"])
    end
    return input unless role == "tool" && obj["function_returns"]

    input + with_workbench_looks(meta_tool_rounds(obj), session, tool_id: method(:meta_output_call_id), files: true) do |looks|
      meta_look_item(looks)
    end + meta_tool_images(session)
  end

  def meta_text_item(role, text)
    type = role == "assistant" ? "output_text" : "input_text"
    { "role" => role, "content" => [{ "type" => type, "text" => text.to_s }] }
  end

  def meta_system_item(msg, session, websearch)
    meta_text_item("system", Monadic::Utils::SystemPromptInjector.augment(
                               base_prompt: msg["text"], session: session,
                               options: { websearch_enabled: websearch,
                                          websearch_prompt: Monadic::WebSearchSetting::NATIVE_PROMPT },
                               separator: "\n\n---\n\n"
                             ))
  end

  def meta_message_item(msg, session)
    item = meta_text_item(msg["role"], msg["text"])
    item["content"].concat(Array(msg["images"]).map { |file| meta_file_part(file) }) if msg["role"] == "user"
    # What the work screen shows, after the message's own parts.
    if (observation = observation_for(session, msg))
      item["content"] << { "type" => "input_text", "text" => observation }
    end
    item
  end

  # An image or a PDF the user attached.
  def meta_file_part(file)
    if file["type"] == "application/pdf"
      { "type" => "input_file", "filename" => file["title"].to_s, "file_data" => file["data"] }
    else
      meta_image_part(file["data"])
    end
  end

  def meta_image_part(url)
    { "type" => "input_image", "image_url" => url, "detail" => "high" }
  end

  # The turn's own message takes the suffix in every request of the turn,
  # after its text.
  def add_meta_suffix(item, suffix)
    return if suffix.to_s.strip.empty? || item["role"] != "user"

    part = item["content"].first
    part["text"] = "#{part['text']}\n\n#{suffix.strip}" unless part["text"].empty?
  end

  def meta_tool_rounds(obj)
    rounds = Array(obj["earlier_tool_rounds"]) + [[obj["assistant_function_calls"], obj["function_returns"]]]
    rounds.flat_map do |items, results|
      Array(items) + Array(results).map do |result|
        { "type" => "function_call_output", "call_id" => result["call_id"], "output" => result["content"].to_s }
      end
    end
  end

  def meta_output_call_id(item)
    item["type"] == "function_call_output" ? item["call_id"] : nil
  end

  # A user message of looks at the work screen (workbench_look_parts).
  def meta_look_item(looks)
    content = looks.flat_map do |look|
      parts = workbench_look_parts(look)
      [{ "type" => "input_text", "text" => parts[:text] },
       (parts[:image] && meta_image_part(parts[:image].data_url)),
       (parts[:file] && { "type" => "input_file", "filename" => parts[:file].filename, "file_data" => parts[:file].data_url })].compact
    end
    { "role" => "user", "content" => content }
  end

  # The images tools gave for the model, each sent once in a turn.
  def meta_tool_images(session)
    names = Array(session.delete(:pending_tool_images))
    shown = session[:images_injected_this_turn] ||= Set.new
    parts = names.reject { |name| shown.include?(name) }.uniq.filter_map do |name|
      image = Monadic::Utils::ToolImageUtils.encode_image_for_api(name) or next
      shown << name
      meta_image_part("data:#{image[:media_type]};base64,#{image[:base64_data]}")
    end
    return [] if parts.empty?

    [{ "role" => "user", "content" => [{ "type" => "input_text", "text" => "[Images from the tool results above]" }, *parts] }]
  end

  def meta_model_error(model)
    Monadic::Utils::ErrorFormatter.api_error(provider: "Meta", message: "The model #{model} is not offered")
  end

  def execute_meta_api_call(headers, body, app, session, call_depth, &block)
    return meta_reply_error(meta_model_error(body["model"]), &block) unless MetaHelper.offered_model?(body["model"])

    # The last request the turn may make is answered in text.
    if session[:call_depth_per_turn].to_i >= tool_round_limit(session, MAX_FUNC_CALLS)
      body.delete("tools")
      body.delete("parallel_tool_calls")
    end

    # A chat with a word table hides its words with it (each attempt is sent
    # only while the table is unchanged).
    hide_words_in_request!(body, session)
    offer_tools!(body, session, app, provider: "meta", model: body["model"])
    Monadic::Utils::ExtraLogger.log do
      "[Meta] Request: app #{app}, model #{body['model']}, #{body['input'].length} input items, " \
        "tools: #{Array(body['tools']).map { |tool| tool['name'] || tool['type'] }.inspect}"
    end

    # Each post of the body is checked for what it holds of the work screen.
    http = HTTP.headers(headers)
    res = post_json_with_retries(http, "#{API_ENDPOINT}/responses", body,
                                 max_retries: MAX_RETRIES, retry_delay: RETRY_DELAY,
                                 looks: { session: session, provider: "meta", model: body["model"] })
    unless res&.status&.success?
      Monadic::Utils::ExtraLogger.log do
        "[Meta] API Error: Status #{res&.status&.code}, Body: #{Monadic::Utils::ExtraLogger.error_body(res&.body, 2000)}"
      end
      return meta_reply_error(meta_error_text(res), &block)
    end

    process_responses_api_data(app: app, session: session, query: body, res: res.body, call_depth: call_depth, &block)
  end

  # ---- The reply ----

  # The Answer of a stream; its text goes to the browser as it arrives.
  def read_meta_stream(res, body, session, &block)
    texts = {}
    items = {}
    answer = Answer.new(text: "", items: [], finish_reason: "stop")
    sequence = 0

    handle = lambda do |json|
      Monadic::Utils::ExtraLogger.log { JSON.generate(record_outline(json)) }
      check_model_switch(json.dig("response", "model"), body["model"], session, &block) if json["response"].is_a?(Hash)

      case json["type"]
      when "response.output_text.delta", "response.refusal.delta"
        delta = json["delta"].to_s
        next if delta.empty?

        # A message after another (a word before a search, then the answer) is a paragraph of its own.
        shown = texts.any? && !texts.key?(json["item_id"]) ? "\n\n#{delta}" : delta
        (texts[json["item_id"]] ||= +"") << delta
        block&.call({ "type" => "fragment", "content" => shown, "sequence" => sequence,
                      "timestamp" => Time.now.to_f, "is_first" => sequence.zero? })
        sequence += 1
      when "response.output_text.done"
        texts[json["item_id"]] = json["text"].to_s if json["text"]
      when "response.output_item.added"
        Monadic::History::OutsideText.after_item(json.dig("item", "type"))
        case json.dig("item", "type")
        when "function_call"
          block&.call({ "type" => "wait", "content" => "<i class='fas fa-cogs'></i> CALLING FUNCTIONS" })
        when "web_search_call"
          block&.call({ "type" => "wait", "content" => "<i class='fas fa-search'></i> SEARCHING WEB" })
        end
      when "response.output_item.done"
        item = json["item"]
        items[item["id"] || item["call_id"] || items.length] = item if item.is_a?(Hash)
      when "response.completed", "response.incomplete"
        response = json["response"] || {}
        answer.usage = response["usage"]
        answer.finish_reason = "length" if response.dig("incomplete_details", "reason") == "max_output_tokens"
      when "response.failed", "error"
        answer.error = meta_stream_error(json)
        throw :meta_stream_end
      end
    end

    catch(:meta_stream_end) do
      read = lambda do |data, _event|
        throw :meta_stream_end if data.strip == "[DONE]"

        handle.call(JSON.parse(data))
      rescue JSON::ParserError
        Monadic::Utils::ExtraLogger.log { "[Meta] Unreadable record skipped (#{data.bytesize} bytes)" }
      end
      records = StreamRecords.new(:sse)
      res.each { |chunk| records.feed(chunk, &read) }
      records.finish(&read)
    end

    answer.text = texts.values.reject(&:empty?).join("\n\n")
    answer.items = items.values
    answer
  end

  def meta_stream_error(json)
    error = json.dig("response", "error") || json["error"] || json
    message = error["message"].to_s if error.is_a?(Hash)
    message.to_s.empty? ? "Unknown error" : message
  end

  # The Answer of a whole (not streamed) response.
  def meta_answer_of(response)
    items = Array(response["output"]).select { |item| item.is_a?(Hash) }
    text = items.select { |item| item["type"] == "message" }
                .map { |item| Array(item["content"]).map { |part| part["text"] || part["refusal"] }.join }
                .reject(&:empty?).join("\n\n")
    error = meta_stream_error("response" => response) if response["status"] == "failed"
    Answer.new(text: text, items: items, finish_reason: "stop", usage: response["usage"], error: error)
  end

  def finish_meta_answer(app, session, answer, body, call_depth, &block)
    if answer.calls.any?
      session[:call_depth_per_turn] = session[:call_depth_per_turn].to_i + 1
      if session[:call_depth_per_turn] > tool_round_limit(session, MAX_FUNC_CALLS)
        return meta_reply_error(Monadic::Utils::ErrorFormatter.api_error(
                                  provider: "Meta", message: "Maximum function call depth exceeded"
                                ), &block)
      end

      start_meta_tool_round(session[:parameters], answer.items)
      calls = answer.calls.map do |call|
        { "id" => call["call_id"], "function" => { "name" => call["name"], "arguments" => call["arguments"] } }
      end
      reply = process_functions(app, session, calls, nil, call_depth, &block)
      return with_text_before_tools(answer.text, reply)
    end

    message = { "role" => "assistant", "content" => answer.text }
    result = { "choices" => [{ "message" => message, "finish_reason" => answer.finish_reason }], "model" => body["model"] }
    if answer.usage.is_a?(Hash)
      result["usage"] = answer.usage.slice("input_tokens", "output_tokens", "total_tokens")
    end
    block&.call({ "type" => "message", "content" => "DONE", "finish_reason" => answer.finish_reason })
    [result]
  end

  # A new round of tool calls: the round before it (its items and their
  # results) is kept with the turn's earlier rounds.
  def start_meta_tool_round(obj, items)
    if Array(obj["assistant_function_calls"]).any?
      (obj["earlier_tool_rounds"] ||= []) << [obj["assistant_function_calls"], Array(obj["function_returns"])]
    end
    obj["assistant_function_calls"] = items.filter_map { |item| meta_item_to_replay(item) }
    obj["function_returns"] = []
  end

  # An output item of the model as it goes back with the results of its
  # calls: the encrypted reasoning, what it wrote, and the calls.
  def meta_item_to_replay(item)
    case item["type"]
    when "reasoning"
      item["encrypted_content"] && { "type" => "reasoning", "summary" => [] }.merge(item.slice("id", "summary", "encrypted_content"))
    when "message"
      text = Array(item["content"]).map { |part| part["text"] }.join
      { "type" => "message", "content" => [{ "type" => "output_text", "text" => text }] }.merge(item.slice("phase"), "role" => "assistant") unless text.empty?
    when "function_call"
      item.slice("type", "id", "call_id", "name").merge("arguments" => arguments_sent_back(item["arguments"]))
    end
  end

  # What the model wrote before it called tools, at the head of the reply.
  def with_text_before_tools(text, reply)
    return reply if text.strip.empty? || !reply.is_a?(Array) || !reply.first.is_a?(Hash)

    message = reply.first.dig("choices", 0, "message")
    return reply if message.nil? || message["content"].to_s.empty?

    # Each part put back with the words its own request was sent with.
    message["content"] = join_put_back(text, reply.first, message["content"])
    reply
  end

  def meta_arguments(json)
    parsed = JSON.parse(json.to_s)
    parsed.is_a?(Hash) ? parsed : {}
  rescue JSON::ParserError
    {}
  end

  # Runs one call. [its result for the model, what the tool returned]
  def invoke_meta_tool(app, session, call, name, &block)
    arguments = read_arguments(name, call.dig("function", "arguments"))
    error_text = lambda do |e|
      Monadic::Utils::ErrorFormatter.tool_error(provider: "Meta", tool_name: name, message: e.message)
    end
    result = run_tool_call(app, session, name, arguments, call_id: call["id"], error_text: error_text, &block)
    returned = result.value
    Monadic::Utils::ExtraLogger.log do
      "Tool executed: #{name}, result: #{Monadic::Utils::ExtraLogger.head(workbench_loggable(returned))}"
    end

    # A result with images for the model goes without its private keys.
    if result.images
      (session[:pending_tool_images] ||= []).concat(result.images)
      returned = result.without_private_keys
    end
    content = returned.is_a?(Hash) || returned.is_a?(Array) ? JSON.generate(returned) : returned.to_s
    [{ "call_id" => call["id"], "name" => name, "content" => content }, result.value]
  end
end

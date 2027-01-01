require_relative '../../utils/content_free_logging'
require 'http'
require_relative "../../utils/system_prompt_injector"
require_relative "../../utils/usage_normalizer"
require_relative "../../utils/function_call_error_handler"
require_relative "../../monadic_performance"
require_relative "../base_vendor_helper"
require_relative "../../utils/extra_logger"
require_relative "../../shared_tools/tavily_definitions"
require_relative "../../workbench/caller"

module OllamaHelper
  include BaseVendorHelper
  prepend Monadic::Utils::Privacy::Words::Requests
  include MonadicPerformance
  include FunctionCallErrorHandler
  define_timeouts "OLLAMA", open: 5, read: 600, write: 60
  MAX_RETRIES = 5
  RETRY_DELAY = 2
  MAX_FUNC_CALLS = 20

  # Tavily-backed web search tools. Single source of truth is
  # `Monadic::SharedTools::TavilyDefinitions` so all four Tavily-fallback
  # helpers (Cohere / DeepSeek / Mistral / Ollama) stay structurally
  # identical. Local constants are kept for backwards compat with the
  # rest of this file that references them by short name.
  #
  # Registration policy: tools are added to body["tools"] only when
  # TAVILY_API_KEY is configured AND the user has toggled web search
  # on for this app instance, and only for a model that can call tools.
  WEBSEARCH_TOOLS = Monadic::SharedTools::TavilyDefinitions::TOOLS
  WEBSEARCH_PROMPT = Monadic::SharedTools::TavilyDefinitions::PROMPT

  # Default model resolved via SystemDefaults (env var > providerDefaults)
  DEFAULT_MODEL = (defined?(SystemDefaults) &&
    SystemDefaults.get_default_model('ollama'))

  ENDPOINT_CANDIDATES = [
    "http://host.docker.internal:11434/api",
    "http://localhost:11434/api"
  ].freeze

  @cached_endpoint = nil
  @cache_checked_at = nil
  @not_found_at = nil
  @capabilities_cache = {}
  @models_fetched_at = nil

  ENDPOINT_PROBE_TIMEOUT = 2  # seconds — keep short: a page waits for it
  LIST_READ_TIMEOUT = 10      # seconds — the page waits for the model list too
  NOT_FOUND_TTL = 2           # seconds — a page asks more than once as it loads
  CACHE_TTL = 30              # seconds — revalidate cached endpoint periodically
  CAPABILITIES_CACHE_TTL = 300 # seconds — per-model capability metadata cache
  MODELS_CACHE_TTL = 30       # seconds — Ollama model list cache; short TTL so
                              # newly pulled/removed models appear promptly

  def self.find_endpoint
    return nil if @not_found_at && (Time.now - @not_found_at) < NOT_FOUND_TTL

    # Return cached endpoint if still fresh
    if @cached_endpoint && @cache_checked_at && (Time.now - @cache_checked_at) < CACHE_TTL
      return @cached_endpoint
    end

    # Revalidate cached endpoint if TTL expired
    if @cached_endpoint
      url = @cached_endpoint.sub("/api", "")
      begin
        res = HTTP.timeout(connect: ENDPOINT_PROBE_TIMEOUT, read: ENDPOINT_PROBE_TIMEOUT)
                   .get(url)
        if res.status.success?
          @cache_checked_at = Time.now
          return @cached_endpoint
        end
      rescue HTTP::Error, HTTP::TimeoutError, Errno::ECONNREFUSED, SocketError, Errno::EHOSTUNREACH
        # Cached endpoint is stale
      end
      @cached_endpoint = nil
      @cache_checked_at = nil
    end

    # Probe all candidates
    ENDPOINT_CANDIDATES.each do |endpoint|
      url = endpoint.sub("/api", "")
      begin
        res = HTTP.timeout(connect: ENDPOINT_PROBE_TIMEOUT, read: ENDPOINT_PROBE_TIMEOUT)
                   .get(url)
        if res.status.success?
          @cached_endpoint = endpoint
          @cache_checked_at = Time.now
          return endpoint
        end
      rescue HTTP::Error, HTTP::TimeoutError, Errno::ECONNREFUSED, SocketError, Errno::EHOSTUNREACH
        next
      end
    end
    @not_found_at = Time.now
    nil
  end

  def self.reset_endpoint_cache
    @not_found_at = nil
    @cached_endpoint = nil
    @cache_checked_at = nil
  end

  def self.reset_capabilities_cache
    @capabilities_cache = {}
  end

  # Fetch capability metadata for a specific Ollama model via /api/show.
  # Returns a hash { capabilities: [...], context_length: N } on success, or
  # nil if Ollama is unreachable or the model is unknown. Results are cached
  # per-model for CAPABILITIES_CACHE_TTL seconds so that subsequent calls
  # (e.g. checking `supports_thinking?` on every request) don't re-hit the API.
  def self.fetch_model_capabilities(model)
    return nil unless model.is_a?(String) && !model.empty?

    @capabilities_cache ||= {}
    cached = @capabilities_cache[model]
    if cached && (Time.now - cached[:fetched_at]) < CAPABILITIES_CACHE_TTL
      return cached
    end

    endpoint = find_endpoint
    return nil unless endpoint

    begin
      res = HTTP.timeout(connect: ENDPOINT_PROBE_TIMEOUT, read: ENDPOINT_PROBE_TIMEOUT)
                 .post("#{endpoint}/show", json: { "model" => model })
      return nil unless res.status.success?

      data = JSON.parse(res.body)
      # A server that reports no capabilities says nothing of the model.
      reported = data["capabilities"].is_a?(Array)
      capabilities = reported ? data["capabilities"] : []

      # context_length is nested under model_info with arch-specific prefix
      # (e.g. "qwen3vl.context_length", "llama.context_length"). We scan for
      # any key ending in ".context_length" to remain architecture-agnostic.
      context_length = nil
      if data["model_info"].is_a?(Hash)
        data["model_info"].each do |key, val|
          if key.to_s.end_with?(".context_length") && val.is_a?(Integer)
            context_length = val
            break
          end
        end
      end

      entry = {
        capabilities: capabilities,
        reported: reported,
        context_length: context_length,
        fetched_at: Time.now
      }
      @capabilities_cache[model] = entry
      entry
    rescue HTTP::Error, HTTP::TimeoutError, JSON::ParserError, Errno::ECONNREFUSED, SocketError => e
      Monadic::Utils::ExtraLogger.log { "[Ollama] fetch_model_capabilities(#{model}) failed: #{e.message}" }
      nil
    end
  end

  # Ollama drops the beginning of a request longer than the context the model
  # is loaded with, without an error, and its default on a computer with little
  # GPU memory is shorter than an app's instructions and tools.
  MIN_CONTEXT = 16_384

  # The context a request asks for: the one the model is loaded with (any other
  # would load it again), or MIN_CONTEXT where that is shorter, as far as the
  # model goes. nil, and no model loaded, when it cannot be known.
  def self.context_for(model)
    endpoint = find_endpoint
    return nil unless endpoint && model.is_a?(String) && !model.empty?

    loaded = loaded_context(endpoint, model)
    if loaded == :none
      # With no prompt the model is only loaded, with the user's own default.
      HTTP.timeout(connect: ENDPOINT_PROBE_TIMEOUT, read: read_timeout)
          .post("#{endpoint}/generate", json: { "model" => model }).flush
      loaded = loaded_context(endpoint, model)
    end
    return nil unless loaded.is_a?(Integer)
    return loaded if loaded >= MIN_CONTEXT

    most = fetch_model_capabilities(model)&.dig(:context_length)
    [MIN_CONTEXT, most].min if most.is_a?(Integer) && most.positive?
  rescue HTTP::Error, JSON::ParserError, SystemCallError, SocketError => e
    Monadic::Utils::ExtraLogger.log { "[Ollama] context_for(#{model}) failed: #{e.class}" }
    nil
  end

  # The context the model is loaded with; :none when it is not loaded, nil when
  # the server does not say.
  def self.loaded_context(endpoint, model)
    res = HTTP.timeout(connect: ENDPOINT_PROBE_TIMEOUT, read: ENDPOINT_PROBE_TIMEOUT).get("#{endpoint}/ps")
    return nil unless res.status.success?

    name = model.include?(":") ? model : "#{model}:latest"
    parsed = JSON.parse(res.body.to_s)
    models = parsed["models"] if parsed.is_a?(Hash)
    return nil unless models.is_a?(Array) && models.all? { |one| one.is_a?(Hash) && one["name"].to_s.strip != "" }

    entry = models.find { |one| one["name"] == name }
    return :none unless entry

    length = entry["context_length"]
    length if length.is_a?(Integer) && length.positive?
  end
  private_class_method :loaded_context

  # Where it is looked for first; where it is, find_endpoint says.
  API_ENDPOINT = ENDPOINT_CANDIDATES.first

  define_models_cache :ollama

  attr_reader :models

  def vendor_name
    "Ollama"
  end
  module_function :vendor_name

  def list_models
    # Return cached list if still fresh. Unlike cloud providers where the
    # model list rarely changes, Ollama users frequently `ollama pull/rm`
    # models, so we expire the cache after MODELS_CACHE_TTL seconds.
    if $MODELS[:ollama] && @models_fetched_at &&
       (Time.now - @models_fetched_at) < MODELS_CACHE_TTL
      return $MODELS[:ollama]
    end

    ollama_endpoint = OllamaHelper.find_endpoint

    # If no endpoint found, return cached (possibly stale) or empty
    unless ollama_endpoint
      return $MODELS[:ollama] || []
    end

    headers = {
      "Content-Type": "application/json"
    }

    target_uri = "#{ollama_endpoint}/tags"

    http = HTTP.headers(headers)

    begin
      res = http.timeout(connect: open_timeout, write: write_timeout, read: LIST_READ_TIMEOUT).get(target_uri)

      if res.status.success?
        model_data = JSON.parse(res.body)
        models = model_data["models"].map do |model|
          model["name"]
        end
        unless models.empty?
          $MODELS[:ollama] = models
          @models_fetched_at = Time.now
        end
        models.empty? ? ($MODELS[:ollama] || []) : models
      else
        $MODELS[:ollama] || []
      end
    rescue HTTP::Error, HTTP::TimeoutError
      $MODELS[:ollama] || []
    end
  end
  module_function :list_models

  # Returns model metadata hash keyed by model name, shaped to match
  # frontend modelSpec entries. Each entry includes context_window,
  # tool/vision/thinking capability flags sourced from Ollama's /api/show.
  # If capability fetch fails for a model, a name-based heuristic fallback
  # is used so the model remains usable (with conservative flags).
  def list_models_with_capabilities
    names = list_models
    result = {}
    names.each do |name|
      caps = OllamaHelper.fetch_model_capabilities(name)
      if caps
        ctx = caps[:context_length] || 8192
        result[name] = {
          "context_window" => [1, ctx],
          "max_output_tokens" => [1, [ctx / 4, 32768].min],
          "tool_capability" => caps[:capabilities].include?("tools"),
          "vision_capability" => caps[:capabilities].include?("vision"),
          "supports_thinking" => caps[:capabilities].include?("thinking")
        }
      else
        # Fallback: conservative name-based heuristic when /api/show is unavailable.
        # Reading comprehension errors on name are preferable to hiding the model.
        lc = name.downcase
        result[name] = {
          "context_window" => [1, 8192],
          "max_output_tokens" => [1, 4096],
          "tool_capability" => true,
          "vision_capability" => lc.include?("-vl") || lc.include?(":vl") || lc.include?("vision") || lc.include?("llava"),
          "supports_thinking" => lc.include?("thinking") || lc.include?("-r1") || lc.include?("deepseek-r1")
        }
      end
    end
    result
  end
  module_function :list_models_with_capabilities

  # No streaming plain text completion/chat call
  def send_query(options, model: nil)
    ollama_endpoint = OllamaHelper.find_endpoint

    return "Error: Ollama service is not available" unless ollama_endpoint

    headers = {
      "Content-Type" => "application/json"
    }

    # Resolve model via SSOT only (no hardcoded fallback), as the other helpers do
    model = model.to_s.strip
    model = nil if model.empty?
    model ||= SystemDefaults.get_default_model('ollama')

    body = {
      "model" => model,
      "stream" => false,
      "messages" => []
    }

    body.merge!(options)
    body["model"] = model if body["model"].to_s.strip.empty?
    # Ollama reads the output limit as options.num_predict.
    limit = [body.delete("max_completion_tokens"), body.delete("max_tokens")].compact.first
    if limit
      body["options"] = { "num_predict" => limit.to_i }.merge(body["options"].is_a?(Hash) ? body["options"] : {})
    end
    given = body["options"].is_a?(Hash) ? body["options"] : {}
    context = OllamaHelper.context_for(body["model"]) unless given.key?("num_ctx")
    body["options"] = given.merge("num_ctx" => context) if context
    http = HTTP.headers(headers)

    res = nil
    last_error = nil
    MAX_RETRIES.times do |attempt|
      begin
        current_endpoint = OllamaHelper.find_endpoint
        unless current_endpoint
          last_error = StandardError.new("Ollama endpoint not found")
          sleep RETRY_DELAY
          next
        end
        target_uri = "#{current_endpoint}/chat"

        words_unchanged!
        res = http.timeout(connect: open_timeout,
                           write: write_timeout,
                           read: read_timeout).post(target_uri, json: body)
        last_error = nil
        break if res.status.success? || request_refused?(res)

        sleep RETRY_DELAY
      rescue HTTP::Error, HTTP::TimeoutError => e
        last_error = e
        Monadic::Utils::ExtraLogger.log { "[Ollama] send_query attempt #{attempt + 1}/#{MAX_RETRIES} failed: #{e.message}" }
        OllamaHelper.reset_endpoint_cache
        sleep RETRY_DELAY
      end
    end

    return "Error: Ollama is not reachable. (#{Monadic::Utils::ErrorFormatter.scrub_identifiers(last_error.message)})" if last_error

    if res&.status&.success?
      parsed = JSON.parse(res.body)
      Monadic::Utils::UsageNormalizer.capture("ollama", parsed)
      parsed.dig("message", "content")
    else
      error = begin
        JSON.parse(res.body)["error"]
      rescue StandardError
        res.body.to_s
      end
      Monadic::Utils::ExtraLogger.log do
        Monadic::Utils::ContentFreeLogging.active? ? "[Ollama API Error] #{res.status}" : "[Ollama API Error] #{error}"
      end
      "ERROR: #{Monadic::Utils::ErrorFormatter.scrub_identifiers(error.to_s)}"
    end
  rescue StandardError => e
    "Error: The request could not be completed. (#{e.message})"
  end

  def api_request(role, session, call_depth: 0, &block)
    # Initialize call_depth_per_turn on user turns
    if role == "user"
      session[:call_depth_per_turn] = 0
      session[:tool_call_sequence] = []
      # The turn's tool rounds so far go back with every later request of
      # the turn, so the model sees what it has already done.
      session[:parameters]&.delete("function_returns")
      # Reset the cross-round reasoning accumulator. Reasoning models emit their
      # trace before a tool call; process_functions recurses with a fresh local
      # thinking_texts, so without accumulating here only the final round's
      # reasoning survives and the persistent Thinking panel disappears once
      # tools are involved. Mirrors the DeepSeek/Grok fix.
      session[:ollama_reasoning] = nil
    end

    session[:messages].delete_if do |msg|
      msg["role"] == "assistant" && msg["text"].to_s == ""
    end

    obj = session[:parameters]
    app = obj["app_name"]
    # The settings of the message being answered, the same in every request
    # of its answer.
    turn = Monadic::TurnSettings.current(obj)
    model = turn.model

    # Validate model exists
    available_models = list_models
    if !available_models.empty? && !available_models.include?(model)
      error_message = "Model '#{model}' not found. Available models: #{available_models.join(', ')}"
      res = { "type" => "error", "content" => error_message }
      block&.call res
      return [res]
    end

    context_size = turn.context_size.to_i
    request_id = SecureRandom.hex(4)

    # Proactive Tavily gate (mirrors Cohere). If
    # TAVILY_API_KEY is absent the UI toggle is silently treated as
    # off — the tools are never registered, the system prompt does
    # not advertise them, and the LLM cannot try to call them. The
    # gate is required because a model that can call tools would
    # otherwise call tavily_search and surface "Tavily API key is not
    # configured" mid-conversation.
    # A model that calls no tools is neither given the search tools nor
    # told of them.
    websearch = Monadic::SharedTools::TavilyDefinitions.websearch_requested?({ "websearch" => turn.websearch }) &&
                supports_tools?(model)

    message = obj["message"].to_s

    if message != ""
      html = markdown_to_html(message)
    end

    if user_turn_to_record?(role, message, session)
      res = { "type" => "user",
              "content" => {
                "mid" => request_id,
                "role" => role,
                "text" => obj["message"],
                "html" => html,
                "lang" => detect_language(obj["message"]),
                "app_name" => obj["app_name"],
                "active" => true
              } }
      res["content"]["images"] = obj["images"] if obj["images"] && obj["images"].is_a?(Array)
      record_user_turn!(session, res, &block)
    end

    session[:messages].each { |msg| msg["active"] = false }
    context = [session[:messages].first]
    if session[:messages].size > 1
      context += session[:messages][1..].last(context_size)
    end
    context.each { |msg| msg["active"] = true }
    strip_inactive_image_data(session)
    context = model_facing_context(context)

    ollama_endpoint = OllamaHelper.find_endpoint

    unless ollama_endpoint
      res = { "type" => "error", "content" => "Ollama service is not available. Please ensure Ollama is running on your system." }
      block&.call res
      return [res]
    end

    headers = {
      "Content-Type" => "application/json"
    }

    body = {
      "model" => model,
      "stream" => true,
      "options" => chat_options(turn)
    }

    # For Ollama, the Show Thinking toggle is the sole control (Ollama has no
    # reasoning_effort API parameter — only binary think on/off), and it is
    # off unless the user turned it on. A model that can think is told either
    # way: left unsaid, it thinks.
    think = think_parameter(turn)
    body["think"] = think unless think.nil?

    # Add tool definitions if available and within call depth limit. A model
    # that cannot call tools gets none: the same app then holds a plain
    # conversation with it.
    tools_config = obj["tools"]
    tools_allowed = supports_tools?(model) && session[:call_depth_per_turn].to_i < tool_round_limit(session, MAX_FUNC_CALLS)
    if tools_config && tools_allowed
      formatted_tools = format_tools_for_ollama(tools_config)
      # Ollama sources tools from obj["tools"] (frontend), so PTD filtering must
      # run here: hide conditional tools not yet unlocked, then annotate the
      # request_tool skill menu. Metadata comes from the app's settings.
      if APPS[app] && !formatted_tools.empty?
        begin
          formatted_tools = Monadic::Utils::ProgressiveToolManager.visible_tools(
            app_name: app, session: session, app_settings: APPS[app].settings, default_tools: formatted_tools
          )
          formatted_tools = Monadic::Utils::ProgressiveToolManager.annotate_request_tool(
            tools: formatted_tools, app_settings: APPS[app].settings, session: session, app_name: app
          )
        rescue StandardError => e
          DebugHelper.debug("Ollama: Progressive tool filtering skipped due to #{e.message}", category: :api, level: :warning) if defined?(DebugHelper)
        end
      end
      body["tools"] = formatted_tools unless formatted_tools.empty?
    end

    # Append Tavily tools when web search is enabled, regardless of
    # whether the app declares any tools of its own. The call-depth
    # cap above still applies — once the limit is reached, neither
    # app tools nor websearch tools are sent (the model must wrap up).
    if websearch && tools_allowed
      body["tools"] ||= []
      body["tools"].concat(WEBSEARCH_TOOLS)
    end

    # Structured Output: map Monadic Chat's OpenAI-compatible `response_format`
    # to Ollama's `format` parameter (Ollama 0.5+ supports constrained decoding).
    #   { "type": "json_object" } → "json"
    #   { "type": "json_schema", "json_schema": { "schema": {...} } } → <schema>
    response_format = obj["response_format"]
    if response_format
      ollama_format = translate_response_format_for_ollama(response_format)
      body["format"] = ollama_format if ollama_format
    end

    messages_containing_img = false
    takes_images = !known_without_vision?(model)
    system_message_modified = false
    body["messages"] = context.compact.map do |msg|
      # Apply unified system prompt injector to first system message
      if msg["role"] == "system" && !system_message_modified
        system_message_modified = true

        augmented_text = Monadic::Utils::SystemPromptInjector.augment(
          base_prompt: msg["text"],
          session: session,
          options: {
            websearch_enabled: websearch,
            websearch_prompt: WEBSEARCH_PROMPT
          },
          separator: "\n\n---\n\n"
        )

        message = { "role" => msg["role"], "content" => augmented_text }
      else
        # What the work screen shows follows the message's text.
        message = { "role" => msg["role"], "content" => Monadic::Workbench::Observation.appended(msg["text"], observation_for(session, msg)) }
      end

      # A user message keeps its images when the request returns tool
      # results too: the answer is written by that later request. A model
      # known to take no images gets the text alone (images sent to an
      # earlier model of the chat included).
      if msg["images"] && takes_images && (role == "user" || msg["role"] == "user")
        message["images"] = msg["images"]&.map do |img|
          img["data"].split(",")[1]
        end
        messages_containing_img = true
      end
      message
    end

    # Handle initiate_from_assistant case where only system message exists:
    # the greeting, which takes no suffix.
    greeting_request = { "role" => "user",
                         "content" => Monadic::Utils::LanguageConfig.opening_request(session) }
    is_initial_greeting = body["messages"].length == 1 && body["messages"][0]["role"] == "system"
    body["messages"] << greeting_request.dup if is_initial_greeting

    if role == "tool"
      # When processing tool results, use the function_returns context
      # which includes the full conversation + assistant tool_calls + tool responses
      if obj["function_returns"]
        # The system message keeps what was added to it above.
        system_message = body["messages"].find { |m| m["role"] == "system" }
        returns = with_workbench_looks(obj["function_returns"].compact, session,
                                       tool_id: ->(m) { m["role"] == "tool" ? m["_look_call"] : nil }) do |looks|
          parts = looks.map { |l| workbench_look_parts(l) }
          { "_look_message" => true, "role" => "user", "content" => parts.map { |p| p[:text] }.join("\n"),
            "images" => parts.filter_map { |p| p[:image]&.base64 } }
        end
        # Only the first system message is the one added to: a later one
        # goes as it is.
        first_system = returns.index { |m| m["role"] == "system" }
        body["messages"] = returns.each_with_index.map do |msg, index|
          if msg["_look_message"]
            msg.except("_look_message")
          elsif index == first_system && system_message
            system_message
          else
            tool_round_entry(msg, session, images: takes_images)
          end
        end
      end
      # A greeting's request goes with its rounds too.
      if body["messages"].none? { |m| m["role"] == "user" }
        system_index = body["messages"].index { |m| m["role"] == "system" } || -1
        body["messages"].insert(system_index + 1, greeting_request.dup)
      end
    end

    # The turn's message takes the suffix in every request of the turn, also
    # those that send tool results back after it (it is the last user message
    # before the turn's first tool call).
    unless is_initial_greeting
      first_call = body["messages"].index { |m| m["tool_calls"] } || body["messages"].length
      turn_message = body["messages"][0...first_call].reverse.find { |m| m["role"] == "user" }
      if turn_message && turn_message["content"]
        turn_message["content"] = Monadic::Utils::SystemPromptInjector.augment_user_message(
          base_message: turn_message["content"], session: session, options: { prompt_suffix: obj["prompt_suffix"] }
        )
      end
    end

    headers["Accept"] = "text/event-stream"
    http = HTTP.headers(headers)

    app_settings = (defined?(APPS) && APPS[app]) ? APPS[app].settings : nil
    # A chat with a word table hides its words with it (each attempt below
    # is sent only while the table is unchanged).
    hiding = hide_words_in_request!(body, session)

    res = nil
    last_error = nil
    begin
      MAX_RETRIES.times do |attempt|
        begin
          # Re-resolve endpoint on each retry (cache may have been cleared)
          current_endpoint = OllamaHelper.find_endpoint
          unless current_endpoint
            last_error = StandardError.new("Ollama endpoint not found")
            Monadic::Utils::ExtraLogger.log { "[Ollama] Endpoint not found on attempt #{attempt + 1}/#{MAX_RETRIES}" }
            sleep RETRY_DELAY
            next
          end
          target_uri = "#{current_endpoint}/chat"

          offer_tools!(body, session, app, provider: "ollama", model: body["model"])
          res = post_with_workbench_looks(session, provider: "ollama", model: body["model"]) do
            http.timeout(connect: open_timeout, write: write_timeout, read: read_timeout).post(target_uri, json: body)
          end
          last_error = nil
          break if res.status.success? || request_refused?(res)

          sleep RETRY_DELAY
        rescue HTTP::Error, HTTP::TimeoutError => e
          last_error = e
          Monadic::Utils::ExtraLogger.log { "[Ollama] Connection attempt #{attempt + 1}/#{MAX_RETRIES} failed: #{e.message}" }
          OllamaHelper.reset_endpoint_cache
          sleep RETRY_DELAY
        end
      end
    end

    if last_error
      error_message = "Ollama is not reachable. Please ensure Ollama is running. (#{last_error.message})"
      Monadic::Utils::ExtraLogger.log { "[Ollama] #{error_message}" }
      res = { "type" => "error",
              "content" => Monadic::Utils::ErrorFormatter.network_error(provider: "Ollama", message: error_message) }
      block&.call res
      return [res]
    end

    unless res&.status&.success?
      error_report = begin
        JSON.parse(res.body)
      rescue StandardError
        res.body.to_s
      end
      Monadic::Utils::ExtraLogger.log { "[Ollama API Error] #{Monadic::Utils::ExtraLogger.error_body(error_report)}" }
      message = error_report.is_a?(Hash) ? (error_report["error"] || error_report).to_s : error_report.to_s
      res = { "type" => "error", "content" => Monadic::Utils::ErrorFormatter.api_error(provider: "Ollama", message: message) }
      block&.call res
      return [res]
    end

    process_json_data(app, session, res.body, call_depth, &block)
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Ollama] Unexpected error: #{e.message}" }
    Monadic::Utils::ExtraLogger.log { "[Ollama] Backtrace: #{e.backtrace.first(5).join("\n")}" }
    OllamaHelper.reset_endpoint_cache
    res = { "type" => "error", "content" => "UNKNOWN ERROR: #{Monadic::Utils::ErrorFormatter.scrub_identifiers(e.message)}" }
    block&.call res
    [res]
  end

  def process_json_data(app, session, body, call_depth, &block)
    Monadic::Utils::ExtraLogger.log { "Processing Ollama streaming response" }

    obj = session[:parameters]

    # Show Thinking toggle. Some thinking models ignore the `think:false`
    # request parameter so we filter at emit time regardless.
    turn = Monadic::TurnSettings.current(obj)
    show_thinking_enabled = turn.show_thinking == true

    records = StreamRecords.new(:ndjson)
    usage = nil
    stream_error = nil
    texts = []
    thinking_texts = []
    accumulated_tool_calls = []
    finish_reason = nil
    fragment_sequence = 0

    # Ollama streams one JSON record per line; a chunk of the body can hold
    # several records or part of one, so records are read by line.
    handle = lambda do |json|
      # An error after the stream began arrives as a record of its own.
      if json["error"]
        stream_error ||= json["error"].to_s
        next
      end

      # A reply cut at the length limit ends as such, so the user can ask for more.
      finish_reason = (json["done_reason"] == "length" ? "length" : "stop") if json["done"]
      if json["done"]
        usage = { "prompt_tokens" => json["prompt_eval_count"], "completion_tokens" => json["eval_count"] }.compact
        usage["total_tokens"] = usage.values.sum unless usage.empty?
      end

      # Detect tool calls (Ollama sends them in the done:true chunk)
      if json.dig("message", "tool_calls")
        json["message"]["tool_calls"].each do |tc|
          accumulated_tool_calls << tc
        end
        Monadic::Utils::ExtraLogger.log { "Tool calls detected: #{accumulated_tool_calls.length}" }
      end

      # Thinking fragment (Ollama 0.9+ separate `thinking` field when think:true)
      # A single chunk may carry either `content` or `thinking` (or neither),
      # so we check and dispatch each independently.
      #
      # Respect the user's "Show Thinking" toggle: skip emitting thinking
      # fragments to the frontend when disabled. Some Ollama models
      # (e.g. qwen3-vl:*-thinking) emit reasoning regardless of the `think`
      # API parameter, so backend-side filtering is the reliable place to
      # honor the user's UI preference. The fragments are still accumulated
      # internally so `reasoning_content` remains available.
      thinking_fragment = json.dig("message", "thinking").to_s
      if !thinking_fragment.empty?
        emit_thinking = show_thinking_enabled
        if emit_thinking
          res = { "type" => "thinking", "content" => thinking_fragment }
          block&.call res
        end
        thinking_texts << thinking_fragment
      end

      content_fragment = json.dig("message", "content").to_s
      if !content_fragment.empty?
        res = {
          "type" => "fragment",
          "content" => content_fragment,
          "sequence" => fragment_sequence,
          "timestamp" => Time.now.to_f,
          "is_first" => fragment_sequence == 0
        }

        Monadic::Utils::ExtraLogger.log { "Fragment: sequence=#{fragment_sequence}, length=#{content_fragment.length}" }

        fragment_sequence += 1
        block&.call res
        texts << content_fragment
      end
    end

    read = lambda do |line|
      handle.call(JSON.parse(line))
    rescue JSON::ParserError
      Monadic::Utils::ExtraLogger.log { "[Ollama Streaming] Unreadable record skipped (#{line.bytesize} bytes)" }
    end

    body.each do |chunk|
      records.feed(chunk, &read)
    rescue StandardError => e
      Monadic::Utils::ExtraLogger.log { "[Ollama Streaming] Error: #{e.message}" }
      Monadic::Utils::ExtraLogger.log { "[Ollama Streaming] Backtrace: #{e.backtrace.first(5).join("\n")}" }
      # Connection dropped mid-stream — invalidate cached endpoint
      OllamaHelper.reset_endpoint_cache
    end
    records.finish(&read)

    if stream_error
      Monadic::Utils::ExtraLogger.log { "[Ollama Streaming] Error record: #{Monadic::Utils::ExtraLogger.error_body(stream_error)}" }
      return StreamRecords.error_reply("Ollama", stream_error, &block)
    end

    Monadic::Utils::ExtraLogger.log { "Total fragments processed: #{texts.length}\nTool calls accumulated: #{accumulated_tool_calls.length}" }

    # Handle tool calls if any were detected
    if accumulated_tool_calls.any?
      session[:call_depth_per_turn] = session[:call_depth_per_turn].to_i + 1

      if session[:call_depth_per_turn] > tool_round_limit(session, MAX_FUNC_CALLS)
        res = { "type" => "error", "content" => "ERROR: Maximum function call depth exceeded (#{tool_round_limit(session, MAX_FUNC_CALLS)})" }
        block&.call res
        return [res]
      end

      # Build context from current session messages for tool result
      # re-invocation, as the model reads them (a user message's attachments
      # described after its text, as in the request for the message).
      # In a later round of the turn, the rounds before it are there already.
      context_size = turn.context_size.to_i
      context = Array(obj["function_returns"]).dup
      if context.empty?
        context = [session[:messages].first]
        context += model_facing_context(session[:messages][1..].last(context_size)) if session[:messages].size > 1
      end

      # Add assistant message with tool_calls to context
      assistant_msg = { "role" => "assistant", "content" => texts.join("") }
      assistant_msg["tool_calls"] = accumulated_tool_calls.map do |tc|
        {
          "function" => {
            "name" => tc.dig("function", "name"),
            "arguments" => tc.dig("function", "arguments")
          }
        }
      end
      # The round's reasoning goes back with its calls (Ollama's tool use
      # with thinking models expects thinking, content and calls together).
      assistant_msg["thinking"] = thinking_texts.join("") unless thinking_texts.empty?
      context << assistant_msg

      # Carry this round's reasoning across the tool-call recursion (which
      # re-enters with a fresh local thinking_texts) so the final answer's
      # Thinking panel reflects the whole trace. Mirrors the DeepSeek/Grok fix.
      round_reasoning = thinking_texts.join("")
      unless round_reasoning.empty?
        acc = session[:ollama_reasoning].to_s
        acc += "\n\n" unless acc.empty?
        session[:ollama_reasoning] = acc + round_reasoning
      end

      return process_functions(app, session, accumulated_tool_calls, context, session[:call_depth_per_turn], &block)
    end

    result = texts.join("")
    thinking_result = thinking_texts.join("")

    if result && !result.empty?
      res = { "type" => "message", "content" => "DONE", "finish_reason" => finish_reason }
      block&.call res
      message = { "content" => result }
      # Merge reasoning accumulated across earlier tool rounds with this final
      # round's own trace, so the persistent Thinking panel survives tool use.
      accumulated = session[:ollama_reasoning].to_s
      merged = if accumulated.empty?
                 thinking_result
               elsif thinking_result.empty?
                 accumulated
               else
                 "#{accumulated}\n\n#{thinking_result}"
               end
      # Kept off the reply while the toggle is off (a model that thinks
      # regardless still returns its reasoning).
      message["reasoning_content"] = merged unless merged.strip.empty? || !show_thinking_enabled
      result = {
        "choices" => [{
          "message" => message,
          "finish_reason" => finish_reason
        }]
      }
      result["usage"] = usage if usage && !usage.empty?
      [result]
    else
      res = { "type" => "message", "content" => "DONE", "finish_reason" => "stop" }
      block&.call res
      [res]
    end
  end

  # A message of a tool round as Ollama reads it. The user's message (a
  # session message here) keeps what the work screen shows, and its images
  # where the model takes them;
  # the assistant's message keeps its reasoning and the tool calls it made, and each result
  # names its tool, or the model sees results of calls it never made and
  # makes them again.
  def tool_round_entry(msg, session, images: true)
    content = msg["content"] || msg["text"] || ""
    entry = { "role" => msg["role"], "content" => Monadic::Workbench::Observation.appended(content, observation_for(session, msg)) }
    if images && msg["role"] == "user" && msg["images"].is_a?(Array) && !msg["images"].empty?
      entry["images"] = msg["images"].filter_map { |img| img["data"].to_s.split(",")[1] }
    end
    if msg["role"] == "assistant"
      entry["thinking"] = msg["thinking"] if msg["thinking"]
      entry["tool_calls"] = msg["tool_calls"] if msg["tool_calls"]
    end
    entry["tool_name"] = msg["tool_name"] if msg["role"] == "tool" && msg["tool_name"]
    entry
  end

  def process_functions(app, session, tool_calls, context, call_depth, &block)
    obj = session[:parameters]

    res = { "type" => "wait", "content" => "<i class='fas fa-cogs'></i> CALLING FUNCTIONS" }
    block&.call res

    tool_images = []
    tool_calls.each_with_index do |tool_call, index|
      function_name = tool_call.dig("function", "name")
      next unless function_name

      record_tool_call(session, function_name)
      block&.call({ "type" => "tool_executing", "content" => function_name })

      arguments = read_arguments(function_name, tool_call.dig("function", "arguments"))

      # Ollama's tool calls carry no id: the look a result is (if any) is
      # known by one made here, kept beside the result and never sent.
      made_id = "call_#{SecureRandom.hex(6)}"
      result = run_tool_call(
        app, session, function_name, arguments, call_id: made_id,
        error_text: ->(e) { "ERROR: #{Monadic::Utils::ErrorFormatter.scrub_identifiers(e.message)}" }, &block
      )
      function_return = result.value
      tool_images.concat(result.images) if result.images
      returned = result.images ? result.without_private_keys : function_return
      context << {
        "role" => "tool",
        "tool_name" => function_name,
        "content" => returned.is_a?(Hash) || returned.is_a?(Array) ? JSON.generate(returned) : returned.to_s,
        "_look_call" => (made_id if !result.stop && function_return.is_a?(Monadic::Workbench::Look::Result))
      }.compact

      # An image was put on the work screen: the reply ends, and the calls
      # not run are answered as such.
      next unless (offered = take_offer(session))

      tool_calls.drop(index + 1).each do |skipped|
        context << { "role" => "tool", "tool_name" => skipped.dig("function", "name"),
                     "content" => Monadic::Workbench::Offered.not_executed }
      end
      obj["function_returns"] = context
      return Monadic::Workbench::Offer.end_reply(offered, &block)
    end

    # Images a tool made for the model (a screenshot) go with the results,
    # to a model that takes images.
    if tool_images.any? && supports_vision?(Monadic::TurnSettings.current(obj).model)
      images = tool_images.filter_map do |name|
        img = Monadic::Utils::ToolImageUtils.encode_image_for_api(name)
        { "data" => "data:#{img[:media_type]};base64,#{img[:base64_data]}" } if img
      end
      if images.any?
        context << { "role" => "user", "content" => "[Tool-generated image. Verify the visual output before presenting results.]",
                     "images" => images }
      end
    end

    obj["function_returns"] = context

    # Stop if repeated errors detected
    return stop_reply(session, &block) if should_stop_for_errors?(session)

    # The tool that takes the reply's text ended the reply.
    ended = Monadic::Utils::TtsTextExtractor.reply_ended(session, &block)
    return ended if ended

    sleep RETRY_DELAY
    api_request("tool", session, call_depth: call_depth, &block)
  end

  private

  # Whether the model can call tools, as Ollama reports it (/api/show);
  # without that report the model is taken to be able to.
  def supports_tools?(model_name)
    return true unless model_name.is_a?(String)
    caps = OllamaHelper.fetch_model_capabilities(model_name)
    # Tools are offered where the local server could not be asked, or
    # reports no capabilities.
    caps && caps[:reported] != false ? caps[:capabilities].include?("tools") : true
  end

  # Whether an Ollama model takes images (the vision capability).
  def supports_vision?(model_name)
    caps = model_name.is_a?(String) && OllamaHelper.fetch_model_capabilities(model_name)
    caps ? caps[:capabilities].include?("vision") : false
  end

  # Whether the local server says the model takes no images. Not so where
  # it could not be asked or reports no capabilities: the chat's images are
  # then sent as they are.
  def known_without_vision?(model_name)
    caps = model_name.is_a?(String) && OllamaHelper.fetch_model_capabilities(model_name)
    caps && caps[:reported] != false ? !caps[:capabilities].include?("vision") : false
  end

  # Detect whether an Ollama model supports the `think:true` parameter.
  # Primary source: Ollama's /api/show endpoint returns a `capabilities`
  # array per model (e.g. ["completion","vision","tools","thinking"]).
  # Fallback: if the API call fails, fall back to a name-based heuristic
  # so thinking-named models still work when Ollama is temporarily flaky.
  # The options of a chat request, of the turn's settings. A message that
  # names no temperature is sent with 0; Ollama reads the output limit as
  # num_predict, and without a limit none is sent.
  def chat_options(turn)
    options = { "temperature" => turn.temperature || 0.0 }
    options["num_predict"] = turn.max_tokens if turn.max_tokens
    context = OllamaHelper.context_for(turn.model)
    options["num_ctx"] = context if context
    options
  end

  # The `think` value of a request: true or false for a model that can
  # think, nil (not sent) for one that cannot. The model's thinking is
  # asked for only when the message says to show it: with no setting (the
  # toggle not on the page yet, a request from outside the page) it is off,
  # as the toggle starts.
  def think_parameter(turn)
    supports_thinking?(turn.model) ? turn.show_thinking == true : nil
  end

  def supports_thinking?(model_name)
    return false unless model_name.is_a?(String)
    caps = OllamaHelper.fetch_model_capabilities(model_name)
    return caps[:capabilities].include?("thinking") if caps
    # Fallback: name heuristic
    name = model_name.downcase
    name.include?("thinking") || name.include?("-r1") || name.include?("deepseek-r1")
  end

  # Translate Monadic Chat's OpenAI-style response_format into Ollama's
  # `format` parameter. Returns nil for unrecognized shapes so the caller
  # can skip setting `format` entirely rather than sending garbage.
  def translate_response_format_for_ollama(rf)
    rf = JSON.parse(rf) if rf.is_a?(String)
    return nil unless rf.is_a?(Hash)

    case rf["type"] || rf[:type]
    when "json_object"
      "json"
    when "json_schema"
      # OpenAI nests the schema under json_schema.schema
      schema = rf.dig("json_schema", "schema") || rf.dig(:json_schema, :schema)
      schema.is_a?(Hash) ? schema : nil
    else
      # Allow callers to pass a raw JSON Schema directly
      rf.is_a?(Hash) && (rf["type"] || rf[:type]) ? rf : nil
    end
  rescue JSON::ParserError => e
    Monadic::Utils::ExtraLogger.log { "[Ollama] translate_response_format_for_ollama: JSON parse failed: #{e.message}" }
    nil
  end

  def format_tools_for_ollama(tools_config)
    # Ollama uses OpenAI-compatible tool format
    return [] unless tools_config

    # Tools arrive from utils/websocket/app_data.rb as a JSON string (it calls
    # `.to_json` on the Array/Hash before sending them over the WebSocket).
    # Parse here so the case statement below can handle it as structured data.
    if tools_config.is_a?(String)
      return [] if tools_config.strip.empty?
      begin
        tools_config = JSON.parse(tools_config)
      rescue JSON::ParserError => e
        Monadic::Utils::ExtraLogger.log { "[Ollama] format_tools_for_ollama: JSON parse failed: #{e.message}" }
        return []
      end
    end

    tools = case tools_config
            when Array
              tools_config
            when Hash
              tools_config["function_declarations"] || []
            else
              []
            end

    tools.map do |tool|
      if tool.is_a?(Hash) && tool["type"] == "function" && tool["function"]
        # Already in OpenAI format — pass through
        tool
      elsif tool.is_a?(Hash) && tool["name"]
        # Claude/Gemini format — convert to OpenAI format
        {
          "type" => "function",
          "function" => {
            "name" => tool["name"],
            "description" => tool["description"] || "",
            "parameters" => tool["input_schema"] || tool["parameters"] || { "type" => "object", "properties" => {} }
          }
        }
      else
        nil
      end
    end.compact
  end
end

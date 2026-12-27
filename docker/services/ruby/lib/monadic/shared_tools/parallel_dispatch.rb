# frozen_string_literal: true

require 'json'
require 'timeout'

require_relative "../utils/gemini_request"
require_relative 'child_threads'
require_relative '../utils/model_spec'
require_relative '../workspace/request_context'
require_relative '../utils/provider_response'
require_relative 'deepseek_search'
require_relative 'mistral_search'

module MonadicSharedTools
  module ParallelDispatch
    include MonadicHelper

    MAX_PARALLEL_TASKS = 5
    DEFAULT_TIMEOUT = 120
    MAX_TIMEOUT = 300
    SUB_AGENT_MAX_TOKENS = 4096
    ANTHROPIC_API_VERSION = "2023-06-01"

    # Provider configuration for direct API calls (no tools in request body).
    # Grouped by API format family so sub-agents never trigger tool loops.
    PROVIDER_CONFIG = {
      "ClaudeHelper"     => { type: :anthropic,      websearch_strategy: :native_tool,
                               endpoint: "https://api.anthropic.com/v1/messages",
                               api_key_env: "ANTHROPIC_API_KEY" },
      "GeminiHelper"     => { type: :gemini,          websearch_strategy: :grounding,
                               endpoint: "https://generativelanguage.googleapis.com/v1beta",
                               api_key_env: "GEMINI_API_KEY" },
      "CohereHelper"     => { type: :cohere,          websearch_strategy: :tavily,
                               endpoint: "https://api.cohere.ai/v2/chat",
                               api_key_env: "COHERE_API_KEY" },
      "DeepSeekHelper"   => { type: :openai_compat,   websearch_strategy: :deepseek_search,
                               endpoint: "https://api.deepseek.com/chat/completions",
                               api_key_env: "DEEPSEEK_API_KEY" },
      "GrokHelper"       => { type: :openai_compat,   websearch_strategy: :responses_api,
                               endpoint: "https://api.x.ai/v1/chat/completions",
                               responses_endpoint: "https://api.x.ai/v1/responses",
                               api_key_env: "XAI_API_KEY" },
      "MistralHelper"    => { type: :openai_compat,   websearch_strategy: :mistral_search,
                               endpoint: "https://api.mistral.ai/v1/chat/completions",
                               api_key_env: "MISTRAL_API_KEY" },
      "MetaHelper"       => { type: :responses,       websearch_strategy: :responses_api,
                               endpoint: "https://api.meta.ai/v1/responses",
                               responses_endpoint: "https://api.meta.ai/v1/responses",
                               store: false,
                               api_key_env: "META_API_KEY" },
      "OpenAIHelper"     => { type: :openai_compat,   websearch_strategy: :responses_api,
                               endpoint: "https://api.openai.com/v1/chat/completions",
                               responses_endpoint: "https://api.openai.com/v1/responses",
                               api_key_env: "OPENAI_API_KEY" }
    }.freeze

    # Dispatch multiple independent sub-tasks to run in parallel.
    # Each sub-task runs as a separate text-only API call (no tools).
    # Results are collected and returned for the orchestrator to synthesize.
    #
    # @param tasks [Array<Hash>] Array of {id:, prompt:, context:?} objects (max 5)
    # @param timeout [Integer, nil] Per-task timeout in seconds (default: 120, max: 300)
    # @param session [Hash, nil] Injected by process_functions
    # @return [String] Formatted result for the model to synthesize
    def dispatch_parallel_tasks(tasks:, timeout: nil, websearch: nil, session: nil)
      # --- Guard: one dispatch per turn ---
      # Prevent infinite dispatch loops by allowing only one call per user turn.
      if session
        if session[:parallel_dispatch_called]
          return "ERROR: dispatch_parallel_tasks has already been called this turn. " \
                 "Synthesize the previous results instead of dispatching again. " \
                 "You may use other tools (e.g., run_code) if needed."
        end
        session[:parallel_dispatch_called] = true
      end

      # --- Input validation ---
      unless tasks.is_a?(Array) && !tasks.empty?
        return "ERROR: tasks parameter is required and must be a non-empty array"
      end

      if tasks.length > MAX_PARALLEL_TASKS
        return "ERROR: Maximum #{MAX_PARALLEL_TASKS} parallel tasks allowed, got #{tasks.length}"
      end

      tasks.each_with_index do |task, i|
        unless task.is_a?(Hash) && task["id"] && task["prompt"]
          return "ERROR: Task at index #{i} must have 'id' and 'prompt' fields"
        end
      end

      # --- Configuration ---
      # The subtasks go to the app's own provider, or nowhere.
      provider_cfg = resolve_provider_config
      return "ERROR: dispatch_parallel_tasks is not available for this app's provider" unless provider_cfg

      # The model and Web Search setting of the message being answered.
      turn = Monadic::TurnSettings.current(session&.dig(:parameters))
      model = turn.model
      unless model
        # Use provider-appropriate default from PROVIDER_CONFIG rather than hardcoding
        model = SystemDefaults.get_default_model(provider_cfg[:api_key_env]&.sub("_API_KEY", "")&.downcase)
      end
      timeout_val = [(timeout || DEFAULT_TIMEOUT), MAX_TIMEOUT].min

      # The subtasks search the web only when the call asks for it and the
      # message may search (the setting and the app, TurnSettings): a search
      # is sent at once (Tavily's, DeepSeek's and Mistral's are made before
      # the subtask runs), so it is never assumed.
      ws_enabled = turn.websearch == true && [true, "true"].include?(websearch)
      parent_ws_session_id = Thread.current[:websocket_session_id]
      provider_name = provider_cfg[:api_key_env].to_s.delete_suffix("_API_KEY").downcase
      unless Monadic::Utils::ModelSpec.provider_offered?(provider_name)
        return "ERROR: dispatch_parallel_tasks is not available for the provider '#{provider_name}'"
      end

      # --- Initial progress ---
      send_parallel_progress(
        "Dispatching #{tasks.length} parallel sub-agents...",
        parent_ws_session_id, tasks, 0
      )

      # --- Parallel execution ---
      results = []
      results_mutex = Mutex.new
      completed_count = 0
      completed_mutex = Mutex.new

      # Started and waited for inside one begin, so stopping this reply at any
      # point (even while the threads are being started) stops every one.
      threads = []
      waited = false
      begin
        tasks.each do |task|
          MonadicSharedTools::ChildThreads.spawn(threads, task) do |t|
            Thread.current.report_on_exception = false
            begin
              prompt = if t["context"]
                         "Context: #{t["context"]}\n\nTask: #{t["prompt"]}"
                       else
                         t["prompt"]
                       end

              text = Timeout.timeout(timeout_val) do
                sub_agent_api_call(model, prompt, provider_cfg, timeout_val, websearch: ws_enabled)
              end

              results_mutex.synchronize do
                results << { "id" => t["id"], "success" => true, "content" => text }
              end
            rescue Timeout::Error
              results_mutex.synchronize do
                results << { "id" => t["id"], "success" => false, "error" => "Timed out after #{timeout_val}s" }
              end
            rescue => e
              results_mutex.synchronize do
                results << { "id" => t["id"], "success" => false, "error" => e.message }
              end
            ensure
              # Not when stopped with the reply (Reset or Cancel): the page has moved on.
              unless Thread.current[:stopped_with_reply]
                completed_mutex.synchronize do
                  completed_count += 1
                  send_parallel_progress(
                    "Parallel tasks: #{completed_count}/#{tasks.length} completed",
                    parent_ws_session_id, tasks, completed_count
                  )
                end
              end
            end
          end
        end

        # Wait for all threads (with buffer beyond per-task timeout)
        threads.each { |t| t.join(timeout_val + 10) }
        waited = true
      ensure
        # Hung ones, and all of them when this reply itself is stopped (Reset
        # or Cancel kills the thread running it): none goes on by itself.
        MonadicSharedTools::ChildThreads.stop(threads, quiet: !waited)
      end

      # --- Build result ---
      succeeded = results.count { |r| r["success"] }
      results_json = JSON.pretty_generate({
        "success" => true,
        "total_tasks" => tasks.length,
        "succeeded" => succeeded,
        "results" => results
      })

      <<~RESULT
        PARALLEL TASKS COMPLETED. #{succeeded}/#{tasks.length} succeeded.

        Results:
        #{results_json}

        Synthesize these results into a coherent response for the user.
        Do NOT call dispatch_parallel_tasks again.
        You may use other tools (e.g., run_code) if needed to fulfill the user's request.
      RESULT
    end

    private

    # The provider API of the app, by its included helper module, or nil when
    # it is not one of those above: never another provider's.
    def resolve_provider_config
      ancestor_names = self.class.ancestors.map { |a| a.name.to_s }
      PROVIDER_CONFIG.each do |helper_name, config|
        return config if ancestor_names.any? { |a| a.end_with?(helper_name) }
      end
      nil
    end

    # Route API call to the appropriate method based on provider and websearch flag.
    def sub_agent_api_call(model, prompt, provider_cfg, timeout_secs, websearch: false)
      api_key = CONFIG[provider_cfg[:api_key_env]] if provider_cfg[:api_key_env]

      if websearch
        case provider_cfg[:websearch_strategy]
        when :responses_api
          responses_api_sub_call(provider_cfg[:responses_endpoint], api_key, model, prompt, timeout_secs,
                                 **provider_cfg.slice(:store))
        when :grounding
          gemini_websearch_sub_call(provider_cfg[:endpoint], api_key, model, prompt, timeout_secs)
        when :native_tool
          anthropic_websearch_sub_call(provider_cfg[:endpoint], api_key, model, prompt, timeout_secs)
        when :tavily
          enriched = tavily_prefetch_and_inject(prompt)
          standard_sub_call(provider_cfg, api_key, model, enriched, timeout_secs)
        when :deepseek_search
          enriched = deepseek_prefetch_and_inject(prompt, api_key)
          standard_sub_call(provider_cfg, api_key, model, enriched, timeout_secs)
        when :mistral_search
          enriched = mistral_prefetch_and_inject(prompt, api_key)
          standard_sub_call(provider_cfg, api_key, model, enriched, timeout_secs)
        else # fallback: provider that has no websearch path — call without enrichment
          standard_sub_call(provider_cfg, api_key, model, prompt, timeout_secs)
        end
      else
        standard_sub_call(provider_cfg, api_key, model, prompt, timeout_secs)
      end
    end

    # Standard (non-websearch) routing by provider type.
    def standard_sub_call(provider_cfg, api_key, model, prompt, timeout_secs)
      case provider_cfg[:type]
      when :anthropic
        anthropic_sub_call(provider_cfg[:endpoint], api_key, model, prompt, timeout_secs)
      when :gemini
        gemini_sub_call(provider_cfg[:endpoint], api_key, model, prompt, timeout_secs)
      when :cohere
        cohere_sub_call(provider_cfg[:endpoint], api_key, model, prompt, timeout_secs)
      when :responses
        responses_api_sub_call(provider_cfg[:endpoint], api_key, model, prompt, timeout_secs,
                               search: false, **provider_cfg.slice(:store))
      else # :openai_compat
        openai_compat_sub_call(provider_cfg[:endpoint], api_key, model, prompt, timeout_secs)
      end
    end

    # Sub-agents answer deterministically where the model takes a sampling
    # temperature: the catalog declares one for it (current OpenAI reasoning
    # models do not, and refuse anything but the default). top_p goes with it
    # because Mistral Large 4 refuses temperature 0 unless top_p is 1.
    def sub_call_sampling(model)
      return {} unless Monadic::Utils::ModelSpec.get_model_property(model, "temperature")

      { "temperature" => 0.0, "top_p" => 1.0 }
    end

    def sub_call_error(parsed, status)
      message = Monadic::Utils::ProviderResponse.error_message(parsed)
      "API error: #{message.to_s.empty? ? status : message}"
    end

    # OpenAI-compatible chat completions (OpenAI, DeepSeek, Grok, Mistral)
    def openai_compat_sub_call(endpoint, api_key, model, prompt, timeout_secs)
      headers = {
        "Content-Type" => "application/json",
        "Authorization" => "Bearer #{api_key}"
      }
      body = {
        "model" => model,
        "messages" => [{ "role" => "user", "content" => prompt }]
      }.merge(sub_call_sampling(model))
      # OpenAI newer models use max_completion_tokens; others use max_tokens
      if endpoint.include?("api.openai.com")
        body["max_completion_tokens"] = SUB_AGENT_MAX_TOKENS
      else
        body["max_tokens"] = SUB_AGENT_MAX_TOKENS
      end
      res = HTTP.headers(headers)
                .timeout(write: timeout_secs, connect: 10, read: timeout_secs)
                .post(endpoint, json: body)
      parsed = JSON.parse(res.body.to_s)
      raise sub_call_error(parsed, res.status) if parsed["error"] || res.status >= 400
      Monadic::Utils::ProviderResponse.message_text(parsed.dig("choices", 0, "message", "content")).to_s
    end

    # Anthropic Messages API
    def anthropic_sub_call(endpoint, api_key, model, prompt, timeout_secs)
      headers = {
        "Content-Type" => "application/json",
        "x-api-key" => api_key,
        "anthropic-version" => ANTHROPIC_API_VERSION
      }
      body = {
        "model" => model,
        "messages" => [{ "role" => "user", "content" => prompt }],
        "max_tokens" => SUB_AGENT_MAX_TOKENS
      }
      # Claude 4.7+ refuses temperature altogether.
      body["temperature"] = 0.0 unless Monadic::Utils::ModelSpec.rejects_sampling_params?(model)
      res = HTTP.headers(headers)
                .timeout(write: timeout_secs, connect: 10, read: timeout_secs)
                .post(endpoint, json: body)
      parsed = JSON.parse(res.body.to_s)
      raise sub_call_error(parsed, res.status) if parsed["error"] || res.status >= 400

      Monadic::Utils::ProviderResponse.claude_text(parsed["content"]).to_s
    end

    # Google Gemini GenerateContent API
    def gemini_sub_call(endpoint, api_key, model, prompt, timeout_secs)
      target_uri = "#{endpoint}/models/#{model}:generateContent"
      body = {
        "contents" => [{ "role" => "user", "parts" => [{ "text" => prompt }] }],
        "generationConfig" => { "temperature" => 0.0, "maxOutputTokens" => SUB_AGENT_MAX_TOKENS }
      }
      res = HTTP.headers("Content-Type" => "application/json", "x-goog-api-key" => api_key)
                .timeout(write: timeout_secs, connect: 10, read: timeout_secs)
                .post(target_uri, json: Monadic::Utils::GeminiRequest.without_storage(body))
      parsed = JSON.parse(res.body.to_s)
      raise sub_call_error(parsed, res.status) if parsed["error"] || res.status >= 400
      parsed.dig("candidates", 0, "content", "parts", 0, "text") || ""
    end

    # Cohere v2 Chat API
    def cohere_sub_call(endpoint, api_key, model, prompt, timeout_secs)
      headers = {
        "Content-Type" => "application/json",
        "Authorization" => "Bearer #{api_key}"
      }
      is_reasoning = model.to_s.include?("reasoning") || model.to_s.include?("thinking")
      body = {
        "model" => model,
        "messages" => [{ "role" => "user", "content" => prompt }]
      }
      # Reasoning models require thinking parameter and don't support temperature
      if is_reasoning
        body["thinking"] = { "type" => "enabled" }
      else
        body["temperature"] = 0.0
      end
      res = HTTP.headers(headers)
                .timeout(write: timeout_secs, connect: 10, read: timeout_secs)
                .post(endpoint, json: body)
      parsed = JSON.parse(res.body.to_s)
      raise "API error: #{parsed["message"] || res.status}" if res.status >= 400
      # Extract text content — reasoning models return [thinking, text] blocks
      content = parsed.dig("message", "content")
      return "" unless content.is_a?(Array)
      text_items = content.select { |item| item["type"] == "text" }
      return text_items.map { |item| item["text"] }.join("\n") if text_items.any?
      # Fallback: extract thinking content if no text blocks
      thinking_items = content.select { |item| item["type"] == "thinking" }
      thinking_items.map { |item| item["thinking"] }.compact.join("\n")
    end

    # OpenAI/Grok/Meta Responses API, with the web_search tool to search.
    def responses_api_sub_call(endpoint, api_key, model, prompt, timeout_secs, search: true, store: nil)
      headers = {
        "Content-Type" => "application/json",
        "Authorization" => "Bearer #{api_key}"
      }
      body = {
        "model" => model,
        "input" => prompt
      }
      body["tools"] = [{ "type" => "web_search" }] if search
      body["store"] = store unless store.nil?
      res = HTTP.headers(headers)
                .timeout(write: timeout_secs, connect: 10, read: timeout_secs)
                .post(endpoint, json: body)
      parsed = JSON.parse(res.body.to_s)
      if parsed["error"] || res.status >= 400
        err = parsed["error"]
        msg = err.is_a?(Hash) ? (err["message"] || err.to_s) : (err || res.status)
        raise "API error: #{msg}"
      end

      # Extract text from Responses API output format
      output = parsed["output"] || []
      output.select { |item| item["type"] == "message" }
            .flat_map { |item| Array(item["content"]) }
            .select { |c| c["type"] == "output_text" }
            .map { |c| c["text"] }
            .join
    end

    # Gemini with google_search grounding tool.
    def gemini_websearch_sub_call(endpoint, api_key, model, prompt, timeout_secs)
      target_uri = "#{endpoint}/models/#{model}:generateContent"
      body = {
        "contents" => [{ "role" => "user", "parts" => [{ "text" => prompt }] }],
        "tools" => [{ "google_search" => {} }],
        "generationConfig" => { "temperature" => 0.0, "maxOutputTokens" => SUB_AGENT_MAX_TOKENS }
      }
      res = HTTP.headers("Content-Type" => "application/json", "x-goog-api-key" => api_key)
                .timeout(write: timeout_secs, connect: 10, read: timeout_secs)
                .post(target_uri, json: Monadic::Utils::GeminiRequest.without_storage(body))
      parsed = JSON.parse(res.body.to_s)
      raise sub_call_error(parsed, res.status) if parsed["error"] || res.status >= 400
      parsed.dig("candidates", 0, "content", "parts", 0, "text") || ""
    end

    # Anthropic Messages API with web_search_20250305 server-side tool.
    def anthropic_websearch_sub_call(endpoint, api_key, model, prompt, timeout_secs)
      headers = {
        "Content-Type" => "application/json",
        "x-api-key" => api_key,
        "anthropic-version" => ANTHROPIC_API_VERSION
      }
      body = {
        "model" => model,
        "messages" => [{ "role" => "user", "content" => prompt }],
        "max_tokens" => SUB_AGENT_MAX_TOKENS,
        "tools" => [{ "type" => "web_search_20250305", "name" => "web_search", "max_uses" => 5 }]
      }
      body["temperature"] = 0.0 unless Monadic::Utils::ModelSpec.rejects_sampling_params?(model)
      res = HTTP.headers(headers)
                .timeout(write: timeout_secs, connect: 10, read: timeout_secs)
                .post(endpoint, json: body)
      parsed = JSON.parse(res.body.to_s)
      raise sub_call_error(parsed, res.status) if parsed["error"] || res.status >= 400

      # Extract only text blocks (skip web_search_tool_result blocks)
      content = parsed["content"]
      return "" unless content.is_a?(Array)
      text_blocks = content.select { |c| c["type"] == "text" }
      text_blocks.map { |c| c["text"] }.join("\n")
    end

    # Prefetch Tavily search results and inject into prompt.
    # Raises RuntimeError if TAVILY_API_KEY is not configured.
    def tavily_prefetch_and_inject(prompt)
      api_key = CONFIG["TAVILY_API_KEY"]
      raise "TAVILY_API_KEY is not configured. Web search requires a Tavily API key for this provider." if api_key.nil? || api_key.empty?

      headers = {
        "Content-Type" => "application/json",
        "Authorization" => "Bearer #{api_key}"
      }
      body = {
        "query" => prompt.slice(0, 400),
        "search_depth" => "basic",
        "max_results" => 3,
        "include_answer" => false,
        "include_raw_content" => false,
        "include_images" => false
      }

      begin
        res = HTTP.headers(headers)
                  .timeout(connect: 10, write: 15, read: 15)
                  .post("https://api.tavily.com/search", json: body)
        parsed = JSON.parse(res.body.to_s)
        results = parsed["results"]
        return prompt unless results.is_a?(Array)

        with_search_results(prompt, results.map { |r| [r["title"], r["url"], r["content"]] })
      rescue StandardError
        # Tavily API error — fall back to original prompt
        prompt
      end
    end

    # Prefetch DeepSeek search results (DeepSeek's Search API, with the
    # chat's DeepSeek key) and inject them into the prompt; the prompt as it
    # is when the search fails or finds nothing.
    def deepseek_prefetch_and_inject(prompt, api_key)
      query = prompt.to_s.gsub(/\s+/, " ").strip.slice(0, Monadic::SharedTools::DeepSeekSearch::MAX_QUERY_LENGTH)
      found = Monadic::SharedTools::DeepSeekSearch.search(query: query, count: 3, api_key: api_key)
      return prompt if found.key?("error")

      with_search_results(prompt, found["results"].map { |r| [r["title"], r["url"], r["summary"]] })
    rescue StandardError
      prompt
    end

    # Prefetch an answer from Mistral's web search (the Conversations API,
    # with the chat's Mistral key) for the start of the prompt, and inject it
    # with its sources into the prompt; the prompt as it is when the search
    # fails or finds nothing.
    def mistral_prefetch_and_inject(prompt, api_key)
      query = prompt.to_s.gsub(/\s+/, " ").strip.slice(0, Monadic::SharedTools::MistralSearch::PREFETCH_QUERY_LENGTH)
      found = Monadic::SharedTools::MistralSearch.search(query: query, api_key: api_key)
      return prompt if found.key?("error")

      results = []
      results << ["Answer from the search", nil, found["answer"]] unless found["answer"].to_s.empty?
      results.concat(found["sources"].map { |s| [s["title"], s["url"], nil] })
      with_search_results(prompt, results)
    rescue StandardError
      prompt
    end

    # The prompt with search results ([title, url, text] each, url or text
    # nil when there is none) before it.
    def with_search_results(prompt, results)
      return prompt if results.empty?

      search_block = results.map do |title, url, text|
        ["### #{title}", ("URL: #{url}" if url), text].compact.join("\n")
      end.join("\n\n")

      "=== Web Search Results ===\n#{search_block}\n=== End Search Results ===\n\n#{prompt}"
    end

    # Send progress update to the WebSocket for temp card display.
    def send_parallel_progress(message, ws_session_id, tasks, completed)
      return unless defined?(WebSocketHelper) && WebSocketHelper.respond_to?(:send_progress_fragment)

      task_names = tasks.map { |t| t["id"] }
      fragment = {
        "type" => "wait",
        "content" => message,
        "source" => "ParallelDispatch",
        "parallel_progress" => {
          "completed" => completed,
          "total" => tasks.length,
          "task_names" => task_names
        },
        "step_progress" => {
          "mode" => "parallel",
          "current" => completed,
          "total" => tasks.length,
          "steps" => task_names
        }
      }
      WebSocketHelper.send_progress_fragment(fragment, ws_session_id)
    rescue StandardError
      # Progress reporting is best-effort; don't fail the dispatch
    end
  end
end

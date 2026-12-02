require_relative "../utils/system_defaults"
require_relative "../second_opinion/evaluator"
require_relative '../utils/privacy/outbound'
require_relative '../utils/privacy/words'
require_relative '../utils/error_formatter'
require_relative '../utils/extra_logger'

module SecondOpinionAgent

  SECOND_OPINION_TIMEOUT = 130    # seconds per provider thread
  FORCE_STOP_DEPTH = 99_999      # Exceeds any MAX_FUNC_CALLS to prevent further tool calls
  # The words hidden for every provider of parallel_second_opinions, given
  # to each of its threads.
  WORDS_KEY = :monadic_second_opinion_words
  HiddenWords = Struct.new(:table, :snapshot, :query, :response)

  PROVIDER_API_KEYS = {
    "openai" => "OPENAI_API_KEY",
    "claude" => "ANTHROPIC_API_KEY",
    "gemini" => "GEMINI_API_KEY",
    "cohere" => "COHERE_API_KEY",
    "mistral" => "MISTRAL_API_KEY",
    "grok" => "XAI_API_KEY",
    "deepseek" => "DEEPSEEK_API_KEY"
  }.freeze

  def parallel_second_opinions(user_query: "", agent_response: "", providers: [], session: nil)
    # Validate providers parameter
    unless providers.is_a?(Array) && providers.length >= 2
      return "Error: `providers` must be an array with at least 2 provider names."
    end
    if providers.length > 5
      return "Error: `providers` must have at most 5 provider names."
    end

    # Normalize provider names and check API key availability
    available = []
    skipped = []
    providers.each do |p|
      normalized = normalize_provider_name(p.to_s)
      if !Monadic::Utils::ModelSpec.provider_offered?(normalized)
        skipped << p.to_s
      elsif normalized == "ollama"
        # Ollama doesn't use API keys; use cached endpoint probe to avoid blocking I/O
        if defined?(OllamaHelper) && OllamaHelper.instance_variable_get(:@cached_endpoint)
          available << normalized
        else
          skipped << p.to_s
        end
      else
        env_key = PROVIDER_API_KEYS[normalized]
        if env_key && (defined?(CONFIG) ? CONFIG[env_key] : ENV[env_key])
          available << normalized
        else
          skipped << p.to_s
        end
      end
    end

    if available.length < 2
      return "Error: At least 2 providers must be available. Skipped (not offered or no API key): #{skipped.join(', ')}"
    end

    # A chat with a word table: the words are hidden once, here, for every
    # provider asked (each thread is given them below).
    begin
      words = second_opinion_words(user_query, agent_response, session)
    rescue Monadic::Utils::Privacy::Outbound::Refused => e
      return "Error: the second opinions were not requested: #{e.message}."
    end

    # Capture WebSocket session ID from current thread for progress reporting
    ws_session_id = Thread.current[:websocket_session_id]

    # Send initial progress
    send_multi_provider_progress(
      "Querying #{available.length} providers...",
      ws_session_id, available, []
    )

    # Parallel execution
    results = []
    results_mutex = Mutex.new
    completed = []
    completed_mutex = Mutex.new

    threads = available.map do |provider_name|
      Thread.new(provider_name) do |pname|
        begin
          Thread.current[WORDS_KEY] = words
          result = second_opinion_agent(
            user_query: user_query,
            agent_response: agent_response,
            provider: pname,
            session: session
          )
          results_mutex.synchronize { results << { provider: pname, result: result } }
        rescue => e
          results_mutex.synchronize do
            results << { provider: pname, result: { comments: "Error: #{e.message}", validity: "error", model: pname } }
          end
        ensure
          count = completed_mutex.synchronize do
            completed << pname
            completed.length
          end
          send_multi_provider_progress(
            "Querying providers: #{count}/#{available.length} completed",
            ws_session_id, available, completed
          )
        end
      end
    end

    # Wait for all threads with timeout, then kill any hung threads
    threads.each { |t| t.join(SECOND_OPINION_TIMEOUT) }
    threads.each { |t| t.kill if t.alive? }

    # Force-stop further tool calls
    session[:call_depth_per_turn] = FORCE_STOP_DEPTH if session.respond_to?(:key?) && session.respond_to?(:[]=)

    # Format and return results
    format_parallel_opinions(results, skipped)
  end

  def second_opinion_agent(user_query: "", agent_response: "", provider: nil, model: nil, session: nil)
    target_provider, target_model = determine_provider_and_model(provider, model)
    refused = Monadic::SecondOpinion::Evaluator.refusal(target_provider, target_model)
    return refused if refused

    helper = get_provider_helper(target_provider)

    # A chat with a word table hides its words with it (the words given by
    # parallel_second_opinions, or hidden here), so that the second-opinion
    # provider does not see them. Refused when the chat's session is not
    # there (see Privacy::Outbound).
    begin
      words = Thread.current[WORDS_KEY] || second_opinion_words(user_query, agent_response, session)
      Monadic::Utils::Privacy::Outbound.chat_session!(session) unless words
    rescue Monadic::Utils::Privacy::Outbound::Refused => e
      return { comments: "Error: the second opinion was not requested: #{e.message}.", validity: "error", model: "none" }
    end

    configure = respond_to?(:configure_reasoning_params) ? ->(parameters, m) { configure_reasoning_params(parameters, m) } : nil
    Monadic::SecondOpinion::Evaluator.opinion(
      provider: target_provider, model: target_model,
      query: words ? words.query : user_query, response: words ? words.response : agent_response,
      session: session, snapshot: words&.snapshot, helper: helper, configure: configure,
      temperature: Monadic::SecondOpinion::Evaluator::CLIENT_TEMPERATURE
    )
  end

  # The evaluator's identity is part of the comments text (Evaluator).
  def append_evaluator_line(comments, provider, model)
    Monadic::SecondOpinion::Evaluator.evaluator_line(comments, provider, model)
  end

  private

  # The query and response of a chat that hides its words with a word table
  # (Privacy::Words), hidden with one snapshot of the table, or nil for a
  # chat without one. They are the model's, written with the placeholders of
  # the request it answered: put back with that request's words first (a
  # placeholder it was not given stays as it is), then hidden as text.
  def second_opinion_words(user_query, agent_response, session)
    words = Monadic::Utils::Privacy::Words
    table = words.table(session)
    return nil unless table

    snapshot, (query, response) = words.hide_texts(table, [user_query, agent_response].map { |text| words.put_back(text.to_s) })
    HiddenWords.new(table, snapshot, query, response)
  end

  def normalize_provider_name(name)
    Monadic::SecondOpinion::Evaluator.normalized_name(name)
  end

  def format_parallel_opinions(results, skipped)
    output = "## Multi-Provider Verification Results\n\n"
    results.each do |entry|
      r = entry[:result]
      output += "### #{entry[:provider].capitalize} (#{r[:model]})\n"
      output += "**Validity:** #{r[:validity]}\n\n"
      output += "#{r[:comments]}\n\n---\n\n"
    end
    unless skipped.empty?
      output += "_Skipped (API key not configured): #{skipped.join(', ')}_\n\n"
    end
    output += "Do NOT call any more tools. Synthesize the above results for the user."
    output
  end

  def send_multi_provider_progress(message, ws_session_id, providers, completed)
    return unless defined?(WebSocketHelper) && WebSocketHelper.respond_to?(:send_progress_fragment)

    provider_labels = providers.map(&:capitalize)
    fragment = {
      "type" => "wait",
      "content" => message,
      "source" => "MultiProviderVerification",
      "parallel_progress" => {
        "completed" => completed.length,
        "total" => providers.length,
        "task_names" => provider_labels
      },
      "step_progress" => {
        "mode" => "parallel",
        "current" => completed.length,
        "total" => providers.length,
        "steps" => provider_labels
      }
    }
    WebSocketHelper.send_progress_fragment(fragment, ws_session_id)
  rescue StandardError
    # Progress reporting is best-effort; don't fail the dispatch
  end

  def determine_provider_and_model(provider, model)
    Monadic::SecondOpinion::Evaluator.provider_and_model(provider, model)
  end

  def get_provider_helper(provider)
    Monadic::SecondOpinion::Evaluator.helper_for(provider)
  end
end

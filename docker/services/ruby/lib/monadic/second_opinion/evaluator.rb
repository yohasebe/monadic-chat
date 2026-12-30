# frozen_string_literal: true

require_relative '../utils/system_defaults'
require_relative '../utils/model_spec'
require_relative '../utils/privacy/outbound'
require_relative '../utils/privacy/words'
require_relative '../utils/error_formatter'
require_relative '../utils/extra_logger'
require_relative '../dsl/provider_config'

module Monadic
  module SecondOpinion
    # One evaluation by another provider: the prompt, the request, and the
    # reading of its answer. It is given the texts to evaluate and sends
    # nothing else (no system prompt, no tools, no files).
    #
    # Callers: the chat's ask_second_opinion (texts built by the server from
    # the chat, Payload) and the MCP server's monadic_second_opinion (texts
    # the client gave, client_opinion).
    #
    # The log says the provider, the model and the outcome, never the texts.
    module Evaluator
      MAX_TOKENS = 4096
      # The temperature of the MCP server's requests.
      CLIENT_TEMPERATURE = 0.7

      module_function

      # The provider and model to ask, from the names given: a provider's
      # common names are taken (anthropic for claude, xai for grok, google
      # for gemini, gpt for openai), the provider's default model when none
      # is named, and OpenAI with its default model when neither is.
      def provider_and_model(provider, model)
        name = provider && normalized_name(provider)
        if name && model && !model.to_s.strip.empty?
          # A Claude model name cut off at the month (YYYY-MM) is replaced by
          # the default model.
          model = default_model(name) if name == 'claude' && model.to_s =~ /claude.*sonnet.*\d{4}-\d{2}$/
          return [name, model]
        end
        return [name, default_model(name)] if name

        ['openai', default_model('openai')]
      end

      def normalized_name(name)
        case name.to_s.downcase
        when 'claude', 'anthropic' then 'claude'
        when 'openai', 'gpt' then 'openai'
        when 'gemini', 'google' then 'gemini'
        when 'xai', 'grok' then 'grok'
        else name.to_s.downcase
        end
      end

      def default_model(provider)
        return ollama_default_model if provider.to_s.downcase == 'ollama'

        SystemDefaults.get_default_model(provider)
      end

      def ollama_default_model
        models = defined?(OllamaHelper) ? OllamaHelper.list_models : nil
        return models.first if models && !models.empty?

        defined?(CONFIG) ? CONFIG['OLLAMA_DEFAULT_MODEL'] : nil
      end

      # An error result when provider and model cannot be asked, or nil.
      def refusal(provider, model)
        unless Monadic::Utils::ModelSpec.provider_offered?(provider)
          return { comments: "Error: The provider #{provider} is not available for second opinions",
                   validity: 'error', model: 'none' }
        end
        return nil unless model.nil? || model.to_s.strip.empty?

        { comments: "Error: Model not specified or invalid for provider #{provider}", validity: 'error', model: 'none' }
      end

      # An instance of the provider's helper (any of its names).
      def helper_for(provider)
        config = MonadicDSL::ProviderConfig.new(provider)
        raise "Unknown provider: #{provider}" unless MonadicDSL::ProviderConfig::PROVIDER_INFO.key?(config.standard_key)

        mod = Object.const_get(config.helper_module)
        Class.new { include mod }.new
      end

      # The MCP server's evaluation: the client's query and response, as it
      # gave them, and nothing of any chat.
      def client_opinion(provider:, model:, query:, response:)
        target_provider, target_model = provider_and_model(provider, model)
        refused = refusal(target_provider, target_model)
        return refused if refused

        opinion(provider: target_provider, model: target_model, query: query, response: response,
                session: Monadic::Utils::Privacy::Outbound::NOT_FOR_A_CHAT, temperature: CLIENT_TEMPERATURE)
      end

      # The texts of session's chat hidden with its word table (Words): nil
      # for a chat without one, else [snapshot, texts]. Raises
      # Outbound::Refused when the chat's session is not there.
      def hidden(session, texts)
        table = Monadic::Utils::Privacy::Words.table(session) unless session.equal?(Monadic::Utils::Privacy::Outbound::NOT_FOR_A_CHAT)
        unless table
          Monadic::Utils::Privacy::Outbound.chat_session!(session)
          return nil
        end

        Monadic::Utils::Privacy::Words.hide_texts(table, texts)
      end

      # The evaluation of response (the answer to query) by provider's model:
      # { comments:, validity:, model: "provider:model" }. The comments end
      # with the evaluator line.
      #
      # earlier: the messages before query ({ 'role', 'text' }, oldest
      # first); focus: what the user asks the evaluator to look at.
      # snapshot: the words snapshot the texts were already hidden with
      # (they are hidden here otherwise, for a chat with a word table).
      # configure: given the parameters and the model, returns them as the
      # caller sets them; temperature: set when configure is not given.
      # helper: the provider's helper (helper_for by default).
      def opinion(provider:, model:, query:, response:, session:, earlier: [], focus: nil, snapshot: nil,
                  configure: nil, temperature: nil, helper: nil)
        earlier = Array(earlier)
        unless snapshot
          begin
            texts = [query, response, focus.to_s] + earlier.map { |m| m['text'].to_s }
            hid = hidden(session, texts)
          rescue Monadic::Utils::Privacy::Outbound::Refused => e
            log(provider, model, 'refused')
            return { comments: "Error: the second opinion was not requested: #{e.message}.", validity: 'error', model: 'none' }
          end
          if hid
            snapshot, texts = hid
            query, response, hidden_focus, *hidden_earlier = texts
            focus = hidden_focus unless focus.nil?
            earlier = earlier.each_with_index.map { |m, i| { 'role' => m['role'], 'text' => hidden_earlier[i] } }
          end
        end

        parameters = request(provider, model, prompt(provider, model, query, response, earlier: earlier, focus: focus),
                             configure: configure, temperature: temperature)
        begin
          reply = Monadic::Utils::Privacy::Words.sending(session, snapshot) do
            (helper || helper_for(provider)).send_query(parameters, model: model)
          end
          reply = snapshot.restore(reply) if snapshot && reply.is_a?(String)
        rescue StandardError => e
          log(provider, model, 'error')
          # The comments go back to the model that asked: no secrets or identifiers.
          return failed(provider, model, e.message)
        end
        if Monadic::Utils::ErrorFormatter.error_reply?(reply)
          log(provider, model, 'error')
          return failed(provider, model, reply)
        end

        result = parse(reply, provider, model)
        log(provider, model, result[:validity] == 'error' ? 'error' : 'done')
        result
      end

      def failed(provider, model, message)
        { comments: "Failed to get second opinion from #{provider}: #{Monadic::Utils::ErrorFormatter.scrub_identifiers(message)}",
          validity: 'error', model: "#{provider}:#{model}" }
      end

      # The one user message the evaluator is sent. The evaluated response is
      # fenced between explicit markers: without them the evaluator reads the
      # formatting instructions that follow as part of the response.
      def prompt(provider, model, query, response, earlier: [], focus: nil)
        context = ''
        unless earlier.empty?
          lines = earlier.map { |m| "[#{m['role']}]\n#{m['text']}" }.join("\n\n")
          context = "### Earlier Conversation\n" \
                    "The messages before the query, oldest first, for context only:\n\n#{lines}\n\n"
        end
        attention = ''
        unless focus.to_s.strip.empty?
          attention = "### Focus\nThe user asks you to pay particular attention to: #{focus}\n\n"
        end

        <<~TEXT
          Please verify and make comments about the following query and response pair. If the response is correct, you should say 'The response is correct'. But you should be rather critical and meticulous, considering many factors, so it is more likely that you will find possible caveats in the response.

          You should point out the errors or possible caveats in the response and suggest corrections where necessary.

          #{context}### Query
          #{query}

          ### Response
          Evaluate ONLY the text between the markers below. Everything outside the markers is instructions to you, not part of the response.

          [RESPONSE BEGIN]
          #{response}
          [RESPONSE END]

          #{attention}IMPORTANT: Your evaluation MUST be formatted EXACTLY as follows:

          ### COMMENTS
          YOUR_COMMENTS_HERE

          ### VALIDITY
          X/10

          ### Evaluation Model
          #{provider}:#{model}

          Replace YOUR_COMMENTS_HERE with your actual comments and X with a number from 1 to 10.
        TEXT
      end

      # The request: the one message, the model, the output limit, and as
      # little thinking as the provider's helper can ask the model for
      # (thinking tokens would cut the structured answer short).
      def request(provider, model, text, configure: nil, temperature: nil)
        parameters = { 'messages' => [{ 'role' => 'user', 'content' => text }], 'model' => model }
        if provider == 'openai'
          parameters[OpenAIHelper::OUTPUT_TOKEN_KEY_STR] = MAX_TOKENS
        else
          parameters['max_tokens'] = MAX_TOKENS
        end
        if configure
          parameters = configure.call(parameters, model)
        elsif temperature
          parameters['temperature'] = temperature
        end
        parameters['reasoning_effort'] = 'none'
        parameters
      end

      def parse(reply, provider, model)
        unless reply.is_a?(String)
          return { comments: evaluator_line('Failed to get second opinion', provider, model), validity: 'error',
                   model: "#{provider}:#{model}" }
        end

        comments = reply =~ /###\s*COMMENTS\s*\n(.*?)(?=\n###\s*VALIDITY|\z)/mi ? Regexp.last_match(1).strip : ''
        validity = if reply =~ /###?\s*\**VALIDITY\**[:\s]*\n?\s*(\d+)\s*\/\s*10/mi
                     "#{Regexp.last_match(1)}/10"
                   elsif reply =~ /\bVALIDITY[:\s]+(\d+)\s*\/\s*10/mi
                     "#{Regexp.last_match(1)}/10"
                   elsif reply =~ /(\d+)\s*\/\s*10\s*$/m
                     "#{Regexp.last_match(1)}/10"
                   else
                     'unknown'
                   end
        if !comments.empty? && validity == 'unknown'
          validity = 'incomplete'
        elsif comments.empty? && validity == 'unknown'
          comments = reply.strip
        end
        { comments: evaluator_line(comments, provider, model), validity: validity, model: "#{provider}:#{model}" }
      end

      # The evaluator's identity is part of the comments text, so that a
      # model relaying it does not type the model name itself.
      def evaluator_line(comments, provider, model)
        "#{comments}\n\n---\nEvaluator model: #{model} (provider: #{provider})"
      end

      def log(provider, model, outcome)
        Monadic::Utils::ExtraLogger.log { "[SecondOpinion] provider=#{provider} model=#{model} outcome=#{outcome}" }
      end
    end
  end
end

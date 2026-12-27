# frozen_string_literal: true

require_relative "secret_redactor"

module Monadic
  module Utils
    # Unified error formatting for all providers
    class ErrorFormatter
      # Error categories
      API_KEY_ERROR = "Configuration Error"
      API_ERROR = "API Error"
      NETWORK_ERROR = "Network Error"
      TIMEOUT_ERROR = "Timeout Error"
      PARSING_ERROR = "Parsing Error"
      VALIDATION_ERROR = "Validation Error"
      TOOL_ERROR = "Tool Execution Error"
      UNKNOWN_ERROR = "Unknown Error"

      # Credentials and account identifiers that providers embed in their error text. These
      # reach the chat, are saved with the conversation, and travel with any
      # export — so they are replaced before the message leaves the server.
      # Each provider names something different, which is why this lives in one
      # place: xAI names the team UUID, Google the project number, OpenAI the
      # organization, and several APIs attach a request id.
      IDENTIFIER_PATTERNS = [
        # Header/hash renderings and URL query values, including short opaque
        # credentials. Keep the label/delimiter so the error stays readable.
        /\b(?:x-goog-api-key|authorization)["']?\s*(?:=>|:|=)\s*["']?(?:Bearer[ \t]+)?+\K[^\s"'<>;,}\]\[]+/i,
        /[?&](?:key|api_key)=\K[^\s&#"'<>\\)\]}\[]+/i,
        /\bBearer[ \t]+\K[A-Za-z0-9._~+\/-]{16,}=*/i,
        /\bAIza[A-Za-z0-9_-]{16,}/,
        /\bsk-[A-Za-z0-9_-]{16,}/,
        /\bxai-[A-Za-z0-9_-]{16,}/,
        /\bLLM_\d{6,}_[A-Za-z0-9_-]{8,}/,

        /\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/,             # UUID (xAI team, Azure ids)
        /\borg-[A-Za-z0-9]{8,}/,                      # OpenAI organization
        /\bproj_[A-Za-z0-9]{8,}/,                     # OpenAI project
        /\bre[qs]_[A-Za-z0-9]{8,}/,                   # request / response ids
        /\bprojects?[\/ ][0-9]{6,}/i,                 # Google Cloud project number
        /\buser-[A-Za-z0-9]{16,}/                     # OpenAI end-user id
      ].freeze

      REDACTION = "[redacted]"

      CATEGORIES = [API_KEY_ERROR, API_ERROR, NETWORK_ERROR, TIMEOUT_ERROR, PARSING_ERROR,
                    VALIDATION_ERROR, TOOL_ERROR, UNKNOWN_ERROR].freeze
      FORMATTED = /\A\[[^\]\n]+\] (?:#{CATEGORIES.map { |c| Regexp.escape(c) }.join('|')}): /

      class << self
        # Whether text is an error this formatter made (what a provider's
        # send_query returns instead of a reply).
        def formatted?(text)
          text.is_a?(String) && FORMATTED.match?(text)
        end

        # Whether what a send_query returned is an error rather than a reply:
        # one this formatter made, or an "ERROR:" line.
        def error_reply?(text)
          text.is_a?(String) && (text.start_with?("ERROR:", "Error:") || formatted?(text))
        end

        # Replace credentials and account identifiers in provider error text. Returns the input
        # unchanged when it carries none, so ordinary messages stay readable.
        def scrub_identifiers(text)
          return text if text.nil?

          IDENTIFIER_PATTERNS.reduce(SecretRedactor.redact(text.to_s)) { |acc, re| acc.gsub(re, REDACTION) }
        end

        # Format error with consistent structure
        # @param category [String] Error category (use constants above)
        # @param message [String] Error message
        # @param details [Hash] Optional details (provider, code, suggestion)
        # @return [String] Formatted error message
        def format(category:, message:, details: {})
          provider = details[:provider] || "System"
          code = details[:code]
          suggestion = details[:suggestion]
          
          # Formatted errors reach the browser, the model and saved chats.
          error_parts = ["[#{provider}] #{category}: #{scrub_identifiers(message.to_s)}"]
          error_parts << "Suggestion: #{suggestion}" if suggestion
          error_parts << "(Code: #{code})" if code
          
          error_parts.join(" ")
        end

        # Format API key missing error
        def api_key_error(provider:, env_var:)
          format(
            category: API_KEY_ERROR,
            message: "#{env_var} not found",
            details: {
              provider: provider,
              suggestion: "Please set #{env_var} in ~/monadic/config/env file"
            }
          )
        end

        # Format API response error
        def api_error(provider:, message:, code: nil)
          format(
            category: API_ERROR,
            message: message,
            details: {
              provider: provider,
              code: code
            }
          )
        end

        # Format network/timeout error
        def network_error(provider:, message:, timeout: false)
          category = timeout ? TIMEOUT_ERROR : NETWORK_ERROR
          format(
            category: category,
            message: message,
            details: {
              provider: provider,
              suggestion: timeout ? "Try increasing timeout or retry" : "Check network connection"
            }
          )
        end

        # Format parsing error
        def parsing_error(provider:, message:)
          format(
            category: PARSING_ERROR,
            message: message,
            details: {
              provider: provider,
              suggestion: "Check API response format"
            }
          )
        end

        # Format tool execution error (the result goes back to the model;
        # format replaces secrets and identifiers).
        def tool_error(provider:, tool_name:, message:)
          format(
            category: TOOL_ERROR,
            message: "#{tool_name}: #{message}",
            details: {
              provider: provider
            }
          )
        end

        # Format validation error
        def validation_error(provider:, message:)
          format(
            category: VALIDATION_ERROR,
            message: message,
            details: {
              provider: provider
            }
          )
        end

        # Format unknown/unexpected error
        def unknown_error(provider:, message:, include_backtrace: false, exception: nil)
          details = { provider: provider }
          
          if include_backtrace && exception
            message = "#{message}\n#{exception.class}: #{exception.message}\n#{exception.backtrace.first(3).join("\n")}"
          end
          
          format(
            category: UNKNOWN_ERROR,
            message: message,
            details: details
          )
        end
      end
    end
  end
end
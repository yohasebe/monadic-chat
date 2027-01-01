# frozen_string_literal: true

require "base64"
require "http"
require "json"
require_relative "gemini_request"
require_relative "model_spec"

module Monadic
  module Utils
    # Google's transcription models (stt_interactions in model_spec.js). They
    # answer over the Interactions API only: generateContent gives them an
    # empty text and no error.
    module GeminiTranscription
      ENDPOINT = "https://generativelanguage.googleapis.com/v1beta/interactions"
      # What the model takes; a container named otherwise goes as audio/<name>.
      MIME_TYPES = {
        "mp3" => "audio/mpeg", "mpeg" => "audio/mpeg", "mpga" => "audio/mpeg",
        "mp4" => "audio/m4a", "mp4a-latm" => "audio/m4a", "m4a" => "audio/m4a",
        "wave" => "audio/wav", "x-wav" => "audio/wav"
      }.freeze

      # The regions Google lists for the conversation languages; a language
      # it does not list is left to the model.
      LANGUAGE_CODES = {
        "af" => "af-ZA", "ar" => "ar-EG", "hy" => "hy-AM", "az" => "az-AZ", "be" => "be-BY", "bs" => "bs-BA",
        "bg" => "bg-BG", "ca" => "ca-ES", "zh" => "cmn-Hans-CN", "hr" => "hr-HR", "cs" => "cs-CZ", "da" => "da-DK",
        "nl" => "nl-NL", "en" => "en-US", "et" => "et-EE", "fi" => "fi-FI", "fr" => "fr-FR", "gl" => "gl-ES",
        "de" => "de-DE", "el" => "el-GR", "he" => "he-IL", "hi" => "hi-IN", "hu" => "hu-HU", "is" => "is-IS",
        "id" => "id-ID", "it" => "it-IT", "ja" => "ja-JP", "kn" => "kn-IN", "kk" => "kk-KZ", "ko" => "ko-KR",
        "lv" => "lv-LV", "lt" => "lt-LT", "mk" => "mk-MK", "ms" => "ms-MY", "mr" => "mr-IN", "ne" => "ne-NP",
        "no" => "nb-NO", "fa" => "fa-IR", "pl" => "pl-PL", "pt" => "pt-BR", "ro" => "ro-RO", "ru" => "ru-RU",
        "sr" => "sr-RS", "sk" => "sk-SK", "sl" => "sl-SI", "es" => "es-419", "sw" => "sw-KE", "sv" => "sv-SE",
        "tl" => "fil-PH", "th" => "th-TH", "tr" => "tr-TR", "uk" => "uk-UA", "vi" => "vi-VN"
      }.freeze
      CJK_CHAR = /[\u3040-\u309F\u30A0-\u30FF\u4E00-\u9FFF\u3000-\u303F\uFF01-\uFF60]/
      # The spaces Google puts between the words of Japanese and Chinese.
      WORD_SPACE = /(?<=#{CJK_CHAR}) +(?![A-Za-z])|(?<![A-Za-z]) +(?=#{CJK_CHAR})/

      module_function

      # Two pieces of one transcript: a space between words, none before what
      # closes or goes on with a word.
      def join(before, piece)
        return piece if before.empty?
        return before if piece.empty?

        spaced = !before.match?(/\s\z/) && !piece.match?(/\A[\s,.;:!?%)\]}'’”…]/) && !"#{before[-1]} #{piece[0]}".match?(WORD_SPACE)
        "#{before}#{" " if spaced}#{piece}"
      end

      def language_codes(lang_code)
        [LANGUAGE_CODES[lang_code.to_s]].compact
      end

      def tidy(text)
        text.gsub(WORD_SPACE, "").strip
      end

      def serves?(model)
        ModelSpec.get_model_property(model, "stt_interactions") == true
      end

      # Returns [text, nil] or [nil, message]. A connection that fails is
      # tried again `retries` times and then raises, as the callers expect.
      def transcribe(raw, format, model, api_key, lang_code, timeout:, retries: 0)
        response = begin
          HTTP.headers("Content-Type" => "application/json", "x-goog-api-key" => api_key)
              .timeout(**timeout)
              .post(ENDPOINT, json: request_body(raw, format, model, lang_code))
        rescue HTTP::Error
          raise unless retries.positive?

          retries -= 1
          sleep 1
          retry
        end
        body = begin
          JSON.parse(response.body.to_s)
        rescue JSON::ParserError
          {}
        end
        body = {} unless body.is_a?(Hash)
        # An interaction can fail in an answer of its own; that is not silence.
        return [text_of(body), nil] if response.status.success? && [nil, "completed"].include?(body["status"])

        [nil, "(#{response.status}): #{body.dig('error', 'message') || body['status'] || 'Unknown error'}"]
      end

      # The language is a hint: without one the model detects it.
      def request_body(raw, format, model, lang_code)
        name = format.to_s.downcase.delete_prefix("audio/")
        GeminiRequest.without_storage(
          "model" => model,
          "input" => [{ "type" => "audio", "data" => Base64.strict_encode64(raw), "mime_type" => MIME_TYPES[name] || "audio/#{name}" }],
          "generation_config" => { "transcription_config" => { "language_codes" => language_codes(lang_code) } }
        )
      end

      def text_of(body)
        tidy(Array(body["steps"]).flat_map { |step| Array(step["content"]) }.select { |part| part["type"] == "text" }
                  .map { |part| part["text"] }.join)
      end
    end
  end
end

# frozen_string_literal: true

require_relative "gemini_transcription"
require_relative "model_spec"

module Monadic
  module Utils
    # What each provider's streaming transcription says over its WebSocket.
    # The recording (RealtimeSttRecording) knows only the events:
    #   [:ready]          the session takes audio
    #   [:partial, text]  the transcript so far
    #   [:final, text]    the whole transcript
    #   [:turn_end]       the end of the audio was handled; text may follow
    #   [:error, message]
    module RealtimeSttWire
      def self.for(model)
        ModelSpec.stt_provider(model) == "gemini" ? Gemini : OpenAI
      end

      # The transcript of the connection being read.
      def self.new_transcript
        { partial: +"", heard: +"", interim: "" }
      end

      module OpenAI
        URL = "wss://api.openai.com/v1/realtime?intent=transcription"
        API_KEY = "OPENAI_API_KEY"
        SESSION_SECONDS = nil
        SILENCE_LIMIT = nil

        module_function

        def headers(api_key)
          { "Authorization" => "Bearer #{api_key}" }
        end

        def setup(model, lang)
          audio_input = {
            format: { type: "audio/pcm", rate: 24_000 },
            transcription: { model: model }.merge(ModelSpec.stt_language_param(model, lang)),
            noise_reduction: { type: "near_field" }
          }
          # gpt-realtime-whisper refuses the key; the others commit at every
          # short pause unless it is null.
          audio_input[:turn_detection] = nil unless model.to_s.start_with?("gpt-realtime-whisper")
          { type: "session.update", session: { type: "transcription", audio: { input: audio_input } } }
        end

        def start = nil

        def append(chunk)
          { type: "input_audio_buffer.append", audio: chunk }
        end

        def finish
          { type: "input_audio_buffer.commit" }
        end

        def events(transcript, payload)
          case payload["type"]
          when "session.updated" then [[:ready]]
          when "conversation.item.input_audio_transcription.delta"
            delta = payload["delta"].to_s
            return [] if delta.empty?

            transcript[:partial] << delta
            [[:partial, transcript[:partial].dup]]
          when "conversation.item.input_audio_transcription.completed"
            transcript[:partial].clear
            [[:final, payload["transcript"].to_s]]
          when "error"
            [[:error, (payload["error"] || {})["message"] || "unknown error"]]
          else []
          end
        end

        def text_of(_transcript) = ""

        def settled?(_transcript) = true
      end

      # The Live API. The recording is one activity, begun and ended by the
      # user's button; its text comes in finished pieces, each after interim
      # guesses at it.
      module Gemini
        URL = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        API_KEY = "GEMINI_API_KEY"
        RATE = 16_000
        # A session takes up to ten minutes of audio.
        SESSION_SECONDS = 9 * 60
        # Silence is not answered, not even with the end of the turn.
        SILENCE_LIMIT = 4

        module_function

        def headers(api_key)
          { "x-goog-api-key" => api_key }
        end

        def setup(model, lang)
          { setup: {
            model: "models/#{model}",
            generationConfig: { responseModalities: ["TEXT"] },
            inputAudioTranscription: { languageCodes: GeminiTranscription.language_codes(lang) },
            realtimeInputConfig: { automaticActivityDetection: { disabled: true } }
          } }
        end

        def start
          { realtimeInput: { activityStart: {} } }
        end

        def append(chunk)
          { realtimeInput: { audio: { data: chunk, mimeType: "audio/pcm;rate=#{RATE}" } } }
        end

        def finish
          { realtimeInput: { activityEnd: {} } }
        end

        def events(transcript, payload)
          return [[:error, payload.dig("error", "message") || "unknown error"]] if payload["error"].is_a?(Hash)

          found = []
          found << [:ready] if payload["setupComplete"]
          content = payload["serverContent"]
          return found unless content.is_a?(Hash)

          interim = content.dig("interimInputTranscription", "text").to_s
          piece = content.dig("inputTranscription", "text").to_s
          transcript[:interim] = interim unless interim.empty?
          unless piece.empty?
            transcript[:heard] = GeminiTranscription.join(transcript[:heard], piece)
            transcript[:interim] = ""
          end
          found << [:partial, text_of(transcript)] unless interim.empty? && piece.empty?
          found << [:turn_end] if content["turnComplete"] || content["generationComplete"]
          found
        end

        def text_of(transcript)
          GeminiTranscription.tidy(GeminiTranscription.join(transcript[:heard], transcript[:interim]))
        end

        # Whether every guess has its finished text.
        def settled?(transcript)
          transcript[:interim].empty?
        end
      end
    end
  end
end

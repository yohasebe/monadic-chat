# frozen_string_literal: true

require "http"
require "json"
require "tempfile"

module Monadic
  module Utils
    # Speech recognition by Meta (/v1/asr/transcribe): one recording, sent as
    # mono 16-bit WAV, the only form the service documents for a file.
    module MetaTranscription
      URL = "https://api.meta.ai/v1/asr/transcribe"
      SAMPLE_RATE = 16_000
      MAX_SECONDS = 600
      # The languages the service takes a hint for, by the code of the
      # Conversation Language. Another language goes without a hint.
      LANGUAGES = {
        "ar" => "Arabic", "bn" => "Bengali", "nl" => "Dutch", "en" => "English", "fr" => "French",
        "de" => "German", "he" => "Hebrew", "hi" => "Hindi", "id" => "Indonesian", "it" => "Italian",
        "ja" => "Japanese", "kn" => "Kannada", "ko" => "Korean", "ms" => "Malay", "zh" => "Mandarin Chinese",
        "mr" => "Marathi", "pl" => "Polish", "pt" => "Portuguese", "es" => "Spanish", "tl" => "Tagalog",
        "ta" => "Tamil", "te" => "Telugu", "th" => "Thai", "tr" => "Turkish", "vi" => "Vietnamese"
      }.freeze
      # The container format ffmpeg reads each kind of recording as: that of
      # its name, never what its content looks like.
      FFMPEG_FORMATS = {
        "webm" => "matroska", "ogg" => "ogg", "mp3" => "mp3", "mpeg" => "mp3", "mp4" => "mov", "m4a" => "mov",
        "mp4a-latm" => "mov", "wav" => "wav", "x-wav" => "wav", "wave" => "wav", "flac" => "flac"
      }.freeze

      module_function

      # The settings that go with the recording.
      def settings(model, lang_code)
        language = LANGUAGES[lang_code.to_s.downcase.split(/[-_]/).first]
        { model: model, audioEncoding: "WAV", mode: "PUSH_TO_TALK" }
          .merge(language ? { languageBias: [language] } : {})
      end

      # The recording as WAV; nil when it could not be converted.
      def wav(blob, format)
        kind = FFMPEG_FORMATS[format.to_s.downcase.split(";").first]
        return nil unless kind

        Tempfile.create("meta_stt") do |input|
          input.binmode
          input.write(blob)
          input.flush
          Tempfile.create(["meta_stt", ".wav"]) do |output|
            output.close
            made = system("ffmpeg", "-y", "-protocol_whitelist", "file,pipe", "-f", kind, "-i", input.path,
                          "-ar", SAMPLE_RATE.to_s, "-ac", "1", "-c:a", "pcm_s16le", "-map_metadata", "-1",
                          "-fflags", "+bitexact", output.path, %i[out err] => File::NULL)
            made && File.size?(output.path) ? File.binread(output.path) : nil
          end
        end
      end

      def too_long?(wav)
        wav.bytesize > MAX_SECONDS * SAMPLE_RATE * 2 + 4096
      end

      # The service's answer to one request (HTTP::Response).
      def post(wav, model:, lang_code:, api_key:, timeouts:)
        form = HTTP::FormData.create({
          "request" => HTTP::FormData::Part.new(JSON.generate(settings(model, lang_code)), content_type: "application/json"),
          "audio" => HTTP::FormData::Part.new(wav, content_type: "audio/wav", filename: "recording.wav")
        })
        HTTP.headers("Authorization" => "Bearer #{api_key}", "Accept" => "application/json",
                     "Content-Type" => form.content_type)
            .timeout(**timeouts).post(URL, body: form.to_s)
      end
    end
  end
end

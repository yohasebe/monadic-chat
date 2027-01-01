# frozen_string_literal: true

require "base64"
require "stringio"
require "http"
require_relative "../utils/gemini_request"
require_relative "../utils/gemini_transcription"
require_relative "../utils/environment"
require_relative "../utils/model_spec"
require_relative "../utils/shared_path_guard"
require_relative "../utils/provider_capabilities"

# AudioTranscriptionAgent provides provider-independent audio transcription.
#
# Supported providers:
#   - OpenAI: Dedicated /v1/audio/transcriptions endpoint (Whisper, gpt-4o-transcribe models)
#   - Gemini: Multimodal generateContent with audio inline_data, or the Interactions API for its transcription models
#   - xAI: /v1/stt file transcription
#
# Only the app's own provider is used (Monadic::Utils::ProviderCapabilities,
# :audio). Any other provider gets an error; the audio is never sent to
# another provider because it has a key.

module AudioTranscriptionAgent
  AUDIO_PROVIDER_MAP = {
    "openai" => "openai",
    "google" => "gemini",
    "xai" => "xai"
  }.freeze

  # Resolve the default audio transcription model for a provider via providerDefaults SSOT
  def self.audio_model_for(provider)
    canonical = AUDIO_PROVIDER_MAP[provider]
    Monadic::Utils::ModelSpec.default_audio_model(canonical) if canonical
  end

  # The Web UI STT selection reaches this agent as `model`, but the provider
  # is resolved from the app's chat provider, so the two can disagree — a
  # Gemini app with Whisper selected, or a Claude app (which falls back to
  # OpenAI) with a Gemini model selected. Send the selection only to the
  # provider that owns it; otherwise use that provider's default.
  def self.model_for(provider, requested)
    return audio_model_for(provider) if requested.nil? || requested.to_s.strip.empty?

    canonical = AUDIO_PROVIDER_MAP[provider]
    return audio_model_for(provider) unless canonical

    # A selection saved before a model was retired resolves to its successor.
    resolved = Monadic::Utils::ModelSpec.stt_file_model(Monadic::Utils::ModelSpec.resolve_deprecated_model(requested))
    return resolved if Monadic::Utils::ModelSpec.stt_provider(resolved) == canonical

    audio_model_for(provider)
  end

  AUDIO_API_KEYS = {
    "openai" => "OPENAI_API_KEY",
    "google" => "GEMINI_API_KEY",
    "xai" => "XAI_API_KEY"
  }.freeze

  AUDIO_PROVIDERS = AUDIO_PROVIDER_MAP.keys.freeze

  AUDIO_CONNECT_TIMEOUT = 10
  AUDIO_READ_TIMEOUT = 180  # 3 minutes for long audio files
  AUDIO_WRITE_TIMEOUT = 60
  AUDIO_MAX_RETRIES = 1
  AUDIO_MAX_FILE_SIZE = 25 * 1024 * 1024 # 25MB (OpenAI limit)

  # MIME types for Gemini inline_data
  AUDIO_MIME_TYPES = {
    "mp3"  => "audio/mpeg",
    "mp4"  => "audio/mp4",
    "mpeg" => "audio/mpeg",
    "mpga" => "audio/mpeg",
    "m4a"  => "audio/mp4",
    "wav"  => "audio/wav",
    "webm" => "audio/webm",
    "ogg"  => "audio/ogg",
    "flac" => "audio/flac"
  }.freeze

  # Main entry point for audio transcription
  # @param audio_path [String] Path to the audio file
  # @param model [String, nil] Override model selection (for OpenAI STT model from Web UI)
  # @param response_format [String] Response format ("text", "json") — OpenAI only
  # @param lang_code [String, nil] Language code hint
  # @return [String] Transcription text or error message
  def audio_transcription_agent(audio_path:, model: nil, response_format: "text", lang_code: nil)
    # 1. Resolve audio file path
    path = resolve_audio_path(audio_path)
    return path if path.is_a?(String) && path.start_with?("ERROR:")

    # 2. Check file size (a plain file of the shared folder; every read below
    # goes through the guard too, never through a link)
    stat = Monadic::Utils::SharedPathGuard.file_stat(path)
    return "ERROR: Audio file not found in the shared folder" unless stat

    file_size = stat.size
    if file_size > AUDIO_MAX_FILE_SIZE
      return "ERROR: Audio file too large (#{file_size / 1024 / 1024}MB). Maximum: 25MB"
    end

    # 3. The app's own provider, or an error (never another provider)
    resolved = Monadic::Utils::ProviderCapabilities.resolve(:audio, settings["provider"] || settings[:provider])
    return resolved[:error] if resolved[:error]

    provider = resolved[:provider]

    # 4. Get API key
    api_key = CONFIG[AUDIO_API_KEYS[provider]].to_s.strip

    if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
      puts "[AudioTranscriptionAgent] Using provider: #{provider}"
    end

    # 5. Call provider-specific transcription API
    case provider
    when "openai"
      stt_model = AudioTranscriptionAgent.model_for("openai", model)
      transcribe_openai(path, stt_model, api_key, response_format, lang_code)
    when "google"
      stt_model = AudioTranscriptionAgent.model_for("google", model)
      transcribe_gemini(path, stt_model, api_key, lang_code)
    when "xai"
      stt_model = AudioTranscriptionAgent.model_for("xai", model)
      transcribe_xai(audio_bytes(path), File.extname(path).delete_prefix(".").downcase, stt_model, api_key, lang_code)
    end
  rescue => e
    "ERROR: Audio transcription failed: #{e.message}"
  end

  # The bytes of the audio file, read through the guard and never more than
  # the size limit, even when the file grows after it was checked.
  def audio_bytes(path)
    bytes = Monadic::Utils::SharedPathGuard.read_bytes!(path, limit: AUDIO_MAX_FILE_SIZE)
    raise ArgumentError, "Audio file too large. Maximum: 25MB" unless bytes

    bytes
  end
  private :audio_bytes

  # Audio already in memory (a speech segment of a video, as WAV), through
  # the same requests as a file. Gemini and xAI only; OpenAI segments go
  # through a realtime session instead. Returns the text or "ERROR: ...".
  def transcribe_audio_bytes(provider, raw, format, model, lang_code = nil)
    api_key = CONFIG[AUDIO_API_KEYS[provider]].to_s.strip
    return "ERROR: #{AUDIO_API_KEYS[provider]} is not set" if api_key.empty?

    # No retry inside: the caller tries a segment again itself, and pays for
    # each try before it is sent.
    case provider
    when "google" then gemini_transcription_request(raw, AUDIO_MIME_TYPES[format] || "audio/wav", model, api_key, lang_code, retries: 0)
    when "xai" then transcribe_xai(raw, format, model, api_key, lang_code, retries: 0)
    else "ERROR: #{provider} audio is not transcribed in segments"
    end
  rescue => e
    "ERROR: Audio transcription failed: #{e.message}"
  end

  private

  # Resolve audio file path against the active shared volume
  # (`/monadic/data` in the Ruby container, `~/monadic/data` on the host
  # in dev mode). Inputs typically arrive as `./audio_<timestamp>.mp3`
  # because the producing scripts run with the shared volume as CWD.
  def resolve_audio_path(audio_path)
    Monadic::Utils::SharedPathGuard.resolve_in_shared!(
      audio_path, extensions: Monadic::Utils::SharedPathGuard::AUDIO_EXTENSIONS, kind: "audio"
    )
  rescue Monadic::Utils::SharedPathGuard::InvalidPath => e
    "ERROR: #{e.message}"
  end

  # The app's own audio provider, or nil. Never another provider.
  def resolve_audio_provider
    Monadic::Utils::ProviderCapabilities.resolve(:audio, settings["provider"] || settings[:provider])[:provider]
  end

  # --- OpenAI Transcription API ---
  # Uses dedicated /v1/audio/transcriptions endpoint with multipart form upload
  # (follows the same pattern as the original stt_query.rb)

  def transcribe_openai(path, model, api_key, response_format, lang_code)
    uri = "https://api.openai.com/v1/audio/transcriptions"

    options = {
      file: HTTP::FormData::File.new(StringIO.new(audio_bytes(path)), filename: File.basename(path)),
      model: model,
      response_format: response_format
    }
    options.merge!(Monadic::Utils::ModelSpec.stt_language_param(model, lang_code, form: true))

    form = HTTP::FormData.create(options)

    if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
      puts "[AudioTranscriptionAgent] OpenAI STT model: #{model}, format: #{response_format}"
    end

    retries = 0
    begin
      res = HTTP.headers(
        "Content-Type" => form.content_type,
        "Authorization" => "Bearer #{api_key}"
      ).timeout(
        connect: AUDIO_CONNECT_TIMEOUT,
        write: AUDIO_WRITE_TIMEOUT,
        read: AUDIO_READ_TIMEOUT
      ).post(uri, body: form.to_s)
    rescue HTTP::Error, HTTP::TimeoutError => e
      if retries < AUDIO_MAX_RETRIES
        retries += 1
        sleep 1
        retry
      end
      raise e
    end

    unless res.status.success?
      error = JSON.parse(res.body.to_s) rescue {}
      return "ERROR: OpenAI STT API error (#{res.status}): #{error.dig("error", "message") || res.body.to_s}"
    end

    res.body.to_s
  end

  # --- Gemini Transcription ---
  # Uses generateContent with audio inline_data (multimodal input)

  def transcribe_gemini(path, model, api_key, lang_code)
    ext = File.extname(path).delete_prefix(".").downcase
    gemini_transcription_request(audio_bytes(path), AUDIO_MIME_TYPES[ext] || "audio/mpeg", model, api_key, lang_code)
  end

  def gemini_transcription_request(raw, mime_type, model, api_key, lang_code, retries: AUDIO_MAX_RETRIES)
    if Monadic::Utils::GeminiTranscription.serves?(model)
      text, problem = Monadic::Utils::GeminiTranscription.transcribe(
        raw, mime_type, model, api_key, lang_code, retries: retries,
        timeout: { connect: AUDIO_CONNECT_TIMEOUT, write: AUDIO_WRITE_TIMEOUT, read: AUDIO_READ_TIMEOUT }
      )
      return problem ? "ERROR: Gemini STT API error #{problem}" : text
    end

    uri = "https://generativelanguage.googleapis.com/v1beta/models/#{model}:generateContent"
    base64_data = Base64.strict_encode64(raw)

    # Build transcription prompt
    prompt = "Transcribe the following audio accurately."
    prompt += " The audio is in #{lang_code}." if lang_code && !lang_code.empty?
    prompt += " Return only the transcription text, without any additional commentary."
    prompt += " Do not describe sound effects or audio characteristics."

    body = {
      contents: [
        {
          parts: [
            {
              inline_data: {
                mime_type: mime_type,
                data: base64_data
              }
            },
            { text: prompt }
          ]
        }
      ]
    }

    if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
      puts "[AudioTranscriptionAgent] Gemini model: #{model}, mime: #{mime_type}, size: #{raw.size} bytes"
    end

    tries_left = retries
    begin
      res = HTTP.headers("Content-Type" => "application/json", "x-goog-api-key" => api_key)
               .timeout(
                 connect: AUDIO_CONNECT_TIMEOUT,
                 write: AUDIO_WRITE_TIMEOUT,
                 read: AUDIO_READ_TIMEOUT
               ).post(uri, json: Monadic::Utils::GeminiRequest.without_storage(body))
    rescue HTTP::Error, HTTP::TimeoutError => e
      if tries_left.positive?
        tries_left -= 1
        sleep 1
        retry
      end
      raise e
    end

    unless res.status.success?
      error = JSON.parse(res.body.to_s) rescue {}
      return "ERROR: Gemini STT API error (#{res.status}): #{error.dig("error", "message") || res.body.to_s}"
    end

    parsed = JSON.parse(res.body.to_s)
    parsed.dig("candidates", 0, "content", "parts", 0, "text") || "ERROR: Empty response from Gemini"
  end

  # --- xAI Transcription ---
  # /v1/stt takes the file as multipart form data; the container format is
  # detected by the service, the extension only hints it.

  def transcribe_xai(raw, format, model, api_key, lang_code, retries: AUDIO_MAX_RETRIES)
    form = HTTP::FormData.create(
      { file: HTTP::FormData::Part.new(raw, filename: "audio.#{format}") }
        .merge(lang_code && !lang_code.empty? && lang_code != "auto" ? { language: lang_code } : {})
    )

    if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
      puts "[AudioTranscriptionAgent] xAI STT model: #{model}, size: #{raw.bytesize} bytes"
    end

    tries_left = retries
    begin
      res = HTTP.headers("Content-Type" => form.content_type, "Authorization" => "Bearer #{api_key}")
                .timeout(connect: AUDIO_CONNECT_TIMEOUT, write: AUDIO_WRITE_TIMEOUT, read: AUDIO_READ_TIMEOUT)
                .post("https://api.x.ai/v1/stt", body: form.to_s)
    rescue HTTP::Error, HTTP::TimeoutError => e
      if tries_left.positive?
        tries_left -= 1
        sleep 1
        retry
      end
      raise e
    end

    unless res.status.success?
      error = JSON.parse(res.body.to_s) rescue {}
      detail = error["error"].is_a?(Hash) ? error.dig("error", "message") : (error["error"] || error["message"])
      return "ERROR: xAI STT API error (#{res.status}): #{detail || res.body.to_s}"
    end

    JSON.parse(res.body.to_s)["text"].to_s
  end
end

require_relative "timed_audio_transcription"

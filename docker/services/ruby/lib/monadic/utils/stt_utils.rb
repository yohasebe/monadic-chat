# frozen_string_literal: true

require 'json'
require 'base64'
require 'tempfile'

require_relative "gemini_request"
require_relative "meta_transcription"
require_relative 'extra_logger'
require_relative 'model_spec'

module InteractionUtils
  # Which request method serves each STT provider. Providers absent from this
  # table (today only "openai") are handled by the inline path at the end of
  # `stt_api_request`. The provider itself comes from model_spec.js via
  # `ModelSpec.stt_provider`, so adding a model means adding an SSOT entry
  # rather than another branch here.
  STT_PROVIDER_REQUEST_METHODS = {
    "gemini" => :gemini_stt_api_request,
    "elevenlabs" => :elevenlabs_stt_api_request,
    "cohere" => :cohere_stt_api_request,
    "mistral" => :mistral_stt_api_request,
    "xai" => :xai_stt_api_request,
    "meta" => :meta_stt_api_request
  }.freeze

  # Convert audio blob to a supported format via ffmpeg if needed.
  # Returns [upload_tempfile, converted_tempfile_or_nil].
  # Caller must close/unlink both files in ensure block.
  def convert_audio_if_needed(blob, format, supported_formats)
    normalized_format = format.to_s.downcase
    normalized_format = "mp3" if normalized_format == "mpeg"
    normalized_format = "wav" if %w[x-wav wave].include?(normalized_format)

    temp_file = Tempfile.new([TEMP_AUDIO_FILE, ".#{normalized_format}"])
    temp_file.binmode
    temp_file.write(blob)
    temp_file.flush

    unless supported_formats.include?(normalized_format)
      converted = Tempfile.new([TEMP_AUDIO_FILE, ".mp3"])
      converted.close
      system("ffmpeg", "-y", "-i", temp_file.path, "-ar", "16000", "-ac", "1", converted.path,
             [:out, :err] => "/dev/null")
      if File.size(converted.path) > 0
        return [converted, temp_file, converted]
      else
        Monadic::Utils::ExtraLogger.log { "[STT] ffmpeg conversion failed, sending original format" }
        converted.close rescue nil
        converted.unlink rescue nil
        return [temp_file, temp_file, nil]
      end
    end

    [temp_file, temp_file, nil]
  end

  def gemini_stt_api_request(blob, format, lang_code, model)
    # Base64 encode the audio data
    base64_audio = Base64.strict_encode64(blob)

    # Map format to MIME type
    mime_type = case format.to_s.downcase
    when "mp3", "mpeg" then "audio/mp3"
    when "wav", "wave", "x-wav" then "audio/wav"
    when "m4a", "mp4", "mp4a-latm" then "audio/aac"
    when "ogg" then "audio/ogg"
    when "flac" then "audio/flac"
    when "aac" then "audio/aac"
    when "aiff" then "audio/aiff"
    else "audio/#{format}"
    end

    # Gemini API endpoint
    # Use GeminiHelper::API_ENDPOINT if available, otherwise fallback
    api_endpoint = defined?(GeminiHelper::API_ENDPOINT) ? GeminiHelper::API_ENDPOINT : "https://generativelanguage.googleapis.com/v1alpha"
    url = "#{api_endpoint}/models/#{model}:generateContent"

    # Build language-specific transcription prompt
    # Ignore "auto" language code as it means automatic detection
    transcription_prompt = if lang_code && lang_code != "auto"
      # Create language-specific instruction
      language_names = {
        "en" => "English",
        "ja" => "Japanese",
        "zh" => "Chinese",
        "es" => "Spanish",
        "fr" => "French",
        "de" => "German",
        "it" => "Italian",
        "pt" => "Portuguese",
        "ru" => "Russian",
        "ko" => "Korean",
        "ar" => "Arabic",
        "hi" => "Hindi"
      }
      language = language_names[lang_code] || lang_code.upcase

      # Flexible language handling: specify primary language but allow others
      # This matches OpenAI STT behavior where language is a hint, not a constraint
      base_prompt = "Please transcribe the spoken words. The primary language is expected to be #{language}, but transcribe any language if spoken. Do not describe sound effects or audio characteristics."

      # Add spacing instruction for Japanese
      if lang_code == "ja"
        base_prompt + " For Japanese text, do not insert spaces between words."
      else
        base_prompt
      end
    else
      # Default prompt for auto-detection
      "Please transcribe the spoken words. Do not describe sound effects or audio characteristics."
    end

    # Prepare request body
    body = {
      contents: [{
        parts: [
          {text: transcription_prompt},
          {inline_data: {mime_type: mime_type, data: base64_audio}}
        ]
      }]
    }

    num_retrial = 0

    begin
      response = HTTP.headers("Content-Type" => "application/json", "x-goog-api-key" => CONFIG["GEMINI_API_KEY"])
        .timeout(connect: OPEN_TIMEOUT, write: WRITE_TIMEOUT, read: READ_TIMEOUT)
        .post(url, json: Monadic::Utils::GeminiRequest.without_storage(body))

      if response.status.success?
        result = JSON.parse(response.body)
        text = result.dig("candidates", 0, "content", "parts", 0, "text")&.strip || ""

        # Remove morpheme-level spacing for Japanese only
        # Japanese text from Gemini STT often has spaces between morphemes (tokens)
        # which is not standard Japanese writing convention
        if lang_code == "ja"
          # Remove spaces between Japanese characters (Hiragana, Katakana, Kanji)
          loop do
            new_text = text.gsub(/([\p{Hiragana}\p{Katakana}\p{Han}])\s+([\p{Hiragana}\p{Katakana}\p{Han}])/, '\1\2')
            break if new_text == text
            text = new_text
          end
        end

        return {
          "text" => text,
          "logprobs" => [] # Gemini does not support logprobs for STT
        }
      else
        error_body = JSON.parse(response.body) rescue {}
        error_message = error_body.dig("error", "message") || "Unknown error"
        return {
          "type" => "error",
          "content" => "Gemini API error (#{response.status}): #{error_message}"
        }
      end
    rescue HTTP::Error, HTTP::TimeoutError => e
      if num_retrial < MAX_RETRIES
        num_retrial += 1
        sleep RETRY_DELAY
        retry
      else
        return {
          "type" => "error",
          "content" => "ERROR: #{e.message}"
        }
      end
    rescue StandardError => e
      return {
        "type" => "error",
        "content" => "ERROR: #{e.message}"
      }
    end
  end

  # Mistral Speech-to-Text API request (Voxtral Transcribe)
  # @param blob [String] The audio data
  # @param format [String] The audio format (e.g., "webm", "mp3", "wav")
  # @param lang_code [String] The language code (e.g., "en", "ja")
  # @param model [String] The model to use (e.g., "voxtral-mini-transcribe-3-0")
  # @return [Hash] The transcription result or error
  def mistral_stt_api_request(blob, format, lang_code, model)
    api_key = CONFIG["MISTRAL_API_KEY"]
    return { "type" => "error", "content" => "Mistral API key is not configured" } if api_key.nil? || api_key.to_s.strip.empty?

    url = "https://api.mistral.ai/v1/audio/transcriptions"
    mistral_supported = %w[flac mp3 mpeg mpga ogg wav webm]
    num_retrial = 0

    begin
      upload_file, temp_file, converted_file = convert_audio_if_needed(blob, format, mistral_supported)

      options = {
        "model" => model,
        "file" => HTTP::FormData::File.new(upload_file.path)
      }
      options["language"] = lang_code if lang_code && lang_code != "auto"

      form_data = HTTP::FormData.create(options)
      response = HTTP.headers(
        "Authorization" => "Bearer #{api_key}",
        "Content-Type" => form_data.content_type
      ).timeout(connect: OPEN_TIMEOUT, write: WRITE_TIMEOUT, read: READ_TIMEOUT)
       .post(url, body: form_data.to_s)
    rescue HTTP::Error, HTTP::TimeoutError => e
      if num_retrial < MAX_RETRIES
        num_retrial += 1
        sleep RETRY_DELAY
        retry
      else
        return { "type" => "error", "content" => "ERROR: #{e.message}" }
      end
    ensure
      temp_file&.close
      temp_file&.unlink
      if converted_file
        converted_file.close unless converted_file.closed?
        converted_file.unlink rescue nil
      end
    end

    if response.status.success?
      result = JSON.parse(response.body)
      { "text" => result["text"]&.strip || "" }
    else
      error_message = begin
        error_data = JSON.parse(response.body)
        "Mistral Transcribe Error: #{error_data['message'] || error_data.to_s}"
      rescue JSON::ParserError
        "Mistral Transcribe Error: #{response.status} - #{response.body}"
      end
      { "type" => "error", "content" => error_message }
    end
  end

  # Cohere Speech-to-Text API request
  # @param blob [String] The audio data
  # @param format [String] The audio format (e.g., "mp3", "wav", "ogg", "flac")
  # @param lang_code [String] The language code (e.g., "en", "ja")
  # @param model [String] The model to use (e.g., "cohere-transcribe-2.0")
  # @return [Hash] The transcription result or error
  def cohere_stt_api_request(blob, format, lang_code, model)
    api_key = CONFIG["COHERE_API_KEY"]
    return { "type" => "error", "content" => "Cohere API key is not configured" } if api_key.nil? || api_key.to_s.strip.empty?

    url = "https://api.cohere.com/v2/audio/transcriptions"
    cohere_supported = %w[flac mp3 mpeg mpga ogg wav]

    # The language field is required; "auto" leaves it to the model.
    language = lang_code.to_s.strip.empty? ? "auto" : lang_code

    num_retrial = 0

    begin
      upload_file, temp_file, converted_file = convert_audio_if_needed(blob, format, cohere_supported)

      # Cohere requires form fields BEFORE the file part in multipart body
      options = {
        "model" => model,
        "language" => language,
        "file" => HTTP::FormData::File.new(upload_file.path)
      }

      form_data = HTTP::FormData.create(options)
      response = HTTP.headers(
        "Authorization" => "Bearer #{api_key}",
        "Content-Type" => form_data.content_type
      ).timeout(connect: OPEN_TIMEOUT, write: WRITE_TIMEOUT, read: READ_TIMEOUT)
       .post(url, body: form_data.to_s)
    rescue HTTP::Error, HTTP::TimeoutError => e
      if num_retrial < MAX_RETRIES
        num_retrial += 1
        sleep RETRY_DELAY
        retry
      else
        return { "type" => "error", "content" => "ERROR: #{e.message}" }
      end
    ensure
      temp_file&.close
      temp_file&.unlink
      if converted_file
        converted_file.close unless converted_file.closed?
        converted_file.unlink rescue nil
      end
    end

    if response.status.success?
      result = JSON.parse(response.body)
      { "text" => result["text"]&.strip || "" }
    else
      error_message = begin
        error_data = JSON.parse(response.body)
        "Cohere Transcribe Error: #{error_data['message'] || error_data.to_s}"
      rescue JSON::ParserError
        "Cohere Transcribe Error: #{response.status} - #{response.body}"
      end
      { "type" => "error", "content" => error_message }
    end
  end

  # ElevenLabs Speech-to-Text API request
  # @param blob [String] The audio data
  # @param format [String] The audio format (e.g., "webm", "mp3", "wav")
  # @param lang_code [String] The language code (e.g., "en", "ja", "auto")
  # @param model [String] The model to use (e.g., "scribe_v2")
  # @return [Hash] The transcription result or error
  def elevenlabs_stt_api_request(blob, format, lang_code, model)
    api_key = CONFIG["ELEVENLABS_API_KEY"]

    if api_key.nil? || api_key.to_s.strip.empty?
      return {
        "type" => "error",
        "content" => "ElevenLabs API key is not configured"
      }
    end

    # ElevenLabs STT endpoint
    url = "https://api.elevenlabs.io/v1/speech-to-text"

    # Normalize format for file extension
    normalized_format = format.to_s.downcase
    normalized_format = "mp3" if normalized_format == "mpeg"
    normalized_format = "mp4" if normalized_format == "mp4a-latm"
    normalized_format = "wav" if %w[x-wav wave].include?(normalized_format)

    num_retrial = 0

    begin
      # Create temporary file with audio data
      temp_file = Tempfile.new([TEMP_AUDIO_FILE, ".#{normalized_format}"])
      temp_file.binmode
      temp_file.write(blob)
      temp_file.flush

      # Build multipart form data
      # ElevenLabs accepts file_format: "other" for standard audio formats
      options = {
        "model_id" => model,
        "file" => HTTP::FormData::File.new(temp_file.path),
        "file_format" => "other",
        "timestamps_granularity" => "word"
      }

      # Add language code if specified (not "auto")
      if lang_code && lang_code != "auto"
        options["language_code"] = lang_code
      end

      form_data = HTTP::FormData.create(options)

      response = HTTP.headers(
        "xi-api-key" => api_key,
        "Content-Type" => form_data.content_type
      ).timeout(connect: OPEN_TIMEOUT, write: WRITE_TIMEOUT, read: READ_TIMEOUT)
       .post(url, body: form_data.to_s)

    rescue HTTP::Error, HTTP::TimeoutError => e
      if num_retrial < MAX_RETRIES
        num_retrial += 1
        sleep RETRY_DELAY
        retry
      else
        return { "type" => "error", "content" => "ERROR: #{e.message}" }
      end
    ensure
      if temp_file
        temp_file.close
        temp_file.unlink
      end
    end

    if response.status.success?
      result = JSON.parse(response.body)

      # ElevenLabs response format:
      # {
      #   "language_code": "en",
      #   "language_probability": 0.99,
      #   "text": "transcribed text",
      #   "words": [{"text": "word", "start": 0.0, "end": 0.5, "type": "word", ...}]
      # }

      text = result["text"]&.strip || ""

      # Build logprobs from word-level data if available
      # ElevenLabs provides logprob per word
      logprobs = []
      if result["words"].is_a?(Array)
        result["words"].each do |word|
          if word["logprob"]
            logprobs << { "logprob" => word["logprob"].to_f }
          end
        end
      end

      return {
        "text" => text,
        "logprobs" => logprobs,
        "language_code" => result["language_code"],
        "language_probability" => result["language_probability"]
      }
    else
      # Parse error from response
      error_message = begin
        error_data = JSON.parse(response.body)
        detail = error_data["detail"]
        if detail.is_a?(Hash)
          detail["message"] || detail.to_s
        elsif detail.is_a?(String)
          detail
        else
          "Unknown error"
        end
      rescue JSON::ParserError
        response.body.to_s
      end

      return {
        "type" => "error",
        "content" => "ElevenLabs STT Error (#{response.status}): #{error_message}"
      }
    end
  end

  # xAI (Grok) Speech-to-Text API request
  # @param blob [String] The audio data
  # @param format [String] The audio format (e.g., "webm", "mp3", "wav")
  # @param lang_code [String] Language code ("en", "ja", ... or "auto")
  # @param model [String] Currently only "xai-stt" (single model; reserved for future variants)
  # @return [Hash] Transcription result or error
  def xai_stt_api_request(blob, format, lang_code, _model)
    api_key = CONFIG["XAI_API_KEY"]
    if api_key.nil? || api_key.to_s.strip.empty?
      return { "type" => "error", "content" => "xAI API key is not configured" }
    end

    url = "https://api.x.ai/v1/stt"

    # xAI auto-detects container formats (WAV/MP3/OGG/Opus/FLAC/AAC/MP4/M4A/MKV),
    # so normalisation only serves the file extension which hints detection.
    normalized_format = format.to_s.downcase
    normalized_format = "mp3" if normalized_format == "mpeg"
    normalized_format = "mp4" if normalized_format == "mp4a-latm"
    normalized_format = "wav" if %w[x-wav wave].include?(normalized_format)

    num_retrial = 0
    response = nil
    temp_file = nil

    begin
      temp_file = Tempfile.new([TEMP_AUDIO_FILE, ".#{normalized_format}"])
      temp_file.binmode
      temp_file.write(blob)
      temp_file.flush

      options = { "file" => HTTP::FormData::File.new(temp_file.path) }
      # xAI's `language` parameter also enables text formatting when supplied.
      # "auto" means no hint — omit the parameter to let the server auto-detect.
      options["language"] = lang_code if lang_code && lang_code != "auto"

      form_data = HTTP::FormData.create(options)

      response = HTTP.headers(
        "Authorization" => "Bearer #{api_key}",
        "Content-Type" => form_data.content_type
      ).timeout(connect: OPEN_TIMEOUT, write: WRITE_TIMEOUT, read: READ_TIMEOUT)
       .post(url, body: form_data.to_s)

    rescue HTTP::Error, HTTP::TimeoutError => e
      if num_retrial < MAX_RETRIES
        num_retrial += 1
        sleep RETRY_DELAY
        retry
      else
        return { "type" => "error", "content" => "ERROR: #{e.message}" }
      end
    ensure
      if temp_file
        temp_file.close rescue nil
        temp_file.unlink rescue nil
      end
    end

    if response.status.success?
      result = JSON.parse(response.body)
      text = (result["text"] || "").to_s.strip

      # Synthesise a minimal logprobs array from word-level timestamps so that
      # downstream confidence heuristics (which expect non-empty logprobs) do
      # not misinterpret silence for a failed transcription.
      logprobs = []
      if result["words"].is_a?(Array)
        result["words"].each { logprobs << { "logprob" => 0.0 } }
      end

      return {
        "text" => text,
        "logprobs" => logprobs,
        "language_code" => result["language"],
        "duration" => result["duration"]
      }
    else
      error_message = begin
        err = JSON.parse(response.body)
        err["error"] || err["message"] || err.to_s
      rescue JSON::ParserError
        response.body.to_s
      end
      return { "type" => "error", "content" => "xAI STT Error (#{response.status}): #{error_message}" }
    end
  end

  # Meta (Muse Voice Transcribe). "auto" goes without a language hint.
  def meta_stt_api_request(blob, format, lang_code, model)
    api_key = CONFIG["META_API_KEY"].to_s.strip
    return { "type" => "error", "content" => "Meta API key is not configured" } if api_key.empty?
    unless Array(Monadic::Utils::ModelSpec.get_provider_models("meta", "audio_transcription")).include?(model)
      return { "type" => "error", "content" => "Meta STT Error: #{model} is not a model of the catalog" }
    end

    wav = Monadic::Utils::MetaTranscription.wav(blob, format)
    return { "type" => "error", "content" => "Meta STT Error: the recording could not be converted to WAV" } unless wav
    if Monadic::Utils::MetaTranscription.too_long?(wav)
      return { "type" => "error", "content" => "Meta STT Error: a recording may be at most 10 minutes long" }
    end

    tries = 0
    begin
      response = Monadic::Utils::MetaTranscription.post(
        wav, model: model, lang_code: lang_code, api_key: api_key,
             timeouts: { connect: OPEN_TIMEOUT, write: WRITE_TIMEOUT, read: READ_TIMEOUT }
      )
    rescue HTTP::Error => e
      tries += 1
      return { "type" => "error", "content" => "ERROR: #{e.message}" } if tries > MAX_RETRIES

      sleep RETRY_DELAY
      retry
    end

    body = begin
      JSON.parse(response.body.to_s)
    rescue JSON::ParserError
      {}
    end
    unless response.status.success?
      detail = body["error"].is_a?(Hash) ? body.dig("error", "message") : (body["message"] || body["error"])
      return { "type" => "error", "content" => ["Meta STT Error (#{response.status})", detail].compact.join(": ") }
    end

    text = body["transcript"].to_s.strip
    # The service gives no word scores: one entry a word keeps the
    # confidence check from taking the text for silence.
    { "text" => text, "logprobs" => text.split.map { { "logprob" => 0.0 } },
      "duration" => (body["audioDurationMs"].to_f / 1000 if body["audioDurationMs"]) }
  end

  # Format diarized transcript segments into readable text
  # @param segments [Array<Hash>] Array of segment hashes with 'speaker' and 'text' keys
  # @return [String] Formatted transcript with speaker labels
  def format_diarized_segments(segments)
    return "" unless segments && segments.is_a?(Array)

    segments.map do |seg|
      speaker = seg["speaker"] || "Unknown"
      text = seg["text"] || ""
      "#{speaker}: #{text}"
    end.join("\n")
  end

  # Provider that owns an STT model, per model_spec.js.
  def stt_provider_for(model)
    Monadic::Utils::ModelSpec.stt_provider(model)
  end

  # The STT model a request sends: the default when none is given, the
  # successor of a retired one (a selection saved before a model was retired
  # still arrives here), and nil for one of a provider that is not offered
  # (unsupportedProviders): the audio never goes to another company instead.
  def stt_request_model(model)
    model ||= Monadic::Utils::ModelSpec.default_audio_model("openai")
    model = Monadic::Utils::ModelSpec.resolve_deprecated_model(model)
    Monadic::Utils::ModelSpec.provider_offered?(stt_provider_for(model)) ? model : nil
  end

  def stt_api_request(blob, format, lang_code, model = nil)
    requested = model
    model = stt_request_model(model)
    result = stt_provider_request(blob, format, lang_code, model)
    Monadic::Utils::ExtraLogger.log do
      outcome = if result["type"] == "error" then "error"
                else result["text"].to_s.strip.empty? ? "empty" : "text"
                end
      "[STT] route=file provider=#{stt_provider_for(model) if model} requested=#{requested || 'default'} " \
        "model=#{model || 'none'} language=#{lang_code.to_s.empty? ? 'auto' : lang_code} result=#{outcome}"
    end
    result
  end

  def stt_provider_request(blob, format, lang_code, model)
    return { "type" => "error", "content" => "ERROR: This model is not available. Choose another." } unless model

    # Route on the provider the model declares in model_spec.js. Anything
    # without a declaration falls through to the OpenAI path below.
    request_method = STT_PROVIDER_REQUEST_METHODS[stt_provider_for(model)]
    return send(request_method, blob, format, lang_code, model) if request_method

    # Normalize format to one that OpenAI API supports
    # OpenAI API officially supports: "mp3", "mp4", "mpeg", "mpga", "m4a", "wav", or "webm"
    normalized_format = format.to_s.downcase
    normalized_format = "mp3" if normalized_format == "mpeg"
    normalized_format = "mp4" if normalized_format == "mp4a-latm"
    normalized_format = "wav" if %w[x-wav wave].include?(normalized_format)

    num_retrial = 0

    url = "#{API_ENDPOINT}/audio/transcriptions"
    file_name = TEMP_AUDIO_FILE
    response = nil

    begin
      temp_file = Tempfile.new([file_name, ".#{normalized_format}"])
      temp_file.write(blob)
      temp_file.flush

      options = {
        "file" => HTTP::FormData::File.new(temp_file.path),
        "model" => model,
      }

      case model
      when "whisper-1"
        options["response_format"] = "verbose_json"
      when "gpt-4o-transcribe-diarize"
        options["response_format"] = "diarized_json"
        options["chunking_strategy"] = "auto"
        # Note: gpt-4o-transcribe-diarize does not support:
        # - prompt parameter
        # - logprobs parameter
        # - timestamp_granularities[]
      else
        options["response_format"] = "json"
        options["include[]"] = ["logprobs"]
      end

      options.merge!(Monadic::Utils::ModelSpec.stt_language_param(model, lang_code, form: true).transform_keys(&:to_s))
      form_data = HTTP::FormData.create(options)
      response = HTTP.headers(
        "Authorization" => "Bearer #{settings.api_key}",
        "Content-Type" => form_data.content_type
      ).timeout(connect: OPEN_TIMEOUT, write: WRITE_TIMEOUT, read: READ_TIMEOUT).post(url, body: form_data.to_s)

    rescue HTTP::Error, HTTP::TimeoutError => e
      if num_retrial < MAX_RETRIES
        num_retrial += 1
        sleep RETRY_DELAY
        retry
      else
        # Debug output removed
        return { "type" => "error", "content" => "ERROR: #{e.message}" }
      end
    ensure
      temp_file.close
      temp_file.unlink
    end

    if response.status.success?
      # Audio file uploaded successfully
      result = JSON.parse(response.body)

      # Format diarized segments if using diarize model
      if model == "gpt-4o-transcribe-diarize" && result["segments"]
        result["text"] = format_diarized_segments(result["segments"])
      end

      result
    else
      # Parse error details from response body
      error_message = begin
        error_data = JSON.parse(response.body)
        formatted_error = format_api_error(error_data, "openai")
        "Speech-to-Text API Error: #{formatted_error}"
      rescue JSON::ParserError
        "Speech-to-Text API Error: #{response.status} - #{response.body}"
      end

      { "type" => "error", "content" => error_message }
    end
  end
end

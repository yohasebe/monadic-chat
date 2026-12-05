# frozen_string_literal: true

require "digest"
require "base64"
require "http"
require "json"
require "tempfile"
require_relative "../utils/gemini_request"
require_relative "../utils/environment"
require_relative "../utils/shared_path_guard"

# AudioAnalysisAgent: Gemini-based *qualitative* analysis of audio.
#
# Distinct from AudioTranscriptionAgent (speech -> text): this sends audio to
# Gemini's multimodal generateContent with an analytical prompt to obtain an
# interpretive critique of the music/performance (mood, dynamics, phrasing,
# genre, overall impression).
#
# Gemini-specific by design: qualitative audio understanding is Gemini's
# capability here. Provider Independence is preserved because this agent is
# only wired into the Gemini variant of Music Analyst.
module AudioAnalysisAgent
  ANALYSIS_CONNECT_TIMEOUT = 10
  ANALYSIS_READ_TIMEOUT = 240   # music files can be long
  ANALYSIS_WRITE_TIMEOUT = 60
  # A request is sent again only when the connection was not made: once it
  # may have reached Gemini, a second one could be billed twice.
  CONNECT_RETRIES = 1

  # How a request ended: :done (text: the analysis), :not_sent (nothing
  # reached Gemini), :refused (Gemini turned the request down), :empty
  # (Gemini answered without an analysis) or :unknown (it was sent, and
  # whether it was taken is not known: the answer was lost, or Gemini failed
  # on its side); text says why for all but the first.
  Result = Struct.new(:status, :text) do
    def done? = status == :done

    # As the tools that take a String say it.
    def to_s = done? ? text : "ERROR: #{text}"
  end

  # Gemini downsamples audio to 16 kHz mono regardless of input, so files above
  # this size are pre-compressed to mp3 16 kHz mono — shrinking the inline_data
  # payload with no loss of information Gemini would have used anyway.
  COMPRESS_THRESHOLD_BYTES = 6 * 1024 * 1024

  # Practical inline_data ceiling for a generateContent request (~20MB total).
  # If compression couldn't get under this (e.g. ffmpeg unavailable on the host
  # in dev mode, or an extreme source file), fail with a clear message instead
  # of letting Gemini reject the oversized request with a generic 400.
  MAX_INLINE_BYTES = 18 * 1024 * 1024

  AUDIO_MIME_TYPES = {
    "mp3"  => "audio/mpeg", "mpeg" => "audio/mpeg",
    "m4a"  => "audio/mp4",  "mp4"  => "audio/mp4",
    "wav"  => "audio/wav",  "ogg"  => "audio/ogg",
    "flac" => "audio/flac"
  }.freeze

  # The container format ffmpeg reads each kind of file as: that of its
  # extension, never what its content looks like (a playlist names other
  # files and addresses), and from files only.
  FFMPEG_FORMATS = {
    "mp3" => "mp3", "mpeg" => "mp3", "m4a" => "mov", "mp4" => "mov",
    "wav" => "wav", "ogg" => "ogg", "flac" => "flac"
  }.freeze

  module_function

  # @param audio_path [String] absolute path to an audio file (Ruby-process local)
  # @param prompt [String] analytical instruction
  # @param model [String] Gemini model id (must support audio input)
  # @return [String] Gemini's qualitative analysis text, or "ERROR: ..."
  def analyze(audio_path:, prompt:, model:)
    request(audio_path: audio_path, prompt: prompt, model: model).to_s
  rescue StandardError => e
    "ERROR: Audio analysis failed: #{e.message}"
  end

  # analyze, with how the request ended (Result). sha256: what the file
  # must be (its digest), when the caller checked one; a file that is no
  # longer that is not sent. before_send: called once the copy to send is
  # ready, just before it goes; nothing is sent unless it returns true.
  def request(audio_path:, prompt:, model:, sha256: nil, before_send: nil)
    api_key = defined?(CONFIG) ? CONFIG["GEMINI_API_KEY"] : ENV.fetch("GEMINI_API_KEY", nil)
    return Result.new(:not_sent, "GEMINI_API_KEY not configured") if api_key.nil? || api_key.to_s.empty?
    # The file is read once, as a plain file of the shared folder (never
    # through a link), into a copy outside it; the size check, ffmpeg and the
    # read below all work on that copy.
    Monadic::Utils::SharedPathGuard.with_local_copy!(audio_path) do |local|
      if sha256 && Digest::SHA256.file(local).hexdigest != sha256
        next Result.new(:not_sent, "The audio file changed since it was checked")
      end

      analyze_local(local, File.extname(audio_path), prompt, model, api_key, before_send)
    end
  rescue Monadic::Utils::SharedPathGuard::InvalidPath, Errno::ENOENT
    Result.new(:not_sent, "Audio file not found: #{File.basename(audio_path.to_s)}")
  end

  def analyze_local(local, ext, prompt, model, api_key, before_send = nil)
    send_path, mime_type, cleanup = prepare_audio(local, ext)
    begin
      size = File.size(send_path)
      if size > MAX_INLINE_BYTES
        return Result.new(:not_sent, "Audio is too large to analyze (#{(size / 1_048_576.0).round(1)}MB after " \
                                     "compression; limit ~#{MAX_INLINE_BYTES / (1024 * 1024)}MB). Please upload a " \
                                     "shorter clip or a compressed mp3.")
      end
      base64_data = Base64.strict_encode64(File.binread(send_path))
      uri = "https://generativelanguage.googleapis.com/v1beta/models/#{model}:generateContent"
      # No generationConfig on purpose. The Gemini 3 Developer Guide strongly
      # recommends keeping temperature at its default 1.0 for ALL Gemini 3
      # models — lowering it "may lead to unexpected behavior, such as looping
      # or degraded performance" — and explicitly advises REMOVING explicitly
      # set low temperatures. A low temperature here makes the critique lose
      # candor (praise bias, missed timing problems). Fabrication and
      # praise-bias countermeasures live in the critique PROMPT instead.
      body = {
        contents: [{
          parts: [
            { inline_data: { mime_type: mime_type, data: base64_data } },
            { text: prompt }
          ]
        }]
      }
      return Result.new(:not_sent, "The request was not agreed to") if before_send && !before_send.call

      post_and_parse(uri, body, api_key)
    ensure
      cleanup&.call
    end
  end

  # Compress large files to mp3 16 kHz mono via ffmpeg (mirrors the proven
  # array-form invocation in stt_utils). Returns [path, mime, cleanup_or_nil];
  # falls back to the original file if ffmpeg is unavailable or fails.
  def prepare_audio(audio_path, original_ext = File.extname(audio_path))
    ext = original_ext.delete_prefix(".").downcase
    mime = AUDIO_MIME_TYPES[ext] || "audio/mpeg"
    format = FFMPEG_FORMATS[ext]
    return [audio_path, mime, nil] if File.size(audio_path) < COMPRESS_THRESHOLD_BYTES || format.nil?

    tmp = Tempfile.new(["music_analyst", ".mp3"])
    tmp.close
    ok = system("ffmpeg", "-y", "-protocol_whitelist", "file,pipe", "-f", format, "-i", audio_path,
                "-ar", "16000", "-ac", "1", "-b:a", "64k", tmp.path, %i[out err] => File::NULL)
    if ok && File.size?(tmp.path)
      [tmp.path, "audio/mpeg", -> { tmp.unlink rescue nil }]
    else
      tmp.unlink rescue nil
      [audio_path, mime, nil]
    end
  end

  def post_and_parse(uri, body, api_key)
    attempts = 0
    begin
      res = HTTP.headers("Content-Type" => "application/json", "x-goog-api-key" => api_key)
               .timeout(connect: ANALYSIS_CONNECT_TIMEOUT, write: ANALYSIS_WRITE_TIMEOUT, read: ANALYSIS_READ_TIMEOUT)
               .post(uri, json: Monadic::Utils::GeminiRequest.without_storage(body))
    rescue HTTP::ConnectTimeoutError => e
      if attempts < CONNECT_RETRIES
        attempts += 1
        sleep 1
        retry
      end
      return Result.new(:not_sent, "Gemini could not be reached: #{e.message}")
    rescue HTTP::Error => e
      return Result.new(:unknown, "Gemini request failed: #{e.message}")
    end

    body = res.body.to_s
    unless res.status.success?
      # A failure on Gemini's side says nothing of whether the request was
      # taken, whatever its body is.
      status = res.status.server_error? ? :unknown : :refused
      return Result.new(status, "Gemini API error (#{res.status}): #{error_said(body)}")
    end
    return Result.new(:empty, "Gemini answered without an analysis") if body.strip.empty?

    text = answer_text(JSON.parse(body))
    text.empty? ? Result.new(:empty, "Gemini answered without an analysis") : Result.new(:done, text)
  rescue JSON::ParserError, HTTP::Error
    Result.new(:unknown, "Gemini's answer could not be read")
  end

  # What an error answer says, whatever its shape.
  def error_said(body)
    error = JSON.parse(body)
    said = error.is_a?(Hash) && error["error"].is_a?(Hash) ? error["error"]["message"] : nil
    said.is_a?(String) && !said.empty? ? said : body
  rescue JSON::ParserError
    body
  end

  # The text of the first candidate's answer, all of its parts in order
  # (thoughts left out).
  def answer_text(answer)
    parts = answer.is_a?(Hash) ? answer.dig("candidates", 0, "content", "parts") : nil
    Array(parts).filter_map { |part| part["text"] if part.is_a?(Hash) && !part["thought"] && part["text"].is_a?(String) }
                .join.strip
  rescue TypeError
    ""
  end
end

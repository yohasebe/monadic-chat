# frozen_string_literal: true

# Streaming STT bridge to the provider of the chosen model (RealtimeSttWire).
#
# Client → server wire format:
#   { "message": "AUDIO_CHUNK", "content": "<b64 PCM16 mono at the model's rate>",
#     "stt_model": "<model>", "lang_code": "<bcp47 or 'auto'>",
#     "recording_id": "<the same for all of one recording>" }
#   { "message": "AUDIO_COMMIT" }
#   { "message": "AUDIO_ABORT" }
#
# Server → client (added by this handler):
#   { "type": "stt_partial", "content": "<accumulated transcript so far>" }
# Followed by the existing batch-path message on final transcript:
#   { "type": "stt", "content": "<final transcript>", "logprob": null,
#     "incomplete": true (some of the audio may be missing) }
# Or, on failure:
#   { "type": "error", "content": "<message>" }
#
# HTTP/1.1 ALPN is forced on the connection: async-http picks HTTP/2 by
# default, which has no WebSocket upgrade.

require 'async'
require 'async/semaphore'
require 'json'
require_relative '../model_spec'
require_relative '../realtime_stt_recording'
require_relative '../privacy/taint'

module WebSocketHelper
  # Default to the natively-streaming whisper variant so deltas flow during
  # the open buffer. `gpt-4o-transcribe` is non-streaming and only emits a
  # final `.completed` after explicit commit — incompatible with the
  # realtime-partials UX the streaming path is meant to deliver.
  REALTIME_STT_DEFAULT_MODEL = "gpt-realtime-whisper"

  # Cap on concurrent upstream WebSocket connections. Each user tab that engages
  # streaming STT opens its own upstream socket; without a cap, N tabs
  # → N sockets, and any per-key concurrent-WS limit a provider imposes
  # bites unpredictably. The semaphore queues excess bridges
  # transparently; a recording waits RealtimeSttRecording::READY_LIMIT for
  # its slot and its session.
  #
  # The default of 8 covers single-host / few-user deployments; raise
  # via REALTIME_STT_MAX_CONCURRENT in env for shared installations.
  REALTIME_STT_MAX_CONCURRENT = 8

  # Read when the semaphore is first built, after the env file is loaded
  # (a value read at file load time would miss ~/monadic/config/env).
  def self.concurrency_setting(key, default)
    raw = (defined?(CONFIG) && CONFIG[key]) || ENV[key]
    value = Integer(raw.to_s, exception: false)
    value && value.positive? ? value : default
  end

  def self.realtime_stt_max_concurrent
    concurrency_setting("REALTIME_STT_MAX_CONCURRENT", REALTIME_STT_MAX_CONCURRENT)
  end

  # NOTE on scope: Async::Semaphore is per-process. Falcon currently runs
  # a single worker, so REALTIME_STT_MAX_CONCURRENT is the effective cap.
  # If Falcon ever moves to multi-worker (configure: count > 1), the
  # cluster-wide cap becomes N × REALTIME_STT_MAX_CONCURRENT — the
  # configured value must be divided down accordingly, or an out-of-
  # process limiter (e.g. shared file lock, Redis) added here.
  def self.realtime_stt_semaphore
    @realtime_stt_semaphore ||= Async::Semaphore.new(realtime_stt_max_concurrent)
  end

  def handle_audio_chunk(_connection, obj)
    # A chat that hides words takes no voice input (its commit says so).
    return unless Monadic::Utils::Privacy::Taint.allows?(session, :voice_input)

    recording = session[:_realtime_stt]
    recording = new_realtime_recording(obj) unless recording&.takes?(obj["recording_id"].to_s)
    recording.append(obj["content"].to_s)
  end

  def handle_audio_commit(_connection, _obj)
    unless Monadic::Utils::Privacy::Taint.allows?(session, :voice_input)
      send_error(Monadic::Utils::Privacy::Taint::PAGE_ERROR, Thread.current[:websocket_session_id])
      return
    end

    recording = session[:_realtime_stt]
    # Without audio no `stt` or `error` event would reach the client, whose
    # spinner and disabled buttons wait for one.
    return send_error("No audio captured", Thread.current[:websocket_session_id]) if recording.nil? || recording.over?

    recording.stop
  end

  def handle_audio_abort(_connection, _obj)
    session[:_realtime_stt]&.abort
  end

  private

  def new_realtime_recording(obj)
    model = obj["stt_model"].to_s.strip
    model = REALTIME_STT_DEFAULT_MODEL if model.empty?
    # Kept for what transcribes a file in this chat, as in the batch path.
    (session[:parameters] ||= {})["stt_model"] = model
    lang = obj["lang_code"].to_s
    ws_session_id = Thread.current[:websocket_session_id]

    # One that was never stopped is over; one that was still owes its text.
    session[:_realtime_stt].abort unless session[:_realtime_stt].nil? || session[:_realtime_stt].stopped?
    session[:_realtime_stt] = Monadic::Utils::RealtimeSttRecording.new(
      # A saved selection can name a retired model.
      model: Monadic::Utils::ModelSpec.resolve_deprecated_model(model),
      lang: lang.empty? || lang == "auto" ? nil : lang,
      id: obj["recording_id"].to_s,
      slots: WebSocketHelper.realtime_stt_semaphore
    ) do |kind, text, incomplete|
      case kind
      when :partial then send_or_broadcast({ "type" => "stt_partial", "content" => text }.to_json, ws_session_id)
      when :final
        message = { "type" => "stt", "content" => text, "logprob" => nil }
        message["incomplete"] = true if incomplete
        send_or_broadcast(message.to_json, ws_session_id)
      when :error then send_error(text, ws_session_id)
      end
    end
  end
end

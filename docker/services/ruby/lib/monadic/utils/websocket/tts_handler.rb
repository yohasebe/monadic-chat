# frozen_string_literal: true

require_relative '../tts_provider'
require_relative '../privacy/outbound'
require_relative '../privacy/words'

# Text-to-speech (TTS) operations for WebSocket connections.
# Handles voice listing, TTS request processing, playback control,
# and streaming TTS delivery.

module WebSocketHelper
  # List available ElevenLabs voices
  # @param api_key [String, nil] Optional API key
  # @return [Array] Array of voice data
  def list_elevenlabs_voices(api_key = nil)
    # Use provided API key or default from config
    api_key ||= CONFIG["ELEVENLABS_API_KEY"] if defined?(CONFIG)
    return [] unless api_key
    
    # Direct implementation to avoid dependency issues with InteractionUtils
    begin
      url = URI("https://api.elevenlabs.io/v1/voices")
      http = Net::HTTP.new(url.host, url.port)
      http.use_ssl = true
      request = Net::HTTP::Get.new(url)
      request["xi-api-key"] = api_key
      response = http.request(request)
      
      return [] unless response.is_a?(Net::HTTPSuccess)
      
      voices = response.read_body
      
      begin
        parsed_voices = JSON.parse(voices)
      rescue JSON::ParserError => e
        DebugHelper.debug("Invalid JSON from ElevenLabs API: #{voices[0..200]}", category: :api, level: :error)
        return []
      end

      parsed_voices&.dig("voices")&.map do |voice|
        {
          "voice_id" => voice["voice_id"],
          "name" => voice["name"]
        }
      end || []
    rescue Net::ReadTimeout => e
      DebugHelper.debug("Timeout reading ElevenLabs voices", category: :api, level: :warning)
      []
    rescue StandardError => e
      []
    end
  end

  # Push voice data to WebSocket
  # @param connection [Async::WebSocket::Connection] WebSocket connection
  def push_voice_data(connection)
    elevenlabs_voices = list_elevenlabs_voices
    if elevenlabs_voices && !elevenlabs_voices.empty?
      WebSocketHelper.broadcast_to_all({ "type" => "elevenlabs_voices", "content" => elevenlabs_voices }.to_json)
    end
    
    # Send Gemini voices if API key is available
    # Full list of 30 voices from Gemini TTS API
    if CONFIG["GEMINI_API_KEY"]
      gemini_voices = [
        { "voice_id" => "zephyr", "name" => "Zephyr" },
        { "voice_id" => "puck", "name" => "Puck" },
        { "voice_id" => "charon", "name" => "Charon" },
        { "voice_id" => "kore", "name" => "Kore" },
        { "voice_id" => "fenrir", "name" => "Fenrir" },
        { "voice_id" => "leda", "name" => "Leda" },
        { "voice_id" => "orus", "name" => "Orus" },
        { "voice_id" => "aoede", "name" => "Aoede" },
        { "voice_id" => "callirrhoe", "name" => "Callirrhoe" },
        { "voice_id" => "autonoe", "name" => "Autonoe" },
        { "voice_id" => "enceladus", "name" => "Enceladus" },
        { "voice_id" => "iapetus", "name" => "Iapetus" },
        { "voice_id" => "umbriel", "name" => "Umbriel" },
        { "voice_id" => "algieba", "name" => "Algieba" },
        { "voice_id" => "despina", "name" => "Despina" },
        { "voice_id" => "erinome", "name" => "Erinome" },
        { "voice_id" => "algenib", "name" => "Algenib" },
        { "voice_id" => "rasalgethi", "name" => "Rasalgethi" },
        { "voice_id" => "laomedeia", "name" => "Laomedeia" },
        { "voice_id" => "achernar", "name" => "Achernar" },
        { "voice_id" => "alnilam", "name" => "Alnilam" },
        { "voice_id" => "schedar", "name" => "Schedar" },
        { "voice_id" => "gacrux", "name" => "Gacrux" },
        { "voice_id" => "pulcherrima", "name" => "Pulcherrima" },
        { "voice_id" => "achird", "name" => "Achird" },
        { "voice_id" => "zubenelgenubi", "name" => "Zubenelgenubi" },
        { "voice_id" => "vindemiatrix", "name" => "Vindemiatrix" },
        { "voice_id" => "sadachbia", "name" => "Sadachbia" },
        { "voice_id" => "sadaltager", "name" => "Sadaltager" },
        { "voice_id" => "sulafat", "name" => "Sulafat" }
      ]
      WebSocketHelper.broadcast_to_all({ "type" => "gemini_voices", "content" => gemini_voices }.to_json)
    end

    # Send Mistral voices if API key is available (fetched from API)
    if CONFIG["MISTRAL_API_KEY"]
      mistral_voices = list_mistral_voices
      if mistral_voices && !mistral_voices.empty?
        WebSocketHelper.broadcast_to_all({ "type" => "mistral_voices", "content" => mistral_voices }.to_json)
      end
    end
  end

  # List available Mistral TTS voices
  def list_mistral_voices(api_key = nil)
    api_key ||= CONFIG["MISTRAL_API_KEY"] if defined?(CONFIG)
    return [] unless api_key

    begin
      url = URI("https://api.mistral.ai/v1/audio/voices?limit=50")
      http = Net::HTTP.new(url.host, url.port)
      http.use_ssl = true
      request = Net::HTTP::Get.new(url)
      request["Authorization"] = "Bearer #{api_key}"
      response = http.request(request)

      return [] unless response.is_a?(Net::HTTPSuccess)

      data = JSON.parse(response.read_body)
      lang_labels = { "en_us" => "US", "en_gb" => "UK", "fr_fr" => "FR", "de_de" => "DE",
                      "es_es" => "ES", "it_it" => "IT", "pt_pt" => "PT", "zh_cn" => "CN",
                      "ja_jp" => "JP", "ko_kr" => "KR" }
      (data["items"] || [])
        .sort_by { |v| [v["name"].to_s.split(" - ").first, v["name"].to_s.include?("Neutral") ? 0 : 1, v["name"].to_s] }
        .map do |voice|
          lang = (voice["languages"] || []).map { |l| lang_labels[l] || l }.join("/")
          { "voice_id" => voice["id"], "name" => "#{voice["name"]} (#{lang})" }
        end
    rescue StandardError => e
      Monadic::Utils::ExtraLogger.log { "[Mistral] Voice list error: #{e.message}" }
      []
    end
  end

  # Single TTS request for post-completion mode (no sentence splitting)
  # This provides better audio quality with natural flow and intonation
  # @param text [String] Text to convert to speech (whole text, not segmented)
  # @param provider [String] TTS provider
  # @param voice [String] Voice ID
  # @param speed [Float] Speech speed
  # @param response_format [String] Audio format
  # @param language [String] Language code
  # @param ws_session_id [String] WebSocket session ID for targeted broadcasting
  # @param instructions [String, nil] Natural-language "how to speak" directive
  #   forwarded to OpenAI TTS (`gpt-4o-mini-tts`) only; nil for other providers
  def start_single_tts_request(text:, provider:, voice:, speed:, response_format:, language:, ws_session_id:, instructions: nil, reply_speech: nil)
    # Special handling for Web Speech API - no API call needed
    if provider == "webspeech" || provider == "web-speech"
      res_hash = speech_frame({ "type" => "web_speech", "content" => text }, reply_speech)
      send_or_broadcast(res_hash.to_json, ws_session_id)

      # Send completion message
      complete_message = speech_frame({ "type" => "tts_complete", "total_segments" => 1 }, reply_speech).to_json
      send_or_broadcast(complete_message, ws_session_id)
      return
    end

    chat_changed = speech_chat_changed

    if Monadic::Utils::TtsProvider.provider_of(provider) == "openai"
      return start_openai_speech(text: text, provider: provider, voice: voice, speed: speed,
                                 ws_session_id: ws_session_id, instructions: instructions,
                                 reply_speech: reply_speech, chat_changed: chat_changed)
    end

    # Start TTS thread for API-based providers
    @tts_thread = Thread.new do
      Thread.current[:type] = :tts_playback

      begin
        res_hash = tts_api_request(text,
                                   previous_text: nil,
                                   provider: provider,
                                   voice: voice,
                                   speed: speed,
                                   response_format: response_format,
                                   language: language,
                                   instructions: instructions)

        if chat_changed.call
          nil # dropped: the chat was reset while the audio was being made
        elsif res_hash && res_hash["type"] == "privacy_withheld"
          send_tts_withheld(ws_session_id, reply_speech)
        elsif res_hash && res_hash["type"] == "audio"
          res_hash["segment_index"] = 0
          res_hash["total_segments"] = 1
          res_hash["is_segment"] = false  # Not segmented
          res_hash["sequence_id"] = "tts_#{SecureRandom.hex(8)}"
          res_hash = speech_frame(res_hash, reply_speech)

          if ws_session_id
            WebSocketHelper.send_audio_to_session(res_hash.to_json, ws_session_id)
          else
            WebSocketHelper.broadcast_to_all(res_hash.to_json)
          end

          # Send progress (100% complete)
          progress_message = {
            "type" => "tts_progress",
            "segment_index" => 0,
            "total_segments" => 1,
            "progress" => 100
          }
          send_or_broadcast(speech_frame(progress_message, reply_speech).to_json, ws_session_id)
        else
          # Forward error to frontend so user sees what went wrong
          error_content = res_hash&.dig("content") || "Unknown TTS error"
          puts "[TTS] Single request failed: #{error_content}"
          send_error(error_content, ws_session_id, speech_frame({}, reply_speech))
        end
      rescue StandardError => e
        puts "[TTS] Single request exception: #{e.message}"
        Monadic::Utils::ExtraLogger.log { "[TTS] Backtrace: #{e.backtrace[0..3].join("\n")}" }
        # Forward exception as error to frontend
        send_error("TTS error: #{e.message}", ws_session_id, speech_frame({}, reply_speech))
      end

      # Send completion message (not into a chat this speech was not for:
      # it would hide the indicator of whatever that chat is doing)
      unless chat_changed.call
        complete_message = speech_frame({ "type" => "tts_complete", "total_segments" => 1 }, reply_speech).to_json
        send_or_broadcast(complete_message, ws_session_id)
      end
    end
  end

  # Whether the chat changed since now: audio that comes back after a Reset
  # or app switch is not sent into the chat the page is now in.
  private def speech_chat_changed
    chat_at_start = respond_to?(:session) && session ? session[Monadic::Workspace::Chats::SESSION_KEY] : nil
    -> { respond_to?(:session) && session && session[Monadic::Workspace::Chats::SESSION_KEY] != chat_at_start }
  end

  # Parts of OpenAI's speech made at once.
  OPENAI_SPEECH_WORKERS = 2

  # OpenAI's speech of text, part by part (SpeechParts): up to
  # OPENAI_SPEECH_WORKERS parts are read at once, and each part's audio is
  # sent as soon as it and every part before it are decided, in the order of
  # the text, so that the first part plays while the rest are made. A part
  # read otherwise twice is left out and counted (one notice, no text); a
  # word the chat hides, a refused key or a failed service ends the speech.
  # The workers are the thread's tts_futures, stopped with it
  # (stop_tts_threads). The page applies the speed (playback_rate).
  private def start_openai_speech(text:, provider:, voice:, speed:, ws_session_id:, instructions:, reply_speech:, chat_changed:)
    speech = Monadic::Utils::OpenAIAudioSpeech
    # The style goes out with every part: a word the chat hides in it, also
    # one split by spaces, line breaks or invisible marks, holds the speech
    # back, as one in the text does.
    if instructions.to_s.strip != "" && respond_to?(:session) && session
      outbound = Monadic::Utils::Privacy::Outbound
      words = outbound.terms_of(session)
      return send_tts_withheld(ws_session_id, reply_speech) if !words.empty? && outbound.leaks_word?(instructions.to_s, words)
    end
    parts = Monadic::Utils::SpeechParts.split(tts_text_as_sent(text, provider), first: Monadic::Utils::SpeechParts::FIRST)
                                       .select { |part| speech.speakable?(part) }
    voice = openai_voice(provider, voice)
    post = openai_speech_post(settings.api_key)
    rate = speed.to_f.positive? ? speed.to_f.clamp(0.25, 4.0) : 1.0
    play = SecureRandom.hex(6)

    @tts_thread = Thread.new do
      Thread.current[:type] = :tts_playback
      done = false
      skipped = 0
      results = {}
      lock = Mutex.new
      decided = ConditionVariable.new
      todo = Queue.new
      parts.each_index { |index| todo << index }
      todo.close
      Thread.current[:tts_futures] = Array.new([OPENAI_SPEECH_WORKERS, parts.size].min) do
        Thread.new do
          while (index = todo.pop)
            result = begin
              speech.speak(parts[index], voice: voice, format: "mp3", style: instructions, post: post)
            rescue Monadic::Utils::Privacy::Outbound::Refused
              { withheld: true }
            rescue StandardError
              # Every part is decided, so the speech never waits for one.
              { reason: "unreachable" }
            end
            lock.synchronize do
              results[index] = result
              decided.broadcast
            end
          end
        end
      end

      parts.each_index do |index|
        result = lock.synchronize do
          decided.wait(lock) until results.key?(index)
          results[index]
        end
        break if chat_changed.call

        if result[:audio]
          frame = { "type" => "audio", "content" => Base64.strict_encode64(result[:audio]), "mime_type" => "audio/mpeg",
                    "sequence_id" => "tts_#{play}_#{index}", "is_segment" => false,
                    "parts_pending" => index < parts.size - 1 }
          frame["playback_rate"] = rate if (rate - 1.0).abs >= 0.01
          WebSocketHelper.send_audio_to_session(speech_frame(frame, reply_speech).to_json, ws_session_id) if ws_session_id
          WebSocketHelper.broadcast_to_all(speech_frame(frame, reply_speech).to_json) unless ws_session_id
          progress = { "type" => "tts_progress", "segment_index" => index, "total_segments" => parts.size,
                       "progress" => ((index + 1) * 100 / parts.size) }
          send_or_broadcast(speech_frame(progress, reply_speech).to_json, ws_session_id)
        elsif result[:withheld]
          send_tts_withheld(ws_session_id, reply_speech)
          break
        elsif speech::RETRIED.include?(result[:reason])
          skipped += 1
        else
          Monadic::Utils::ExtraLogger.log { "[TTS] OpenAI speech stopped: #{result[:reason]}" }
          send_error("OpenAI speech failed (#{result[:reason]}).", ws_session_id, speech_frame({}, reply_speech))
          break
        end
      end
      done = true
    rescue StandardError => e
      Monadic::Utils::ExtraLogger.log { "[TTS] OpenAI speech failed: #{e.class}" }
      send_error("OpenAI speech failed.", ws_session_id, speech_frame({}, reply_speech))
      done = true
    ensure
      Array(Thread.current[:tts_futures]).each { |worker| worker.kill if worker.alive? }
      # A speech stopped (Stop, Reset) says nothing more; one that ended
      # says what was left out, and that it is complete.
      if done && !chat_changed.call
        if skipped.positive?
          notice = { "type" => "tts_notice", "content" => { "notice_type" => "not_as_written", "count" => skipped } }
          send_or_broadcast(speech_frame(notice, reply_speech).to_json, ws_session_id)
        end
        complete = { "type" => "tts_complete", "total_segments" => parts.size }
        send_or_broadcast(speech_frame(complete, reply_speech).to_json, ws_session_id)
      end
    end
  end

  # Speech made for an answer names it (reply_speech: its request), so that
  # the page drops what comes for an answer it cancelled, even what was on
  # its way when it did.
  private def speech_frame(hash, reply_speech)
    reply_speech ? hash.merge("reply_speech" => reply_speech) : hash
  end

  # Common TTS playback processing for PLAY_TTS and Auto Speech.
  # Synthesizes the full text as a single request; when Auto TTS text exceeds
  # AUTO_TTS_MAX_BYTES, trims at sentence boundaries and notifies the client.
  # @param text [String] Text to convert to speech
  # @param provider [String] TTS provider (e.g., "elevenlabs-v3", "gemini-flash")
  # @param voice [String] Voice ID
  # @param speed [Float] Speech speed
  # @param response_format [String] Audio format (e.g., "aac")
  # @param language [String] Language code
  # @param manual_play [Boolean] If true, this is a manual Play button click - no byte limit applied
  # @param ws_session_id [String, nil] WebSocket session ID for targeted audio delivery
  def start_tts_playback(text:, provider:, voice:, speed:, response_format:, language:, manual_play: false, ws_session_id: nil, instructions: nil, reply_speech: nil)
    # Use passed ws_session_id or fall back to thread-local variable
    ws_session_id ||= Thread.current[:websocket_session_id]

    Monadic::Utils::ExtraLogger.log { "[DEBUG] start_tts_playback CALLED: text_length=#{text.length}, provider=#{provider}, manual_play=#{manual_play}" }

    # Strip Markdown markers and HTML tags before processing
    text = StringUtils.strip_markdown_for_tts(text)

    # MANUAL PLAY MODE: User explicitly clicked Play button - no byte limit, play full text
    if manual_play
      total_segments = WebSocketHelper.segment_sentences(text).length

      notice_message = {
        "type" => "tts_notice",
        "content" => {
          "notice_type" => "manual_play",
          "segments_total" => total_segments
        }
      }
      send_or_broadcast(speech_frame(notice_message, reply_speech).to_json, ws_session_id)

      return start_single_tts_request(
        text: text,
        provider: provider,
        voice: voice,
        speed: speed,
        response_format: response_format,
        language: language,
        ws_session_id: ws_session_id,
        instructions: instructions,
        reply_speech: reply_speech
      )
    end

    # Auto TTS path: cap payload with AUTO_TTS_MAX_BYTES, trimming at sentence
    # boundaries when necessary, then send as a single TTS request.
    max_bytes = CONFIG["AUTO_TTS_MAX_BYTES"] || 4000
    text_bytes = text.bytesize

    Monadic::Utils::ExtraLogger.log { "[TTS] Auto TTS: text_bytes=#{text_bytes}, max_bytes=#{max_bytes}" }

    if text_bytes <= max_bytes
      Monadic::Utils::ExtraLogger.log { "[TTS] Text within limit, sending as single request" }
      return start_single_tts_request(
        text: text,
        provider: provider,
        voice: voice,
        speed: speed,
        response_format: response_format,
        language: language,
        ws_session_id: ws_session_id,
        instructions: instructions,
        reply_speech: reply_speech
      )
    end

    Monadic::Utils::ExtraLogger.log { "[TTS] Text exceeds limit (#{text_bytes} > #{max_bytes}), using sentence boundary cutoff" }

    all_segments = WebSocketHelper.segment_sentences(text)

    # Accumulate consecutive segments from the beginning until byte limit is reached
    accumulated_bytes = 0
    tts_segments = []
    skipped_segments = []
    limit_reached = false

    all_segments.each do |segment|
      if limit_reached
        skipped_segments << segment
      else
        segment_bytes = segment.bytesize
        if accumulated_bytes + segment_bytes <= max_bytes
          tts_segments << segment
          accumulated_bytes += segment_bytes
        else
          limit_reached = true
          skipped_segments << segment
        end
      end
    end

    Monadic::Utils::ExtraLogger.log { "[TTS] Sentence boundary cutoff: #{tts_segments.length}/#{all_segments.length} segments included\n[TTS] Accumulated bytes: #{accumulated_bytes}" }

    if tts_segments.any? && skipped_segments.any?
      notice_message = {
        "type" => "tts_notice",
        "content" => {
          "notice_type" => "partial",
          "segments_played" => tts_segments.length,
          "segments_total" => all_segments.length,
          "bytes_played" => accumulated_bytes,
          "bytes_total" => text_bytes
        }
      }
      send_or_broadcast(speech_frame(notice_message, reply_speech).to_json, ws_session_id)
    end

    # If no segments fit within the limit, always include at least the first
    # segment — playing something is better than silence.
    if tts_segments.empty? && all_segments.any?
      first_segment = skipped_segments.shift
      tts_segments << first_segment
      accumulated_bytes = first_segment.bytesize

      Monadic::Utils::ExtraLogger.log { "[TTS] First segment exceeds limit but will be played anyway (#{accumulated_bytes} bytes)" }

      if skipped_segments.any?
        notice_message = {
          "type" => "tts_notice",
          "content" => {
            "notice_type" => "partial",
            "segments_played" => 1,
            "segments_total" => all_segments.length,
            "bytes_played" => accumulated_bytes,
            "bytes_total" => text_bytes
          }
        }
        send_or_broadcast(speech_frame(notice_message, reply_speech).to_json, ws_session_id)
      end
    end

    combined_text = tts_segments.join(" ")
    start_single_tts_request(
      text: combined_text,
      provider: provider,
      voice: voice,
      speed: speed,
      response_format: response_format,
      language: language,
      ws_session_id: ws_session_id,
      instructions: instructions,
      reply_speech: reply_speech
    )
  end


  private def handle_ws_tts(connection, obj, session)
    # Get session ID for targeted broadcasting
    ws_session_id = Thread.current[:websocket_session_id]

    provider = obj["provider"]
    voice = case Monadic::Utils::TtsProvider.provider_of(provider)
            when "elevenlabs" then obj["elevenlabs_voice"]
            when "gemini" then provider == "gemini" ? obj["voice"] : obj["gemini_voice"]
            when "mistral" then obj["mistral_voice"]
            when "xai" then obj["grok_voice"]
            else obj["voice"]
            end
    text = obj["text"]
    # Card text comes back from the page with the chat's words put back.
    # In a chat that hides words they are read as their type and number
    # ("PERSON 1", ...), so the speech service never gets them; Web Speech
    # (browser-native) gets the same text.
    #     parity even though the audio synthesis is local
    text = privacy_sanitize_tts_text(text, session, obj["provider"] || obj["tts_provider"])
    return if text.nil? && obj["text"].is_a?(String) && !obj["text"].empty?
    elevenlabs_voice = obj["elevenlabs_voice"]
    speed = obj["speed"]
    response_format = obj["response_format"]
    language = obj["conversation_language"] || "auto"

    # OpenAI's speech goes part by part, as a card's Play does (one speech
    # at a time).
    if Monadic::Utils::TtsProvider.provider_of(provider) == "openai"
      stop_tts_threads("TTS")
      return start_openai_speech(text: text, provider: provider, voice: voice, speed: speed, ws_session_id: ws_session_id,
                                 instructions: nil, reply_speech: nil, chat_changed: speech_chat_changed)
    end

    # Special handling for Web Speech API
    if provider == "webspeech" || provider == "web-speech"
      # Create a special response for Web Speech API
      res_hash = { "type" => "web_speech", "content" => text }
    else
      # Generate TTS content for other providers
      puts "TTS: About to call tts_api_request with voice='#{voice}', provider='#{provider}'"
      res_hash = tts_api_request(text,
                                provider: provider,
                                voice: voice,
                                speed: speed,
                                response_format: response_format,
                                language: language)
      # Add unique ID to prevent false duplicate detection on frontend
      res_hash["sequence_id"] = "tts_#{SecureRandom.hex(8)}" if res_hash&.dig("type") == "audio"
      return send_tts_withheld(ws_session_id) if res_hash&.dig("type") == "privacy_withheld"
    end

    # Send TTS response to session only
    if ws_session_id
      WebSocketHelper.send_audio_to_session(res_hash.to_json, ws_session_id)
    else
      WebSocketHelper.broadcast_to_all(res_hash.to_json)
    end
  end

  # Speech held back because its text holds a word the chat hides: the page stops waiting for speech, then shows why (a
  # notice for the speech only: the reply itself is fine and stays).
  private def send_tts_withheld(ws_session_id, reply_speech = nil)
    send_or_broadcast(speech_frame({ "type" => "tts_stopped" }, reply_speech).to_json, ws_session_id)
    send_or_broadcast(speech_frame({ "type" => "tts_notice", "content" => { "notice_type" => "privacy_withheld" } }, reply_speech).to_json, ws_session_id)
  end

  private def handle_ws_stop_tts(connection, obj, session)
    # Get session ID for targeted broadcasting
    ws_session_id = Thread.current[:websocket_session_id]

    stop_tts_threads("STOP_TTS message")

    # Send confirmation
    tts_stopped_message = { "type" => "tts_stopped" }.to_json
    send_or_broadcast(tts_stopped_message, ws_session_id)
  end

  # Stops the running TTS thread and its prefetch threads (STOP_TTS, Reset).
  private def stop_tts_threads(reason)
    if defined?(@tts_thread) && @tts_thread && @tts_thread.alive?
      # Kill all prefetch subthreads first
      begin
        tts_futures = @tts_thread[:tts_futures]
        if tts_futures && tts_futures.is_a?(Array)
          tts_futures.each do |future_thread|
            future_thread.kill if future_thread && future_thread.alive?
          rescue StandardError => e
            # Already dead or error during kill - safe to ignore
          end
        end
      rescue StandardError => e
        # Error accessing thread locals - continue with main thread cleanup
        Monadic::Utils::ExtraLogger.log { "Error cleaning up TTS subthreads: #{e.message}" }
      end

      # Kill main TTS thread
      @tts_thread.kill
      @tts_thread = nil
      puts "TTS thread and subthreads stopped by #{reason}"
      true
    else
      false
    end
  end

  private def handle_ws_play_tts(connection, obj, session, thread)
    # Handle play TTS message
    # This is similar to auto_speech processing but for card playback

    # Get session ID for targeted broadcasting
    ws_session_id = Thread.current[:websocket_session_id]

    # Stop any existing TTS thread first
    if defined?(@tts_thread) && @tts_thread && @tts_thread.alive?
      @tts_thread.kill
      @tts_thread = nil
    end

    # The answer being written is made first (not taken by this: the HTML
    # handler records it).
    wait_for_answer(thread)

    # Extract TTS parameters
    provider = obj["tts_provider"]
    voice = case Monadic::Utils::TtsProvider.provider_of(provider)
            when "elevenlabs" then obj["elevenlabs_tts_voice"]
            when "gemini" then provider == "gemini" ? obj["tts_voice"] : obj["gemini_tts_voice"]
            when "mistral" then obj["mistral_tts_voice"]
            when "xai" then obj["grok_tts_voice"]
            else obj["tts_voice"]
            end
    text = obj["text"]
    # As in handle_ws_tts: the Play button speaks the same text, so a word
    # the chat hides does not go to the speech service.
    text = privacy_sanitize_tts_text(text, session, obj["tts_provider"] || obj["provider"])
    return if text.nil? && obj["text"].is_a?(String) && !obj["text"].empty?
    speed = obj["tts_speed"]
    response_format = "aac"
    language = obj["conversation_language"] || "auto"

    # Use common TTS playback method with manual_play: true (no byte limit for explicit Play button)
    start_tts_playback(
      text: text,
      provider: provider,
      voice: voice,
      speed: speed,
      response_format: response_format,
      language: language,
      manual_play: true,
      ws_session_id: ws_session_id
    )
  end

  # The text as it may be spoken for a chat that hides its words: each word
  # read as its placeholder's type and number. Done on the server so the
  # table stays here. nil (nothing is spoken; the page is told why) when
  # that cannot be done.
  private def privacy_sanitize_tts_text(text, session, provider = nil)
    return text unless text.is_a?(String) && !text.empty?

    begin
      Monadic::Utils::Privacy::Outbound.chat_session!(session)
      table = Monadic::Utils::Privacy::Words.table(session)
    rescue Monadic::Utils::Privacy::Outbound::Refused => e
      send_error("Speech was not made: #{e.message}.", Thread.current[:websocket_session_id])
      return nil
    end
    spoken = table ? Monadic::Utils::Privacy::Words.spoken(table, text) : text
    # A word the chat hides is never spoken, however it is written: the
    # text is checked as the TTS service would receive it too (after the
    # user's dictionary and the provider's conversion of markers).
    begin
      Monadic::Utils::Privacy::Outbound.check_no_marked_words!(session, spoken)
      Monadic::Utils::Privacy::Outbound.check_no_marked_words!(session, tts_text_as_sent(spoken, provider)) if provider && respond_to?(:tts_text_as_sent, true)
    rescue Monadic::Utils::Privacy::Outbound::Refused => e
      send_error("Speech was not made: #{e.message}.", Thread.current[:websocket_session_id])
      return nil
    end
    spoken
  end

end

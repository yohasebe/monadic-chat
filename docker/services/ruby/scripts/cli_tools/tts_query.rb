#!/usr/bin/env ruby

# Add lib path for SSL configuration
$LOAD_PATH.unshift('/monadic/lib') if File.directory?('/monadic/lib')
$LOAD_PATH.unshift(File.expand_path('../../lib', __dir__)) if File.directory?(File.expand_path('../../lib', __dir__))

require "http"
require_relative "../../lib/monadic/utils/gemini_request"
require_relative "../../lib/monadic/utils/shared_path_guard"
require_relative "../../lib/monadic/utils/stdin_fields"
require "json"
require_relative "../../lib/monadic/utils/secret_references"
require "net/http"
require "monadic/utils/tts_audio"
require "monadic/utils/tts_provider"
require "monadic/utils/speech_parts"
require "monadic/utils/openai_audio_speech"
require "open3"
require "tmpdir"

# Configure SSL to avoid CRL check errors
begin
  require 'monadic/utils/ssl_configuration'
  Monadic::Utils::SSLConfiguration.configure!
rescue LoadError
  # SSL configuration not available, continue without it
end

API_ENDPOINT = "https://api.openai.com/v1"
OPEN_TIMEOUT = 10
READ_TIMEOUT = 300  # 5 minutes for long TTS (e.g., 1000+ words can take 3+ minutes)
WRITE_TIMEOUT = 60
MAX_RETRIES = 5
RETRY_DELAY = 1

# The config file first, then this process's environment.
def tts_api_key(provider)
  from_file = ->(name) { Monadic::Utils::SecretReferences.config_value(name) }
  Monadic::Utils::TtsProvider.api_key(provider, from_file, ENV)
end

# Load ModelSpec for SSOT model resolution (optional — falls back to hardcoded defaults)
begin
  require 'monadic/utils/model_spec'
rescue LoadError
  # ModelSpec not available in this environment
end

# The model a TTS provider selector value sends (ttsChoices in model_spec.js,
# read through Monadic::Utils::TtsProvider, as the app does).
def resolve_tts_model(provider_label)
  Monadic::Utils::TtsProvider.model_for(provider_label)
end

# Helper to configure SSL for Net::HTTP
def configure_net_http_ssl(http)
  return unless http.use_ssl?

  # Create a cert store with CRL checks disabled
  cert_store = OpenSSL::X509::Store.new
  cert_store.set_default_paths

  # Disable CRL checks on the store
  if defined?(OpenSSL::X509::V_FLAG_CRL_CHECK)
    # Start with no flags, then explicitly avoid CRL flags
    cert_store.flags = 0
  end

  http.cert_store = cert_store
  http.verify_mode = OpenSSL::SSL::VERIFY_PEER
end

# The voices of the model OpenAI's choice sends (model_spec.js).
def list_openai_voices
  model = resolve_tts_model("openai")
  voices = defined?(Monadic::Utils::ModelSpec) && model ? Array(Monadic::Utils::ModelSpec.get_model_property(model, "tts_voices")) : []
  voices.map do |voice|
    {
      "name" => voice.capitalize,
      "voice_id" => voice
    }
  end
end

def list_elevenlabs_voices
  elevenlabs_api_key = tts_api_key("elevenlabs")

  return [] unless elevenlabs_api_key

  begin
    url = URI("https://api.elevenlabs.io/v1/voices")
    http = Net::HTTP.new(url.host, url.port)
    http.use_ssl = true
    configure_net_http_ssl(http)
    http.open_timeout = 10
    http.read_timeout = 30
    request = Net::HTTP::Get.new(url)
    request["xi-api-key"] = elevenlabs_api_key
    response = http.request(request)

    unless response.is_a?(Net::HTTPSuccess)
      STDERR.puts "[ElevenLabs] API returned #{response.code}: #{response.body[0..200]}"
      return []
    end

    voices = response.read_body
    parsed = JSON.parse(voices)

    if parsed["voices"].nil? || parsed["voices"].empty?
      STDERR.puts "[ElevenLabs] No voices found in response"
      return []
    end

    parsed["voices"].map do |voice|
      {
        "display_name" => voice["name"],
        "voice_id" => voice["voice_id"]
      }
    end
  rescue Net::OpenTimeout, Net::ReadTimeout => e
    STDERR.puts "[ElevenLabs] Timeout fetching voices: #{e.message}"
    []
  rescue StandardError => e
    STDERR.puts "[ElevenLabs] Error fetching voices: #{e.class} - #{e.message}"
    []
  end
end

def list_gemini_voices
  # Gemini 2.5 TTS voices - full list of 30 voices
  [
    { "name" => "Zephyr", "voice_id" => "zephyr" },
    { "name" => "Puck", "voice_id" => "puck" },
    { "name" => "Charon", "voice_id" => "charon" },
    { "name" => "Kore", "voice_id" => "kore" },
    { "name" => "Fenrir", "voice_id" => "fenrir" },
    { "name" => "Leda", "voice_id" => "leda" },
    { "name" => "Orus", "voice_id" => "orus" },
    { "name" => "Aoede", "voice_id" => "aoede" },
    { "name" => "Callirrhoe", "voice_id" => "callirrhoe" },
    { "name" => "Autonoe", "voice_id" => "autonoe" },
    { "name" => "Enceladus", "voice_id" => "enceladus" },
    { "name" => "Iapetus", "voice_id" => "iapetus" },
    { "name" => "Umbriel", "voice_id" => "umbriel" },
    { "name" => "Algieba", "voice_id" => "algieba" },
    { "name" => "Despina", "voice_id" => "despina" },
    { "name" => "Erinome", "voice_id" => "erinome" },
    { "name" => "Algenib", "voice_id" => "algenib" },
    { "name" => "Rasalgethi", "voice_id" => "rasalgethi" },
    { "name" => "Laomedeia", "voice_id" => "laomedeia" },
    { "name" => "Achernar", "voice_id" => "achernar" },
    { "name" => "Alnilam", "voice_id" => "alnilam" },
    { "name" => "Schedar", "voice_id" => "schedar" },
    { "name" => "Gacrux", "voice_id" => "gacrux" },
    { "name" => "Pulcherrima", "voice_id" => "pulcherrima" },
    { "name" => "Achird", "voice_id" => "achird" },
    { "name" => "Zubenelgenubi", "voice_id" => "zubenelgenubi" },
    { "name" => "Vindemiatrix", "voice_id" => "vindemiatrix" },
    { "name" => "Sadachbia", "voice_id" => "sadachbia" },
    { "name" => "Sadaltager", "voice_id" => "sadaltager" },
    { "name" => "Sulafat", "voice_id" => "sulafat" }
  ]
end

def list_providers
  providers = {
    "openai" => {
      "name" => "openai",
      "voices" => list_openai_voices,
    },
    "elevenlabs" => {
      "name" => "elevenlabs",
      "voices" => list_elevenlabs_voices
    },
    "gemini" => {
      "name" => "gemini",
      "voices" => list_gemini_voices
    }
  }

  # remove empty providers
  providers.reject { |_, provider| provider["voices"].empty? }
end

def tts_api_request(text,
                    provider: "openai",
                    response_format: "mp3",
                    speed: "1.0",
                    voice: "alloy",
                    language: "auto",
                    instructions: ""
                   )
  num_retrial = 0
  response = nil

  case Monadic::Utils::TtsProvider.provider_of(provider)
  when "elevenlabs"
    api_key = tts_api_key("elevenlabs")

    if api_key.nil?
      return { type: "error", content: "ERROR: ELEVENLABS_API_KEY is not set." }
    end
    
    model = resolve_tts_model(provider)
    
    headers = {
      "Content-Type" => "application/json",
      "xi-api-key" => api_key
    }
    body = {
      "text" => text,
      "model_id" => model,
    }
    
    # Add voice settings including speed if not default
    # ElevenLabs speed range is typically 0.5 to 2.0, but we'll map from OpenAI's 0.25-4.0 range
    if speed.to_f != 1.0
      # Map OpenAI speed range (0.25-4.0) to ElevenLabs range (approx 0.5-2.0)
      elevenlabs_speed = if speed.to_f < 0.5
                          0.5
                        elsif speed.to_f > 2.0
                          2.0
                        else
                          speed.to_f
                        end
      
      body["voice_settings"] = {
        "stability" => 0.5,
        "similarity_boost" => 0.75,
        "speed" => elevenlabs_speed
      }
    end

    unless language == "auto"
      body["language_code"] = language
    end

    unless instructions == ""
      body["instructions"] = instructions
    end

    # The CLI writes a whole file, so every model goes to the convert
    # endpoint (no /stream, no latency option, no previous_text).
    output_format = "mp3_44100_128"
    target_uri = "https://api.elevenlabs.io/v1/text-to-speech/#{voice}?output_format=#{output_format}"
  when "gemini"
    api_key = tts_api_key("gemini")

    if api_key.nil?
      return { type: "error", content: "ERROR: GEMINI_API_KEY is not set." }
    end

    # Import HTTP for API calls
    require 'json'

    headers = {
      "Content-Type" => "application/json",
      "x-goog-api-key" => api_key
    }

    # Apply speed control using natural language instructions
    # Gemini TTS doesn't have a numeric speed parameter, so we use natural language prompts
    # Note: Voice-specific style instructions removed to let each voice's natural characteristics come through
    model_name = resolve_tts_model(provider)
    speed_val = speed.to_f
    speed_instruction = if model_name.to_s.start_with?("gemini-3")
      ""  # Keep pace prefixes out of dedicated 3.x TTS prompts.
    elsif speed_val >= 1.8
      "[extremely fast] "
    elsif speed_val >= 1.4
      "Speak quickly and at a faster pace. "
    elsif speed_val >= 1.2
      "Speak at a slightly faster pace than normal. "
    elsif speed_val <= 0.6
      "Speak very slowly and deliberately. "
    elsif speed_val <= 0.8
      "Speak slowly and take your time. "
    elsif speed_val < 1.0
      "Speak at a slightly slower pace than normal. "
    else
      "Speak at a natural, conversational pace. "  # Normal speed (0.95-1.15 range)
    end

    prompt_text = speed_instruction + text
    
    body = {
      "contents" => [{
        "parts" => [{
          "text" => prompt_text
        }]
      }],
      "generationConfig" => {
        "responseModalities" => ["AUDIO"],
        "speechConfig" => {
          "voiceConfig" => {
            "prebuiltVoiceConfig" => {
              "voiceName" => voice.to_s.downcase
            }
          }
        }
      }
    }

    # The model comes from ttsChoices (model_spec.js)
    model_name = resolve_tts_model(provider)
    body = Monadic::Utils::GeminiRequest.without_storage(body)
    target_uri = "https://generativelanguage.googleapis.com/v1beta/models/#{model_name}:generateContent"
  when "openai"
    api_key = tts_api_key("openai")
    return { type: "error", content: "ERROR: OPENAI_API_KEY is not set." } if api_key.nil?

    return openai_file_speech(text, api_key: api_key, voice: voice, speed: speed, style: instructions)
  else
    # Never sent to another provider in its place.
    return { type: "error", content: "ERROR: Unsupported TTS provider: #{provider}" }
  end

  http = HTTP.headers(headers)
  begin
    res = http.timeout(connect: OPEN_TIMEOUT, write: WRITE_TIMEOUT, read: READ_TIMEOUT).post(target_uri, json: body)
    unless res.status.success?
      error_report = JSON.parse(res.body.to_s) rescue { "error" => { "message" => res.body.to_s } }
      error_message = error_report["error"] ? error_report["error"]["message"] : "API request failed"
      return { type: "error", content: "ERROR: #{error_message}" }
    end
    
    # Handle Gemini response format
    if Monadic::Utils::TtsProvider.gemini?(provider)
      begin
        gemini_response = JSON.parse(res.body.to_s)
        
        # Extract audio data from Gemini response
        if gemini_response["candidates"] && 
           gemini_response["candidates"][0] && 
           gemini_response["candidates"][0]["content"] && 
           gemini_response["candidates"][0]["content"]["parts"] &&
           gemini_response["candidates"][0]["content"]["parts"][0] &&
           gemini_response["candidates"][0]["content"]["parts"][0]["inlineData"]
          
          audio_data = gemini_response["candidates"][0]["content"]["parts"][0]["inlineData"]["data"]
          mime_type = gemini_response["candidates"][0]["content"]["parts"][0]["inlineData"]["mimeType"]
          
          # Decode base64 audio data
          require 'base64'
          decoded_audio = Base64.decode64(audio_data)
          
          # Log the actual format received
          STDERR.puts "INFO: Gemini returned audio in #{mime_type} format"
          
          decoded_audio = Monadic::Utils::TtsAudio.to_wav(decoded_audio, mime_type: mime_type)
          mime_type = "audio/wav"

          # Return both audio data and mime type for proper file extension handling
          response = {
            audio_data: decoded_audio,
            mime_type: mime_type
          }
        else
          return { type: "error", content: "ERROR: Invalid response format from Gemini API" }
        end
      rescue JSON::ParserError, Monadic::Utils::TtsAudio::InvalidWav => e
        return { type: "error", content: "ERROR: Failed to parse Gemini response: #{e.message}" }
      end
    else
      response = res.body
    end
  rescue HTTP::Error, HTTP::TimeoutError
    if num_retrial < MAX_RETRIES
      num_retrial += 1
      sleep RETRY_DELAY
      retry
    else
      return { type: "error", content: "ERROR: The request has timed out." }
    end
  end

  response
end

# OpenAI's speech of text for a file: its parts read by the audio model and
# checked (Monadic::Utils::OpenAIAudioSpeech), their MP3 joined, the speed
# applied with ffmpeg. { audio_data:, skipped: } or an error. Nothing of the
# text or of the provider's answer is printed.
def openai_file_speech(text, api_key:, voice:, speed:, style:, post: nil)
  speech = Monadic::Utils::OpenAIAudioSpeech
  parts = Monadic::Utils::SpeechParts.split(text).select { |part| speech.speakable?(part) }
  return { type: "error", content: "ERROR: There is nothing to read in the text." } if parts.empty?

  voices = list_openai_voices.map { |entry| entry["voice_id"] }
  unless voices.include?(voice.to_s)
    voice = (defined?(Monadic::Utils::ModelSpec) && Monadic::Utils::ModelSpec.get_model_property(speech::MODEL, "tts_default_voice")) || "coral"
  end
  post ||= lambda do |body|
    res = HTTP.headers("Content-Type" => "application/json", "Authorization" => "Bearer #{api_key}")
              .timeout(connect: OPEN_TIMEOUT, write: WRITE_TIMEOUT, read: READ_TIMEOUT)
              .post(speech::ENDPOINT, json: body)
    [res.status.code, res.body.to_s]
  end
  audio = +""
  audio.force_encoding(Encoding::BINARY)
  skipped = 0
  parts.each do |part|
    result = speech.speak(part, voice: voice, format: "mp3", style: style.to_s.empty? ? nil : style, post: post)
    if result[:audio]
      audio << result[:audio]
    elsif speech::RETRIED.include?(result[:reason])
      skipped += 1
    else
      return { type: "error", content: "ERROR: OpenAI speech failed (#{result[:reason]})." }
    end
  end
  return { type: "error", content: "ERROR: OpenAI did not read the text as written." } if audio.empty?

  audio = at_speed(audio, speed)
  return { type: "error", content: "ERROR: The speed could not be applied to the audio." } unless audio

  { audio_data: audio, skipped: skipped }
end

# The filters of ffmpeg's atempo for speed (0.25 to 4): each within 0.5 to
# 2, their product the speed. [] for 1.
def atempo_filters(speed)
  rest = speed.to_f.clamp(0.25, 4.0)
  return [] if (rest - 1.0).abs < 0.001

  filters = []
  while rest > 2.0
    filters << 2.0
    rest /= 2.0
  end
  while rest < 0.5
    filters << 0.5
    rest /= 0.5
  end
  filters << rest.round(4)
end

# mp3 at speed (ffmpeg, the pitch kept), the same bytes at speed 1, or nil
# when ffmpeg fails.
def at_speed(mp3, speed)
  filters = atempo_filters(speed)
  return mp3 if filters.empty?

  Dir.mktmpdir("tts-speed") do |dir|
    input = File.join(dir, "in.mp3")
    output = File.join(dir, "out.mp3")
    File.binwrite(input, mp3)
    chain = filters.map { |factor| "atempo=#{factor}" }.join(",")
    # The bitrate the speech came at (OpenAI's MP3 is about 64 to 80 kbps),
    # not ffmpeg's lower default.
    _out, _err, status = Open3.capture3("ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", input,
                                        "-filter:a", chain, "-b:a", "96k", output)
    status.success? && File.exist?(output) ? File.binread(output) : nil
  end
end

# The value of an option --name=value (the rest of the argument after the
# first "=", so a value may hold "="), or nil.
def option_value(name)
  prefix = "--#{name}="
  ARGV.find { |arg| arg.start_with?(prefix) }&.delete_prefix(prefix)
end

# Usage:

# To list providers and voices:
#   tts_query.rb --list
#
# To convert text to speech, the text read from a file:
#   tts_query.rb <textfile> --provider=<provider> --speed=<speed> --voice=<voice> --language=<language>
# or the text (and the instructions) read from stdin as a JSON object
# {"text": ..., "instructions": ...}, the audio saved in <dir> as <name>.<ext>:
#   tts_query.rb --text-from-stdin --out-dir=<dir> --name=<name> --provider=<provider> ...

# Check if --list option is specified

if ARGV.include?("--list")
  providers = list_providers
  puts JSON.pretty_generate(providers)
  exit 0
end

def usage_error(message)
  STDERR.puts "ERROR: #{message}"
  STDERR.puts "Usage:"
  STDERR.puts "  To list providers and voices:"
  STDERR.puts "    #{$PROGRAM_NAME} --list"
  STDERR.puts "  To convert text to speech:"
  STDERR.puts "    #{$PROGRAM_NAME} <textfile> --provider=<provider> --speed=<speed> --voice=<voice> --language=<language>"
  STDERR.puts "    #{$PROGRAM_NAME} #{Monadic::Utils::StdinFields::FLAG} --out-dir=<dir> --name=<name> --provider=<provider> ..."
  exit 1
end

instructions = option_value("instructions") || ""

if ARGV.include?(Monadic::Utils::StdinFields::FLAG)
  # The text and the instructions come on stdin; the audio goes in the
  # folder of the shared folder the caller chose, under the name it gave.
  begin
    fields = Monadic::Utils::StdinFields.read($stdin, %w[text instructions])
  rescue Monadic::Utils::StdinFields::Invalid => e
    usage_error(e.message)
  end
  text = fields["text"].to_s
  instructions = fields["instructions"] if fields.key?("instructions")
  save_path = option_value("out-dir")
  outfile = option_value("name")
  usage_error("An output folder (--out-dir=) is required.") if save_path.to_s.empty?
  usage_error("An output name (--name=) of letters, digits, '_' and '-' is required.") unless outfile.to_s.match?(/\A[A-Za-z0-9_-]+\z/)
else
  # Get the text file path from command line arguments
  textpath = ARGV[0]
  usage_error("Text file not found or not provided.") unless textpath && !textpath.start_with?("-") && File.exist?(textpath)

  # Read as a plain file of the shared folder, never through a link.
  text = Monadic::Utils::SharedPathGuard.read_file!(textpath, &:read).force_encoding("UTF-8")
  # The audio goes beside its text, named after it.
  save_path = File.dirname(textpath)
  outfile = File.basename(textpath, ".*")
end

# Parse command line options with default values

provider = option_value("provider") || "openai"
speed = option_value("speed") || "1.0"
voice = option_value("voice") || "alloy"
# If language is not specified, "auto" is used by default
language = option_value("language") || "auto"

response_format = "mp3"

# Validate text content

if text.nil? || text.empty?
  STDERR.puts "ERROR: No text content in the file."
  exit 1
end

begin
  # Make API request to convert text to speech

  response = tts_api_request(text,
                           provider: provider,
                           response_format: response_format,
                           speed: speed,
                           voice: voice,
                           language: language,
                           instructions: instructions)

  # Handle API error response (check both symbol and string keys for compatibility)

  if response.is_a?(Hash) && (response[:type] == "error" || response["type"] == "error")
    error_content = response[:content] || response["content"]
    # Use STDERR so send_command captures the error message properly
    STDERR.puts error_content
    exit 1
  end

  # Determine file extension based on provider and response
  file_extension = if (Monadic::Utils::TtsProvider.gemini?(provider)) && response.is_a?(Hash) && response[:mime_type]
    # Extract extension from mime type (e.g., "audio/wav" -> "wav")
    mime_ext = response[:mime_type].split("/").last
    # Default to wav if we can't determine the format
    %w[mp3 wav ogg flac aac].include?(mime_ext) ? mime_ext : "wav"
  else
    "mp3"
  end
  
  filename = "#{outfile}.#{file_extension}"
  file_path = File.join(save_path, filename)

  # Save the audio file
  audio_content = response.is_a?(Hash) ? response[:audio_data] : response
  skipped = response.is_a?(Hash) ? response[:skipped].to_i : 0

  Monadic::Utils::SharedPathGuard.write_file!(file_path, audio_content)

  # Display appropriate message based on file format
  if (Monadic::Utils::TtsProvider.gemini?(provider)) && file_extension != "mp3"
    puts "Text-to-speech audio saved to #{filename} (#{file_extension.upcase} format)"
  else
    puts "Text-to-speech audio MP3 saved to #{filename}"
  end
  # Parts of the text that were not read as written are left out of it.
  puts "#{skipped} part(s) of the text were left out: they were not read as written." if skipped.positive?
rescue StandardError => e
  puts "An error occurred: #{e.message}"
  puts e.backtrace.join("\n")
end

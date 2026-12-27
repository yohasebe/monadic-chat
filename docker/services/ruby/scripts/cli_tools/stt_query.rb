#!/usr/bin/env ruby

# Add lib path for SSL configuration
$LOAD_PATH.unshift('/monadic/lib') if File.directory?('/monadic/lib')
$LOAD_PATH.unshift(File.expand_path('../../lib', __dir__)) if File.directory?(File.expand_path('../../lib', __dir__))

require "securerandom"
require "stringio"
require_relative "../../lib/monadic/utils/shared_path_guard"
require "base64"
require "http"
require_relative "../../lib/monadic/utils/secret_references"
require_relative "../../lib/monadic/utils/model_spec"

# Configure SSL to avoid CRL check errors
begin
  require 'monadic/utils/ssl_configuration'
  Monadic::Utils::SSLConfiguration.configure!
rescue LoadError
  # SSL configuration not available, continue without it
end

API_ENDPOINT = "https://api.openai.com/v1"
OPEN_TIMEOUT = 10
READ_TIMEOUT = 180
WRITE_TIMEOUT = 60
MAX_RETRIES = 5
RETRY_DELAY = 1

# Resolve default STT model from providerDefaults SSOT
def default_stt_model
  Monadic::Utils::ModelSpec.default_audio_model("openai")
end

def stt_api_request(audiofile, response_format = "text", lang_code = nil, model = nil)
  model ||= default_stt_model
  num_retrial = 0

  api_key = Monadic::Utils::SecretReferences.config_value("OPENAI_API_KEY")

  url = "#{API_ENDPOINT}/audio/transcriptions"
  response = nil

  begin
    options = {
      # Read as a plain file of the shared folder, never through a link.
      file: HTTP::FormData::File.new(StringIO.new(Monadic::Utils::SharedPathGuard.read_file!(audiofile, &:read)), filename: File.basename(audiofile)),
      model: model,
      response_format: response_format
    }
    options.merge!(Monadic::Utils::ModelSpec.stt_language_param(model, lang_code, form: true))

    if response_format == "json"
      options["include[]"] = ["logprobs"]
    end

    form_data = HTTP::FormData.create(options)
    response = HTTP.headers(
      "Content-Type": form_data.content_type,
      Authorization: "Bearer #{api_key}"
    ).timeout(connect: OPEN_TIMEOUT, write: WRITE_TIMEOUT, read: READ_TIMEOUT).post(url, body: form_data.to_s)
  rescue HTTP::Error, HTTP::TimeoutError => e
    if num_retrial < MAX_RETRIES
      num_retrial += 1
      sleep RETRY_DELAY
      retry
    else
      return { type: "error", content: "ERROR: #{e.message}" }
    end
  end

  if response.status.success?
    response.body
  else
    pp "Error: #{response.status} - #{response.body}"
    { type: "error", content: "Speech-to-Text API Error" }
  end
end

audiofile = ARGV[0]
outpath = ARGV[1] || "."
response_format = ARGV[2] || "json"  # Changed default from srt to json
lang_code = ARGV[3] || nil
model = ARGV[4] || default_stt_model  # Resolved from providerDefaults SSOT

if audiofile.nil?
  puts "ERROR: No audio file provided."
  exit 1
end

begin
  # Detect the file format from the extension
  format = File.extname(audiofile).sub(/^\./, '') # Remove leading dot
  
  # Normalize format to one that OpenAI API supports
  # OpenAI API supports: "mp3", "mp4", "mpeg", "mpga", "m4a", "wav", or "webm"
  format = "mp3" if format == "mpeg" || format == "audio/mpeg"
  format = "mp4" if format == "mp4a-latm"
  format = "wav" if %w[x-wav wave].include?(format)
  
  # Default to mp3 for empty or unsupported formats for better compatibility
  format = "mp3" if format.empty? || !%w[mp3 mp4 mpeg mpga m4a wav webm].include?(format)
  
  puts "Using audio format: #{format}, model: #{model}"
  
  response = stt_api_request(audiofile, response_format, lang_code, model)
  outfile = "#{outpath}/stt_#{Time.now.strftime("%Y%m%d_%H%M%S")}.json"
  Monadic::Utils::SharedPathGuard.write_file!(outfile, response.to_s)
  puts response
rescue StandardError => e
  pp e.message
  pp e.backtrace
  pp e.inspect
  puts "An error occurred: #{e.message}"
end

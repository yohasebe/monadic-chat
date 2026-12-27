#!/usr/bin/env ruby

require "base64"
require "json"
require "optparse"
require "securerandom"
require_relative "../../lib/monadic/utils/http_client"
require_relative "../../lib/monadic/utils/shared_path_guard"
require_relative "../../lib/monadic/utils/stdin_fields"
require_relative "../../lib/monadic/utils/tool_image_utils"
require_relative "../../lib/monadic/utils/ssl_configuration"
require_relative "../../lib/monadic/utils/secret_references"
require_relative "../../lib/monadic/utils/model_spec"
require_relative "../../lib/monadic/utils/error_formatter"

Monadic::Utils::SSLConfiguration.configure! if defined?(Monadic::Utils::SSLConfiguration)

# One video from a description (and one image), by Meta's video model: one
# job, asked for once, waited for, then saved in a folder of the shared one.
API_URL = "https://api.meta.ai/v1/videos"
RATIOS = %w[16:9 4:3 1:1 3:4 9:16 21:9 auto].freeze
SECONDS = (4..30)
POLL_SECONDS = 10
# Checks in a row that may fail before a job that was paid for is given up.
FAILED_CHECKS = 5
# Said when Meta was asked and what became of the video is not known.
MAY_EXIST = "Meta may have made the video all the same: it may be charged, and is kept there for 30 days"

def parse_options(argv)
  options = { duration: 5, max_wait: 500 }
  OptionParser.new do |opts|
    opts.banner = "Usage: video_generator_meta.rb [options]"
    opts.on("-p", "--prompt PROMPT", "What to make") { |prompt| options[:prompt] = prompt }
    opts.on(Monadic::Utils::StdinFields::FLAG, "Read the prompt from stdin, as a JSON object with \"prompt\"") do
      fields = Monadic::Utils::StdinFields.read($stdin, %w[prompt])
      options[:prompt] = fields["prompt"] if fields.key?("prompt")
    end
    opts.on("-d", "--duration SECONDS", Integer, "4 to 30 (default: 5)") { |seconds| options[:duration] = seconds }
    opts.on("-a", "--aspect-ratio RATIO", "#{RATIOS.join(', ')} (default: 16:9, auto with an image)") { |ratio| options[:aspect_ratio] = ratio }
    opts.on("-i", "--image PATH", "The image to start from") { |path| options[:image] = path }
    opts.on("--out-dir PATH", "The folder of the shared folder to save in") { |dir| options[:out_dir] = dir }
    opts.on("--max-wait SECONDS", Integer, "Longest wait (default: 500)") { |seconds| options[:max_wait] = seconds }
  end.parse!(argv)
  options
end

# nil when the options are usable, or why not.
def options_error(options)
  return "Prompt is required" if options[:prompt].to_s.strip.empty?
  return "Duration must be between #{SECONDS.min} and #{SECONDS.max} seconds" unless SECONDS.cover?(options[:duration])
  return "Invalid aspect ratio. Allowed: #{RATIOS.join(', ')}" if options[:aspect_ratio] && !RATIOS.include?(options[:aspect_ratio])
  return "The folder to save in is not a folder of the shared folder" unless save_folder(options)

  nil
end

def save_folder(options)
  options[:out_dir] && Monadic::Utils::SharedPathGuard.shared_dir(options[:out_dir])
end

def request_body(options)
  body = { model: Monadic::Utils::ModelSpec.default_video_model("meta"), prompt: options[:prompt],
           duration: options[:duration], resolution: "720p",
           ratio: options[:aspect_ratio] || (options[:image] ? "auto" : "16:9") }
  return body unless options[:image]

  bytes = Monadic::Utils::SharedPathGuard.read_file!(options[:image], &:read)
  mime = Monadic::Utils::ToolImageUtils.image_media_type(bytes)
  raise ArgumentError, "#{File.basename(options[:image])} is not a PNG, JPEG, GIF or WebP image" unless mime

  body[:reference_images] = [{ image_url: "data:#{mime};base64,#{Base64.strict_encode64(bytes)}" }]
  body[:prompt] = "#{body[:prompt]}\nThe video starts from @Image1." unless body[:prompt].include?("@Image1")
  body
end

def failure(text)
  { success: false, error: Monadic::Utils::ErrorFormatter.scrub_identifiers(text.to_s) }
end

def answer_of(response)
  parsed = JSON.parse(response.body.to_s)
  parsed.is_a?(Hash) ? parsed : {}
rescue JSON::ParserError
  {}
end

def error_of(answer, otherwise)
  (answer["error"]["message"] if answer["error"].is_a?(Hash)) || otherwise
end

# The finished job, or a failure ({ success: false, ... }).
def wait_for(id, headers, max_wait)
  failed = 0
  (max_wait / POLL_SECONDS).times do
    sleep POLL_SECONDS
    begin
      response = Monadic::Utils::HttpClient.rest.headers(headers).get("#{API_URL}/#{id}")
      ok = response.status.success?
    rescue HTTP::Error
      ok = false
    end
    unless ok
      failed += 1
      return failure("The state of the video could not be read. #{MAY_EXIST}") if failed >= FAILED_CHECKS

      next
    end
    failed = 0
    job = answer_of(response)
    case job["status"]
    when "completed" then return job
    when "failed" then return failure(error_of(job, "The video could not be made"))
    end
  end
  failure("The video was not ready after #{max_wait} seconds. #{MAY_EXIST}")
end

def generate_video(options)
  api_key = Monadic::Utils::SecretReferences.config_value("META_API_KEY")
  return failure("META_API_KEY is not set") if api_key.to_s.strip.empty?

  headers = { "Authorization" => "Bearer #{api_key}" }
  body = request_body(options)
  asked = true
  response = Monadic::Utils::HttpClient.generation.headers(headers).post(API_URL, json: body)
  job = answer_of(response)
  return failure(error_of(job, "Meta answered with status #{response.status.code}")) unless response.status.success?

  id = job["id"].to_s
  return failure("Meta named no video") unless id.match?(/\A[A-Za-z0-9_-]+\z/)

  done = wait_for(id, headers, options[:max_wait])
  return done if done[:success] == false

  video = Monadic::Utils::HttpClient.download.headers(headers).get("#{API_URL}/#{id}/content")
  return failure("The video could not be downloaded. #{MAY_EXIST}") unless video.status.success?

  filename = "meta_video_#{Time.now.to_i}_#{SecureRandom.hex(3)}.mp4"
  Monadic::Utils::SharedPathGuard.write_file!(File.join(save_folder(options), filename), video.body.to_s)
  { success: true, filename: filename, model: body[:model], duration: body[:duration], aspect_ratio: body[:ratio] }
rescue HTTP::Error, ArgumentError, SystemCallError => e
  failure([e.message, (MAY_EXIST if asked)].compact.join(". "))
end

if __FILE__ == $PROGRAM_NAME
  begin
    options = parse_options(ARGV)
    problem = options_error(options)
  rescue OptionParser::ParseError, Monadic::Utils::StdinFields::Invalid => e
    problem = e.message
  end
  result = problem ? failure(problem) : generate_video(options)
  puts JSON.generate(result)
  exit 1 unless result[:success]
end

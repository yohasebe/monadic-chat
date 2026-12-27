#!/usr/bin/env ruby

require "base64"
require "json"
require "optparse"
require "securerandom"
require_relative "../../lib/monadic/utils/http_client"
require_relative "../../lib/monadic/utils/stdin_fields"
require_relative "../../lib/monadic/utils/tool_image_utils"
require_relative "../../lib/monadic/utils/ssl_configuration"
require_relative "../../lib/monadic/utils/secret_references"
require_relative "../../lib/monadic/utils/model_spec"
require_relative "../../lib/monadic/utils/error_formatter"
require_relative "../../lib/monadic/workbench/job_output"

Monadic::Utils::SSLConfiguration.configure! if defined?(Monadic::Utils::SSLConfiguration)

# One image from a description, or from the images the server put in the
# run's input folder and what to change, by Meta's image model: one request,
# never sent again. The image goes in the run's output folder.
API_URL = "https://api.meta.ai/v1/images"
MAX_IMAGES = 10
READ_TIMEOUT = 240
# Whether a request was handed to the API (the server keeps the images it
# was given as sent only then).
POSTED = { value: false }

def parse_options(argv)
  options = { operation: "generate", job_inputs: [] }
  OptionParser.new do |opts|
    opts.banner = "Usage: image_generator_meta.rb [options]"
    opts.on("-p", "--prompt PROMPT", "What to make, or what to change") { |prompt| options[:prompt] = prompt }
    opts.on(Monadic::Utils::StdinFields::FLAG, "Read the prompt from stdin, as a JSON object with \"prompt\"") do
      fields = Monadic::Utils::StdinFields.read($stdin, %w[prompt])
      options[:prompt] = fields["prompt"] if fields.key?("prompt")
    end
    opts.on("-o", "--operation OPERATION", %w[generate edit], "generate or edit") { |op| options[:operation] = op }
    opts.on("-s", "--size SIZE", "Width x height in pixels (omitted: the model chooses)") { |size| options[:size] = size }
    opts.on("--out-dir DIR", "The run's output folder") { |dir| options[:out_dir] = dir }
    opts.on("--job-input PATH", "An image of the run's input folder, to edit (repeatable)") { |path| options[:job_inputs] << path }
  end.parse!(argv)
  options
end

# nil when the options are usable, or why not.
def options_error(options)
  return "A prompt is required" if options[:prompt].to_s.strip.empty?
  return "An output folder is required" unless options[:out_dir]
  return "An image is required for an edit" if options[:operation] == "edit" && options[:job_inputs].empty?
  return "At most #{MAX_IMAGES} images can be edited" if options[:job_inputs].size > MAX_IMAGES

  Monadic::Workbench::JobOutput.checked_dir!(options[:out_dir], part: "out")
  nil
rescue Monadic::Workbench::JobOutput::Refused => e
  "The output folder is refused: #{e.message}"
end

def data_url(path, job)
  bytes = Monadic::Workbench::JobOutput.read_input(path, job: job)
  mime = Monadic::Utils::ToolImageUtils.image_media_type(bytes)
  raise ArgumentError, "#{File.basename(path)} is not a PNG, JPEG, GIF or WebP image" unless mime

  "data:#{mime};base64,#{Base64.strict_encode64(bytes)}"
end

def request_body(options)
  body = { model: Monadic::Utils::ModelSpec.default_image_model("meta"), prompt: options[:prompt],
           n: 1, output_format: "png" }
  body[:size] = options[:size] if options[:size]
  if options[:operation] == "edit"
    job = File.dirname(options[:out_dir])
    body[:images] = options[:job_inputs].map { |path| { image_url: data_url(path, job) } }
  end
  body
end

def generate_image(options)
  api_key = Monadic::Utils::SecretReferences.config_value("META_API_KEY")
  return { success: false, message: "META_API_KEY is not set" } if api_key.to_s.strip.empty?

  body = request_body(options)
  POSTED[:value] = true
  response = Monadic::Utils::HttpClient.generation(read: READ_TIMEOUT)
                                       .headers("Authorization" => "Bearer #{api_key}")
                                       .post("#{API_URL}/#{options[:operation] == 'edit' ? 'edits' : 'generations'}", json: body)
  answer = JSON.parse(response.body.to_s) rescue {}
  unless response.status.success?
    why = answer.dig("error", "message") if answer["error"].is_a?(Hash)
    return { success: false, message: Monadic::Utils::ErrorFormatter.scrub_identifiers(why || "Meta answered with status #{response.status.code}") }
  end

  image = answer.dig("data", 0, "b64_json")
  return { success: false, message: "Meta returned no image" } if image.to_s.empty?

  filename = "#{Time.now.to_i}_#{SecureRandom.hex(4)}.png"
  Monadic::Workbench::JobOutput.write!(options[:out_dir], filename, Base64.decode64(image))
  { success: true, filename: filename, model: body[:model] }
rescue HTTP::Error, ArgumentError, Monadic::Workbench::JobOutput::Refused => e
  { success: false, message: e.message }
end

if __FILE__ == $PROGRAM_NAME
  begin
    options = parse_options(ARGV)
    problem = options_error(options)
  rescue OptionParser::ParseError, Monadic::Utils::StdinFields::Invalid => e
    problem = e.message
  end
  result = problem ? { success: false, message: problem } : generate_image(options)
  result[:posted] = true if POSTED[:value]
  puts JSON.generate(result)
  exit 1 unless result[:success]
end

#!/usr/bin/env ruby

require "base64"
require_relative "../../lib/monadic/utils/shared_path_guard"
require_relative "../../lib/monadic/utils/stdin_fields"
require_relative "../../lib/monadic/utils/tool_image_utils"
require "http"
require "json"
require "optparse"
require "securerandom"
require_relative "../../lib/monadic/utils/ssl_configuration"
require_relative "../../lib/monadic/utils/secret_references"
require_relative "../../lib/monadic/utils/model_spec"
require_relative "../../lib/monadic/utils/error_formatter"
require_relative "../../lib/monadic/workbench/job_output"

if defined?(Monadic::Utils::SSLConfiguration)
  Monadic::Utils::SSLConfiguration.configure!
end

# Resolve default image model from providerDefaults SSOT
def default_grok_image_model
  Monadic::Utils::ModelSpec.default_image_model("xai")
rescue
  nil
end

# Selectable image models (SSOT: providerDefaults.xai.image).
def grok_image_models
  Monadic::Utils::ModelSpec.get_provider_models("xai", "image") || []
rescue
  []
end

# Unknown or blank input resolves to the default, so a stale or hallucinated
# model name never reaches the API.
def resolve_grok_image_model(requested)
  name = requested.to_s.strip
  return default_grok_image_model if name.empty?
  return name if grok_image_models.include?(name)

  warn "Unknown image model #{name.inspect}; using the default" if ENV["EXTRA_LOGGING"]
  default_grok_image_model
end

# xAI error text names the account's team UUID when a model is not enabled for
# it. This message reaches the chat and is saved with the conversation, so the
# identifier is scrubbed before it leaves the script; the EXTRA_LOGGING trace
# keeps the untouched text for debugging.
def scrub_account_ids(text)
  Monadic::Utils::ErrorFormatter.scrub_identifiers(text)
end

# Encode an image file as a data URI string, typed by its signature: a file
# that does not start like an image is refused before anything is sent.
def encode_image_as_data_uri(file_path)
  bytes = Monadic::Utils::SharedPathGuard.read_file!(file_path, &:read)
  mime = Monadic::Utils::ToolImageUtils.image_media_type(bytes)
  raise ArgumentError, "#{File.basename(file_path)} is not a PNG, JPEG, GIF or WebP image" unless mime

  "data:#{mime};base64,#{Base64.strict_encode64(bytes)}"
end

# Resolve image file path from shared folders
def resolve_image_path(filename)
  return filename if File.exist?(filename)

  basename = File.basename(filename)
  ["/monadic/data/", File.expand_path("~/monadic/data/")].each do |dir|
    path = File.join(dir, basename)
    return path if File.exist?(path)
  end
  nil
end

# Parse command line arguments. Kept as a function (with the invocation behind
# a __FILE__ guard at the bottom) so specs can require this file and exercise
# the pieces in-process instead of spawning the script — spawning is what let a
# unit test reach the real API and bill for an image.
def parse_options(argv)
  options = { operation: "generate", images: [] }
  OptionParser.new do |opts|
    opts.banner = "Usage: image_generator_grok.rb [options]"

    opts.on("-p", "--prompt PROMPT", "The prompt to generate/edit an image") do |prompt|
      options[:prompt] = prompt
    end

    opts.on(Monadic::Utils::StdinFields::FLAG, "Read the prompt from stdin, as a JSON object with \"prompt\"") do
      fields = Monadic::Utils::StdinFields.read($stdin, %w[prompt])
      options[:prompt] = fields["prompt"] if fields.key?("prompt")
    rescue Monadic::Utils::StdinFields::Invalid => e
      puts "ERROR: #{e.message}"
      exit 1
    end

    opts.on("-o", "--operation OPERATION", "Operation: generate, edit") do |op|
      options[:operation] = op
      unless %w[generate edit].include?(op)
        puts "ERROR: Invalid operation '#{op}'. Must be 'generate' or 'edit'."
        exit 1
      end
    end

    opts.on("-a", "--aspect-ratio RATIO", "Aspect ratio (see imageGenerationOptions.xai)") do |ratio|
      options[:aspect_ratio] = ratio
    end

    opts.on("-q", "--quality QUALITY", "Image quality (omitted: API default)") do |quality|
      options[:quality] = quality
    end

    opts.on("-i", "--image IMAGE", "Image file path for editing (can be specified multiple times, max 5)") do |img|
      options[:images] << img
    end

    opts.on("-m", "--model MODEL", "Image model to use (defaults to the provider default)") do |model|
      options[:model] = model
    end

    opts.on("--tries COUNT", Integer, "How many requests may be sent (1: none is sent again, with this model or another)") do |count|
      options[:tries] = count
    end

    opts.on("--out-dir DIR", "Job folder the server made to receive the image (instead of the shared folder)") do |dir|
      options[:out_dir] = dir
    end

    opts.on("--job-input PATH", "Image the server put in the job's input folder, to edit (can be given more than once)") do |path|
      (options[:job_inputs] ||= []) << path
    end
  end.parse!(argv)
  options
end

# Returns nil when the options are usable, or the error message to print.
def validate_options(options)
  return "ERROR: A prompt is required. Use -p or --prompt to specify the prompt." unless options[:prompt]

  inputs = options[:images].size + Array(options[:job_inputs]).size
  if options[:operation] == "edit" && inputs.zero?
    return "ERROR: At least one image is required for edit operation. Use -i or --image."
  end
  return "❌ Maximum 5 images allowed for xAI edit API." if inputs > 5

  if options[:out_dir]
    begin
      Monadic::Workbench::JobOutput.checked_dir!(options[:out_dir], part: "out")
    rescue Monadic::Workbench::JobOutput::Refused => e
      return "ERROR: The output folder is refused: #{e.message}"
    end
  end

  nil
end

# The images to edit as data URIs, read once (a try again sends the same):
# images of the shared folder, and those the server put in the job's input
# folder (read only from there, for the run that writes to out_dir).
# Whether a request was handed to the API (the server keeps the images
# it was given as sent only then).
POSTED = { value: false }

def encode_inputs(images, job_inputs, out_dir)
  encoded = images.map do |img_path|
    resolved = resolve_image_path(img_path)
    raise ArgumentError, "Image file not found: #{img_path}" unless resolved

    encode_image_as_data_uri(resolved)
  end
  job = out_dir && File.dirname(out_dir)
  Array(job_inputs).each do |path|
    bytes = Monadic::Workbench::JobOutput.read_input(path, job: job)
    mime = Monadic::Utils::ToolImageUtils.image_media_type(bytes)
    raise ArgumentError, "#{File.basename(path)} is not a PNG, JPEG, GIF or WebP image" unless mime

    encoded << "data:#{mime};base64,#{Base64.strict_encode64(bytes)}"
  end
  encoded
end

# tries: how many requests may be sent in all (1: none is sent again after a
# failure, with this model or with another); nil leaves both as they are.
def generate_image(prompt, operation: "generate", aspect_ratio: nil, quality: nil, images: [], model: nil, num_retrials: 3,
                   job_inputs: [], out_dir: nil, encoded: nil, tries: nil)
  num_retrials = [tries.to_i, 1].max if tries
  if images.size + Array(job_inputs).size > 5
    return { original_prompt: prompt, success: false, message: "❌ Maximum 5 images allowed for xAI edit API." }
  end
  if quality && !Monadic::Utils::ModelSpec.image_options("xai", "quality").include?(quality)
    return { original_prompt: prompt, success: false, message: "❌ Invalid quality: #{quality}" }
  end
  model ||= default_grok_image_model
  if operation == "edit" && encoded.nil?
    begin
      encoded = encode_inputs(images, job_inputs, out_dir)
    rescue ArgumentError, Monadic::Workbench::JobOutput::Refused => e
      return { original_prompt: prompt, success: false, message: e.message }
    end
  end
  api_key = Monadic::Utils::SecretReferences.config_value("XAI_API_KEY")

  res = nil

  begin
    headers = {
      "Content-Type": "application/json",
      Authorization: "Bearer #{api_key}"
    }

    case operation
    when "generate"
      url = "https://api.x.ai/v1/images/generations"
      body = {
        model: model,
        prompt: prompt,
        n: 1,
        response_format: "b64_json"
      }
      body[:aspect_ratio] = aspect_ratio if aspect_ratio

    when "edit"
      url = "https://api.x.ai/v1/images/edits"
      body = {
        model: model,
        prompt: prompt,
        n: 1,
        response_format: "b64_json"
      }

      encoded_images = encoded.map { |url| { type: "image_url", url: url } }

      # xAI uses "image" for single, "images" for multiple
      if encoded_images.size == 1
        body[:image] = encoded_images.first
      else
        body[:images] = encoded_images
      end
    end

    body[:quality] = quality if quality

    puts "Sending #{operation} request with prompt: #{prompt}" if ENV["EXTRA_LOGGING"]
    POSTED[:value] = true
    res = HTTP.headers(headers).timeout(120).post(url, json: body)
  rescue HTTP::Error, HTTP::TimeoutError => e
    error_msg = "ERROR: #{e.message}"
    return { original_prompt: prompt, success: false, message: error_msg }
  end

  if res.status.success?
    json = JSON.parse(res.body)
    data = json["data"].first
    base64_data = data["b64_json"]
    revised_prompt = data["revised_prompt"]

    if base64_data.nil?
      error_msg = "Error: No image data received from the API."
      return { original_prompt: prompt, success: false, message: error_msg }
    else
      image_data = Base64.decode64(base64_data)
    end

    # Random suffix: Time.now.to_i has 1-second resolution, so concurrent
    # generations (e.g. parallel Conduit jobs) would otherwise collide on the
    # same output filename. The caller reads the name from this script's output.
    filename = "#{Time.now.to_i}_#{SecureRandom.hex(4)}.png"
    if out_dir
      # A job folder the server made: a new file there, nothing else.
      Monadic::Workbench::JobOutput.write!(out_dir, filename, image_data)
    else
      primary_save_path = "/monadic/data/"
      secondary_save_path = File.expand_path("~/monadic/data/")
      save_path = Dir.exist?(primary_save_path) ? primary_save_path : secondary_save_path
      Monadic::Utils::SharedPathGuard.write_file!(File.join(save_path, filename), image_data)
    end

    { original_prompt: prompt, revised_prompt: revised_prompt, success: true, filename: filename }
  else
    error_msg = begin
      error_response = JSON.parse(res.body)
      if error_response.is_a?(Hash) && error_response['error']
        (error_response['error']['message'] rescue "Error with API response")
      else
        "Error with API response: #{error_response.to_s[0..100]}"
      end
    rescue JSON::ParserError
      "Error parsing API response"
    end

    # Whether a model is available to this account can only be learned by
    # asking: the API answers "does not exist OR you have no access" as one
    # error. Retry once with the default so a bad choice degrades to a working
    # image. The model != fallback guard also stops the retry from recursing.
    fallback = default_grok_image_model
    if fallback && model != fallback && tries.nil?
      warn "Image model #{model.inspect} failed (#{error_msg}); retrying with #{fallback.inspect}" if ENV["EXTRA_LOGGING"]
      retried = generate_image(prompt, operation: operation, aspect_ratio: aspect_ratio, quality: quality,
                               images: images, model: fallback, num_retrials: 0,
                               job_inputs: job_inputs, out_dir: out_dir, encoded: encoded)
      if retried.is_a?(Hash) && retried[:success]
        retried[:fallback_from] = model
        retried[:message] = "Requested model #{model} was unavailable; generated with #{fallback} instead."
        return retried
      end
    end

    return { original_prompt: prompt, success: false, message: scrub_account_ids(error_msg) }
  end
rescue StandardError => e
  error_msg = "Error: #{e.message}"
  puts error_msg
  puts e.backtrace

  num_retrials -= 1
  if num_retrials.positive?
    sleep 1
    return generate_image(prompt, operation: operation, aspect_ratio: aspect_ratio, quality: quality, images: images,
                          model: model, num_retrials: num_retrials, job_inputs: job_inputs, out_dir: out_dir,
                          encoded: encoded, tries: (num_retrials if tries))
  else
    return { original_prompt: prompt, success: false, message: "Error: Image operation failed after multiple attempts." }
  end
end

if __FILE__ == $PROGRAM_NAME
  options = parse_options(ARGV)
  if (message = validate_options(options))
    puts message
    exit 1
  end

  res = generate_image(options[:prompt], operation: options[:operation], aspect_ratio: options[:aspect_ratio], quality: options[:quality],
                       images: options[:images], model: resolve_grok_image_model(options[:model]),
                       job_inputs: Array(options[:job_inputs]), out_dir: options[:out_dir], tries: options[:tries])
  res[:posted] = true if POSTED[:value] && res.is_a?(Hash)
  puts JSON.pretty_generate(res)
end

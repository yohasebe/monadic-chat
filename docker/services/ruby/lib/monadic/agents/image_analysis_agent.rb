# frozen_string_literal: true

require "base64"
require "http"
require_relative "../utils/gemini_request"
require_relative "../utils/environment"
require_relative "../utils/shared_path_guard"
require_relative "../utils/provider_capabilities"
require_relative "../utils/provider_response"

# ImageAnalysisAgent analyzes an image with the app's own provider's Vision
# API. Which providers it can call is Monadic::Utils::ProviderCapabilities
# (:image); for any other provider, or without that provider's key, it
# returns an error rather than sending the image to another provider.

module ImageAnalysisAgent
  # Provider key mapping for ModelSpec (which uses canonical keys)
  VISION_PROVIDER_MAP = {
    "openai"    => "openai",
    "anthropic" => "anthropic",
    "google"    => "gemini",
    "xai"       => "xai",
    "mistral"   => "mistral",
    "cohere"    => "cohere",
    "deepseek"  => "deepseek",
    "meta"      => "meta"
  }.freeze

  # Resolve the default vision model for a provider via providerDefaults SSOT
  def self.vision_model_for(provider)
    canonical = VISION_PROVIDER_MAP[provider]
    Monadic::Utils::ModelSpec.default_vision_model(canonical) if canonical
  end

  # Returns a hash of provider => default vision model
  def self.vision_models
    VISION_PROVIDER_MAP.each_with_object({}) do |(provider, _), h|
      h[provider] = vision_model_for(provider)
    end
  end

  VISION_API_KEYS = {
    "openai"    => "OPENAI_API_KEY",
    "anthropic" => "ANTHROPIC_API_KEY",
    "google"    => "GEMINI_API_KEY",
    "xai"       => "XAI_API_KEY",
    "mistral"   => "MISTRAL_API_KEY",
    "cohere"    => "COHERE_API_KEY",
    "deepseek"  => "DEEPSEEK_API_KEY",
    "meta"      => "META_API_KEY"
  }.freeze

  VISION_PROVIDERS = VISION_PROVIDER_MAP.keys.freeze

  IMAGE_CONNECT_TIMEOUT = 10
  IMAGE_READ_TIMEOUT = 60
  IMAGE_WRITE_TIMEOUT = 30
  IMAGE_MAX_RETRIES = 1
  IMAGE_MAX_FILE_SIZE = 10 * 1024 * 1024 # 10MB

  def image_analysis_agent(message:, image_path:, detail: nil)
    # 1. The app's own provider, or an error (never another provider)
    resolved = Monadic::Utils::ProviderCapabilities.resolve(:image, analysis_app_provider)
    return resolved[:error] if resolved[:error]

    provider = resolved[:provider]

    # 2. Load and encode the image
    image_data = prepare_image_for_analysis(image_path)
    return image_data if image_data.is_a?(String) # Error message

    # 3. Get API key
    api_key = CONFIG[VISION_API_KEYS[provider]].to_s.strip

    # 4. Call provider-specific Vision API
    model = ImageAnalysisAgent.vision_model_for(provider)

    if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
      puts "[ImageAnalysisAgent] Using provider: #{provider}, model: #{model}"
    end

    case provider
    when "openai"    then vision_query_openai(message, image_data, model, api_key, detail: detail)
    when "anthropic" then vision_query_claude(message, image_data, model, api_key)
    when "google"    then vision_query_gemini(message, image_data, model, api_key)
    when "xai"       then vision_query_grok(message, image_data, model, api_key)
    when "mistral"   then vision_query_mistral(message, image_data, model, api_key)
    when "cohere"    then vision_query_cohere(message, image_data, model, api_key)
    when "deepseek"  then vision_query_deepseek(message, image_data, model, api_key)
    when "meta"      then vision_query_meta(message, image_data, model, api_key)
    end
  rescue => e
    "ERROR: Image analysis failed: #{e.message}"
  end

  private

  def analysis_app_provider
    settings["provider"] || settings[:provider]
  end

  def prepare_image_for_analysis(image_path)
    path = Monadic::Utils::SharedPathGuard.resolve_in_shared!(
      image_path, extensions: Monadic::Utils::SharedPathGuard::IMAGE_EXTENSIONS, kind: "image"
    )


    # Detect MIME type
    ext = File.extname(path).delete_prefix(".").downcase
    mime_type = case ext
                when "jpg", "jpeg" then "image/jpeg"
                when "png" then "image/png"
                when "gif" then "image/gif"
                when "webp" then "image/webp"
                else
                  return "ERROR: Unsupported image format: #{ext}. Supported: jpg, jpeg, png, gif, webp"
                end

    # Read once, as a plain file of the shared folder (never through a link
    # swapped in after the check above), with the size checked on what is read.
    raw = Monadic::Utils::SharedPathGuard.read_bytes!(path, limit: IMAGE_MAX_FILE_SIZE)
    return "ERROR: Image file too large. Maximum: 10MB" unless raw

    base64 = Base64.strict_encode64(raw)

    { base64: base64, mime_type: mime_type }
  rescue Monadic::Utils::SharedPathGuard::InvalidPath => e
    "ERROR: #{e.message}"
  end

  # The app's own vision provider, or nil. Kept for callers that only need
  # the name; it never picks another provider.
  def resolve_vision_provider
    Monadic::Utils::ProviderCapabilities.resolve(:image, analysis_app_provider)[:provider]
  end

  def vision_http_post(uri, headers, body)
    retries = 0
    begin
      res = HTTP.headers(headers)
               .timeout(connect: IMAGE_CONNECT_TIMEOUT,
                        write: IMAGE_WRITE_TIMEOUT,
                        read: IMAGE_READ_TIMEOUT)
               .post(uri, json: body)
      res
    rescue HTTP::Error, HTTP::TimeoutError => e
      if retries < IMAGE_MAX_RETRIES
        retries += 1
        sleep 1
        retry
      end
      raise e
    end
  end

  # --- Provider-specific Vision API implementations ---

  def vision_query_openai(message, image_data, model, api_key, detail: nil)
    uri = "https://api.openai.com/v1/chat/completions"
    headers = {
      "Content-Type" => "application/json",
      "Authorization" => "Bearer #{api_key}"
    }
    # Output-token key sourced from OpenAIHelper::OUTPUT_TOKEN_KEY (SSOT).
    # GPT-5.x requires `max_completion_tokens`; older models accept it.
    # Omit temperature: GPT-5.x rejects it.
    body = {
      model: model,
      OpenAIHelper::OUTPUT_TOKEN_KEY => 1000,
      messages: [
        {
          role: "user",
          content: [
            { type: "text", text: message },
            { type: "image_url", image_url: { url: "data:#{image_data[:mime_type]};base64,#{image_data[:base64]}" } }
          ]
        }
      ]
    }
    # Unasked, a reasoning model reasons at its own default level and can
    # spend the output budget on it, leaving the description empty.
    lowest = Monadic::Utils::ModelSpec.lowest_reasoning_effort(model)
    body[:reasoning_effort] = lowest if lowest
    # Optional fidelity control (the platform accepts
    # low/high/auto/original across GPT-5.x; "original" preserves full
    # resolution). Omitted by default so existing behavior is unchanged.
    if %w[low high auto original].include?(detail.to_s)
      body[:messages][0][:content][1][:image_url][:detail] = detail.to_s
    end

    res = vision_http_post(uri, headers, body)
    unless res.status.success?
      return "ERROR: OpenAI Vision API error (#{res.status}): #{Monadic::Utils::ProviderResponse.error_message(res.body.to_s)}"
    end

    JSON.parse(res.body.to_s).dig("choices", 0, "message", "content") || "ERROR: Empty response from OpenAI"
  end

  def vision_query_claude(message, image_data, model, api_key)
    uri = "https://api.anthropic.com/v1/messages"
    headers = {
      "Content-Type" => "application/json",
      "x-api-key" => api_key,
      "anthropic-version" => "2023-06-01"
    }
    body = {
      model: model,
      messages: [
        {
          role: "user",
          content: [
            {
              type: "image",
              source: {
                type: "base64",
                media_type: image_data[:mime_type],
                data: image_data[:base64]
              }
            },
            { type: "text", text: message }
          ]
        }
      ]
    }.merge(Monadic::Utils::ProviderResponse.claude_light_request(model, 1000))

    res = vision_http_post(uri, headers, body)
    unless res.status.success?
      return "ERROR: Claude Vision API error (#{res.status}): #{Monadic::Utils::ProviderResponse.error_message(res.body.to_s)}"
    end

    content = JSON.parse(res.body.to_s)["content"]
    return "ERROR: Unexpected response format from Claude" unless content.is_a?(Array)

    Monadic::Utils::ProviderResponse.claude_text(content) || "ERROR: Empty response from Claude"
  end

  def vision_query_gemini(message, image_data, model, api_key)
    uri = "https://generativelanguage.googleapis.com/v1beta/models/#{model}:generateContent"
    headers = {
      "Content-Type" => "application/json", "x-goog-api-key" => api_key
    }
    body = {
      contents: [
        {
          parts: [
            {
              inline_data: {
                mime_type: image_data[:mime_type],
                data: image_data[:base64]
              }
            },
            { text: message }
          ]
        }
      ]
    }

    res = vision_http_post(uri, headers, Monadic::Utils::GeminiRequest.without_storage(body))
    unless res.status.success?
      return "ERROR: Gemini Vision API error (#{res.status}): #{Monadic::Utils::ProviderResponse.error_message(res.body.to_s)}"
    end

    parsed = JSON.parse(res.body.to_s)
    parsed.dig("candidates", 0, "content", "parts", 0, "text") || "ERROR: Empty response from Gemini"
  end

  def vision_query_grok(message, image_data, model, api_key)
    # Grok uses OpenAI-compatible API format
    uri = "https://api.x.ai/v1/chat/completions"
    headers = {
      "Content-Type" => "application/json",
      "Authorization" => "Bearer #{api_key}"
    }
    body = {
      model: model,
      temperature: 0.0,
      max_tokens: 1000,
      messages: [
        {
          role: "user",
          content: [
            { type: "text", text: message },
            { type: "image_url", image_url: { url: "data:#{image_data[:mime_type]};base64,#{image_data[:base64]}" } }
          ]
        }
      ]
    }

    res = vision_http_post(uri, headers, body)
    unless res.status.success?
      return "ERROR: Grok Vision API error (#{res.status}): #{Monadic::Utils::ProviderResponse.error_message(res.body.to_s)}"
    end

    JSON.parse(res.body.to_s).dig("choices", 0, "message", "content") || "ERROR: Empty response from Grok"
  end

  # Mistral, Cohere and DeepSeek: the image formats their chat helpers already
  # send (MistralHelper, CohereHelper, DeepSeekHelper).

  def vision_query_mistral(message, image_data, model, api_key)
    vision_query_chat_completions(
      "https://api.mistral.ai/v1/chat/completions", "Mistral", message, image_data, model, api_key
    )
  end

  def vision_query_deepseek(message, image_data, model, api_key)
    vision_query_chat_completions(
      "https://api.deepseek.com/chat/completions", "DeepSeek", message, image_data, model, api_key
    )
  end

  # OpenAI-style chat completions with a data-URL image part. The answer is
  # a string, or an array of parts for models that also return reasoning; only
  # the text parts are kept.
  def vision_query_chat_completions(uri, label, message, image_data, model, api_key)
    headers = {
      "Content-Type" => "application/json",
      "Authorization" => "Bearer #{api_key}"
    }
    body = {
      model: model,
      max_tokens: 1000,
      messages: [
        {
          role: "user",
          content: [
            { type: "text", text: message },
            { type: "image_url", image_url: { url: "data:#{image_data[:mime_type]};base64,#{image_data[:base64]}" } }
          ]
        }
      ]
    }
    # Keep a model that thinks by default from spending the budget on it:
    # DeepSeek V4 thinks unless told not to; Mistral Large 4 reasons unless
    # the effort says none.
    if label == "DeepSeek"
      body[:thinking] = { type: "disabled" }
    elsif (lowest = Monadic::Utils::ModelSpec.lowest_reasoning_effort(model))
      body[:reasoning_effort] = lowest
    end

    res = vision_http_post(uri, headers, body)
    unless res.status.success?
      return "ERROR: #{label} Vision API error (#{res.status}): #{Monadic::Utils::ProviderResponse.error_message(res.body.to_s)}"
    end

    content = JSON.parse(res.body.to_s).dig("choices", 0, "message", "content")
    text = if content.is_a?(Array)
             content.filter_map { |part| part["text"] if part.is_a?(Hash) && part["type"] == "text" }.join
           else
             content.to_s
           end
    text.strip.empty? ? "ERROR: Empty response from #{label}" : text
  end

  def vision_query_cohere(message, image_data, model, api_key)
    uri = "https://api.cohere.ai/v2/chat"
    headers = {
      "Content-Type" => "application/json",
      "Authorization" => "Bearer #{api_key}"
    }
    body = {
      model: model,
      max_tokens: 1000,
      messages: [
        {
          role: "user",
          content: [
            { type: "text", text: message },
            { type: "image", image: "data:#{image_data[:mime_type]};base64,#{image_data[:base64]}" }
          ]
        }
      ]
    }

    res = vision_http_post(uri, headers, body)
    unless res.status.success?
      return "ERROR: Cohere Vision API error (#{res.status}): #{Monadic::Utils::ProviderResponse.error_message(res.body.to_s)}"
    end

    parts = JSON.parse(res.body.to_s).dig("message", "content")
    text = Array(parts).filter_map { |part| part["text"] if part.is_a?(Hash) && part["type"] == "text" }.join
    text.strip.empty? ? "ERROR: Empty response from Cohere" : text
  end

  # Meta: the Responses API, as MetaHelper sends an image, and not stored.
  def vision_query_meta(message, image_data, model, api_key)
    headers = {
      "Content-Type" => "application/json",
      "Authorization" => "Bearer #{api_key}"
    }
    body = {
      model: model,
      max_output_tokens: 1000,
      store: false,
      input: [
        {
          role: "user",
          content: [
            { type: "input_text", text: message },
            { type: "input_image", image_url: "data:#{image_data[:mime_type]};base64,#{image_data[:base64]}", detail: "high" }
          ]
        }
      ]
    }
    lowest = Monadic::Utils::ModelSpec.lowest_reasoning_effort(model)
    body[:reasoning] = { effort: lowest } if lowest

    res = vision_http_post("#{MetaHelper::API_ENDPOINT}/responses", headers, body)
    unless res.status.success?
      return "ERROR: Meta Vision API error (#{res.status}): #{Monadic::Utils::ProviderResponse.error_message(res.body.to_s)}"
    end

    messages = Array(JSON.parse(res.body.to_s)["output"]).select { |item| item["type"] == "message" }
    text = messages.flat_map { |item| Array(item["content"]) }.filter_map { |part| part["text"] }.join
    text.strip.empty? ? "ERROR: Empty response from Meta" : text
  end

end

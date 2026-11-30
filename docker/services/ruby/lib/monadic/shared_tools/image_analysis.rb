# frozen_string_literal: true

require_relative "../utils/provider_capabilities"

module MonadicSharedTools
  module ImageAnalysis
    # Available if a provider that can analyze images itself has a key.
    # Which provider runs it is the app's own (Monadic::Utils::ProviderCapabilities).
    def self.available?
      Monadic::Utils::ProviderCapabilities.any_configured?(:image, CONFIG || {})
    end

    TOOLS = [
      {
        type: "function",
        function: {
          name: "analyze_image",
          description: "Analyze and describe the contents of an image file using vision capabilities",
          parameters: {
            type: "object",
            properties: {
              message: {
                type: "string",
                description: "Question or instruction about the image"
              },
              image_path: {
                type: "string",
                description: "The filename of the image to analyze"
              },
              detail: {
                type: "string",
                enum: ["low", "high", "auto", "original"],
                description: "Optional image fidelity: 'original' preserves full resolution (best for fine text/diagrams), 'auto' lets the API decide, 'high'/'low' force a level. Omit for the default. Honored by OpenAI vision; other providers ignore it."
              }
            },
            required: ["message", "image_path"]
          }
        }
      }
    ].freeze

    def self.tools
      TOOLS
    end
  end
end

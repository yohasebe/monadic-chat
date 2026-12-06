# frozen_string_literal: true

require_relative "../consent/tool_offers"
require_relative "../workbench/image_tool"

module MonadicSharedTools
  # A new image from a description, made by the image model of the chat's
  # own provider: the tool of the `image_creation` group (Registry) for an
  # app on OpenAI (Tools), of `image_creation_xai` for one on xAI
  # (XaiTools) and of `image_creation_gemini` for one on Gemini
  # (GeminiTools). Each asks its own provider only; what they share is how the
  # user's agreement is asked for and used (Flow).
  module ImageCreation
    TOOL = "create_image"
    # Its kind of offer (Consent::ToolOffers).
    KIND = "image_creation"
    PROVIDER = "openai"
    TO = "OpenAI"
    XAI = "xai"
    XAI_TO = "xAI"
    XAI_DEFAULT_ASPECT_RATIO = "1:1"
    GEMINI = "gemini"
    GEMINI_TO = "Gemini"
    NO_MODEL = "❌ Nothing was sent: no image model is known for this provider."
    # The longest description taken: the button shows all of it.
    PROMPT_CHARS = Monadic::Consent::ToolOffers::CHARS.fetch("about")
    DEFAULT_SIZE = "1024x1024"
    # Used when the catalog names no default image model.
    MODEL_FALLBACK = "gpt-image-2.5-flare"

    NO_PROMPT = "❌ Give a description of the image to make."
    TOO_LONG = "❌ The description is too long: give one of at most #{PROMPT_CHARS} characters. Nothing was sent."
    IN_VOICE = "❌ An image is made with the user's agreement in a typed chat. Nothing was sent. Tell the user " \
               "they can ask for it there."
    OFFERED = "Nothing was sent yet. The image is made only when the user agrees: they see a button on this reply " \
              "that shows the description, the size and where it is sent. Tell the user briefly, do not call this " \
              "tool again in this reply, and when their next message agrees, call it again: the image is made " \
              "from the description they agreed to."
    ANOTHER = "❌ Nothing was sent: the user agreed to something else in this message. Tell them."
    ALREADY = "❌ Nothing was sent: the user's agreement in this message was already used, and an image is made " \
              "once for an agreement. Tell the user; they can ask again."

    # How the user's agreement is asked for and used, for every provider:
    # the call offers, the user's next message agrees with the button on
    # the reply, and the call of that message's turn makes the image from
    # what the button showed (the offer's own values, whatever this call
    # gives), with one request for an agreement. A provider's tool gives
    # what would be made and makes it.
    module Flow
      private

      # options: the provider's own options, by name. to: the provider as
      # the button names it. The block makes the image of an offer (its
      # values, the job's out folder and inputs) with the provider's own
      # generator, in one request.
      def image_offered_or_made(prompt, options, provider:, to:, workbench:, &generate)
        if (refused = Monadic::Workbench::ImageTool.refusal(workbench))
          return refused
        end

        offers = Monadic::Consent::ToolOffers
        agreed = offers.accepted(workbench.chat_id, workbench.request_id)
        # An image agreed to is made by the provider the button named only.
        if agreed && agreed.target.kind == ImageCreation::KIND && agreed.target.match["provider"] == provider
          return image_agreed_to(agreed, workbench, &generate)
        end
        if offers.answered?(workbench.chat_id, workbench.request_id)
          return agreed ? ImageCreation::ANOTHER : ImageCreation::ALREADY
        end
        return ImageCreation::IN_VOICE if workbench.respond_to?(:voice) && workbench.voice

        target = image_target(prompt, options, provider: provider, to: to)
        return target if target.is_a?(String)

        made = offers.offer(chat_id: workbench.chat_id, request_id: workbench.request_id, target: target,
                            tab: workbench.tab, generation: workbench.generation)
        made ? ImageCreation::OFFERED : offers::NO_PAGE
      rescue StandardError => e
        "❌ Image generation failed: #{e.message}"
      end

      # What would be made, as the button shows it and as it is made; or
      # why not (a String).
      def image_target(prompt, options, provider:, to:)
        prompt = prompt.to_s.strip
        return ImageCreation::NO_PROMPT if prompt.empty?
        return ImageCreation::TOO_LONG if prompt.length > ImageCreation::PROMPT_CHARS

        model = image_creation_model(provider) or return ImageCreation::NO_MODEL
        options = options.transform_values { |value| value.to_s.strip.empty? ? nil : value.to_s.strip }
        options.each do |name, value|
          next if value.nil? || Monadic::Utils::ModelSpec.image_option_supported?(provider, name, value, model: model)

          return "❌ Nothing was sent: #{model} does not take the #{name.tr('_', ' ')} #{value}."
        end
        made = { "prompt" => prompt, "provider" => provider, "model" => model }.merge(options)
        # The button names the options chosen; without any, the model.
        chosen = options.values.compact
        Monadic::Consent::ToolOffers::Target.new(kind: ImageCreation::KIND, subject: chosen.empty? ? model : chosen.join(", "),
                                                 to: to, model: model, about: prompt, match: made)
      end

      # The image of the offer the user agreed to, made with one request:
      # the agreement is taken when the request is about to be made.
      def image_agreed_to(agreed, workbench)
        made = agreed.target.match
        Monadic::Workbench::ImageTool.run_job(workbench) do |out_dir, inputs|
          taken = Monadic::Consent::ToolOffers.take(workbench.chat_id, workbench.request_id, agreed.target,
                                                    tab: workbench.tab, generation: workbench.generation)
          next ImageCreation::ALREADY unless taken

          yield made, out_dir, inputs
        end
      end

      def image_creation_model(provider)
        Monadic::Utils::ModelSpec.default_image_model(provider)
      rescue StandardError
        nil
      end
    end

    # For an app on OpenAI.
    module Tools
      include Flow

      # One new image from `prompt`, shown on the work screen of the chat,
      # made by OpenAI's image model with the user's agreement (Flow).
      def create_image(prompt: nil, size: nil, quality: nil, session: nil, workbench: nil)
        options = { "size" => size.to_s.strip.empty? ? ImageCreation::DEFAULT_SIZE : size, "quality" => quality }
        image_offered_or_made(prompt, options, provider: ImageCreation::PROVIDER, to: ImageCreation::TO,
                                               workbench: workbench) do |made, out_dir, inputs|
          generate_image_with_openai(operation: "generate", model: made["model"], prompt: made["prompt"], n: 1,
                                     size: made["size"], quality: made["quality"], output_format: "png",
                                     out_dir: out_dir, job_inputs: inputs, tries: 1)
        end
      end

      private

      def image_creation_model(provider)
        super || ImageCreation::MODEL_FALLBACK
      end
    end

    # For an app on Gemini.
    module GeminiTools
      include Flow

      # One new image from `prompt`, shown on the work screen of the chat,
      # made by Gemini's image model with the user's agreement (Flow), from
      # the description alone: no image of the conversation goes with it.
      def create_image(prompt: nil, session: nil, workbench: nil)
        image_offered_or_made(prompt, {}, provider: ImageCreation::GEMINI, to: ImageCreation::GEMINI_TO,
                                          workbench: workbench) do |made, out_dir, _inputs|
          generate_image_with_gemini_native(prompt: made["prompt"], model: made["model"], images: [], out_dir: out_dir)
        end
      end
    end

    # For an app on xAI.
    module XaiTools
      include Flow

      # One new image from `prompt`, shown on the work screen of the chat,
      # made by xAI's image model with the user's agreement (Flow): the
      # model of the offer only, never another in its place.
      def create_image(prompt: nil, aspect_ratio: nil, quality: nil, session: nil, workbench: nil)
        ratio = aspect_ratio.to_s.strip.empty? ? ImageCreation::XAI_DEFAULT_ASPECT_RATIO : aspect_ratio
        options = { "aspect_ratio" => ratio, "quality" => quality }
        image_offered_or_made(prompt, options, provider: ImageCreation::XAI, to: ImageCreation::XAI_TO,
                                               workbench: workbench) do |made, out_dir, inputs|
          generate_image_with_grok(operation: "generate", prompt: made["prompt"], aspect_ratio: made["aspect_ratio"],
                                   quality: made["quality"], image_model: made["model"], out_dir: out_dir,
                                   job_inputs: inputs, tries: 1)
        end
      end
    end
  end
end

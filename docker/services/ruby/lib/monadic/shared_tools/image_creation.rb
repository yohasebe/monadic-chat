# frozen_string_literal: true

require_relative "../consent/tool_offers"
require_relative "../workbench/image_tool"

module MonadicSharedTools
  # A new image from a description, made by the image model of the chat's
  # own provider: the tool of the `image_creation` group (Registry). OpenAI
  # only for now, so only an app on OpenAI imports the group.
  module ImageCreation
    TOOL = "create_image"
    # Its kind of offer (Consent::ToolOffers).
    KIND = "image_creation"
    PROVIDER = "openai"
    TO = "OpenAI"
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

    module Tools
      # One new image from `prompt`, shown on the work screen of the chat.
      # The description goes to the image model only with the user's
      # agreement (Consent::ToolOffers): the call offers, the user's next
      # message agrees with the button on the reply, and the call of that
      # message's turn makes the image from what the button showed (the
      # description, size, quality and model of the offer, whatever this
      # call gives), with one request for an agreement.
      def create_image(prompt: nil, size: nil, quality: nil, session: nil, workbench: nil)
        if (refused = Monadic::Workbench::ImageTool.refusal(workbench))
          return refused
        end

        offers = Monadic::Consent::ToolOffers
        agreed = offers.accepted(workbench.chat_id, workbench.request_id)
        return image_agreed_to(agreed, workbench) if agreed && agreed.target.kind == ImageCreation::KIND
        if offers.answered?(workbench.chat_id, workbench.request_id)
          return agreed ? ImageCreation::ANOTHER : ImageCreation::ALREADY
        end
        return ImageCreation::IN_VOICE if workbench.respond_to?(:voice) && workbench.voice

        target = image_target(prompt, size, quality)
        return target if target.is_a?(String)

        made = offers.offer(chat_id: workbench.chat_id, request_id: workbench.request_id, target: target,
                            tab: workbench.tab, generation: workbench.generation)
        made ? ImageCreation::OFFERED : offers::NO_PAGE
      rescue StandardError => e
        "❌ Image generation failed: #{e.message}"
      end

      private

      # What would be made, as the button shows it and as it is made; or
      # why not (a String).
      def image_target(prompt, size, quality)
        prompt = prompt.to_s.strip
        return ImageCreation::NO_PROMPT if prompt.empty?
        return ImageCreation::TOO_LONG if prompt.length > ImageCreation::PROMPT_CHARS

        model = image_creation_model
        size = size.to_s.strip.empty? ? ImageCreation::DEFAULT_SIZE : size.to_s.strip
        quality = quality.to_s.strip.empty? ? nil : quality.to_s.strip
        { "size" => size, "quality" => quality }.each do |name, value|
          next if value.nil? || Monadic::Utils::ModelSpec.image_option_supported?(ImageCreation::PROVIDER, name, value, model: model)

          return "❌ Nothing was sent: #{model} does not take the #{name} #{value}."
        end
        made = { "prompt" => prompt, "size" => size, "quality" => quality, "model" => model }
        Monadic::Consent::ToolOffers::Target.new(kind: ImageCreation::KIND, subject: [size, quality].compact.join(", "),
                                                 to: ImageCreation::TO, model: model, about: prompt, match: made)
      end

      # The image of the offer the user agreed to, made with one request:
      # the agreement is taken when the request is about to be made.
      def image_agreed_to(agreed, workbench)
        made = agreed.target.match
        Monadic::Workbench::ImageTool.run_job(workbench) do |out_dir, inputs|
          taken = Monadic::Consent::ToolOffers.take(workbench.chat_id, workbench.request_id, agreed.target,
                                                    tab: workbench.tab, generation: workbench.generation)
          next ImageCreation::ALREADY unless taken

          generate_image_with_openai(operation: "generate", model: made["model"], prompt: made["prompt"], n: 1,
                                     size: made["size"], quality: made["quality"], output_format: "png",
                                     out_dir: out_dir, job_inputs: inputs, tries: 1)
        end
      end

      def image_creation_model
        Monadic::Utils::ModelSpec.default_image_model(ImageCreation::PROVIDER) || ImageCreation::MODEL_FALLBACK
      rescue StandardError
        ImageCreation::MODEL_FALLBACK
      end
    end
  end
end

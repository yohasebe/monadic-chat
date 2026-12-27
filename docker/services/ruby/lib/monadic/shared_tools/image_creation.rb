# frozen_string_literal: true

require "base64"
require_relative "../workbench/image_tool"

module MonadicSharedTools
  # A new image from a description (create_image), or from an image item of
  # the work screen and what to change in it (edit_image), made by the image
  # model of the chat's own provider: the tools of the `image_creation`
  # group (Registry) for an app on OpenAI (Tools), of `image_creation_xai`
  # for one on xAI (XaiTools) and of `image_creation_gemini` for one on
  # Gemini (GeminiTools), and of `image_creation_meta` for one on Meta
  # (MetaTools). Each asks its own provider only, in one request
  # for a call; what they share is how what is made is checked (Flow).
  module ImageCreation
    TOOL = "create_image"
    EDIT_TOOL = "edit_image"
    PROVIDER = "openai"
    XAI = "xai"
    XAI_DEFAULT_ASPECT_RATIO = "1:1"
    GEMINI = "gemini"
    META = "meta"
    NO_MODEL = "❌ Nothing was sent: no image model is known for this provider."
    # The longest description taken.
    PROMPT_CHARS = 1000
    DEFAULT_SIZE = "1024x1024"
    # Used when the catalog names no default image model.
    MODEL_FALLBACK = "gpt-image-2.5-flare"

    NO_PROMPT = "❌ Give a description of the image to make."
    TOO_LONG = "❌ The description is too long: give one of at most #{PROMPT_CHARS} characters. Nothing was sent."
    NO_ITEM = "❌ Give the id of an image on the work screen to edit. Nothing was sent."
    # The size of an edit that names none (the model keeps the image's own).
    EDIT_SIZE = "auto"

    # What every provider's tool does with a call: what would be made is
    # checked against the catalog, and the provider's own generator makes
    # it in a run of the chat's work screen.
    module Flow
      private

      # options: the provider's own options, by name. The block makes the
      # image (given what is made, the job's out folder and inputs) with
      # the provider's own generator, in one request.
      def image_made(prompt, options, provider:, workbench:)
        if (refused = Monadic::Workbench::ImageTool.refusal(workbench))
          return refused
        end

        made = image_plan(prompt, options, provider: provider)
        return made if made.is_a?(String)

        Monadic::Workbench::ImageTool.run_job(workbench) { |out_dir, inputs| yield made, out_dir, inputs }
      rescue StandardError => e
        "❌ Image generation failed: #{e.message}"
      end

      # The same for an edit: the image is the work screen item `item` (an
      # image, or a whiteboard drawn on one) and nothing in its place; the
      # item itself is left as it is. The block is also given the edit's
      # source (ImageTool::Source).
      def image_edited(prompt, item, options, provider:, workbench:)
        if (refused = Monadic::Workbench::ImageTool.refusal(workbench))
          return refused
        end
        return ImageCreation::NO_ITEM if item.to_s.strip.empty?

        made = image_plan(prompt, options, provider: provider)
        return made if made.is_a?(String)

        source = Monadic::Workbench::ImageTool.item_source(workbench, item.to_s.strip, nil)
        made = made.merge("prompt" => Monadic::Workbench::ImageTool.edit_prompt(source, made["prompt"]))
        Monadic::Workbench::ImageTool.run_job(workbench, board_input: source.board_input, drawn: source.inputs) do |out_dir, inputs|
          yield made, out_dir, inputs
        end
      rescue Monadic::Workbench::ImageTool::NoSource => e
        e.message
      rescue StandardError => e
        "❌ Image generation failed: #{e.message}"
      end

      # What is made (the description, the provider's model and options);
      # or why not (a String).
      def image_plan(prompt, options, provider:)
        prompt = prompt.to_s.strip
        return ImageCreation::NO_PROMPT if prompt.empty?
        return ImageCreation::TOO_LONG if prompt.length > ImageCreation::PROMPT_CHARS

        model = image_creation_model(provider) or return ImageCreation::NO_MODEL
        options = options.transform_values { |value| value.to_s.strip.empty? ? nil : value.to_s.strip }
        options.each do |name, value|
          next if value.nil? || Monadic::Utils::ModelSpec.image_option_supported?(provider, name, value, model: model)

          return "❌ Nothing was sent: #{model} does not take the #{name.tr('_', ' ')} #{value}."
        end
        { "prompt" => prompt, "provider" => provider, "model" => model }.merge(options)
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
      # made by OpenAI's image model (Flow).
      def create_image(prompt: nil, size: nil, quality: nil, session: nil, workbench: nil)
        options = { "size" => size.to_s.strip.empty? ? ImageCreation::DEFAULT_SIZE : size, "quality" => quality }
        image_made(prompt, options, provider: ImageCreation::PROVIDER, workbench: workbench) do |made, out_dir, inputs|
          generate_image_with_openai(operation: "generate", model: made["model"], prompt: made["prompt"], n: 1,
                                     size: made["size"], quality: made["quality"], output_format: "png",
                                     out_dir: out_dir, job_inputs: inputs, tries: 1)
        end
      end

      # One new image from the work screen item `item` changed as `prompt`
      # says, by OpenAI's image model (Flow).
      def edit_image(item: nil, prompt: nil, size: nil, quality: nil, session: nil, workbench: nil)
        options = { "size" => size.to_s.strip.empty? ? ImageCreation::EDIT_SIZE : size, "quality" => quality }
        image_edited(prompt, item, options, provider: ImageCreation::PROVIDER, workbench: workbench) do |made, out_dir, inputs|
          generate_image_with_openai(operation: "edit", model: made["model"], prompt: made["prompt"], n: 1,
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
      # made by Gemini's image model (Flow), from the description alone: no
      # image of the conversation goes with it.
      def create_image(prompt: nil, session: nil, workbench: nil)
        image_made(prompt, {}, provider: ImageCreation::GEMINI, workbench: workbench) do |made, out_dir, _inputs|
          generate_image_with_gemini_native(prompt: made["prompt"], model: made["model"], images: [], out_dir: out_dir)
        end
      end

      # One new image from the work screen item `item` changed as `prompt`
      # says, by Gemini's image model (Flow): that item's image goes with
      # the description, and no other image of the conversation.
      def edit_image(item: nil, prompt: nil, session: nil, workbench: nil)
        image_edited(prompt, item, {}, provider: ImageCreation::GEMINI, workbench: workbench) do |made, out_dir, inputs|
          images = inputs.map do |path|
            input = Monadic::Workbench::ImageTool.job_input(path)
            { "data" => "data:#{input[:content_type]};base64,#{Base64.strict_encode64(input[:bytes])}" }
          end
          generate_image_with_gemini_native(prompt: made["prompt"], model: made["model"], images: images, out_dir: out_dir)
        end
      end
    end

    # For an app on Meta.
    module MetaTools
      include Flow

      # One new image from `prompt`, shown on the work screen of the chat,
      # made by Meta's image model (Flow).
      def create_image(prompt: nil, size: nil, session: nil, workbench: nil)
        options = { "size" => size.to_s.strip.empty? ? ImageCreation::DEFAULT_SIZE : size }
        image_made(prompt, options, provider: ImageCreation::META, workbench: workbench) do |made, out_dir, _inputs|
          generate_image_with_meta(operation: "generate", prompt: made["prompt"], size: made["size"], out_dir: out_dir)
        end
      end

      # One new image from the work screen item `item` changed as `prompt`
      # says, by Meta's image model (Flow).
      def edit_image(item: nil, prompt: nil, size: nil, session: nil, workbench: nil)
        image_edited(prompt, item, { "size" => size }, provider: ImageCreation::META, workbench: workbench) do |made, out_dir, inputs|
          generate_image_with_meta(operation: "edit", prompt: made["prompt"], size: made["size"], out_dir: out_dir,
                                   job_inputs: inputs)
        end
      end
    end

    # For an app on xAI.
    module XaiTools
      include Flow

      # One new image from `prompt`, shown on the work screen of the chat,
      # made by xAI's image model (Flow): the provider's default model
      # only, never another in its place.
      def create_image(prompt: nil, aspect_ratio: nil, quality: nil, session: nil, workbench: nil)
        ratio = aspect_ratio.to_s.strip.empty? ? ImageCreation::XAI_DEFAULT_ASPECT_RATIO : aspect_ratio
        options = { "aspect_ratio" => ratio, "quality" => quality }
        image_made(prompt, options, provider: ImageCreation::XAI, workbench: workbench) do |made, out_dir, inputs|
          generate_image_with_grok(operation: "generate", prompt: made["prompt"], aspect_ratio: made["aspect_ratio"],
                                   quality: made["quality"], image_model: made["model"], out_dir: out_dir,
                                   job_inputs: inputs, tries: 1)
        end
      end

      # One new image from the work screen item `item` changed as `prompt`
      # says, by xAI's image model (Flow). Without proportions the model
      # keeps the image's own.
      def edit_image(item: nil, prompt: nil, aspect_ratio: nil, quality: nil, session: nil, workbench: nil)
        options = { "aspect_ratio" => aspect_ratio, "quality" => quality }
        image_edited(prompt, item, options, provider: ImageCreation::XAI, workbench: workbench) do |made, out_dir, inputs|
          generate_image_with_grok(operation: "edit", prompt: made["prompt"], aspect_ratio: made["aspect_ratio"],
                                   quality: made["quality"], image_model: made["model"], out_dir: out_dir,
                                   job_inputs: inputs, tries: 1)
        end
      end
    end
  end
end

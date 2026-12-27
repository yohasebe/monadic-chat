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
    PROMPT_CHARS = 4000
    DEFAULT_SIZE = "1024x1024"
    # Used when the catalog names no default image model.
    MODEL_FALLBACK = "gpt-image-2.5-flare"

    NO_PROMPT = "❌ Give a description of the image to make."
    TOO_LONG = "❌ The description is too long: give one of at most #{PROMPT_CHARS} characters. Nothing was sent."
    NO_ITEM = "❌ Give the id of an image on the work screen to edit. Nothing was sent."
    # The size of an edit that names none (the model keeps the image's own).
    EDIT_SIZE = "auto"
    # The most images one edit sends, by provider.
    MOST_IMAGES = { "openai" => 16, "xai" => 5, "gemini" => 14, "meta" => 10 }.freeze
    # Gemini's proportions and sizes: the catalog lists none.
    GEMINI_RATIO = /\A\d{1,2}:\d{1,2}\z/
    GEMINI_SIZES = %w[1K 2K 4K].freeze
    BAD_RATIO = "❌ Nothing was sent: give the proportions as two numbers, such as 16:9."
    BAD_SIZE = "❌ Nothing was sent: the image size is one of #{GEMINI_SIZES.join(', ')}."
    NO_ALPHA = "❌ Nothing was sent: a transparent background needs the format png or webp."
    NO_COMPRESSION = "❌ Nothing was sent: the compression is 1 to 100."

    # The image models of provider a call may name.
    def self.models(provider)
      Array(Monadic::Utils::ModelSpec.get_provider_models(provider, "image"))
    end

    # What every provider's tool does with a call: what would be made is
    # checked against the catalog, and the provider's own generator makes
    # it in a run of the chat's work screen.
    module Flow
      private

      # options: the provider's own options, by name. The block makes the
      # image (given what is made, the job's out folder and inputs) with
      # the provider's own generator, in one request.
      def image_made(prompt, options, provider:, workbench:, model: nil)
        if (refused = Monadic::Workbench::ImageTool.refusal(workbench))
          return refused
        end

        made = image_plan(prompt, options, provider: provider, model: model)
        return made if made.is_a?(String)

        Monadic::Workbench::ImageTool.run_job(workbench) { |out_dir, inputs| yield made, out_dir, inputs }
      rescue StandardError => e
        "❌ Image generation failed: #{e.message}"
      end

      # The same for an edit: the image is the work screen item `item` (an
      # image, or a whiteboard drawn on one) and nothing in its place; the
      # item itself is left as it is. more_items: further images of the work
      # screen that go with it.
      def image_edited(prompt, item, options, provider:, workbench:, model: nil, more_items: nil)
        if (refused = Monadic::Workbench::ImageTool.refusal(workbench))
          return refused
        end
        return ImageCreation::NO_ITEM if item.to_s.strip.empty?

        made = image_plan(prompt, options, provider: provider, model: model)
        return made if made.is_a?(String)

        ids = [item, *Array(more_items)].map { |id| id.to_s.strip }.reject(&:empty?)
        source = Monadic::Workbench::ImageTool.items_source(workbench, ids, limit: ImageCreation::MOST_IMAGES.fetch(provider))
        made = made.merge("prompt" => Monadic::Workbench::ImageTool.edit_prompt(source, made["prompt"]))
        Monadic::Workbench::ImageTool.run_job(workbench, board_input: source.board_input, drawn: source.inputs, others: source.others) do |out_dir, inputs|
          yield made, out_dir, inputs
        end
      rescue Monadic::Workbench::ImageTool::NoSource => e
        e.message
      rescue StandardError => e
        "❌ Image generation failed: #{e.message}"
      end

      # What is made (the description, the provider's model and options);
      # or why not (a String). model: the one asked for; the provider's
      # default without one, and never another in its place.
      def image_plan(prompt, options, provider:, model: nil)
        prompt = prompt.to_s.strip
        return ImageCreation::NO_PROMPT if prompt.empty?
        return ImageCreation::TOO_LONG if prompt.length > ImageCreation::PROMPT_CHARS

        model = model.to_s.strip
        if model.empty?
          model = image_creation_model(provider) or return ImageCreation::NO_MODEL
        elsif !ImageCreation.models(provider).include?(model)
          return "❌ Nothing was sent: the image model is one of #{ImageCreation.models(provider).join(', ')}."
        end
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
      def create_image(prompt: nil, model: nil, size: nil, quality: nil, background: nil, output_format: nil,
                       output_compression: nil, session: nil, workbench: nil)
        options = openai_image_options(size, ImageCreation::DEFAULT_SIZE, quality, background, output_format)
        refused = openai_format_refusal(options, output_compression) and return refused

        image_made(prompt, options, provider: ImageCreation::PROVIDER, workbench: workbench, model: model) do |made, out_dir, inputs|
          openai_image("generate", made, out_dir, inputs, output_compression: output_compression)
        end
      end

      # One new image from the work screen item `item` changed as `prompt`
      # says, by OpenAI's image model (Flow).
      def edit_image(item: nil, prompt: nil, more_items: nil, model: nil, size: nil, quality: nil, background: nil,
                     output_format: nil, output_compression: nil, session: nil, workbench: nil)
        options = openai_image_options(size, ImageCreation::EDIT_SIZE, quality, background, output_format)
        refused = openai_format_refusal(options, output_compression) and return refused

        image_edited(prompt, item, options, provider: ImageCreation::PROVIDER, workbench: workbench, model: model,
                                            more_items: more_items) do |made, out_dir, inputs|
          openai_image("edit", made, out_dir, inputs, output_compression: output_compression)
        end
      end

      private

      def openai_image_options(size, usual_size, quality, background, output_format)
        { "size" => size.to_s.strip.empty? ? usual_size : size, "quality" => quality, "background" => background,
          "output_format" => output_format.to_s.strip.empty? ? "png" : output_format }
      end

      # Why the format does not go with the background, or the compression is
      # none, or nil. A png takes no compression: one given with it is left out.
      def openai_format_refusal(options, compression)
        format = options["output_format"].to_s.strip
        return ImageCreation::NO_ALPHA if options["background"].to_s.strip == "transparent" && format == "jpeg"
        return nil if format == "png" || compression.to_s.strip.empty?

        ImageCreation::NO_COMPRESSION unless compression.to_s.match?(/\A\d+\z/) && (1..100).cover?(compression.to_i)
      end

      def openai_image(operation, made, out_dir, inputs, output_compression:)
        generate_image_with_openai(operation: operation, model: made["model"], prompt: made["prompt"], n: 1,
                                   size: made["size"], quality: made["quality"], output_format: made["output_format"],
                                   background: made["background"],
                                   output_compression: made["output_format"] == "png" ? nil : output_compression,
                                   out_dir: out_dir, job_inputs: inputs, tries: 1)
      end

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
      def create_image(prompt: nil, model: nil, aspect_ratio: nil, image_size: nil, session: nil, workbench: nil)
        refused = gemini_shape_refusal(aspect_ratio, image_size) and return refused

        image_made(prompt, {}, provider: ImageCreation::GEMINI, workbench: workbench, model: model) do |made, out_dir, _inputs|
          gemini_image(made, [], out_dir, aspect_ratio, image_size)
        end
      end

      # One new image from the work screen item `item` changed as `prompt`
      # says, by Gemini's image model (Flow): that item's image goes with
      # the description, with those of more_items, and no other image of
      # the conversation.
      def edit_image(item: nil, prompt: nil, more_items: nil, model: nil, aspect_ratio: nil, image_size: nil, session: nil,
                     workbench: nil)
        refused = gemini_shape_refusal(aspect_ratio, image_size) and return refused

        image_edited(prompt, item, {}, provider: ImageCreation::GEMINI, workbench: workbench, model: model,
                                       more_items: more_items) do |made, out_dir, inputs|
          images = inputs.map do |path|
            input = Monadic::Workbench::ImageTool.job_input(path)
            { "data" => "data:#{input[:content_type]};base64,#{Base64.strict_encode64(input[:bytes])}" }
          end
          gemini_image(made, images, out_dir, aspect_ratio, image_size)
        end
      end

      private

      def gemini_shape_refusal(aspect_ratio, image_size)
        ratio, size = [aspect_ratio, image_size].map { |value| value.to_s.strip }
        return ImageCreation::BAD_RATIO unless ratio.empty? || ratio.match?(ImageCreation::GEMINI_RATIO)

        ImageCreation::BAD_SIZE unless size.empty? || ImageCreation::GEMINI_SIZES.include?(size)
      end

      def gemini_image(made, images, out_dir, aspect_ratio, image_size)
        generate_image_with_gemini_native(prompt: made["prompt"], model: made["model"], images: images, out_dir: out_dir,
                                          aspect_ratio: aspect_ratio.to_s.strip, image_size: image_size.to_s.strip)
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
      def edit_image(item: nil, prompt: nil, more_items: nil, size: nil, session: nil, workbench: nil)
        image_edited(prompt, item, { "size" => size }, provider: ImageCreation::META, workbench: workbench, more_items: more_items) do |made, out_dir, inputs|
          generate_image_with_meta(operation: "edit", prompt: made["prompt"], size: made["size"], out_dir: out_dir,
                                   job_inputs: inputs)
        end
      end
    end

    # For an app on xAI.
    module XaiTools
      include Flow

      # One new image from `prompt`, shown on the work screen of the chat,
      # made by xAI's image model (Flow): the provider's default model, or
      # the one asked for, never another in its place.
      def create_image(prompt: nil, model: nil, aspect_ratio: nil, quality: nil, session: nil, workbench: nil)
        ratio = aspect_ratio.to_s.strip.empty? ? ImageCreation::XAI_DEFAULT_ASPECT_RATIO : aspect_ratio
        options = { "aspect_ratio" => ratio, "quality" => quality }
        image_made(prompt, options, provider: ImageCreation::XAI, workbench: workbench, model: model) do |made, out_dir, inputs|
          xai_image("generate", made, out_dir, inputs)
        end
      end

      # One new image from the work screen item `item` changed as `prompt`
      # says, by xAI's image model (Flow). Without proportions the model
      # keeps the image's own.
      def edit_image(item: nil, prompt: nil, more_items: nil, model: nil, aspect_ratio: nil, quality: nil, session: nil,
                     workbench: nil)
        options = { "aspect_ratio" => aspect_ratio, "quality" => quality }
        image_edited(prompt, item, options, provider: ImageCreation::XAI, workbench: workbench, model: model,
                                            more_items: more_items) do |made, out_dir, inputs|
          xai_image("edit", made, out_dir, inputs)
        end
      end

      private

      def xai_image(operation, made, out_dir, inputs)
        generate_image_with_grok(operation: operation, prompt: made["prompt"], aspect_ratio: made["aspect_ratio"],
                                 quality: made["quality"], image_model: made["model"], out_dir: out_dir,
                                 job_inputs: inputs, tries: 1)
      end
    end
  end
end

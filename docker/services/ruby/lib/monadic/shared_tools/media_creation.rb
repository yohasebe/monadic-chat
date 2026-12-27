# frozen_string_literal: true

require "json"

module MonadicSharedTools
  # A new video or a new piece of music from a description, made by the
  # chat's own provider: the tools of the `video_creation_gemini`,
  # `video_creation_xai`, `video_creation_meta` and `music_creation_gemini`
  # groups (Registry).
  # Each asks its provider for one result in one generation request, which
  # is not sent again; what is made is kept in the chat's folder and shown
  # on the work screen. An image goes with the description only as a work
  # screen item the call names: none of the conversation is taken in its
  # place.
  module MediaCreation
    PROMPT_CHARS = 4000
    NO_CHAT = "❌ Nothing was sent: the chat this reply is for could not be identified."
    NO_PROMPT = "❌ Give a description of what to make."
    TOO_LONG = "❌ The description is too long: give one of at most #{PROMPT_CHARS} characters. Nothing was sent."
    NOT_AGAIN = "It is not asked for again in this reply. Tell the user what happened; they can ask again."

    # What the tools share: the description is checked, and the model is
    # told how the one request ended.
    module Flow
      private

      # The description as sent; or why nothing is sent (a String starting with ❌).
      def media_prompt(prompt, workbench)
        return MediaCreation::NO_CHAT unless workbench

        prompt = prompt.to_s.strip
        return MediaCreation::NO_PROMPT if prompt.empty?
        return MediaCreation::TOO_LONG if prompt.length > MediaCreation::PROMPT_CHARS

        prompt
      end

      def media_refused?(prompt)
        prompt.start_with?("❌")
      end

      # One of `allowed` (a String), nil when none is given; raises for another.
      def media_choice(name, value, allowed)
        value = value.to_s.strip
        return nil if value.empty?
        return value if allowed.include?(value)

        raise ArgumentError, "the #{name} is one of #{allowed.join(', ')}"
      end

      # A whole number of seconds in `range`, nil when none is given.
      def media_seconds(value, range)
        return nil if value.to_s.strip.empty?

        seconds = Integer(value.to_s.strip, 10)
        return seconds if range.cover?(seconds)

        raise ArgumentError, "the length is #{range.min} to #{range.max} seconds"
      rescue TypeError
        raise ArgumentError, "the length is #{range.min} to #{range.max} seconds"
      end

      # What the model is told of a generator's result (its JSON).
      def media_told(result, what:, by:)
        data = result.is_a?(String) ? (JSON.parse(result) rescue {}) : result.to_h
        if data["success"] == true
          return [data["notice"] || "#{what} was made: #{data['path'] || data['filename']}.",
                  "#{what} was made by #{by}#{" (#{data['model']})" if data['model']}."].join(" ")
        end

        why = (data["message"] || data["error"]).to_s.strip
        "❌ #{what} was not made#{": #{why}" unless why.empty?} #{MediaCreation::NOT_AGAIN}".squeeze(" ")
      end
    end

    # A video, for an app on Gemini.
    module GeminiVideoTools
      include Flow

      RATIOS = %w[16:9 9:16].freeze
      SECONDS = (3..10)

      def create_video(prompt: nil, item: nil, aspect_ratio: nil, duration: nil, avoid: nil, session: nil, workbench: nil)
        prompt = media_prompt(prompt, workbench)
        return prompt if media_refused?(prompt)
        return MediaCreation::TOO_LONG if avoid.to_s.length > MediaCreation::PROMPT_CHARS

        result = generate_video_with_gemini(prompt: prompt, item: item.to_s.strip,
                                            aspect_ratio: media_choice("aspect ratio", aspect_ratio, RATIOS),
                                            duration: media_seconds(duration, SECONDS), negative_prompt: avoid,
                                            session: session, workbench: workbench)
        media_told(result, what: "The video", by: "Gemini's video model")
      rescue ArgumentError => e
        "❌ Nothing was sent: #{e.message}."
      end
    end

    # A video, for an app on xAI.
    module XaiVideoTools
      include Flow

      RATIOS = %w[16:9 9:16 1:1].freeze
      RESOLUTIONS = %w[720p 480p].freeze
      SECONDS = (1..15)
      # From an image, the provider takes no shorter video.
      SECONDS_FROM_IMAGE = (6..15)

      def create_video(prompt: nil, item: nil, aspect_ratio: nil, duration: nil, resolution: nil, session: nil, workbench: nil)
        prompt = media_prompt(prompt, workbench)
        return prompt if media_refused?(prompt)

        item = item.to_s.strip
        result = generate_video_with_grok_imagine(prompt: prompt, item: item,
                                                  duration: media_seconds(duration, item.empty? ? SECONDS : SECONDS_FROM_IMAGE),
                                                  aspect_ratio: media_choice("aspect ratio", aspect_ratio, RATIOS),
                                                  resolution: media_choice("resolution", resolution, RESOLUTIONS),
                                                  session: session, workbench: workbench)
        media_told(result, what: "The video", by: "xAI's video model")
      rescue ArgumentError => e
        "❌ Nothing was sent: #{e.message}."
      end
    end

    # A video, for an app on Meta.
    module MetaVideoTools
      include Flow

      RATIOS = %w[16:9 4:3 1:1 3:4 9:16 21:9].freeze
      SECONDS = (4..30)
      KEPT = "Tell the user in one sentence: Meta keeps the video for 30 days, and it cannot be deleted from here."
      IMAGE_KEPT = "The image given stays with Meta too, for a time it does not publish."

      def create_video(prompt: nil, item: nil, aspect_ratio: nil, duration: nil, session: nil, workbench: nil)
        prompt = media_prompt(prompt, workbench)
        return prompt if media_refused?(prompt)

        result = generate_video_with_meta(prompt: prompt, item: item.to_s.strip,
                                          aspect_ratio: media_choice("aspect ratio", aspect_ratio, RATIOS),
                                          duration: media_seconds(duration, SECONDS), session: session, workbench: workbench)
        told = media_told(result, what: "The video", by: "Meta's video model")
        return told if media_refused?(told)

        [told, KEPT, (IMAGE_KEPT unless item.to_s.strip.empty?)].compact.join(" ")
      rescue ArgumentError => e
        "❌ Nothing was sent: #{e.message}."
      end
    end

    # Music, for an app on Gemini.
    module GeminiMusicTools
      include Flow

      KINDS = { "song" => "pro", "clip" => "clip" }.freeze
      FORMATS = %w[mp3 wav].freeze

      def create_music(prompt: nil, kind: nil, output_format: nil, items: nil, session: nil, workbench: nil)
        prompt = media_prompt(prompt, workbench)
        return prompt if media_refused?(prompt)

        kind = media_choice("kind", kind, KINDS.keys) || "song"
        format = media_choice("format", output_format, FORMATS)
        raise ArgumentError, "a clip is made as mp3 only" if kind == "clip" && format == "wav"

        result = generate_music_with_lyria(prompt: prompt, lyria_model: KINDS.fetch(kind), output_format: format,
                                           items: Array(items).map { |id| id.to_s.strip }.reject(&:empty?),
                                           session: session, workbench: workbench)
        media_told(result, what: "The track", by: "Google's music model")
      rescue ArgumentError => e
        "❌ Nothing was sent: #{e.message}."
      end
    end
  end
end

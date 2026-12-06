# frozen_string_literal: true

require 'base64'
require 'fileutils'
require 'securerandom'
require_relative 'environment'
require_relative 'shared_path_guard'
require_relative '../turn_state'

module Monadic
  module Utils
    module ToolImageUtils
      # An image a tool makes only for the model to look at (a diagram's
      # preview) is named with this prefix: it is removed once it is read.
      FOR_MODEL_PREFIX = "model_view_"
      # One not read (a model that takes no images, a reply that failed) is
      # removed when it is older than this, in seconds.
      FOR_MODEL_MAX_AGE = 600

      # A new name for such an image (suffix: what tells several of one call
      # apart, such as "_tile1").
      def self.for_model_name(suffix = nil)
        "#{FOR_MODEL_PREFIX}#{Time.now.to_i}_#{SecureRandom.hex(4)}#{suffix}.png"
      end

      # Where a tool's image for the model may be, besides a name directly in
      # the shared folder: a chat's browser folder or a run folder (of a chat
      # or of the MCP server). Paths come from the tools' own output.
      TOOL_IMAGE_DIR = %r{\A(?:conversations/[^/]+/(?:work/\.browser|artifacts/j_[a-z0-9]+)|mcp/artifacts/j_[a-z0-9]+)\z}

      # Gives a tool's image (a name directly in the shared folder, or a path
      # in one of the folders above) such a name, in the same folder; returns
      # the new path, or nil when it could not be renamed.
      def self.for_model!(name)
        return nil unless tool_image_path?(name)

        dir = File.dirname(name)
        view = dir == "." ? for_model_name : File.join(dir, for_model_name)
        SharedPathGuard.rename_file!(File.join(Environment.data_path, name), File.join(Environment.data_path, view))
        view
      rescue SharedPathGuard::InvalidPath, SystemCallError
        nil
      end

      # Removes the images for the model that were never read.
      def self.sweep_for_model
        patterns = ["#{FOR_MODEL_PREFIX}*.png", "conversations/*/work/.browser/#{FOR_MODEL_PREFIX}*.png"]
        Dir.glob(patterns.map { |pattern| File.join(Environment.data_path, pattern) }).each do |path|
          next if Time.now - File.lstat(path).mtime < FOR_MODEL_MAX_AGE

          SharedPathGuard.delete_file!(path)
        rescue SharedPathGuard::InvalidPath, SystemCallError
          next
        end
      end

      # Read an image file from the shared data directory and return base64-encoded data.
      # @param filename [String] image filename relative to data_path
      # @param max_base64_size [Integer] maximum allowed size of base64 string in bytes (default 5 MB)
      # @return [Hash, nil] { media_type: "image/png", base64_data: "..." } or nil
      def self.encode_image_for_api(filename, max_base64_size: 5 * 1024 * 1024)
        # The name comes from a tool's output: one name directly in the shared
        # folder, or one in a chat's browser folder or a run folder.
        return nil unless tool_image_path?(filename)

        image_path = File.join(Environment.data_path, filename)

        # A plain file of the shared folder, never through a link.
        raw_data = SharedPathGuard.read_bytes!(image_path, limit: max_base64_size * 3 / 4, strict: true)
        return nil unless raw_data

        SharedPathGuard.delete_file!(image_path) if File.basename(filename).start_with?(FOR_MODEL_PREFIX)

        # Sent only when the bytes start with an image signature, typed by it
        # and not by the name: text such as the config env file is not sent.
        # The image itself is not decoded or checked.
        media_type = image_media_type(raw_data)
        return nil unless media_type

        base64_data = Base64.strict_encode64(raw_data)
        return nil if base64_data.bytesize > max_base64_size

        { media_type: media_type, base64_data: base64_data }
      rescue SharedPathGuard::InvalidPath, SystemCallError
        nil
      end

      # A path in a chat's folder must be in the folder of the chat the
      # request answers, so no name can reach another chat's images.
      def self.tool_image_path?(path)
        return single_name?(path) unless path.is_a?(String) && path.include?("/")
        return false unless single_name?(File.basename(path)) && !path.split("/").include?("..")

        dir = File.dirname(path)
        return false unless dir.match?(TOOL_IMAGE_DIR)
        return true unless dir.start_with?("conversations/")

        folder = current_chat_folder
        !folder.nil? && dir.start_with?("#{folder}/")
      end

      # The folder (relative to the shared folder) of the chat the current
      # request answers, or nil.
      def self.current_chat_folder
        require_relative "../workspace/request_context"
        require_relative "../workspace/ledger"
        chat_id = Monadic::Workspace::RequestContext.current&.chat_id
        chat_id && Monadic::Workspace::Ledger.default.workspace_for_chat(chat_id)&.dig(:relative_dir)
      rescue StandardError
        nil
      end

      def self.single_name?(filename)
        filename.is_a?(String) && !filename.empty? &&
          !filename.include?("\0") && !filename.match?(%r{[/\\]}) &&
          filename != "." && filename != ".."
      end

      # The media type the leading bytes' signature shows, or nil when they do
      # not start like one of the image formats the providers take. A
      # signature is not proof that the rest is an image.
      def self.image_media_type(bytes)
        head = bytes.byteslice(0, 12).to_s.b
        if head.start_with?("\x89PNG\r\n\x1A\n".b) then "image/png"
        elsif head.start_with?("\xFF\xD8\xFF".b) then "image/jpeg"
        elsif head.start_with?("GIF87a".b, "GIF89a".b) then "image/gif"
        elsif head.start_with?("RIFF".b) && head.byteslice(8, 4) == "WEBP".b then "image/webp"
        end
      end

      # Raised when an image was uploaded but could not be materialized to a
      # file (decode/write failure or an absurd payload). Callers surface this
      # instead of silently falling back to text-to-video.
      class ImageMaterializationError < StandardError; end

      # Sanity guard against pathological payloads (prevents decoding an absurd
      # base64 string into memory). This is NOT a provider limit — neither xAI
      # nor Google publish an image-to-video input-size limit, so the real cap
      # is enforced by the provider API and its error is surfaced to the user.
      MAX_IMAGE_DECODE_BYTES = 100 * 1024 * 1024

      # Resolve the source image for an image-to-video request into a real file
      # in the shared data directory, returning its bare filename.
      #
      # Uploaded images live in the session as a data URL
      # (message["images"].first["data"] == "data:image/...;base64,...") and are
      # NOT yet written to disk; the video CLI generators need a file on the
      # shared volume. This materializes that data URL into
      # "video_gen_temp_<timestamp>_<hex>.<ext>" and returns the filename.
      #
      # Resolution order:
      #   0. An item of the work screen the model named (item: its id), an
      #      image read at the version it has now; nothing else in its place.
      #   1. The most recent uploaded image in the session (data URL → file).
      #   2. An explicit image_path argument (a real filename), ignoring the
      #      literal placeholder "image_path" that models sometimes emit.
      #   3. The image the app used last: its state's "last_images" (a
      #      deleted turn's image is not used again).
      #
      # @param session [Hash] the WebSocket session (provides :messages and fallbacks)
      # @param image_path [String, nil] filename passed by the tool call, if any
      # @param into [Hash, nil] the run folder (Workspace::Jobs) an upload is
      #   written in; without one an upload is not written
      # @param item [String, nil] an item of the work screen, by its id
      # @param workbench [Monadic::Workbench::Caller, nil] who called (the chat
      #   whose work screen item names an item of)
      # @return [String, nil] the image's path in the shared folder, or nil
      # @raise [ImageMaterializationError] if an upload exists but cannot be
      #   written, or the item named is no image that can be read now
      def self.materialize_session_image(session, image_path: nil, into: nil, item: nil, workbench: nil, uploads: true)
        return write_item_image(workbench, item.to_s, into: into) unless item.to_s.strip.empty?
        # A caller that starts from a work screen item only: no upload, file
        # name or image used last takes the place of an item not given.
        return nil unless uploads

        materialized = nil

        # A freshly uploaded image always wins. Resolve it first regardless of
        # image_path, because models sometimes pass a hallucinated filename
        # (e.g. "image.jpg" or the literal "image_path") that does not exist.
        if session && session[:messages]
          with_images = session[:messages].select do |m|
            m["role"] == "user" && m["images"] && m["images"].any?
          end
          first_image = with_images.last && with_images.last["images"].first
          if first_image
            data_url = first_image["data"]
            if data_url.is_a?(String) && data_url.start_with?("data:image/")
              # An upload is present: a failure here is an error to surface, not
              # a reason to silently downgrade to text-to-video.
              materialized = write_data_url_to_shared(data_url, first_image["type"], into: into)
            elsif first_image["filename"]
              materialized = first_image["filename"]
            elsif first_image["title"]
              materialized = first_image["title"]
            end
          end
        end

        # Explicit filename, ignoring the literal "image_path" placeholder.
        if materialized.nil? && image_path && image_path != "image_path"
          materialized = image_path
        end

        if materialized.nil? && session
          materialized = Array(Monadic::TurnState.data_of(session, "last_images")).first&.to_s
        end

        materialized
      end

      # Names the image a tool used in the app's state ("last_images"), for
      # the next call to use again; not kept when the app has no state tools
      # or the change is refused.
      def self.remember_image(app, session, image_path)
        return unless session && app.respond_to?(:monadic_save_state)

        name = File.basename(image_path.to_s)
        return if Array(Monadic::TurnState.data_of(session, "last_images")) == [name]

        app.monadic_save_state(key: "last_images", payload: [name], session: session)
      end

      # Names this process wrote with write_data_url_to_shared and has not
      # removed: the only files discard_materialized removes.
      @materialized = {}
      @materialized_mutex = Mutex.new

      # Removes a file write_data_url_to_shared made, once its run is done.
      # Any other name (one a model or a session gave) is left alone.
      def self.discard_materialized(filename)
        return false unless @materialized_mutex.synchronize { @materialized.delete(filename) }

        SharedPathGuard.delete_file!(File.join(Environment.data_path, filename))
      rescue SharedPathGuard::InvalidPath, SystemCallError
        false
      end

      # Decode a "data:image/...;base64,..." URL and write it in the run
      # folder into (Workspace::Jobs). Returns its path in the shared folder.
      # @raise [ImageMaterializationError] on oversize payload, no run folder
      #   or write failure
      # The image of the work screen's item item_id, written in the run
      # folder: its path in the shared folder.
      def self.write_item_image(workbench, item_id, into:)
        require_relative "../workbench/image_tool"
        input = Monadic::Workbench::ImageTool.item_image(workbench, item_id)
        write_image_bytes(input[:bytes], input[:content_type], into: into)
      rescue Monadic::Workbench::ImageTool::NoSource => e
        raise ImageMaterializationError, e.message
      end

      def self.write_data_url_to_shared(data_url, declared_mime = nil, into: nil)
        raise ImageMaterializationError, "There is no chat folder to keep the uploaded image in." unless into

        base64_data = data_url.split(",", 2).last
        mime = declared_mime
        mime ||= data_url.split(";").first.split(":").last if data_url.include?("image/")
        mime ||= %w[image/png image/gif image/webp].find { |type| data_url.include?(type) }
        write_image_bytes(Base64.decode64(base64_data), mime, into: into)
      end

      # An image's bytes, written in the run folder under a name of its
      # own: its path in the shared folder.
      def self.write_image_bytes(binary, mime, into:)
        raise ImageMaterializationError, "There is no chat folder to keep the image in." unless into

        require "securerandom"
        if binary.bytesize > MAX_IMAGE_DECODE_BYTES
          raise ImageMaterializationError,
                "The image is too large to process (#{binary.bytesize / (1024 * 1024)} MB)."
        end

        ext = case mime
              when "image/png" then ".png"
              when "image/gif" then ".gif"
              when "image/webp" then ".webp"
              else ".jpg"
              end

        filename = "video_gen_temp_#{Time.now.to_i}_#{SecureRandom.hex(4)}#{ext}"
        SharedPathGuard.write_file!(File.join(into[:path], filename), binary, replace: false, strict: true)
        relative = File.join(into[:relative], filename)
        @materialized_mutex.synchronize { @materialized[relative] = true }
        relative
      rescue ImageMaterializationError
        raise
      rescue StandardError => e
        raise ImageMaterializationError, "Failed to process the image: #{e.message}"
      end
    end
  end
end

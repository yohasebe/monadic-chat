# frozen_string_literal: true

require_relative "../workbench/media_item"
require "json"
require_relative "environment"
require_relative "shared_path_guard"
require_relative "../workbench/chat_output"

module Monadic
  module Utils
    # The features measured from an audio or MIDI file of the shared folder
    # (tempo, key, time signature, chords, sections): one run of the analyzer
    # in the Python container, for every app that offers it. The app that
    # includes this says the result in its own words.
    module MusicFeatures
      # Audio is measured with the optional Music Analysis package (librosa +
      # madmom). MIDI is read with pretty_midi, and the analyzer itself says
      # when that is missing.
      AUDIO_EXTENSIONS = %w[mp3 mpeg m4a mp4 wav ogg flac].freeze
      # The shared folder as the Python container sees it, in either mode.
      SHARED_FOLDER = Environment::CONTAINER_DATA_PATH
      PACKAGE_NEEDED = "❌ Measuring the features of an audio file needs the optional Music Analysis package " \
                       "(librosa + madmom). Turn it on under Actions → Install Options and rebuild " \
                       "the Python container."

      # The music file that is the work screen item `item` (its id), as
      # { relative:, absolute: } (its path in the shared folder, and where
      # this process reads it), or { error: }. Audio is shown on the work
      # screen of the reply, so the user can listen while reading.
      def music_file(item:, workbench: nil)
        found = Monadic::Workbench::MediaItem.resolve(workbench, item, kinds: %w[audio midi])
        relative, absolute = found[:record] ? found[:record].values_at(:relative_path, :path) : opened_file(found[:path])
        if AUDIO_EXTENSIONS.include?(File.extname(relative).delete_prefix(".").downcase)
          Monadic::Workbench::ChatOutput.show(relative, workbench)
        end
        { relative: relative, absolute: absolute }
      rescue Monadic::Workbench::MediaItem::Refused, SharedPathGuard::InvalidPath => e
        { error: e.message }
      end

      # A file opened on the work screen, by its path in the shared folder:
      # no path that leaves the folder, by its name or through a link.
      def opened_file(path)
        seen = SharedPathGuard.command_path(path, container: "python", must_exist: false)
        raise SharedPathGuard::InvalidPath, "The file is not in the shared folder." unless seen

        [seen.delete_prefix("#{SHARED_FOLDER}/"), SharedPathGuard.resolve_in_shared(path, must_exist: false)]
      end

      # The analyzer's result for a file music_file found ("success" => true,
      # with the features), or "success" => false with "error";
      # "package_needed" => true when the Music Analysis package is off.
      def measure_music_features(file)
        extension = File.extname(file[:relative]).delete_prefix(".").downcase
        if AUDIO_EXTENSIONS.include?(extension) && !MusicFeatures.package_enabled?
          return { "success" => false, "error" => PACKAGE_NEEDED, "package_needed" => true }
        end

        # The parameters go on stdin; the command names the user's file and
        # is not logged.
        params = JSON.generate({ "file_path" => "#{SHARED_FOLDER}/#{file[:relative]}" })
        command = %w[python3 /monadic/scripts/music/music_analyzer.py analyze --params=-]
        MusicFeatures.parse(send_command(command: command, container: "python", stdin: params, log: false))
      end

      # The Music Analysis install option, recorded as PYOPT_LIBROSA.
      def self.package_enabled?
        defined?(CONFIG) && CONFIG.respond_to?(:[]) && CONFIG["PYOPT_LIBROSA"].to_s.strip.downcase == "true"
      end

      # The analyzer prints one JSON object, which may have other text
      # around it.
      def self.parse(output)
        return output if output.is_a?(Hash)

        text = output.to_s
        start = text.index("{")
        finish = text.rindex("}")
        return { "success" => false, "error" => "The analyzer gave no result." } unless start && finish && finish > start

        parsed = JSON.parse(text[start..finish])
        parsed.is_a?(Hash) ? parsed : { "success" => false, "error" => "The analyzer gave no result." }
      rescue JSON::ParserError => e
        { "success" => false, "error" => "The analyzer's result could not be read: #{e.message}" }
      end
    end
  end
end

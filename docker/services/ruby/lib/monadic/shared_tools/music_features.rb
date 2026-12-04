# frozen_string_literal: true

require_relative "../utils/music_features"
require_relative "../utils/container_dependencies"

module MonadicSharedTools
  # The features measured from an audio or MIDI file of the work screen:
  # the tool of the `music_features` group (Registry), and what the Music
  # Analyst app says of a measurement.
  module MusicFeatures
    module Tools
      include Monadic::Utils::MusicFeatures

      PYTHON_STARTING = "❌ The Python container that measures music is starting. Call measure_music again in a moment."

      # The measured features of the work screen item `item` (its id), in a
      # few lines. Only an item of this chat's work screen is read: no path
      # is taken.
      def measure_music(item:, session: nil, workbench: nil)
        return "❌ Give the id of an audio or MIDI file on the work screen." if item.to_s.strip.empty?

        file = music_file(item: item, session: session, workbench: workbench)
        return "❌ The music was not measured: #{file[:error]}" if file[:error]

        unless Monadic::Utils::ContainerDependencies.container_running?(:python)
          Monadic::Utils::ContainerDependencies.start_service_async(:python, reason: "measuring music")
          return PYTHON_STARTING
        end

        result = measure_music_features(file)
        return result["error"] if result["package_needed"]

        result["success"] ? format_features(result) : "❌ The music was not measured: #{result['error'] || 'Unknown error'}"
      rescue StandardError => e
        "❌ The music was not measured: #{e.message}"
      end

      private

      # Compact summary of the measured features using the music_analyzer.py JSON schema
      # (tempo/key/time_signature are nested objects; chords/sections are arrays).
      def format_features(result)
        lines = ["**Measured features** (estimated by signal processing):"]

        if (dur = result["duration_seconds"])
          lines << "- Duration: #{(dur / 60).to_i}:#{format('%02d', (dur % 60).to_i)}"
        end
        if result.key?("tempo")
          bpm = result.dig("tempo", "bpm").to_f
          lines << (bpm.positive? ? "- Tempo: #{bpm.round(1)} BPM" : "- Tempo: unknown (no steady beat found)")
        end
        if (key = result.dig("key", "key"))
          mode = result.dig("key", "mode")
          lines << "- Key: #{key}#{mode ? " #{mode}" : ''}"
        end
        if (bpb = result.dig("time_signature", "beats_per_bar"))
          nv = result.dig("time_signature", "note_value") || 4
          lines << "- Time signature: #{bpb}/#{nv}"
        end

        chords = result["chords"]
        if chords.is_a?(Array) && chords.any?
          # Drop spurious brief No-Chord blips (monophonic solo lines make madmom
          # emit short "N.C." spans between real chords); keep N.C. spans >= 1s as
          # genuinely chord-less passages. `.to_f` is nil-safe — chord entries may
          # carry no duration. Then collapse consecutive duplicates.
          meaningful = chords.reject { |c| c["chord"] == "N.C." && c["duration"].to_f < 1.0 }
          seq = meaningful.map { |c| c["chord"] }.compact.chunk_while { |a, b| a == b }.map(&:first)
          if seq.any?
            suffix = seq.length > 24 ? " …" : ""
            lines << "- Chords: #{seq.first(24).join(' - ')}#{suffix}"
          end
        end

        sections = result["sections"]
        if sections.is_a?(Array) && sections.any?
          lines << "- Sections: #{sections.map { |s| s['label'] }.compact.join(', ')}"
        end

        # MIDI files additionally carry per-track instrument info.
        tracks = result["tracks"]
        if tracks.is_a?(Array) && tracks.any?
          # A track's name is often the song's title, so the instrument is said too.
          names = tracks.map do |t|
            name, instrument = t["name"].to_s.strip, t["instrument"].to_s.strip
            name.empty? || instrument.empty? || name == instrument ? [name, instrument].reject(&:empty?).first : "#{name} (#{instrument})"
          end.compact
          lines << "- Tracks: #{names.join(', ')}" if names.any?
        end

        lines << "- Summary: #{result['description']}" if result["description"]
        lines.join("\n")
      end
    end
  end
end

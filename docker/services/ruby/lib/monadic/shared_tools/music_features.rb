# frozen_string_literal: true

require_relative "../utils/music_features"
require_relative "../utils/container_dependencies"

module MonadicSharedTools
  # The features measured from an audio or MIDI file of the work screen:
  # the tool of the `music_features` group (Registry).
  module MusicFeatures
    BARS_A_ROW = 4
    BARS_SHOWN = 200
    CHORDS_LISTED = 24

    module Tools
      include Monadic::Utils::MusicFeatures

      PYTHON_STARTING = "❌ The Python container that measures music is starting. Call measure_music again in a moment."

      # The measured features of the work screen item `item` (its id), in a
      # few lines. Only an item of this chat's work screen is read: no path
      # is taken.
      def measure_music(item:, session: nil, workbench: nil)
        return "❌ Give the id of an audio or MIDI file on the work screen." if item.to_s.strip.empty?

        file = music_file(item: item, workbench: workbench)
        return "❌ The music was not measured: #{file[:error]}" if file[:error]

        ready = Monadic::Utils::ContainerDependencies.python_ready?(reason: "measuring music")
        return Monadic::Utils::ContainerDependencies::PYTHON_UNAVAILABLE if ready.nil?
        return PYTHON_STARTING unless ready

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
          lines << "- Duration: #{clock(dur)}"
        end
        if result.key?("tempo")
          bpm = result.dig("tempo", "bpm").to_f
          lines << (bpm.positive? ? "- Tempo: #{bpm.round(1)} BPM" : "- Tempo: unknown (no steady beat found)")
        end
        if (key = result.dig("key", "key"))
          mode = result.dig("key", "mode")
          sure = result.dig("key", "confidence").to_f
          lines << "- Key: #{key}#{mode ? " #{mode}" : ''}#{" (confidence #{(sure * 100).round}%)" if sure.positive?}"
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
          # carry no duration.
          meaningful = chords.reject { |c| c["chord"] == "N.C." && c["duration"].to_f < 1.0 }
          lines.concat(chord_lines(meaningful, result.dig("tempo", "bpm").to_f, result.dig("time_signature", "beats_per_bar").to_i))
        end

        sections = result["sections"]
        if sections.is_a?(Array) && sections.any?
          lines << "- Sections: #{sections.map { |s| section_said(s) }.compact.join(', ')}"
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

      # The chords bar by bar, as a chart, when the beat and the chords'
      # times are known; otherwise their order.
      def chord_lines(chords, bpm, beats)
        bars = chords_by_bar(chords, bpm, beats)
        if bars.empty?
          order = chords.map { |c| c["chord"] }.compact.chunk_while { |a, b| a == b }.map(&:first)
          return [] if order.empty?

          return ["- Chords: #{order.first(MusicFeatures::CHORDS_LISTED).join(' - ')}#{' …' if order.length > MusicFeatures::CHORDS_LISTED}"]
        end

        cut = bars.length > MusicFeatures::BARS_SHOWN
        ["- Chords, one cell a bar#{" (the first #{MusicFeatures::BARS_SHOWN} of #{bars.length} bars)" if cut}:"] +
          bars.first(MusicFeatures::BARS_SHOWN).each_slice(MusicFeatures::BARS_A_ROW).map { |row| "  | #{row.join(' | ')} |" }
      end

      # The chord that sounds longest in each bar, counted from the start of
      # the file; [] when it cannot be told. A bar without one keeps the
      # chord before it.
      def chords_by_bar(chords, bpm, beats)
        return [] unless bpm.positive? && beats.positive? && chords.any? && chords.all? { |c| c["chord"] && c["time"] }

        bar = beats * 60.0 / bpm
        spans = chords.map { |c| [c["chord"], c["time"].to_f, c["time"].to_f + c["duration"].to_f] }
        count = [((spans.last[2] / bar) - 0.05).ceil, 1].max
        sounding = Array.new(count) { Hash.new(0.0) }
        spans.each do |chord, from, to|
          ((from / bar).floor..(to / bar).floor).each do |at|
            shared = [to, (at + 1) * bar].min - [from, at * bar].max
            sounding[at][chord] += shared if at < count && shared.positive?
          end
        end
        last = spans.first[0]
        sounding.map { |heard| last = heard.empty? ? last : heard.max_by { |_, seconds| seconds }.first }
      end

      # A section as its label, with its times when they are known.
      def section_said(section)
        return section["label"] unless section["label"] && section["start"] && section["end"]

        "#{section['label']} (#{clock(section['start'])}-#{clock(section['end'])})"
      end

      def clock(seconds)
        "#{(seconds.to_f / 60).to_i}:#{format('%02d', (seconds.to_f % 60).to_i)}"
      end
    end
  end
end

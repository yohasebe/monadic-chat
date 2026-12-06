require 'json'
require_relative '../../lib/monadic/workbench/chat_output'
require_relative '../../lib/monadic/utils/music_features'
require_relative '../../lib/monadic/shared_tools/music_examples'

module MusicLabTools
  include Monadic::Utils::MusicFeatures
  include MonadicSharedTools::MusicExamples::ExampleTools
  include MonadicSharedTools::MusicExamples::BackingTools

  # The features measured from an uploaded audio or MIDI file.
  def analyze_audio_file(file_path: nil, attachment_id: nil, session: nil, workbench: nil, item: nil)
    file = music_file(file_path: file_path, attachment_id: attachment_id, session: session, workbench: workbench, item: item)
    return "Error: #{file[:error]}" if file[:error]

    result = measure_music_features(file)
    return result["error"] if result["package_needed"]

    result["success"] ? format_analysis_result(result) : "Error: #{result['error'] || 'Unknown error'}"
  rescue => e
    "Error: Audio analysis failed: #{e.message}"
  end

  private

  def format_analysis_result(result)
    file_name = result["file_name"] || "unknown"
    file_type = result["file_type"] || "audio"
    duration = result["duration_seconds"] || 0
    dur_min = (duration / 60).to_i
    dur_sec = (duration % 60).to_i

    tempo = result.dig("tempo", "bpm")
    key_name = result.dig("key", "key") || "Unknown"
    key_mode = result.dig("key", "mode") || "unknown"
    beats_per_bar = result.dig("time_signature", "beats_per_bar") || 4
    note_value = result.dig("time_signature", "note_value") || 4

    lines = []
    heading = file_type == "midi" ? "MIDI Analysis" : "Audio Analysis"
    lines << "## #{heading}: #{file_name}"
    lines << "- Duration: #{dur_min}:#{format('%02d', dur_sec)}"
    lines << (tempo.to_f.positive? ? "- Tempo: #{tempo.to_f.round(1)} BPM" : "- Tempo: unknown (no steady beat found)")

    if file_type == "midi"
      key_source = result.dig("key", "source") || "unknown"
      lines << "- Key: #{key_name} #{key_mode} (source: #{key_source})"
    else
      key_conf = result.dig("key", "confidence") || 0
      lines << "- Key: #{key_name} #{key_mode} (confidence: #{(key_conf * 100).round}%)"
    end

    lines << "- Time Signature: #{beats_per_bar}/#{note_value}"

    if result["truncated"]
      orig = result["original_duration_seconds"] || 0
      lines << "- Note: Only first 5 minutes analyzed (full duration: #{(orig / 60).round(1)} min)"
    end

    # Tracks (MIDI only)
    tracks = result["tracks"] || []
    if tracks.any?
      lines << ""
      lines << "## Tracks:"
      tracks.each_with_index do |t, i|
        name = t["name"] || t["instrument"] || "Unknown"
        if t["is_drum"]
          lines << "#{i + 1}. #{name} (Drums) - #{t['note_count']} hits"
        else
          instrument = t["instrument"] || "Unknown"
          pitch_range = t["pitch_range"].to_s.empty? ? "" : ", #{t['pitch_range']}"
          lines << "#{i + 1}. #{name} (#{instrument}) - #{t['note_count']} notes#{pitch_range}"
        end
      end
    end

    chords = result["chords"] || []
    if chords.any?
      chord_method = result["chord_method"] || (file_type == "midi" ? "piano_roll" : "unknown")
      lines << ""
      lines << "## Chord Progression (method: #{chord_method}):"
      lines << ""

      # Build bar-aligned chord chart
      bar_chords = quantize_chords_to_bars(chords, tempo, beats_per_bar)
      if bar_chords.any?
        bar_chords.each_slice(4) do |row|
          cells = row.map { |bc| bc.center(12) }
          lines << "| #{cells.join(' | ')} |"
        end
        lines << ""
        lines << "_#{bar_chords.length} bars, #{bar_chords.uniq.length} unique chords_"
      end
    end

    sections = result["sections"] || []
    if sections.any?
      lines << ""
      lines << "## Sections:"
      sections.each do |s|
        s_start = s["start"].to_f
        s_end = s["end"].to_f
        lines << "#{s['label'].capitalize}: #{format_time(s_start)} - #{format_time(s_end)}"
      end
    end

    lines << ""
    lines << "## Summary"
    lines << result["description"] if result["description"]

    lines.join("\n")
  end

  def format_time(seconds)
    min = (seconds / 60).to_i
    sec = (seconds % 60).to_i
    "#{min}:#{format('%02d', sec)}"
  end

  def quantize_chords_to_bars(chords, tempo, beats_per_bar)
    return [] if chords.empty? || tempo.to_f <= 0 || beats_per_bar.to_f <= 0

    bar_duration = (beats_per_bar.to_f / tempo.to_f) * 60.0
    last_chord = chords.last
    total_duration = last_chord["time"].to_f + (last_chord["duration"]&.to_f || 2.0)
    total_bars = (total_duration / bar_duration).ceil
    total_bars = [total_bars, 200].min

    bars = Array.new(total_bars, nil)
    chords.each do |c|
      bar_index = (c["time"].to_f / bar_duration).floor
      next if bar_index >= total_bars
      bars[bar_index] ||= c["chord"]
    end

    # Fill nil bars with the preceding chord
    bars.each_with_index do |b, i|
      bars[i] = bars[i - 1] if b.nil? && i > 0
    end
    bars[0] ||= chords.first["chord"]
    bars.compact
  end
end

class MusicLabOpenAI < MonadicApp
  include OpenAIHelper if defined?(OpenAIHelper)
  include MusicLabTools
end

class MusicLabClaude < MonadicApp
  include ClaudeHelper if defined?(ClaudeHelper)
  include MusicLabTools
end

class MusicLabGemini < MonadicApp
  include GeminiHelper if defined?(GeminiHelper)
  include MusicLabTools
end

class MusicLabGrok < MonadicApp
  include GrokHelper if defined?(GrokHelper)
  include MusicLabTools
end

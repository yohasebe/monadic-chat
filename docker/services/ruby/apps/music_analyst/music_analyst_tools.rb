# frozen_string_literal: true

require "json"
require_relative "../../lib/monadic/utils/environment"
require_relative "../../lib/monadic/shared_tools/music_features"
require_relative "../../lib/monadic/shared_tools/music_critique"

# Tools for the Music Analyst app: two complementary lenses on an uploaded
# audio file.
#   - analyze_audio_features: measured features (DSP via music_analyzer.py)
#   - critique_audio:         INTERPRETIVE / qualitative (Gemini audio understanding)
#
# The DSP feature extraction is provider-independent (Python). The qualitative
# critique is Gemini-specific (see AudioAnalysisAgent), so this module is only
# included into the Gemini variant — Provider Independence is preserved.
module MusicAnalystTools
  include MonadicSharedTools::MusicFeatures::Tools
  include MonadicSharedTools::MusicCritique::Tools

  # The measured lens: features estimated by signal processing.
  def analyze_audio_features(file_path: nil, attachment_id: nil, session: nil, workbench: nil, item: nil)
    file = music_file(file_path: file_path, attachment_id: attachment_id, session: session, workbench: workbench, item: item)
    return "❌ Audio feature analysis failed: #{file[:error]}" if file[:error]

    result = measure_music_features(file)
    if result["package_needed"]
      return "#{result['error']} The interpretive critique (critique_audio) works without it."
    end

    result["success"] ? format_features(result) : "❌ Audio feature analysis failed: #{result['error'] || 'Unknown error'}"
  rescue StandardError => e
    "❌ Audio feature analysis failed: #{e.message}"
  end

  # INTERPRETIVE lens: Gemini listens and critiques the music/performance.
  def critique_audio(file_path: nil, attachment_id: nil, focus: nil, session: nil, workbench: nil, item: nil)
    file = music_file(file_path: file_path, attachment_id: attachment_id, session: session, workbench: workbench, item: item)
    return "❌ Audio critique failed: #{file[:error]}" if file[:error]

    ext = File.extname(file[:relative]).delete_prefix(".").downcase
    unless CRITIQUE_AUDIO_EXTS.include?(ext)
      return "❌ critique_audio supports audio only (#{CRITIQUE_AUDIO_EXTS.join(', ')}). " \
             "For MIDI, use analyze_audio_features."
    end

    AudioAnalysisAgent.analyze(audio_path: file[:absolute], prompt: build_critique_prompt(focus), model: critique_model)
  rescue StandardError => e
    "❌ Audio critique failed: #{e.message}"
  end
end

class MusicAnalystGemini < MonadicApp
  include GeminiHelper if defined?(GeminiHelper)
  include MusicAnalystTools
end

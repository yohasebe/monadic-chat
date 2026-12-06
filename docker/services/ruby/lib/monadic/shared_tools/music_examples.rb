# frozen_string_literal: true

require "json"
require_relative "../utils/container_dependencies"
require_relative "../workbench/chat_output"

module MonadicSharedTools
  # Scores to hear: a chord, a scale, an interval or a progression
  # (ExampleTools, the `music_examples` group of the Registry), and a backing
  # track with a melody (BackingTools, the `backing_track` group). The
  # generator in the Python container writes the score in ABC notation on
  # this computer; it is kept as a .abc file of the chat's folder and shown
  # on the work screen, which draws and plays it. Nothing goes to a
  # provider.
  module MusicExamples
    # The names the generator takes (music_generator.py and
    # melody_generator.py), which the tools' descriptions give.
    INSTRUMENTS = %w[piano electric_piano organ guitar acoustic_guitar electric_guitar bass electric_bass strings
                     ensemble brass synth_lead synth_pad vibraphone].freeze
    SCALES = %w[major minor natural_minor harmonic_minor melodic_minor dorian phrygian lydian mixolydian locrian
                pentatonic minor_pentatonic blues whole_tone diminished chromatic bebop_dominant].freeze
    INTERVALS = %w[unison minor_2nd major_2nd minor_3rd major_3rd perfect_4th tritone perfect_5th minor_6th
                   major_6th minor_7th major_7th octave minor_9th major_9th minor_10th major_10th].freeze
    VOICINGS = %w[root first_inv second_inv drop2 drop3 spread].freeze
    DIRECTIONS = %w[ascending descending both].freeze
    STYLES = %w[pop jazz rock bossa ballad].freeze
    MELODY_STYLES = %w[lyrical rhythmic jazz latin gentle].freeze

    PYTHON_STARTING = "❌ The Python container that writes scores is starting. Call the tool again in a moment."

    # What both groups' tools do with a call: the generator makes the
    # score, which is kept and shown.
    module Scores
      private

      def run_music_action(action, params, session, workbench)
        unless Monadic::Utils::ContainerDependencies.container_running?(:python)
          Monadic::Utils::ContainerDependencies.start_service_async(:python, reason: "writing a score")
          return MusicExamples::PYTHON_STARTING
        end

        # The action is one argument; the parameters go on stdin; nothing is
        # logged.
        stdout = send_command(command: ["python3", "/monadic/scripts/music/music_generator.py", action.to_s, "--params=-"],
                              container: "python", stdin: JSON.generate(params), log: false)
        result = parse_music_result(stdout)

        if result.is_a?(Hash) && result["success"]
          text = "#{result['description']}\n"
          text += "Notes: #{result['notes'].join(', ')}\n" if result["notes"]&.any?
          result["abc"] ? text + keep_score(result["abc"], action, session, workbench) : text
        else
          error_msg = result.is_a?(Hash) ? result["error"] : "Unknown error"
          "Error: #{error_msg}. No score was made; do not call it again with the same values."
        end
      rescue => e
        "Error: Music generation failed: #{e.message}"
      end

      # Keeps the ABC as a .abc file in a run folder of the chat's folder and
      # shows it on the work screen, which draws the score. The
      # file is named after the tune's title (its T: line).
      def keep_score(abc, action, session, workbench)
        app_name = (session && session.dig(:parameters, "app_name")) || self.class.name
        job = Monadic::Workbench::ChatOutput.run_folder(session: session, workbench: workbench, app_name: app_name)
        return "The score could not be kept: there is no chat folder to keep it in." unless job

        title = abc[/^T:(.+)$/, 1].to_s.gsub(/[^\p{L}\p{N} _.-]/, "").strip[0, 60]
        title = action if title.empty? || title.start_with?(".")
        path = Monadic::Workbench::ChatOutput.keep(job, "#{title}.abc", abc)
        Monadic::Workbench::ChatOutput.said("The score", path, shown: Monadic::Workbench::ChatOutput.show(path, workbench))
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
        Monadic::Workbench::ChatOutput.drop_if_empty(job)
        "The score could not be kept."
      end

      def parse_music_result(output)
        return { "success" => false, "error" => "No output from music generator" } if output.nil? || output.strip.empty?

        # send_command may prepend success messages; extract the JSON portion
        json_str = output.to_s.strip
        # Find the first '{' to handle any prefix text
        json_start = json_str.index('{')
        if json_start
          json_str = json_str[json_start..]
          # Find matching closing brace
          depth = 0
          json_str.each_char.with_index do |c, i|
            depth += 1 if c == '{'
            depth -= 1 if c == '}'
            if depth == 0
              json_str = json_str[0..i]
              break
            end
          end
        end

        JSON.parse(json_str)
      rescue JSON::ParserError => e
        { "success" => false, "error" => "Failed to parse music generator output: #{e.message}", "raw" => output.to_s[0..200] }
      end
    end

    module ExampleTools
      include Scores

      def play_chord(chord_name:, voicing: nil, instrument: nil, octave: nil, session: nil, workbench: nil)
        params = { "chord_name" => chord_name }
        params["voicing"] = voicing if voicing
        params["instrument"] = instrument if instrument
        params["octave"] = octave if octave

        run_music_action("chord", params, session, workbench)
      end

      def play_scale(scale_name:, root:, octave: nil, direction: nil, instrument: nil, session: nil, workbench: nil)
        params = { "scale_name" => scale_name, "root" => root }
        params["octave"] = octave if octave
        params["direction"] = direction if direction
        params["instrument"] = instrument if instrument

        run_music_action("scale", params, session, workbench)
      end

      def play_interval(root:, interval:, octave: nil, instrument: nil, session: nil, workbench: nil)
        params = { "root" => root, "interval" => interval }
        params["octave"] = octave if octave
        params["instrument"] = instrument if instrument

        run_music_action("interval", params, session, workbench)
      end

      def play_progression(chords:, tempo: nil, instrument: nil, bars_per_chord: nil, octave: nil, session: nil, workbench: nil)
        params = { "chords" => chords }
        params["tempo"] = tempo if tempo
        params["instrument"] = instrument if instrument
        params["bars_per_chord"] = bars_per_chord if bars_per_chord
        params["octave"] = octave if octave

        run_music_action("progression", params, session, workbench)
      end
    end

    module BackingTools
      include Scores

      def generate_backing_track(chords:, tempo: nil, style: nil, bars: nil, instruments: nil, octave: nil, melody: nil, melody_instrument: nil, melody_style: nil, melody_seed: nil, session: nil, workbench: nil)
        params = { "chords" => chords }
        params["tempo"] = tempo if tempo
        params["style"] = style if style
        params["bars"] = bars if bars
        params["instruments"] = instruments if instruments
        params["octave"] = octave if octave
        params["melody"] = melody if melody
        params["melody_instrument"] = melody_instrument if melody_instrument
        params["melody_style"] = melody_style if melody_style
        params["melody_seed"] = melody_seed if melody_seed

        run_music_action("backing", params, session, workbench)
      end
    end
  end
end

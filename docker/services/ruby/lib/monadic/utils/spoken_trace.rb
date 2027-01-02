# frozen_string_literal: true

module Monadic
  module Utils
    # How loud and how long an utterance was, for an app that shows it in
    # place of the words recognized in it (`user_speech_display "waveform"`).
    # The sound itself is not kept: only its levels, on the user's message.
    class SpokenTrace
      KEY = "spoken"
      # One level is the loudness of this much sound.
      STEP = 0.05
      TOP = 9
      # A level from here on is a voice; below it, a quiet room.
      VOICE = 3
      # A silence this long parts the utterance from what is before or after.
      APART = (2.5 / STEP).round
      # The sound looked back on, and the most bars drawn for an utterance.
      KEPT = (120 / STEP).round
      BARS = 40
      # A bar stands for this many levels or more.
      PER_BAR = 2
      LONGEST = 3600
      # One sample in this many is enough to tell the loudness.
      SPARSE = 4

      def self.for(settings)
        settings = settings.to_h
        shown = settings[:user_speech_display] || settings["user_speech_display"]
        return unless shown.to_s == "waveform"

        rate = (settings[:sts_input_rate] || settings["sts_input_rate"]).to_i
        new(rate.positive? ? rate : 24_000)
      end

      # A message's trace in its checked form, or nil.
      def self.clean(value)
        return unless value.is_a?(Hash)

        levels = value["levels"] || value[:levels]
        seconds = value["seconds"] || value[:seconds]
        return unless levels.is_a?(Array) && levels.length <= BARS && levels.all? { |level| level.is_a?(Integer) && level.between?(0, TOP) }
        return unless seconds.is_a?(Numeric) && seconds.between?(0, LONGEST)

        { "levels" => levels, "seconds" => seconds.round(1) }
      end

      # Two utterances that became one message.
      def self.join(first, second)
        first = clean(first)
        second = clean(second)
        return first || second unless first && second

        { "levels" => bars(first["levels"] + second["levels"], 1),
          "seconds" => [first["seconds"] + second["seconds"], LONGEST].min.round(1) }
      end

      # The levels in at most BARS bars, each the loudest of its part.
      def self.bars(levels, per_bar = PER_BAR)
        return [] if levels.empty?

        count = (levels.length / per_bar.to_f).ceil.clamp(1, BARS)
        Array.new(count) do |i|
          from = i * levels.length / count
          levels[from...[(i + 1) * levels.length / count, from + 1].max].max
        end
      end

      def initialize(rate)
        @bytes = (rate * STEP).round * 2
        @rest = +"".b
        @levels = []
      end

      # A piece of the microphone's sound: base64 of 16-bit samples.
      def hear(content)
        @rest << content.to_s.unpack1("m").b
        @levels << level(@rest.slice!(0, @bytes)) while @rest.bytesize >= @bytes
        @levels.shift(@levels.length - KEPT) if @levels.length > KEPT
        nil
      end

      # The utterance heard since the last one was taken. One too quiet to
      # tell from the room has no levels.
      def take
        said = utterances.max_by { |levels| levels.count { |level| level >= VOICE } }
        @levels = []
        return { "levels" => [], "seconds" => 0 } unless said

        { "levels" => self.class.bars(said), "seconds" => (said.length * STEP).round(1) }
      end

      private

      # The levels of each utterance, from its first to its last loud one.
      def utterances
        loud = @levels.each_index.select { |i| @levels[i] >= VOICE }
        loud.slice_when { |a, b| b - a > APART }.map { |span| @levels[span.first..span.last] }
      end

      # Loudness as the ear takes it: -50 dB is 0, -14 dB and above the top.
      def level(sound)
        samples = sound.unpack("s<*")
        taken = 0.step(samples.length - 1, SPARSE)
        power = taken.sum { |i| samples[i] * samples[i] } / taken.size.to_f
        return 0 if power.zero?

        decibels = 10 * Math.log10(power / (32_768.0**2))
        ((decibels + 50) / 36 * TOP).round.clamp(0, TOP)
      end
    end
  end
end

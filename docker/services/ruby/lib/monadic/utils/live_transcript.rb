# frozen_string_literal: true

module Monadic
  # What two people said, from two streams of transcript fragments that mark
  # no turn: a provider that lets both speak at once sends the user's and
  # the assistant's words as they come, each fragment with the time it was
  # said. The fragments of one speaker are kept together until that speaker
  # pauses, and what each said comes out in the order it began. What the
  # assistant said is also divided where the user began to speak and the
  # assistant stopped for a moment: what it says next answers the user. What
  # the user said is not divided by the assistant, which may speak a word
  # while the user goes on.
  #
  # Times are of two kinds: start_ms and end_ms are the provider's, from the
  # start of its session; `now` is the caller's own clock, in seconds.
  class LiveTranscript
    Said = Struct.new(:speaker, :text, :start_ms, :end_ms, keyword_init: true)

    SPEAKERS = %i[user assistant].freeze
    # A gap in one speaker's fragments, by the provider's times, that ends
    # what they were saying.
    PAUSE_MS = 1500
    # Seconds without a fragment from a speaker that end what they were saying.
    QUIET = 1.5
    # Seconds more that what the assistant said waits, for words of the user
    # that began before it and arrive after it.
    HOLD = 0.5
    # A gap in the assistant's fragments at which what it said is divided,
    # where the user began to speak before it: with less, the user spoke
    # while the assistant went on.
    GAP_MS = 300
    # Times at which the user began to speak that are kept.
    BEGINNINGS = 20
    # Characters of one speaker kept together.
    LIMIT = 8_000

    def initialize(pause_ms: PAUSE_MS, quiet: QUIET, hold: HOLD, limit: LIMIT, gap_ms: GAP_MS)
      @gap_ms = gap_ms
      @pause_ms = pause_ms
      @quiet = quiet
      @hold = hold
      @limit = limit
      @open = {}
      @began = []
      @closed = []
      @count = 0
    end

    # A fragment of what speaker says.
    def add(speaker, delta, start_ms, end_ms, now)
      return unless SPEAKERS.include?(speaker) && !delta.to_s.empty?

      part = @open[speaker]
      close(speaker) if part && start_ms && part[:end_ms] && ended?(speaker, part, start_ms)
      began = @open[speaker].nil?
      part = (@open[speaker] ||= { text: +"", pieces: [], start_ms: start_ms, end_ms: nil, at: now })
      part[:text] << delta.to_s
      part[:pieces] << [start_ms, delta.to_s, end_ms]
      part[:start_ms] ||= start_ms
      part[:end_ms] = [part[:end_ms], end_ms].compact.max
      part[:at] = now
      close(speaker) if part[:text].length >= @limit
      return unless began && start_ms && speaker == :user

      @began = @began.last(BEGINNINGS - 1) << start_ms
      divide(start_ms)
    end

    # What is settled by now, in the order it began. What a speaker said
    # stays back while the other is still saying something that began
    # before it.
    def take(now)
      @open.select { |_, part| now - part[:at] >= @quiet }.each_key { |speaker| close(speaker) }
      out = []
      ordered.each do |entry|
        break unless ready?(entry, now)

        out << entry[:said]
      end
      @closed.reject! { |entry| out.any? { |said| said.equal?(entry[:said]) } }
      out
    end

    # All of it, in the order it began: the conversation is over.
    def finish
      @open.keys.each { |speaker| close(speaker) }
      out = ordered.map { |entry| entry[:said] }
      @closed = []
      out
    end

    def empty?
      @open.empty? && @closed.empty?
    end

    # What speaker is saying now and has not ended.
    def saying(speaker)
      @open[speaker] ? @open[speaker][:text].dup : ""
    end

    private

    # What speaker was saying ended before a fragment said at start_ms: by
    # a pause, or for the assistant by a moment's stop in which the user
    # began to speak.
    def ended?(speaker, part, start_ms)
      gap = start_ms - part[:end_ms]
      return true if gap > @pause_ms

      last = part[:pieces].last.first
      speaker == :assistant && gap >= @gap_ms && !last.nil? && @began.any? { |at| at > last && at <= start_ms }
    end

    def close(speaker)
      part = @open.delete(speaker) or return

      keep(speaker, part[:pieces], part[:at])
    end

    def keep(speaker, pieces, at)
      text = pieces.map { |piece| piece[1] }.join.strip
      return if text.empty?

      @count += 1
      said = Said.new(speaker: speaker, text: text, start_ms: pieces.filter_map(&:first).min,
                      end_ms: pieces.filter_map(&:last).max)
      @closed << { said: said, at: at, order: @count, pieces: pieces }
    end

    # What the assistant has said and not given yet is divided where the
    # user began to speak (at_ms): the user's words arrive after words of
    # the assistant that were said later.
    def divide(at_ms)
      if (part = @open[:assistant]) && (before = cut(part[:pieces], at_ms))
        keep(:assistant, before, part[:at])
        rest = part[:pieces].drop(before.size)
        part.merge!(pieces: rest, text: rest.map { |piece| piece[1] }.join, start_ms: rest.first.first)
      end
      entry = @closed.find { |held| held[:said].speaker == :assistant && cut(held[:pieces], at_ms) } or return

      before = cut(entry[:pieces], at_ms)
      @closed.delete(entry)
      keep(:assistant, before, entry[:at])
      keep(:assistant, entry[:pieces].drop(before.size), entry[:at])
    end

    # The pieces said before at_ms, where some were, some were not, and
    # the speaker stopped for a moment between them.
    def cut(pieces, at_ms)
      index = pieces.index { |start_ms, _, _| start_ms && start_ms >= at_ms }
      return nil unless index&.positive?

      before = pieces.first(index)
      ended = before.filter_map(&:last).max
      ended && pieces[index].first - ended >= @gap_ms ? before : nil
    end

    # By when it began; of two that began together the user's is first, and
    # one with no time keeps its place of arrival.
    def ordered
      last = 0
      @closed.sort_by { |entry| entry[:order] }
             .map { |entry| [last = entry[:said].start_ms || last, entry] }
             .sort_by { |start, entry| [start, entry[:said].speaker == :user ? 0 : 1, entry[:order]] }
             .map(&:last)
    end

    def ready?(entry, now)
      said = entry[:said]
      open = @open[said.speaker == :user ? :assistant : :user]
      return false if open && began_before?(open[:start_ms], said)
      return false if said.speaker == :assistant && now - entry[:at] < @quiet + @hold

      true
    end

    def began_before?(start_ms, said)
      start_ms.nil? || said.start_ms.nil? || start_ms < said.start_ms ||
        (start_ms == said.start_ms && said.speaker == :assistant)
    end
  end
end

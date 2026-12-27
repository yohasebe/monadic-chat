# frozen_string_literal: true

require_relative 'live_transcript'

module Monadic
  # What two people said, from a provider that marks turns: when each began,
  # and its text, which may come after the other's turn began. They come out
  # in the order they began, each once its text is whole.
  class LiveTurns
    # Seconds a turn of the user's waits for its text after the next began
    # or it ended; one with none by then was a noise.
    WAIT = 5

    def initialize(wait: WAIT)
      @wait = wait
      @turns = []
      @given = []
      @last = {}
    end

    # A turn of speaker's begins. One of the same speaker that has no text
    # yet goes on.
    def begin(speaker, now)
      last = @turns.last
      return last.update(at: now) if last && last[:speaker] == speaker && !last[:done] && last[:text].empty?

      @turns << (@last[speaker] = { speaker: speaker, text: +"", at: now, began: now, done: false })
    end

    # Whether the last turn speaker began by then has no words.
    def wordless?(speaker, by)
      last = @last[speaker]
      !last.nil? && last[:began] <= by && last[:text].strip.empty?
    end

    # A piece of what speaker is saying.
    def add(speaker, text, now)
      turn = open_of(speaker) || self.begin(speaker, now) && open_of(speaker)
      turn[:text] << text.to_s
      turn[:at] = now
    end

    # The first turn of speaker's without its whole text is whole: with
    # text, or with the pieces that came where there is none.
    def settle(speaker, text, now)
      return if text.to_s.strip.empty? && open_of(speaker).nil?

      turn = open_of(speaker) || self.begin(speaker, now) && open_of(speaker)
      turn[:text] = +text.to_s unless text.to_s.strip.empty?
      turn[:done] = true
    end

    # What speaker is saying, as far as it came.
    def saying(speaker)
      open_of(speaker)&.fetch(:text).to_s
    end

    # Whether speaker began something whose text is not whole.
    def waiting?(speaker)
      !open_of(speaker).nil?
    end

    # What is whole by now, in the order it began.
    def take(now)
      out = []
      while (turn = @turns.first)
        turn[:done] = true if !turn[:done] && turn[:speaker] == :user && now - turn[:at] >= @wait
        break unless turn[:done]

        out << said(@turns.shift)
      end
      kept(out)
    end

    # All of it: the conversation is over.
    def finish
      out = @turns.map { |turn| said(turn) }
      @turns = []
      kept(out)
    end

    # Everything said so far ([role, text]), what is not whole too.
    def so_far
      (@given + @turns.map { |turn| said(turn) }).reject { |one| one.text.strip.empty? }
                                                 .map { |one| [one.speaker.to_s, one.text] }
    end

    private

    def open_of(speaker)
      @turns.find { |turn| turn[:speaker] == speaker && !turn[:done] }
    end

    def said(turn) = LiveTranscript::Said.new(speaker: turn[:speaker], text: turn[:text].strip)

    def kept(list)
      list = list.reject { |one| one.text.empty? }
      @given.concat(list)
      list
    end
  end
end

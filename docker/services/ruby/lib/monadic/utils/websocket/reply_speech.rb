# frozen_string_literal: true

require_relative '../tts_instruction_extractor'

module WebSocketHelper
  # What of an answer's text is read aloud when: before a tool that takes a
  # while (MonadicSharedTools::SayFirst), what was written up to it; at the
  # end of the answer, the rest. Nothing is taken twice.
  #
  # The sentence such a tool's call carries is part of the answer when the
  # model wrote nothing itself since the tool before (say); the answer the
  # provider returns has not got it, and is given it back (with_said).
  class ReplySpeech
    # The bytes of text taken before the end of the answer.
    attr_reader :early_bytes

    def initialize
      @taken = 0
      @early_bytes = 0
      @style = nil
      @stopped = false
      @said = []
      @written = 0
      @before = ""
    end

    # The sentence to add to the answer's text (as streamed so far) before a
    # tool runs, or nil when the model wrote something for it, or gave none.
    def say(text, sentence)
      silent = text[@written..].to_s.strip.empty?
      sentence = Monadic::Utils::TtsInstructionExtractor.strip_from_history(sentence.to_s).strip
      @written = text.length
      @before = own_text(text)
      return if !silent || sentence.empty?

      addition = "#{"\n\n" unless text.strip.empty? || text.end_with?("\n")}#{sentence}\n\n"
      @said << [own_text(text), text.length, addition]
      @written += addition.length
      addition
    end

    # The answer as the provider returned it, with what the model wrote before
    # the tools when it lacks that (a helper can return the last part only),
    # and with what was added where it was shown.
    def with_said(answer)
      answer = answer.to_s
      answer = "#{@before.rstrip}\n\n#{answer}" unless @before.strip.empty? || end_of(@before, answer).positive?
      @said.reverse.inject(answer) do |result, (own, _, addition)|
        at = end_of(own, result)
        at.zero? ? "#{addition.lstrip}#{result}" : "#{result[0...at]}\n\n#{addition.strip}\n\n#{result[at..].lstrip}"
      end
    end

    # The user stopped the reading of the answer: the rest is not read.
    def stop!
      @stopped = true
    end

    def stopped?
      @stopped
    end

    # The text not taken yet, to be read before a tool: nil when there is
    # none, or when it does not fit in limit bytes (it is then read at the
    # end, cut as a long answer is).
    def take_early(text, limit:)
      rest, = parts(text)
      return if rest.empty? || early_bytes + rest.bytesize > limit

      @early_bytes += rest.bytesize
      @taken = text.length
      rest
    end

    # The text not taken yet, at the end of the answer.
    def take_rest(text)
      parts(text).first
    end

    # How to speak, as the answer said it last (its directive), or nil.
    attr_reader :style

    # The answer's text starts over (what was written so far was cleared).
    def restart
      @taken = 0
      @written = 0
      @before = ""
      @said.clear
    end

    private

    # Where own ends in answer, which begins with it but for its spaces (the
    # provider's helper joins the parts its own way); 0 when it does not.
    def end_of(own, answer)
      at = 0
      own.each_char do |char|
        next if char.match?(/\s/)

        at = answer.index(/\S/, at)
        return 0 unless at && answer[at] == char

        at += 1
      end
      at
    end

    # The text as the model wrote it: without what was added.
    def own_text(text)
      @said.reverse.inject(text) { |rest, (_, at, addition)| rest[0...at] + rest[(at + addition.length)..].to_s }
    end

    def parts(text)
      rest, style = Monadic::Utils::TtsInstructionExtractor.extract(text[@taken..].to_s)
      @style = style if style
      [rest.strip, style]
    end
  end
end

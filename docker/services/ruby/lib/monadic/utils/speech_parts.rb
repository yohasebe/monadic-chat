# frozen_string_literal: true

module Monadic
  module Utils
    # A text to read aloud, cut into parts a speech request takes one at a
    # time: each part is a slice of the text as it is (nothing is joined or
    # rewritten), at most LIMIT characters, cut where a reader would pause.
    # The cut is the farthest one within the limit of the strongest kind
    # there: the end of a paragraph, then of a sentence, then of a clause;
    # a stretch with none of them is cut at the limit. No cut falls inside
    # a web address, a number or a common abbreviation.
    module SpeechParts
      LIMIT = 500
      # The first part of a speech that is played as it is made: short, so
      # that its sound starts soon (a part takes longer to make the longer
      # it is).
      FIRST = 80
      # The same for a text written mostly in Chinese, Japanese or Korean,
      # whose characters each take longer to say.
      FIRST_CJK = 30
      CJK = /[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]/

      PARAGRAPH = /\n[ \t　]*\n\s*/
      # A sentence ends at 。！？!? (with the closing marks after them), or at
      # a period followed by a space.
      CLOSERS = "」』）)]】〉》\"'”’"
      SENTENCE = /[。！？!?]+[#{Regexp.escape(CLOSERS)}]*\s*|\.[#{Regexp.escape(CLOSERS)}]*\s+/
      CLAUSE = /[、，,;；：:][ \t]*/
      ADDRESS = %r{https?://\S+|www\.\S+}i
      ABBREVIATIONS = /\b(?:Mr|Mrs|Ms|Dr|Prof|St|vs|etc|e\.g|i\.e|No|Fig|approx)\.\s+\z/i

      module_function

      # The parts of text, in order, without the spaces at their edges;
      # [] for a text with nothing but spaces. first: the limit of the first
      # part (limit when not given; FIRST_CJK in place of FIRST for a text
      # that starts mostly in those scripts).
      def split(text, limit: LIMIT, first: nil)
        text = text.to_s
        return [] if text.strip.empty?

        first = FIRST_CJK if first == FIRST && cjk?(text)

        cuts = cuts_of(text)
        parts = []
        start = 0
        while start < text.length
          stop = next_cut(cuts, start, text.length, parts.empty? && first ? [first, limit].min : limit, text)
          part = text[start...stop].strip
          parts << part unless part.empty?
          start = stop
        end
        parts
      end

      # Whether most letters of the start of text are Chinese, Japanese or
      # Korean.
      def cjk?(text)
        letters = text[0, 200].scan(/\p{L}/)
        !letters.empty? && letters.count { |char| char.match?(CJK) } * 2 > letters.size
      end

      # { offset => strength } of the places text may be cut after.
      def cuts_of(text)
        guarded = guarded_ranges(text)
        cuts = {}
        { PARAGRAPH => 3, SENTENCE => 2, CLAUSE => 1 }.each do |pattern, strength|
          text.scan(pattern) do
            match = Regexp.last_match
            next if guarded.any? { |range| range.cover?(match.begin(0)) }
            next if strength == 2 && text[0...match.end(0)].match?(ABBREVIATIONS)

            offset = match.end(0)
            cuts[offset] = [cuts[offset].to_i, strength].max
          end
        end
        cuts
      end

      # Web addresses and numbers (3.14, 1,000) are never cut.
      def guarded_ranges(text)
        ranges = []
        [ADDRESS, /\d[.,:]\d/].each do |pattern|
          text.scan(pattern) { ranges << (Regexp.last_match.begin(0)...Regexp.last_match.end(0)) }
        end
        ranges
      end

      # The end of the part that starts at start: the farthest cut of the
      # strongest kind within limit (among those past a third of it when
      # there are any, so that parts are not needlessly short), else the
      # last whole character within limit.
      def next_cut(cuts, start, length, limit, text = nil)
        return length if length - start <= limit

        within = cuts.select { |offset, _| offset > start && offset <= start + limit }
        far = within.select { |offset, _| offset >= start + (limit / 3) }
        within = far unless far.empty?
        return whole_characters(text, start, limit) if within.empty?

        strongest = within.values.max
        within.select { |_, strength| strength == strongest }.keys.max
      end

      # start plus the length of the whole characters (grapheme clusters)
      # that fit in limit, at least one.
      def whole_characters(text, start, limit)
        return start + limit unless text

        taken = 0
        text[start, limit + 8].each_grapheme_cluster do |cluster|
          break if taken + cluster.length > limit

          taken += cluster.length
        end
        start + [taken, 1].max
      end
    end
  end
end

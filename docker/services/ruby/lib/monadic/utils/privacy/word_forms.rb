# frozen_string_literal: true

module Monadic
  module Utils
    module Privacy
      # Where a hidden word is in a text, however it is written: the one rule
      # of what counts as the word, for what is masked and for every check of
      # what is sent.
      #
      # A word is found as written (anywhere, also inside a longer word), and
      # also written otherwise:
      #
      # - in other case, or in full or half width (each grapheme NFKC-normalised
      #   and case-folded);
      # - with characters that show nothing anywhere in it (UNSEEN);
      # - with its parts (split at SEPARATOR in the word) joined by any run of
      #   separators (white space of any kind, a line break, _, -, a dash, ・)
      #   or by none.
      #
      # A word written otherwise is found only where no Latin letter is just
      # before or after it, so that "ann" does not find "annual" (the word as
      # written still finds it, as it always has).
      module WordForms
        # Characters that show nothing (control characters, a soft hyphen, a
        # zero-width space, a word joiner, a byte order mark).
        UNSEEN = /[\u0000-\u0008\u000E-\u001F\u007F­​‎‏‪-‮⁠-⁤⁦-⁩﻿]/
        # Between the parts of a word, after NFKC (full width forms are the
        # ASCII ones by then).
        SEPARATOR = /[[:space:]_\-‐-―−・]/
        LATIN = /\p{Latin}/

        module_function

        # [[first, last, word], ...]: each place in text where a word of
        # words is (offsets in text, last exclusive), in no order; a place
        # where one is as written and otherwise too is given once.
        def spans(text, words)
          text = text.to_s
          found = []
          words.each do |word|
            next if word.to_s.empty?

            at = 0
            while (i = text.index(word, at))
              found << [i, i + word.length, word]
              at = i + 1
            end
          end
          others = candidates(text, words)
          found.concat(other_spans(text, others)) unless others.empty?
          found.uniq
        end

        # Whether text holds a word of words, as written or otherwise.
        def holds?(text, words)
          text = text.to_s
          return true if words.any? { |word| !word.to_s.empty? && text.include?(word) }

          others = candidates(text, words)
          !others.empty? && !other_spans(text, others).empty?
        end

        # The text as compared: unseen characters dropped, NFKC, case-folded.
        def fold(text)
          text = text.to_s.gsub(UNSEEN, '')
          (text.unicode_normalize(:nfkc) rescue text).downcase(:fold)
        end

        # The folded parts of word, between its separators.
        def plain_parts(word)
          fold(word).split(SEPARATOR).reject(&:empty?)
        end

        # The words that may be in text written otherwise: a quick look at
        # the whole text, folded and without separators, before the exact
        # one (most texts hold none).
        def candidates(text, words)
          bare = nil
          words.select do |word|
            parts = plain_parts(word)
            next false if parts.empty?

            bare ||= fold(text).gsub(SEPARATOR, '')
            bare.include?(parts.join)
          end
        end

        def other_spans(text, words)
          view, starts, ends = view_of(text)
          found = []
          words.each do |word|
            pattern = Regexp.new(plain_parts(word).map { |part| Regexp.escape(part) }.join("#{SEPARATOR.source}*"))
            at = 0
            while (m = pattern.match(view, at))
              first = m.begin(0)
              last = m.end(0)
              at = first + 1
              next if last == first

              span = [starts[first], ends[last - 1], word]
              written = text[span[0]...span[1]] == word
              next unless written || apart?(view, first, last)

              found << span
            end
          end
          found
        end

        # No Latin letter just before first or at last in view.
        def apart?(view, first, last)
          !(first.positive? && view[first - 1].match?(LATIN)) && !(last < view.length && view[last].match?(LATIN))
        end

        # [view, starts, ends]: text folded grapheme by grapheme, and for each
        # character of the view the offsets in text of the grapheme it is of.
        def view_of(text)
          view = +''
          starts = []
          ends = []
          at = 0
          text.each_grapheme_cluster do |cluster|
            folded = fold(cluster)
            folded.each_char do |char|
              view << char
              starts << at
              ends << (at + cluster.length)
            end
            at += cluster.length
          end
          [view, starts, ends]
        end
      end
    end
  end
end

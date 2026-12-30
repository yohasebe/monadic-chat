# frozen_string_literal: true

module Monadic
  module Utils
    # Changes parts of a text by exact replacement: each edit names a part of
    # the text as it is and what takes its place. All edits are found in the
    # text as given, so their order does not matter; a part that is not
    # there, or is there more than once, refuses them all.
    module TextEdits
      class Refused < StandardError; end

      LIMIT = 100

      module_function

      # text with edits ([[old, new], ...]) made in it.
      def apply(text, edits)
        raise Refused, 'No edits were given.' if edits.empty?
        raise Refused, "At most #{LIMIT} edits can be made at once." if edits.length > LIMIT

        spans = edits.each_with_index.map { |(old, new), index| span(text, old.to_s, new.to_s, index + 1) }.sort_by(&:first)
        spans.each_cons(2) do |(_, stop, _, first), (start, _, _, second)|
          raise Refused, "Edits #{[first, second].minmax.join(' and ')} change the same part of the text." if start < stop
        end

        made = +''
        at = 0
        spans.each do |start, stop, new, _|
          made << text[at...start] << new
          at = stop
        end
        made << text[at..]
      end

      def span(text, old, new, number)
        raise Refused, "Edit #{number} does not say what to replace." if old.empty?

        start = text.index(old)
        raise Refused, "The text to replace in edit #{number} was not found. It must be copied exactly, spaces and line breaks included." unless start
        if text.index(old, start + 1)
          raise Refused, "The text to replace in edit #{number} is there more than once. Give more of the lines around it."
        end

        [start, start + old.length, new, number]
      end
      private_class_method :span
    end
  end
end

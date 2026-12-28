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
      # Edits as a model writes them in a reply, one block each.
      BLOCK = /^<{7} SEARCH[ \t]*\r?\n(.*?)^={7}[ \t]*\r?\n(.*?)^>{7} REPLACE[ \t]*$/m
      BLOCK_FORM = <<~TEXT.gsub(/^\|/, '').strip
        |<<<<<<< SEARCH
        |the lines to change, copied exactly as they are now
        |=======
        |the lines that take their place
        |>>>>>>> REPLACE
      TEXT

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

      # The edits written as blocks in reply, or nil when it has none. One
      # that is not whole refuses them all.
      def blocks(reply)
        found = reply.to_s.scan(BLOCK)
        raise Refused, 'An edit is not whole.' if reply.to_s.gsub(BLOCK, '').match?(/^(?:<{7} SEARCH|>{7} REPLACE)/)

        found.empty? ? nil : found.map { |part| part.map { |lines| lines.sub(/\r?\n\z/, '') } }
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

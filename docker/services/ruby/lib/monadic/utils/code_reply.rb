# frozen_string_literal: true

module Monadic
  module Utils
    # The code in a model's reply that was asked for code alone.
    module CodeReply
      # A fenced block that is the whole text. Fences inside it stay in it.
      WHOLE = /\A(`{3,})[^\n`]*\n(.*)^\1\z/m
      # The first fenced block that holds a script, wherever it is.
      SCRIPT = /^(`{3,})[^\n`]*\n(#!.*?)^\1[ \t]*$/m
      PAGE = /<!DOCTYPE html|<html[\s>]/i

      module_function

      # text without the fence around it.
      def bare(text)
        text = text.to_s.strip
        (text[WHOLE, 2] || text).strip
      end

      # The script in text (its first line says what runs it), or nil.
      def script(text)
        text = bare(text)
        text = text[SCRIPT, 2].to_s.strip unless text.start_with?('#!')
        text.empty? ? nil : text
      end

      # The whole HTML page in text, or nil when there is none or its end is
      # missing (a reply that was cut off).
      def page(text)
        text = text.to_s
        start = text.index(PAGE)
        stop = text.rindex(%r{</html\s*>}i)
        return nil unless start && stop && stop > start

        "#{text[start...stop]}</html>\n"
      end
    end
  end
end

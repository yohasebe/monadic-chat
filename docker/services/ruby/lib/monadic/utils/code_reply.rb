# frozen_string_literal: true

module Monadic
  module Utils
    # The code in a model's reply that was asked for code alone.
    module CodeReply
      # A fenced block that is the whole text. Fences inside it stay in it.
      WHOLE = /\A(`{3,})[^\n`]*\n(.*)^\1\z/m

      module_function

      # text without the fence around it.
      def bare(text)
        text = text.to_s.strip
        (text[WHOLE, 2] || text).strip
      end
    end
  end
end

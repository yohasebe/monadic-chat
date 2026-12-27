# frozen_string_literal: true

module Monadic
  module History
    # Whether the AI may search and read the user's past chats in every
    # chat: the setting HISTORY_IN_CHATS (Settings, Sources the AI can use;
    # off unless "true"), read when the server starts. While it is off, a
    # chat may still be allowed by the user (HistoryConsent).
    module InChats
      KEY = 'HISTORY_IN_CHATS'

      module_function

      def on?
        value = defined?(CONFIG) && CONFIG.is_a?(Hash) ? CONFIG[KEY] : nil
        value.to_s.strip.downcase == 'true'
      end
    end
  end
end

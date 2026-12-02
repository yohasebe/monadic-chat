# frozen_string_literal: true

module Monadic
  # Whether the AI may read Wikipedia in a chat: the setting
  # WIKIPEDIA_IN_CHATS (Settings, Sources the AI can use; on unless
  # "false"), read when the server starts. While it is off the Wikipedia
  # tools are not offered in any app (ProgressiveToolManager.closed_tool_names).
  module WikipediaSetting
    KEY = 'WIKIPEDIA_IN_CHATS'

    module_function

    def on?
      value = defined?(CONFIG) && CONFIG.is_a?(Hash) ? CONFIG[KEY] : nil
      value.to_s.strip.downcase != 'false'
    end
  end
end

# frozen_string_literal: true

module Monadic
  module SecondOpinion
    # Whether the AI may offer a second opinion in a chat: the setting
    # SECOND_OPINION_IN_CHATS (Settings, Sources the AI can use; on unless
    # "false"), read when the server starts. While it is off the second
    # opinion tools are not offered in any app
    # (ProgressiveToolManager.closed_tool_names).
    module Setting
      KEY = 'SECOND_OPINION_IN_CHATS'

      module_function

      def on?
        value = defined?(CONFIG) && CONFIG.is_a?(Hash) ? CONFIG[KEY] : nil
        value.to_s.strip.downcase != 'false'
      end
    end
  end
end

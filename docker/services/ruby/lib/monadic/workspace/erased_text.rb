# frozen_string_literal: true

require_relative '../workbench/draw'
require_relative '../workbench/terminal'

module Monadic
  module Workspace
    # A message whose text the user removed: its card, its place and what it
    # changed stay, what was said in it does not. TEXT takes the place of the
    # text itself, so that whatever reads the chat's messages (each provider,
    # Live Conversation, the second opinion, the Library) reads that. The
    # flag tells such a message, never the text: a user may type the same.
    module ErasedText
      TEXT = '[Message text removed.]'
      FLAG = 'text_erased'

      # What stays: which message it is and how it ended, and what is needed
      # to take its changes back when its turn is deleted later. Anything not
      # named here goes.
      KEPT = (%w[mid role app_name continued_in type model timestamp active request_id reply_to reply_stopped interrupted
                 state_changes workbench_made workbench_revisions ground_changes] +
              [Workbench::Draw::KEY, Workbench::Terminal::INSTALLED]).freeze

      module_function

      def erased?(message)
        message.is_a?(Hash) && (message[FLAG] || message[FLAG.to_sym]) == true
      end

      # The message without its text, as a new Hash.
      def of(message)
        kept = message.transform_keys(&:to_s).slice(*KEPT)
        # What the chat agreed on by it stays agreed on, without words.
        kept['ground_changes'] = kept['ground_changes'].grep(Hash).map { |change| change.except('text', :text) } if kept['ground_changes'].is_a?(Array)
        kept.merge('text' => TEXT, FLAG => true)
      end

      # The message as it may be kept or read in: an erased one holds nothing
      # but what of leaves, whatever came with the flag.
      def clean(message)
        erased?(message) ? of(message) : message
      end
    end
  end
end

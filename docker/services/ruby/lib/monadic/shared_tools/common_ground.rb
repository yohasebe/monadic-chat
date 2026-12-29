# frozen_string_literal: true

require_relative '../common_ground'

module MonadicSharedTools
  # What the user and the AI agreed on for a chat (Monadic::CommonGround):
  # the AI names what to keep or take away in the user's own words, and the
  # server settles it as the reply is kept (CommonGround::Reply).
  module CommonGround
    TAKEN = 'Taken. It is settled when your reply is shown: the user sees there what was kept, or is asked. ' \
            'Do not say that it was kept, and do not ask about it yourself.'
    REFUSED = {
      no_message: "this reply is not to a message of the user's",
      again: 'a reply changes it once',
      form: 'each change needs an action and a quote, four changes at most',
      quote: "the quote of change %s is not in the user's latest message, word for word, once. Correct it, or leave that change out and " \
             'call again with the others',
      over: "the quotes are not in the user's latest message, word for word. Go on without it",
      permission: 'a permission is not kept: where the app needs one, it asks the user with a button. Nor is a wish in the same sentence: ' \
                  'if there is one, ask the user to say that one in a sentence of its own',
      target: 'the target is not a number of the list',
      text: 'a proposal needs a text of at most 500 characters',
      same: 'two of the changes are about the same thing',
      sources: 'the wish was made from too many messages; the user has to say it anew',
      full: 'five wishes are kept already; one has to be replaced or taken away'
    }.freeze

    module Tools
      def update_common_ground(changes: nil, workbench: nil)
        return "❌ Nothing was changed: #{REFUSED[:no_message]}." unless workbench&.request_id && !workbench.voice

        result = Monadic::CommonGround::Reply.take(workbench.request_id, changes, workbench.session[:messages])
        if result == :taken
          return Monadic::CommonGround::Reply.allowed?(workbench.request_id) ? "#{TAKEN} But #{REFUSED[:permission]}." : TAKEN
        end

        numbers = Monadic::CommonGround::Reply.unquoted(workbench.request_id, changes, workbench.session[:messages]) if result == :quote
        "❌ Nothing was changed: #{format(REFUSED.fetch(result), Array(numbers).join(' and '))}."
      rescue StandardError => e
        "❌ Nothing was changed: #{e.class.name.split('::').last}"
      end

      # What Ruby resolves in the method above when it is an app's own.
      TAKEN = CommonGround::TAKEN
      REFUSED = CommonGround::REFUSED
    end
  end
end

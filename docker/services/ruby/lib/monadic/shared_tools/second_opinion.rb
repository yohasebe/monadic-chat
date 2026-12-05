# frozen_string_literal: true

require_relative '../second_opinion'

# The second opinion tools, in every app whose desk allows them
# (`second_opinion`, Workbench::Desk) while the setting allows them
# (SecondOpinion::Setting) and another provider has a key
# (SecondOpinion::Targets). The model offers; only the user's press of Ask
# on its reply lets it ask (Monadic::SecondOpinion).
module MonadicSharedTools
  module SecondOpinion
    # Seconds the evaluator is waited for.
    TIMEOUT = 130

    NO_PAGE = 'Nothing was offered: the page of this chat is not connected now. Tell the user; they can ask again.'
    OFFERED_NOTE = 'Tell the user in one sentence what you offer. They agree by pressing the Ask button ' \
                   'on your reply; nothing is sent before that. Do not call offer_second_opinion again this turn.'
    SENDS = 'Your reply in this turn, the user message it answers, up to ' \
            "#{Monadic::SecondOpinion::Payload::EARLIER} earlier text messages of this chat and the focus " \
            "(#{Monadic::SecondOpinion::Payload::CHARS} characters at most). No system prompt, tool results or files."
    RESULT_NOTE = "The user sees the evaluator's text unedited in its own panel on your reply, with the provider " \
                  'and model. Give your own view of it; do not repeat it in full.'

    module_function

    # The chat whose message is being answered, when it is session's: [chat
    # id, request id], or nil.
    def turn_of(session)
      context = Monadic::Workspace::RequestContext.current
      chat_id = Monadic::SecondOpinion.chat_of(session)
      context && chat_id && context.chat_id == chat_id ? [chat_id, context.request_id] : nil
    end

    # The connection the turn's message came through.
    def connection
      context = Monadic::Workspace::RequestContext.current
      Monadic::Consent::Connections.of(context&.tab, context&.generation)
    end

    def progress(text)
      return unless defined?(WebSocketHelper) && WebSocketHelper.respond_to?(:send_progress_fragment)

      WebSocketHelper.send_progress_fragment({ 'type' => 'wait', 'content' => text, 'source' => 'SecondOpinion' },
                                             Thread.current[:websocket_session_id])
    rescue StandardError
      nil
    end

    # Runs the block in a thread of its own for at most TIMEOUT seconds:
    # its value, or nil when it did not end in time.
    def within_timeout
      session_id = Thread.current[:websocket_session_id]
      worker = Thread.new do
        Thread.current[:websocket_session_id] = session_id
        yield
      end
      worker.join(TIMEOUT) ? worker.value : nil
    ensure
      worker&.kill if worker&.alive?
    end

    module Tools
      # Offers the user a second opinion from provider (one of the targets;
      # the first when none is named) on the reply being written.
      def offer_second_opinion(provider: nil, focus: nil, session: nil)
        so = Monadic::SecondOpinion
        chat_id, request_id = SecondOpinion.turn_of(session)
        return { offered: false, error: 'A second opinion can be offered only while answering a message of this chat.' } unless chat_id

        app = so.app_of(session)
        targets = so::Targets.for_app(app)
        unless so.available?(session, app)
          return { offered: false, error: 'A second opinion is not available in this chat.' }
        end

        key = provider.to_s.strip.empty? ? targets.first : so::Targets.key_of(provider)
        unless key && targets.include?(key)
          return { offered: false,
                   error: "#{provider} cannot give a second opinion here (it is not another provider with a key). " \
                          'Name one of these, or none for the first.',
                   providers: targets.map { |k| so::Targets.label(k) } }
        end

        model = so::Targets.model(key)
        return { offered: false, error: "No model is set for #{so::Targets.label(key)}." } unless model

        begin
          so::Payload.check_turn!(session[:messages], request_id: request_id)
        rescue so::Payload::Refused
          return { offered: false, error: 'This exchange has images or attached files; no second opinion is offered for it.' }
        end

        offer = so::Offers.create(chat_id: chat_id, request_id: request_id, provider: key, model: model, focus: focus,
                                  connection: SecondOpinion.connection)
        return { offered: false, error: SecondOpinion::NO_PAGE } unless offer

        { offered: true, provider: so::Targets.label(key), model: model, focus: offer.focus, sends: SecondOpinion::SENDS,
          note: SecondOpinion::OFFERED_NOTE }.compact
      end

      # Runs the second opinion the user accepted for this message, once.
      def ask_second_opinion(session: nil)
        so = Monadic::SecondOpinion
        chat_id, request_id = SecondOpinion.turn_of(session)
        offer = chat_id && so::Offers.accepted(chat_id, request_id)
        unless offer
          return { error: 'No second opinion was accepted for this message. Offer one with offer_second_opinion; ' \
                          'the user agrees by pressing Ask on your reply.' }
        end

        label = so::Targets.label(offer.provider)
        refused = lambda do |reason|
          so::Evaluator.log(offer.provider, offer.model, 'refused')
          { error: "The second opinion was not asked: #{reason}." }
        end
        return refused.call('this chat cannot send it any more') unless so.available?(session)
        return refused.call("#{label} cannot give it any more") unless so::Targets.for_app(so.app_of(session)).include?(offer.provider)

        built = begin
          so::Payload.build(session[:messages], mid: offer.mid, focus: offer.focus)
        rescue so::Payload::Refused
          nil
        end
        unless built&.digest == offer.digest
          # The agreement was to what was shown: it ends here, unused.
          so::Offers.spend(chat_id, request_id)
          return refused.call('the conversation changed after it was offered')
        end
        # The agreement is used when what was shown is about to be sent.
        return refused.call('the answer was stopped, or the page connected again') unless so::Offers.use!(chat_id, request_id, SecondOpinion.connection)

        SecondOpinion.progress("#{label} (#{offer.model})")
        result = SecondOpinion.within_timeout do
          so::Evaluator.opinion(provider: offer.provider, model: offer.model, query: built.query, response: built.response,
                                earlier: built.earlier, focus: built.focus, session: session)
        end
        unless result
          so::Evaluator.log(offer.provider, offer.model, 'timeout')
          return { error: "#{label} did not answer within #{TIMEOUT} seconds." }
        end

        text = result[:comments].to_s
        so::Offers.record_result(request_id, { 'provider' => label, 'model' => offer.model,
                                               'validity' => result[:validity].to_s, 'text' => text })
        { provider: label, model: offer.model, validity: result[:validity], comments: text, note: SecondOpinion::RESULT_NOTE }
      end
    end
  end
end

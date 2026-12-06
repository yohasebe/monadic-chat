# frozen_string_literal: true

require 'set'
require_relative 'second_opinion/setting'
require_relative 'second_opinion/targets'
require_relative 'second_opinion/payload'
require_relative 'second_opinion/offers'
require_relative 'second_opinion/evaluator'
require_relative 'workspace/ids'
require_relative 'workspace/chats'
require_relative 'workspace/request_context'
require_relative 'workbench/desk'
require_relative 'utils/privacy/taint'

module Monadic
  # A second opinion in a chat: the AI offers one (offer_second_opinion),
  # the user agrees by pressing Ask on the reply (the next message comes
  # with the offer's id), and in that message's turn the AI runs it
  # (ask_second_opinion). Another provider, with a key, evaluates the reply
  # from what the server builds of the chat (Payload).
  #
  # Where the offer goes through: Offers. The tools: the shared group
  # second_opinion (MonadicSharedTools::SecondOpinion).
  module SecondOpinion
    OFFER = 'offer_second_opinion'
    ASK = 'ask_second_opinion'
    TOOLS = [OFFER, ASK].freeze
    # The sink of Privacy::Taint the tools write to.
    SINK = :second_opinion
    # The reply's message keeps the offer as STATE_KEY ({ provider, model,
    # focus, state }, no id), and the evaluator's answer as RESULT_KEY.
    STATE_KEY = 'second_opinion'
    RESULT_KEY = 'second_opinion_result'
    STATES = %w[offered accepted declined].freeze

    module_function

    def chat_of(session)
      id = session.respond_to?(:[]) ? session[Monadic::Workspace::Chats::SESSION_KEY] : nil
      Monadic::Workspace::Ids.valid?(:chat, id) ? id : nil
    end

    def app_of(session)
      params = session.respond_to?(:[]) ? session[:parameters] : nil
      params.respond_to?(:[]) ? (params['app_name'] || params[:app_name]) : nil
    end

    # Whether app's chat of session may have a second opinion: the setting
    # is on, the app's desk offers it, the chat takes the sink, and another
    # provider can give it.
    def available?(session, app = nil)
      app ||= app_of(session)
      Setting.on? && Monadic::Workbench::Desk.for_app(app)[:second_opinion] &&
        Monadic::Utils::Privacy::Taint.allows?(session, SINK) && !Targets.for_app(app).empty?
    end

    # The tools of the group that are not offered to the chat of session in
    # app, beside those its desk and the chat's sink close: both while the
    # setting is off or no other provider has a key; otherwise, in the turn
    # of a message that accepted an offer, offer_second_opinion (and
    # ask_second_opinion once it ran), and in any other turn
    # ask_second_opinion.
    def closed_tool_names(session, app = nil)
      app ||= app_of(session)
      return Set.new(TOOLS) unless Setting.on? && !Targets.for_app(app).empty?

      context = Monadic::Workspace::RequestContext.current
      chat_id = chat_of(session)
      state = context && chat_id && context.chat_id == chat_id ? Offers.answered_state(chat_id, context.request_id) : nil
      case state
      when :accepted then Set[OFFER]
      when :used then Set.new(TOOLS)
      else Set[ASK]
      end
    end

    # A user message of the chat of session, about to be kept (message, a
    # Hash with its mid) and answered under request_id; offer_id: what it
    # came with in second_opinion_accept, or nil. The chat's offer is
    # accepted or taken away (Offers.receive), and the reply it was tied to
    # keeps which. tab, generation: the connection the message came
    # through. Returns the offer accepted, or nil.
    def receive(session, chat_id:, offer_id:, request_id:, message:, tab:, generation:)
      messages = Array(session[:messages])
      decision = Offers.receive(chat_id: chat_id, offer_id: offer_id, request_id: request_id,
                                user_mid: message['mid'], messages: messages,
                                connection: Offers::Connections.of(tab, generation)) do |offer|
        chat_of(session) == chat_id && available?(session) && Targets.for_app(app_of(session)).include?(offer.provider)
      end
      mark(messages, decision.closed, decision.accepted ? 'accepted' : 'declined') if decision.closed
      decision.accepted
    end

    # Takes the chat's offer away (Reset, Load): its reply keeps "declined"
    # when the user had not agreed to it.
    # by: the connection (tab, generation) that asks, when one does: a
    # connection that is not the tab's now takes nothing away. id: the
    # offer the user set aside on its reply, by that connection (its own
    # offer, waiting there, and no other).
    def decline(session, chat_id = chat_of(session), by: nil, id: :any)
      by &&= Offers::Connections.of(*by)
      offer = chat_id && Offers.decline(chat_id, by: by, of: (by unless id == :any), id: id)
      mark(Array(session[:messages]), offer, 'declined') if offer && offer.mid && %i[made pending].include?(offer.state)
      offer
    end

    # The page's message for the Ask chip (sent, as reply_kept gave it) is
    # written to the offer's connection by the block (given its tab and
    # generation, saying whether it was written). An offer whose chip
    # could not be written is taken away, and its reply among messages
    # keeps "declined".
    def deliver(chat_id, sent, messages, &write)
      return false unless sent.is_a?(Hash)

      outcome = Offers.deliver(chat_id, sent['offer_id'], &write)
      mark(Array(messages), outcome, 'declined') if outcome && outcome != true
      outcome == true
    end

    def mark(messages, offer, state)
      return unless offer&.mid

      reply = messages.find { |m| m.is_a?(Hash) && m['mid'] == offer.mid && m[STATE_KEY].is_a?(Hash) }
      reply[STATE_KEY] = reply[STATE_KEY].merge('state' => state) if reply
    end

    # The reply new_data of request_id, about to be sent and kept in
    # messages (those before it): the offer made while it was written is
    # tied to it, and it keeps the offer's state and the evaluator's answer
    # given in its turn. Returns what the page is sent for the Ask chip, or
    # nil.
    def reply_kept(session, chat_id:, request_id:, reply:, messages:)
      return nil unless request_id

      result = Offers.seal_result(request_id)
      reply[RESULT_KEY] = result if result
      return nil unless chat_id && Monadic::Utils::Privacy::Taint.allows?(session, SINK)

      offer = Offers.bind(chat_id: chat_id, request_id: request_id, mid: reply['mid'], messages: Array(messages) + [reply])
      return nil unless offer

      reply[STATE_KEY] = { 'provider' => Targets.label(offer.provider), 'model' => offer.model,
                           'focus' => offer.focus, 'state' => 'offered' }.compact
      { 'type' => 'second_opinion_offer', 'mid' => offer.mid, 'offer_id' => offer.id,
        'provider' => Targets.label(offer.provider), 'model' => offer.model, 'focus' => offer.focus,
        'sends' => offer.summary }.compact
    end

    # A message's STATE_KEY and RESULT_KEY as a file or the history may
    # hold them: strings of the known fields only, or nil.
    def clean_state(value)
      return nil unless value.is_a?(Hash)

      state = value['state'].to_s
      return nil unless STATES.include?(state)

      { 'provider' => value['provider'], 'model' => value['model'], 'focus' => value['focus'], 'state' => state }
        .select { |_, v| v.is_a?(String) && !v.empty? }
    end

    def clean_result(value)
      return nil unless value.is_a?(Hash) && value['text'].is_a?(String)

      %w[provider model validity text].each_with_object({}) do |key, kept|
        kept[key] = value[key] if value[key].is_a?(String)
      end
    end
  end
end

# frozen_string_literal: true

require 'securerandom'
require_relative 'store'
require_relative '../workspace/chats'

module Monadic
  module Consent
    # A tool that sends something out at a cost runs only once the user
    # agreed, by a button on the AI's reply. The tool makes an offer the
    # first time it is called (offer); the reply that was written with it
    # shows the button (reply_kept); pressing the button sends the user's
    # next message with the offer's id (FIELD, read in receive); and in
    # that message's turn the same tool, called for the same thing, takes
    # the offer and runs, once (take). Any other message, a Reset or a Load
    # takes the offer away.
    #
    # One agreement is one run: take gives the offer to one caller only, so
    # a tool that sends when it took the offer sends once, whatever calls
    # it again in the turn.
    #
    # The offers go through Consent::Store, one per chat. The reply keeps
    # the offer as STATE_KEY ({ kind, subject, to, model, about, state }, no
    # id):
    # offered, then accepted or declined; a reply shown again (a reload,
    # the history, a file) shows it as text, without the button.
    module ToolOffers
      ID = /\Ato_\h{32}\z/
      STORE = Store.new(ID)
      # What the message the button sends carries.
      FIELD = 'tool_offer_accept'
      STATE_KEY = 'tool_offer'
      STATES = %w[offered accepted declined].freeze
      # The kinds of offer, and the tool that makes and runs each.
      KINDS = {
        'music_critique' => 'critique_music',
        'image_creation' => 'create_image'
      }.freeze
      # The longest of each part the button shows.
      CHARS = { 'subject' => 200, 'to' => 80, 'model' => 80, 'about' => 1000 }.freeze
      # The parts every offer shows, and those it may.
      REQUIRED = %w[subject to].freeze
      OPTIONAL = %w[model about].freeze

      # What is offered, as the user is shown it and as the tool must be
      # called to run it: its kind, what the button names (subject: a file's
      # name, a few words), where it goes (to: a provider's name; model:
      # the model there), what the user asked of it (about: a focus, a few
      # words; may be empty), and what a call must be of to be the one
      # agreed to (match, kept on the server). The tool makes all of them
      # from the one thing it checked, so that what is shown is what runs.
      Target = Struct.new(:kind, :subject, :to, :model, :about, :match, keyword_init: true) do
        def same?(other)
          other && kind == other.kind && match == other.match
        end

        # What the page shows on the button.
        def chip
          shown = (REQUIRED + OPTIONAL).to_h { |part| [part, self[part].to_s[0, CHARS[part]]] }
          { 'kind' => kind }.merge(shown.reject { |part, text| OPTIONAL.include?(part) && text.empty? })
        end
      end

      # epoch: the chat's epoch (Workspace::Chats) when the offer was made;
      # an offer of a chat that was since taken up again from the history
      # is neither agreed to nor used.
      Offer = Struct.new(:id, :chat_id, :request_id, :mid, :state, :accepted_request_id, :accepted_mid, :accepted_at,
                         :target, :epoch, keyword_init: true)

      module_function

      # The offer of target, made while the reply of request_id in chat_id
      # is written.
      def offer(chat_id:, request_id:, target:)
        raise ArgumentError, "unknown kind of offer: #{target.kind}" unless KINDS.key?(target.kind)

        STORE.put(Offer.new(id: "to_#{SecureRandom.hex(16)}", chat_id: chat_id, request_id: request_id, target: target,
                            epoch: Monadic::Workspace::Chats.epoch(chat_id)))
      end

      # The reply of request_id, about to be sent and kept: the offer made
      # while it was written is tied to it, and the reply keeps it as
      # offered. What the page is sent for the button, or nil.
      def reply_kept(chat_id:, request_id:, reply:)
        return nil unless chat_id && request_id && reply.is_a?(Hash)

        offer = STORE.bind(chat_id: chat_id, request_id: request_id, mid: reply['mid'])
        return nil unless offer

        reply[STATE_KEY] = offer.target.chip.merge('state' => 'offered')
        { 'type' => 'tool_offer', 'mid' => offer.mid, 'offer_id' => offer.id }.merge(offer.target.chip)
      end

      # A user message of the chat of session, about to be kept (message, a
      # Hash with its mid) and answered under request_id; offer_id: what it
      # came with in FIELD, or nil. The chat's offer is accepted when it is
      # pending, offer_id is its id, the message is the first after its
      # reply, and the chat may still run its tool (available: given the
      # tool's name, whether the chat's app has it and it is not closed);
      # taken away otherwise. Returns the offer accepted, or nil. The reply
      # the offer was tied to keeps which.
      def receive(session, chat_id:, offer_id:, request_id:, message:, available:)
        offer_id = nil unless offer_id.is_a?(String)
        messages = Array(session[:messages])
        decision = STORE.receive(chat_id: chat_id, offer_id: offer_id, request_id: request_id, user_mid: message['mid'],
                                 messages: messages) do |offer|
          session[Monadic::Workspace::Chats::SESSION_KEY] == offer.chat_id && current?(offer) &&
            available.call(KINDS[offer.target.kind])
        end
        mark(messages, decision.closed, decision.accepted ? 'accepted' : 'declined') if decision.closed
        decision.accepted
      end

      # The offer accepted for request_id in chat_id that is of target (the
      # same kind and the same thing), marked as used: given once. nil
      # otherwise.
      def take(chat_id, request_id, target)
        STORE.use!(chat_id, request_id) { |offer| offer.target.same?(target) && current?(offer) }
      end

      # Whether offer's chat is still as it was when the offer was made.
      def current?(offer)
        Monadic::Workspace::Chats.epoch(offer.chat_id) == offer.epoch
      end

      # The offer of chat_id accepted for request_id and not yet used, or nil.
      def accepted(chat_id, request_id)
        STORE.accepted(chat_id, request_id)
      end

      # Whether an offer was accepted for request_id in chat_id, used or not.
      def answered?(chat_id, request_id)
        !STORE.answered_state(chat_id, request_id).nil?
      end

      # Takes the chat's offer away. Its reply among messages (when given)
      # keeps "declined" when the user had not agreed to it; one they
      # agreed to stays "accepted", run or not.
      def decline(chat_id, messages = nil)
        offer = chat_id && STORE.decline(chat_id)
        mark(Array(messages), offer, 'declined') if offer && messages && %i[made pending].include?(offer.state)
        offer
      end

      def mark(messages, offer, state)
        return unless offer&.mid

        reply = messages.find { |m| m.is_a?(Hash) && m['mid'] == offer.mid && m[STATE_KEY].is_a?(Hash) }
        reply[STATE_KEY] = reply[STATE_KEY].merge('state' => state) if reply
      end

      # A message's STATE_KEY as a file or the history may hold it: a known
      # kind, its parts as short text (subject and to are needed), and one
      # of STATES; nil otherwise.
      def clean_state(value)
        return nil unless value.is_a?(Hash)
        return nil unless KINDS.key?(value['kind']) && STATES.include?(value['state'])

        parts = (REQUIRED + OPTIONAL).filter_map do |part|
          text = value[part]
          next nil if text.nil? && OPTIONAL.include?(part)
          return nil unless text.is_a?(String) && !text.empty? && text.length <= CHARS[part]

          [part, text]
        end
        { 'kind' => value['kind'] }.merge(parts.to_h).merge('state' => value['state'])
      end

      def clear!
        STORE.clear!
      end
    end
  end
end

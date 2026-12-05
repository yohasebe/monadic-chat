# frozen_string_literal: true

require 'securerandom'
require_relative 'store'
require_relative 'connections'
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
    # An offer belongs to the connection it was made on, and is taken
    # while the reply of its turn is running (Consent::Connections).
    #
    # The offers go through Consent::Store, one per chat. The reply keeps
    # the offer as STATE_KEY ({ kind, its parts (CHARS), state }, no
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
        'image_creation' => 'create_image',
        'speech_file' => 'make_speech_file'
      }.freeze
      # The longest of each part the button shows.
      CHARS = { 'subject' => 200, 'to' => 80, 'model' => 80, 'about' => 1000,
                'voice' => 40, 'characters' => 12, 'requests' => 6 }.freeze
      # The parts every offer shows, and those it may.
      REQUIRED = %w[subject to].freeze
      OPTIONAL = %w[model about voice characters requests].freeze

      # What is offered, as the user is shown it and as the tool must be
      # called to run it: its kind, what the button names (subject: a file's
      # name, a few words), where it goes (to: a provider's name; model:
      # the model there), what the user asked of it (about: a focus, a few
      # words; may be empty), for a text read aloud its voice, its length
      # (characters) and how many requests it takes at most (requests, both
      # as digits), and what a call must be of to be the one
      # agreed to (match, kept on the server). The tool makes all of them
      # from the one thing it checked, so that what is shown is what runs.
      Target = Struct.new(:kind, :subject, :to, :model, :about, :voice, :characters, :requests, :match,
                          keyword_init: true) do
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
      # is neither agreed to nor used. tab, generation: the connection it
      # was made on.
      Offer = Struct.new(:id, :chat_id, :request_id, :mid, :state, :accepted_request_id, :accepted_mid, :accepted_at,
                         :target, :epoch, :tab, :generation, keyword_init: true)

      # What a tool tells the model when its offer could not be made.
      NO_PAGE = "❌ Nothing was sent, and the user could not be asked: the page of this chat is not connected now. " \
                "Tell the user; they can ask again."

      module_function

      # The offer of target, made while the reply of request_id in chat_id
      # is written, on the connection tab, generation. nil when that is not
      # the tab's connection now: nothing is kept.
      def offer(chat_id:, request_id:, target:, tab:, generation:)
        raise ArgumentError, "unknown kind of offer: #{target.kind}" unless KINDS.key?(target.kind)

        made = Offer.new(id: "to_#{SecureRandom.hex(16)}", chat_id: chat_id, request_id: request_id, target: target,
                         epoch: Monadic::Workspace::Chats.epoch(chat_id), tab: tab, generation: generation)
        STORE.put(made) { Connections.live?(Connections.of(tab, generation), chat_id) }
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

      # The page's message for the button (sent, as reply_kept gave it),
      # given to the block with the tab and the generation of the offer's
      # connection: the block writes it there and says whether it did. An
      # offer whose button could not be written is taken away, and its
      # reply among messages keeps "declined".
      def deliver(chat_id, sent, messages)
        return false unless sent.is_a?(Hash)

        outcome = Connections.deliver(STORE, chat_id, sent['offer_id']) { |tab, generation| yield(tab, generation) }
        mark(Array(messages), outcome, 'declined') if outcome && outcome != :written
        outcome == :written
      end

      # A user message of the chat of session, about to be kept (message, a
      # Hash with its mid) and answered under request_id, that came through
      # the connection tab, generation; offer_id: what it came with in
      # FIELD, or nil. The chat's offer is accepted when it is pending,
      # offer_id is its id, the message is the first after its reply, it
      # came through the offer's connection, and the chat may still run its
      # tool (available: given the tool's name, whether the chat's app has
      # it and it is not closed); taken away otherwise. A message of a
      # connection that is not the tab's now changes nothing. Returns the
      # offer accepted, or nil. The reply the offer was tied to keeps
      # which; the block, when given, is told of an offer that was closed
      # (the offer, and "accepted" or "declined").
      def receive(session, chat_id:, offer_id:, request_id:, message:, available:, tab:, generation:)
        connection = Connections.of(tab, generation)
        offer_id = nil unless offer_id.is_a?(String)
        messages = Array(session[:messages])
        decision = STORE.receive(chat_id: chat_id, offer_id: offer_id, request_id: request_id, user_mid: message['mid'],
                                 messages: messages, guard: -> { Connections.live?(connection, chat_id) }) do |offer|
          session[Monadic::Workspace::Chats::SESSION_KEY] == offer.chat_id && current?(offer) && connection.of?(offer) &&
            available.call(KINDS[offer.target.kind])
        end
        if decision.closed
          state = decision.accepted ? 'accepted' : 'declined'
          mark(messages, decision.closed, state)
          yield(decision.closed, state) if block_given?
        end
        decision.accepted
      end

      # The offer accepted for request_id in chat_id that is of target (the
      # same kind and the same thing), marked as used: given once, to a
      # call of the offer's connection while that is still the tab's and
      # the reply of request_id is running and not cancelled. nil
      # otherwise. A Cancel that comes first leaves the offer unused; one
      # that comes after finds what the caller sends already allowed.
      def take(chat_id, request_id, target, tab:, generation:)
        connection = Connections.of(tab, generation)
        STORE.use!(chat_id, request_id) do |offer|
          offer.target.same?(target) && current?(offer) && Connections.admit?(offer, connection, chat_id, request_id)
        end
      end

      # Whether the call that took offer for the turn of request_id may
      # send again for it: the chat is as it was when the offer was made,
      # the offer is of the caller's connection (tab, generation), which is
      # still the tab's, and the reply is running and not cancelled. For a
      # tool that sends more than once for one agreement, asked before
      # each request after the first.
      def going?(offer, request_id, tab:, generation:)
        connection = Connections.of(tab, generation)
        current?(offer) && connection.of?(offer) && Connections.going?(connection, offer.chat_id, request_id)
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
      # agreed to stays "accepted", run or not. by: the connection (tab,
      # generation) that asks, when one does: a connection that is not the
      # tab's now takes nothing away. of: a connection (tab, generation)
      # whose own offer only is taken away.
      def decline(chat_id, messages = nil, by: nil, of: nil)
        offer = chat_id && STORE.decline(chat_id) do |kept|
          Connections.may_decline?(kept, chat_id, by: by && Connections.of(*by), of: of && Connections.of(*of))
        end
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

# frozen_string_literal: true

require 'securerandom'
require_relative 'store'
require_relative 'connections'
require_relative '../workspace/chats'
require_relative '../utils/privacy/taint'

module Monadic
  module Consent
    # Something the user allows for the rest of a chat by pressing a chip on
    # a reply (CodeRunConsent, HistoryConsent): the model's call makes an
    # offer in place of doing it (offer); the reply written with it shows
    # the chip (reply_kept, deliver); pressing it sends the user's next
    # message with the offer's id (read in receive), and the chat is allowed
    # before that message's request is built. Nothing the model writes or
    # calls allows it.
    #
    # An offer belongs to the connection it was made on (Connections) and
    # goes through a Store of its own. Which chats are allowed is kept by
    # the one that holds the grant (receive's block).
    class ChatGrant
      # tab, generation: the connection it was made on.
      Offer = Struct.new(:id, :chat_id, :request_id, :mid, :state, :accepted_request_id, :accepted_mid, :accepted_at,
                         :tab, :generation, keyword_init: true)

      attr_reader :store

      # prefix: what its ids begin with; type: the type of the page's
      # message for the chip; sink: what a chat must be open for
      # (Privacy::Taint) to be asked or allowed.
      def initialize(prefix:, type:, sink:)
        @prefix = prefix
        @type = type
        @sink = sink
        @store = Store.new(/\A#{Regexp.escape(prefix)}_\h{32}\z/)
      end

      # The offer made for the turn of caller (a Workbench::Caller), on its
      # connection, or nil when there is none to ask through now.
      def offer(caller)
        return nil unless caller&.chat_id && caller.request_id && caller.tab && caller.generation
        return nil unless allowable?(caller.chat_id)

        made = Offer.new(id: "#{@prefix}_#{SecureRandom.hex(16)}", chat_id: caller.chat_id, request_id: caller.request_id,
                         tab: caller.tab, generation: caller.generation)
        @store.put(made) { Connections.live?(Connections.of(caller.tab, caller.generation), caller.chat_id) }
      end

      # The reply of request_id, about to be sent and kept: the offer made
      # while it was written is tied to it. What the page is sent for the
      # chip, or nil.
      def reply_kept(chat_id:, request_id:, reply:)
        return nil unless chat_id && request_id && reply.is_a?(Hash)

        offer = @store.bind(chat_id: chat_id, request_id: request_id, mid: reply['mid'])
        offer && { 'type' => @type, 'mid' => offer.mid, 'offer_id' => offer.id }
      end

      # The page's message for the chip (sent, as reply_kept gave it) is
      # written to the offer's connection by the block (given its tab and
      # generation, saying whether it was written). An offer whose chip
      # could not be written is taken away.
      def deliver(chat_id, sent)
        return false unless sent.is_a?(Hash)

        Connections.deliver(@store, chat_id, sent['offer_id']) { |tab, generation| yield(tab, generation) } == :written
      end

      # A user message of the chat of session, about to be kept (message, a
      # Hash with its mid) and answered under request_id, that came through
      # the connection tab, generation; offer_id: what it came with, or nil.
      # The chat's offer is accepted when it is pending, offer_id is its id,
      # the message is the first after its reply, it came through the
      # offer's connection and the chat does not hide words; taken away
      # otherwise. A message of a connection that is not the tab's now
      # changes nothing. The block is given the chat allowed. Returns the
      # offer accepted, or nil.
      def receive(session, chat_id:, offer_id:, request_id:, message:, tab:, generation:)
        connection = Connections.of(tab, generation)
        offer_id = nil unless offer_id.is_a?(String)
        decision = @store.receive(chat_id: chat_id, offer_id: offer_id, request_id: request_id, user_mid: message['mid'],
                                  messages: Array(session[:messages]),
                                  guard: -> { Connections.live?(connection, chat_id) }) do |offer|
          session[Monadic::Workspace::Chats::SESSION_KEY] == offer.chat_id && connection.of?(offer) &&
            allowable?(offer.chat_id)
        end
        yield decision.accepted.chat_id if decision.accepted
        decision.accepted
      end

      # Takes the chat's offer away; returns it, or nil. by: the connection
      # (tab, generation) that asks, when one does: a connection that is not
      # the tab's now takes nothing away. of: a connection (tab, generation)
      # whose own offer only is taken away. id: the offer's id, when only
      # that offer waiting on its reply is.
      def decline(chat_id, by: nil, of: nil, id: :any)
        chat_id && @store.decline(chat_id) do |kept|
          Connections.may_decline?(kept, chat_id, by: by && Connections.of(*by), of: of && Connections.of(*of)) &&
            (id == :any || @store.waiting?(kept, id))
        end
      end

      # Whether it may be allowed in chat_id at all.
      def allowable?(chat_id)
        !chat_id.nil? && Monadic::Utils::Privacy::Taint.allows?(chat_id, @sink)
      end
    end
  end
end

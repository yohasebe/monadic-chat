# frozen_string_literal: true

require 'openssl'
require 'time'

module Monadic
  module Consent
    # Offers the AI makes in a chat that wait for the user's agreement, in
    # memory only (a restart drops them). One per chat: a new offer replaces
    # the one before. Each kind of offer has a store of its own
    # (SecondOpinion::Offers, BrowserPress).
    #
    # An offer is any object with id, chat_id, request_id, mid, state,
    # accepted_request_id, accepted_mid and accepted_at (readers and
    # writers). It goes through these states:
    #   :made      the tool made it while a reply was written (put)
    #   :pending   the reply was kept (bind): the offer is tied to the
    #              reply's mid
    #   :accepted  the user's next message came with its id (receive),
    #              before that message's request was built
    #   :used      the tool ran it (use!), once
    # Any other message of the chat, a Reset or a Load takes it away
    # (receive, decline).
    #
    # Its id is random and goes only to the page of the chat it was made in.
    class Store
      # What receive decided: the offer accepted (or nil), and the offer of
      # the chat that was pending (accepted or declined), or nil.
      Decision = Struct.new(:accepted, :closed, keyword_init: true)

      # id: the pattern every id of this store matches.
      def initialize(id)
        @id = id
        @offers = {}
        @lock = Mutex.new
      end

      # Keeps offer (made while the reply of its request is written) as the
      # chat's offer. With a block (called under the lock): only when it
      # says yes; nil otherwise, and the chat's offer stays as it was.
      def put(offer)
        @lock.synchronize do
          next nil if block_given? && !yield

          offer.state = :made
          @offers[offer.chat_id] = offer
        end
      end

      # Ties the offer made for request_id to its reply (mid), now that the
      # reply is kept: the offer, or nil when there is none or the block
      # (given the offer, under the lock) says it may not be kept (it is
      # then taken away).
      def bind(chat_id:, request_id:, mid:)
        @lock.synchronize do
          offer = @offers[chat_id]
          next nil unless offer && offer.state == :made && offer.request_id == request_id

          unless !block_given? || yield(offer)
            @offers.delete(chat_id)
            next nil
          end
          offer.mid = mid
          offer.state = :pending
          offer
        end
      end

      # A user message of chat_id, about to be kept and answered under
      # request_id (messages: the chat's messages before it). offer_id: what
      # the message came with. The chat's offer is accepted when all of
      # these hold, and taken away otherwise:
      #   - offer_id is the id of the chat's pending offer
      #   - the offer was made in an earlier turn
      #   - this message is the first after the reply the offer is tied to
      #   - the block (given the offer) says yes
      # guard (called under the lock, before anything is changed): when it
      # says no, the message changes nothing here.
      def receive(chat_id:, offer_id:, request_id:, user_mid:, messages:, guard: nil)
        @lock.synchronize do
          next Decision.new(accepted: nil, closed: nil) if guard && !guard.call

          offer = @offers.delete(chat_id)
          next Decision.new(accepted: nil, closed: nil) unless offer && offer.state == :pending

          accepted = offer_id.is_a?(String) && offer_id.match?(@id) && Store.same?(offer.id, offer_id) &&
                     offer.chat_id == chat_id && offer.request_id != request_id &&
                     Store.last_mid(messages) == offer.mid && (!block_given? || yield(offer))
          if accepted
            offer.state = :accepted
            offer.accepted_request_id = request_id
            offer.accepted_mid = user_mid
            offer.accepted_at = Time.now.utc.iso8601
            @offers[chat_id] = offer
          end
          Decision.new(accepted: accepted ? offer : nil, closed: offer)
        end
      end

      # The offer of chat_id accepted for request_id and not yet run, or nil.
      def accepted(chat_id, request_id)
        offer = find(chat_id)
        offer if offer&.state == :accepted && offer.accepted_request_id == request_id
      end

      # The state of the offer accepted for request_id in chat_id (:accepted
      # or :used), or nil.
      def answered_state(chat_id, request_id)
        offer = find(chat_id)
        offer&.accepted_request_id == request_id ? offer.state : nil
      end

      # The offer accepted for request_id, marked as run: given once. The
      # block (given the offer, under the lock) may refuse it: it is then
      # left as it is and nil is returned.
      def use!(chat_id, request_id)
        @lock.synchronize do
          offer = @offers[chat_id]
          next nil unless offer&.state == :accepted && offer.accepted_request_id == request_id
          next nil if block_given? && !yield(offer)

          offer.state = :used
          offer
        end
      end

      # Whether offer waits on its reply for the user's answer and id is
      # its id.
      def waiting?(offer, id)
        offer.state == :pending && id.is_a?(String) && id.match?(@id) && Store.same?(offer.id, id)
      end

      # Takes the chat's offer away; returns it, or nil. With a block
      # (given the offer, under the lock), only when the block says yes.
      def decline(chat_id)
        @lock.synchronize do
          offer = @offers[chat_id]
          next nil if offer && block_given? && !yield(offer)

          @offers.delete(chat_id)
        end
      end

      def find(chat_id)
        @lock.synchronize { @offers[chat_id] }
      end

      def clear!
        @lock.synchronize { @offers.clear }
      end

      def self.same?(expected, given)
        expected.bytesize == given.bytesize && OpenSSL.fixed_length_secure_compare(expected, given)
      end

      def self.last_mid(messages)
        last = Array(messages).reverse.find { |m| m.is_a?(Hash) }
        last && last['mid']
      end
    end
  end
end

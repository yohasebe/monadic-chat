# frozen_string_literal: true

require 'securerandom'
require 'openssl'
require 'time'
require_relative 'payload'

module Monadic
  module SecondOpinion
    # The second opinions offered in chats, in memory only (a restart drops
    # them). One per chat: a new offer replaces the one before.
    #
    # An offer goes through these states:
    #   :made      offer_second_opinion made it while a reply was written
    #   :pending   the reply was kept (bind): the offer is tied to the
    #              reply's mid, with the digest of what it sends (Payload)
    #   :accepted  the user's next message came with its id (receive),
    #              before that message's request was built
    #   :used      ask_second_opinion ran it (use!), once
    # Any other message of the chat, a Reset or a Load takes it away
    # (receive, decline).
    #
    # Its id is random and goes only to the page of the chat it was made in.
    module Offers
      ID = /\Aso_\h{32}\z/
      RESULTS_LIMIT = 200

      Offer = Struct.new(:id, :chat_id, :request_id, :provider, :model, :focus, :mid, :digest, :summary, :state,
                         :accepted_request_id, :accepted_mid, :accepted_at, keyword_init: true)

      # What receive decided: the offer accepted (or nil), and the offer of
      # the chat that was pending (accepted or declined), or nil.
      Decision = Struct.new(:accepted, :closed, keyword_init: true)

      @offers = {}
      @results = {}
      @lock = Mutex.new

      module_function

      # The offer made while the reply of request_id in chat_id is written.
      def create(chat_id:, request_id:, provider:, model:, focus:)
        offer = Offer.new(id: "so_#{SecureRandom.hex(16)}", chat_id: chat_id, request_id: request_id,
                          provider: provider, model: model, focus: Payload.clean_focus(focus), state: :made)
        @lock.synchronize { @offers[chat_id] = offer }
        offer
      end

      # Ties the offer made for request_id to its reply (mid), now that the
      # reply is among messages: the offer, or nil when there is none or
      # what it would send is refused (it is then taken away).
      def bind(chat_id:, request_id:, mid:, messages:)
        @lock.synchronize do
          offer = @offers[chat_id]
          next nil unless offer && offer.state == :made && offer.request_id == request_id

          built = begin
            Payload.build(messages, mid: mid, focus: offer.focus)
          rescue Payload::Refused
            nil
          end
          unless built
            @offers.delete(chat_id)
            next nil
          end
          offer.mid = mid
          offer.digest = built.digest
          offer.summary = built.summary
          offer.state = :pending
          offer
        end
      end

      # A user message of chat_id, about to be kept and answered under
      # request_id (messages: the chat's messages before it). offer_id: what
      # the message came with in second_opinion_accept. The chat's offer is
      # accepted when all of these hold, and taken away otherwise:
      #   - offer_id is the id of the chat's pending offer
      #   - the offer was made in an earlier turn
      #   - this message is the first after the reply the offer is tied to
      #   - allowed (a block: whether the chat may still have it, given the
      #     offer) says yes
      #   - what it sends builds to the digest the user was shown
      def receive(chat_id:, offer_id:, request_id:, user_mid:, messages:)
        @lock.synchronize do
          offer = @offers.delete(chat_id)
          next Decision.new(accepted: nil, closed: nil) unless offer && offer.state == :pending

          accepted = offer_id.is_a?(String) && offer_id.match?(ID) && same?(offer.id, offer_id) &&
                     offer.chat_id == chat_id && offer.request_id != request_id &&
                     last_mid(messages) == offer.mid && (!block_given? || yield(offer)) &&
                     digest_of(messages, offer) == offer.digest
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

      # The offer accepted for request_id, marked as run: given once.
      def use!(chat_id, request_id)
        @lock.synchronize do
          offer = @offers[chat_id]
          next nil unless offer&.state == :accepted && offer.accepted_request_id == request_id

          offer.state = :used
          offer
        end
      end

      # Takes the chat's offer away; returns it, or nil.
      def decline(chat_id)
        @lock.synchronize { @offers.delete(chat_id) }
      end

      def find(chat_id)
        @lock.synchronize { @offers[chat_id] }
      end

      # The evaluator's answer in the reply of request_id, given to that
      # reply's message once (seal_result).
      def record_result(request_id, result)
        @lock.synchronize do
          @results.delete(@results.keys.first) while @results.size >= RESULTS_LIMIT
          @results[request_id] = result
        end
      end

      def seal_result(request_id)
        @lock.synchronize { @results.delete(request_id) }
      end

      def clear!
        @lock.synchronize do
          @offers.clear
          @results.clear
        end
      end

      def same?(expected, given)
        expected.bytesize == given.bytesize && OpenSSL.fixed_length_secure_compare(expected, given)
      end

      def last_mid(messages)
        last = Array(messages).reverse.find { |m| m.is_a?(Hash) }
        last && last['mid']
      end

      def digest_of(messages, offer)
        Payload.build(messages, mid: offer.mid, focus: offer.focus).digest
      rescue Payload::Refused
        nil
      end
    end
  end
end

# frozen_string_literal: true

require 'securerandom'
require_relative 'payload'
require_relative '../consent/store'
require_relative '../consent/connections'

module Monadic
  module SecondOpinion
    # The second opinions offered in chats, kept as Consent::Store keeps an
    # offer: offer_second_opinion makes it (:made), the kept reply ties it
    # with the digest of what it sends (Payload) (:pending), the user's next
    # message accepts it (:accepted), and ask_second_opinion runs it once
    # (:used).
    #
    # An offer belongs to the connection it was made on, and is run while
    # the reply of its turn is running (Consent::Connections).
    module Offers
      ID = /\Aso_\h{32}\z/
      RESULTS_LIMIT = 200

      # tab, generation: the connection it was made on.
      Offer = Struct.new(:id, :chat_id, :request_id, :provider, :model, :focus, :mid, :digest, :summary, :state,
                         :accepted_request_id, :accepted_mid, :accepted_at, :tab, :generation, keyword_init: true)
      Connections = Monadic::Consent::Connections

      # What receive decided: the offer accepted (or nil), and the offer of
      # the chat that was pending (accepted or declined), or nil.
      Decision = Monadic::Consent::Store::Decision

      STORE = Monadic::Consent::Store.new(ID)
      @results = {}
      @lock = Mutex.new

      module_function

      # The offer made while the reply of request_id in chat_id is written,
      # on connection (Connections.of). nil when that is not the tab's
      # connection now: nothing is kept.
      def create(chat_id:, request_id:, provider:, model:, focus:, connection:)
        made = Offer.new(id: "so_#{SecureRandom.hex(16)}", chat_id: chat_id, request_id: request_id,
                         provider: provider, model: model, focus: Payload.clean_focus(focus),
                         tab: connection.tab, generation: connection.generation)
        STORE.put(made) { Connections.live?(connection, chat_id) }
      end

      # Ties the offer made for request_id to its reply (mid), now that the
      # reply is among messages: the offer, or nil when there is none or
      # what it would send is refused (it is then taken away).
      def bind(chat_id:, request_id:, mid:, messages:)
        STORE.bind(chat_id: chat_id, request_id: request_id, mid: mid) do |offer|
          built = begin
            Payload.build(messages, mid: mid, focus: offer.focus)
          rescue Payload::Refused
            nil
          end
          next false unless built

          offer.digest = built.digest
          offer.summary = built.summary
          true
        end
      end

      # A user message of chat_id, about to be kept and answered under
      # request_id (messages: the chat's messages before it), that came
      # through connection. offer_id: what the message came with in
      # second_opinion_accept. The chat's offer is accepted when
      # Consent::Store#receive accepts it, the message came through the
      # offer's connection, allowed (a block: whether the chat may still
      # have it, given the offer) says yes, and what it sends builds to the
      # digest the user was shown; it is taken away otherwise. A message of
      # a connection that is not the tab's now changes nothing.
      def receive(chat_id:, offer_id:, request_id:, user_mid:, messages:, connection:)
        STORE.receive(chat_id: chat_id, offer_id: offer_id, request_id: request_id, user_mid: user_mid,
                      messages: messages, guard: -> { Connections.live?(connection, chat_id) }) do |offer|
          connection.of?(offer) && (!block_given? || yield(offer)) && digest_of(messages, offer) == offer.digest
        end
      end

      # The offer of chat_id accepted for request_id and not yet run, or nil.
      def accepted(chat_id, request_id)
        STORE.accepted(chat_id, request_id)
      end

      # The state of the offer accepted for request_id in chat_id (:accepted
      # or :used), or nil.
      def answered_state(chat_id, request_id)
        STORE.answered_state(chat_id, request_id)
      end

      # The offer accepted for request_id, marked as run: given once, to a
      # call of the offer's connection while that is still the tab's and
      # the reply of request_id is running and not cancelled.
      def use!(chat_id, request_id, connection)
        STORE.use!(chat_id, request_id) { |offer| Connections.admit?(offer, connection, chat_id, request_id) }
      end

      # Takes the chat's offer away; returns it, or nil. by: the connection
      # that asks, when one does: a connection that is not the tab's now
      # takes nothing away. of: a connection whose own offer only is taken
      # away. id: the id of the offer that is taken away, when it is the
      # one waiting on its reply; any other id changes nothing.
      def decline(chat_id, by: nil, of: nil, id: :any)
        STORE.decline(chat_id) do |kept|
          Connections.may_decline?(kept, chat_id, by: by, of: of) && (id == :any || STORE.waiting?(kept, id))
        end
      end

      # Ends the agreement accepted for request_id without running it: what
      # it would send is no longer what the user was shown.
      def spend(chat_id, request_id)
        STORE.use!(chat_id, request_id)
      end

      # The page's message for the Ask chip (it carries offer_id) is written
      # to the offer's connection by the block (given its tab and
      # generation, saying whether it was written): true when it was. The
      # offer, taken away, when it could not be; nil for another offer.
      def deliver(chat_id, offer_id, &write)
        outcome = Connections.deliver(STORE, chat_id, offer_id, &write)
        outcome == :written ? true : outcome
      end

      def find(chat_id)
        STORE.find(chat_id)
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
        STORE.clear!
        @lock.synchronize { @results.clear }
      end

      def digest_of(messages, offer)
        Payload.build(messages, mid: offer.mid, focus: offer.focus).digest
      rescue Payload::Refused
        nil
      end
    end
  end
end

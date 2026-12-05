# frozen_string_literal: true

module Monadic
  module Consent
    # What an offer that waits for the user's agreement is checked against,
    # besides the offer itself: the connection it was made on (a tab and
    # its generation), and the reply of the turn that uses it.
    #
    # Whether a connection is the tab's is asked under the offer's Store's
    # lock, in the same step as the change it allows: a connection replaced
    # between the question and the change would undo what the new one did.
    #
    # An offer belongs to the connection it was made on: its id goes to
    # that connection only, and it is agreed to and used only through it,
    # while it is still the tab's connection. A connection that replaced it
    # starts without the offer; one that was replaced changes nothing. The
    # use of an offer is also the reply's last word on a Cancel: it is
    # given only while the reply of its turn is running and not cancelled.
    module Connections
      # The connection of a caller: a tab and its generation.
      Connection = Struct.new(:tab, :generation) do
        # Whether offer (answers tab and generation) was made on it.
        def of?(offer)
          !tab.nil? && !generation.nil? && offer.tab == tab && offer.generation == generation
        end
      end

      @live = ->(_tab, _generation, _chat_id) { false }
      @reply = ->(_request_id) {}

      class << self
        # live: called with a tab, a generation and a chat id, and maybe a
        # block. False unless that connection is the tab's now, in that
        # chat; otherwise the block's value (true without one), the
        # connection staying the tab's while the block runs.
        # reply: called with a request id; the reply being written for it
        # (answers admit_write, request_id, chat_id, tab, generation), or
        # nil.
        attr_accessor :live, :reply
      end

      module_function

      def of(tab, generation)
        Connection.new(tab, generation)
      end

      def live?(connection, chat_id, &while_live)
        Connections.live.call(connection.tab, connection.generation, chat_id, &while_live)
      end

      # The page's message for an offer's button or chip is written to the
      # offer's connection by the block (given its tab and generation,
      # saying whether it was written). store: the offer's Store; offer_id:
      # the id the message carries. :written; the offer, taken away, when
      # it could not be written; nil when the chat's offer is not that one
      # waiting on its reply.
      def deliver(store, chat_id, offer_id)
        offer = store.find(chat_id)
        return nil unless offer && offer.id == offer_id && offer.state == :pending
        return :written if yield(offer.tab, offer.generation)

        store.decline(chat_id) { |kept| kept.equal?(offer) && kept.state == :pending }
      end

      # Whether the chat's offer kept may be taken away by a caller: by, the
      # connection that asks (when one does), is the tab's now; and kept is
      # the offer of the connection of (when one is given). Called under
      # the offer's Store's lock (Store#decline), so that a connection that
      # was replaced meanwhile takes nothing away.
      def may_decline?(kept, chat_id, by: nil, of: nil)
        (by.nil? || live?(by, chat_id)) && (of.nil? || of.of?(kept))
      end

      # Whether a call of the turn of request_id in chat_id, made through
      # connection, may use offer now: the offer is that connection's, the
      # connection is still the tab's, and the reply of the turn is running
      # and not cancelled. A Cancel that comes first leaves the offer
      # unused; one that comes after finds what the caller does already
      # allowed. Called where the offer is marked as used (Store#use!).
      def admit?(offer, connection, chat_id, request_id)
        connection.of?(offer) && going?(connection, chat_id, request_id)
      end

      # Whether the reply of the turn of request_id in chat_id is being
      # written through connection, which is still the tab's, and is
      # running and not cancelled: what a call that sends more than once
      # for one offer asks before each request after the first.
      def going?(connection, chat_id, request_id)
        reply = Connections.reply.call(request_id)
        return false unless reply && reply.request_id == request_id && reply.chat_id == chat_id &&
                            reply.tab == connection.tab && reply.generation == connection.generation

        live?(connection, chat_id) { reply.admit_write }
      end
    end
  end
end

# frozen_string_literal: true

require 'securerandom'
require_relative 'consent/store'
require_relative 'consent/connections'
require_relative 'workspace/chats'
require_relative 'utils/privacy/taint'

module Monadic
  # Running code and commands in a chat of an app that offers the tools for
  # it on request (Chat and the apps based on it): they open in a chat once
  # the user agreed there. The model's request for them (request_tool)
  # makes an offer in place of opening them (offer); the reply written with
  # it shows a chip (reply_kept, deliver); pressing the chip sends the
  # user's next message with the offer's id (FIELD, read in receive), and
  # the chat is allowed (allowed?) before that message's request is built.
  # request_tool written in text opens nothing. An app that offers the
  # tools always does not ask.
  #
  # An offer belongs to the connection it was made on (Consent::Connections)
  # and goes through Consent::Store. The reply keeps no state of it: a reply
  # shown again shows no chip. The chats allowed are kept in this process,
  # at most CHATS: a restart, a new chat or deleting the chat asks again,
  # and a chat that hides words is never allowed.
  module CodeRunConsent
    ID = /\Acr_\h{32}\z/
    STORE = Consent::Store.new(ID)
    # What the message the chip sends carries.
    FIELD = 'code_run_accept'
    # The shared tool groups whose tools ask.
    GROUPS = %w[python_execution parallel_python_execution].freeze
    CHATS = 1000

    # tab, generation: the connection it was made on.
    Offer = Struct.new(:id, :chat_id, :request_id, :mid, :state, :accepted_request_id, :accepted_mid, :accepted_at,
                       :tab, :generation, keyword_init: true)
    Connections = Consent::Connections

    @allowed = {}
    @lock = Mutex.new

    module_function

    # The offer made for the turn of caller (a Workbench::Caller), on its
    # connection, or nil when there is none to ask through now.
    def offer(caller)
      return nil unless caller&.chat_id && caller.request_id && caller.tab && caller.generation
      return nil unless Monadic::Utils::Privacy::Taint.allows?(caller.chat_id, :code_run)

      made = Offer.new(id: "cr_#{SecureRandom.hex(16)}", chat_id: caller.chat_id, request_id: caller.request_id,
                       tab: caller.tab, generation: caller.generation)
      STORE.put(made) { Connections.live?(Connections.of(caller.tab, caller.generation), caller.chat_id) }
    end

    # The reply of request_id, about to be sent and kept: the offer made
    # while it was written is tied to it. What the page is sent for the
    # chip, or nil.
    def reply_kept(chat_id:, request_id:, reply:)
      return nil unless chat_id && request_id && reply.is_a?(Hash)

      offer = STORE.bind(chat_id: chat_id, request_id: request_id, mid: reply['mid'])
      offer && { 'type' => 'code_run_offer', 'mid' => offer.mid, 'offer_id' => offer.id }
    end

    # The page's message for the chip (sent, as reply_kept gave it) is
    # written to the offer's connection by the block (given its tab and
    # generation, saying whether it was written). An offer whose chip could
    # not be written is taken away.
    def deliver(chat_id, sent, _messages = nil)
      return false unless sent.is_a?(Hash)

      Connections.deliver(STORE, chat_id, sent['offer_id']) { |tab, generation| yield(tab, generation) } == :written
    end

    # A user message of the chat of session, about to be kept (message, a
    # Hash with its mid) and answered under request_id, that came through
    # the connection tab, generation; offer_id: what it came with in FIELD,
    # or nil. The chat's offer is accepted when it is pending, offer_id is
    # its id, the message is the first after its reply, it came through the
    # offer's connection and the chat does not hide words; taken away
    # otherwise. A message of a connection that is not the tab's now
    # changes nothing. The chat is allowed when it was accepted. Returns
    # the offer accepted, or nil.
    def receive(session, chat_id:, offer_id:, request_id:, message:, tab:, generation:)
      connection = Connections.of(tab, generation)
      offer_id = nil unless offer_id.is_a?(String)
      decision = STORE.receive(chat_id: chat_id, offer_id: offer_id, request_id: request_id, user_mid: message['mid'],
                               messages: Array(session[:messages]),
                               guard: -> { Connections.live?(connection, chat_id) }) do |offer|
        session[Monadic::Workspace::Chats::SESSION_KEY] == offer.chat_id && connection.of?(offer) &&
          Monadic::Utils::Privacy::Taint.allows?(offer.chat_id, :code_run)
      end
      allow!(decision.accepted.chat_id) if decision.accepted
      decision.accepted
    end

    # Takes the chat's offer away; returns it, or nil. by: the connection
    # (tab, generation) that asks, when one does: a connection that is not
    # the tab's now takes nothing away. of: a connection (tab, generation)
    # whose own offer only is taken away. id: the offer's id, when only
    # that offer waiting on its reply is.
    def decline(chat_id, by: nil, of: nil, id: :any)
      chat_id && STORE.decline(chat_id) do |kept|
        Connections.may_decline?(kept, chat_id, by: by && Connections.of(*by), of: of && Connections.of(*of)) &&
          (id == :any || STORE.waiting?(kept, id))
      end
    end

    # Whether the user allowed running code in chat_id (and it does not
    # hide words).
    def allowed?(chat_id)
      return false unless chat_id && Monadic::Utils::Privacy::Taint.allows?(chat_id, :code_run)

      @lock.synchronize { @allowed.key?(chat_id) }
    end

    def allow!(chat_id)
      @lock.synchronize do
        @allowed.delete(chat_id)
        @allowed[chat_id] = true
        @allowed.shift while @allowed.size > CHATS
      end
    end

    # Forgets that chat_id was allowed, and its offer.
    def forget(chat_id)
      @lock.synchronize { @allowed.delete(chat_id) }
      STORE.decline(chat_id)
    end

    def clear!
      @lock.synchronize { @allowed.clear }
      STORE.clear!
    end
  end
end

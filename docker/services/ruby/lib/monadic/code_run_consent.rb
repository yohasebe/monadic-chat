# frozen_string_literal: true

require 'securerandom'
require_relative 'consent/chat_grant'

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
  # A live voice conversation asks on the screen instead (ask_live): its
  # model is given ask_to_run_code in place of run_code while the chat is
  # not allowed; the page of the conversation shows the question near its
  # controls, and only the page's answer with the question's id settles it
  # (answer_live). Nothing said aloud and no call of the model's answers
  # it. One question per chat, made on a connection by a live session
  # (bridge); it waits LIVE_SECONDS at most and until the user's next
  # utterance with words (close_live).
  #
  # The offer is a Consent::ChatGrant's. The reply keeps no state of it: a reply
  # shown again shows no chip. The chats allowed are kept in this process,
  # at most CHATS: a restart, a new chat or deleting the chat asks again,
  # and a chat that hides words is never allowed.
  module CodeRunConsent
    GRANT = Consent::ChatGrant.new(prefix: 'cr', type: 'code_run_offer', sink: :code_run)
    STORE = GRANT.store
    # What the message the chip sends carries.
    FIELD = 'code_run_accept'
    # The shared tool groups whose tools ask.
    GROUPS = %w[python_execution parallel_python_execution notebooks].freeze
    CHATS = 1000
    LIVE_ID = /\Acrl_\h{32}\z/
    LIVE_SECONDS = 60

    Connections = Consent::Connections
    # turn: the number of the session's latest turn when it was asked.
    LiveAsk = Struct.new(:id, :chat_id, :tab, :generation, :bridge, :turn, :made, keyword_init: true)

    # The chats allowed and the live questions waiting, under one lock: a
    # question settled as a chat is forgotten cannot allow it again.
    @allowed = {}
    @asks = {}
    @lock = Mutex.new
    # Called with a chat id and its live question taken away (or nil) when
    # the chat is allowed from a typed chat's chip: set by the WebSocket
    # layer, which tells the chat's live sessions.
    @on_allowed = ->(_chat_id, _ask) {}

    class << self
      attr_accessor :on_allowed
    end

    module_function

    # The typed chat's offer (Consent::ChatGrant).
    def offer(caller)
      GRANT.offer(caller)
    end

    def reply_kept(**of_reply)
      GRANT.reply_kept(**of_reply)
    end

    def deliver(chat_id, sent, _messages = nil, &block)
      GRANT.deliver(chat_id, sent, &block)
    end

    # The chat is allowed when its offer was accepted; its live question,
    # when one waits, is taken away.
    def receive(session, **message)
      GRANT.receive(session, **message) do |chat_id|
        asked = @lock.synchronize do
          allow_locked(chat_id)
          @asks.delete(chat_id)
        end
        CodeRunConsent.on_allowed.call(chat_id, asked)
      end
    end

    def decline(chat_id, **which)
      GRANT.decline(chat_id, **which)
    end

    # Whether the user allowed running code in chat_id (and it does not
    # hide words).
    def allowed?(chat_id)
      return false unless allowable?(chat_id)

      @lock.synchronize { @allowed.key?(chat_id) }
    end

    # Whether running code may be allowed in chat_id: a chat that hides
    # words never is.
    def allowable?(chat_id)
      GRANT.allowable?(chat_id)
    end

    def live_clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    # The question asked for chat_id on the connection tab, generation by
    # bridge (a live session's state) at its turn, kept as the chat's:
    # [question, nil], or [nil, why] (:not_allowable, :allowed, :waiting,
    # :set_aside: the user set it aside or it ran out and they have not
    # spoken words since, :connection: not the tab's connection now).
    def ask_live(chat_id:, tab:, generation:, bridge:, turn:)
      return [nil, :not_allowable] unless allowable?(chat_id)

      ask = LiveAsk.new(id: "crl_#{SecureRandom.hex(16)}", chat_id: chat_id, tab: tab, generation: generation,
                        bridge: bridge, turn: turn, made: live_clock)
      @lock.synchronize do
        waiting = @asks[chat_id]
        aside = bridge && bridge[:code_run_set_aside]
        next [nil, :allowed] if @allowed.key?(chat_id)
        # A question kept is waiting until its timer or the user's answer
        # settles it, even past its time.
        next [nil, :waiting] if waiting
        next [nil, :set_aside] if aside && bridge[:spoken_n].to_i <= aside
        next [nil, :connection] unless Connections.live?(Connections.of(tab, generation), chat_id)

        @asks[chat_id] = ask
        [ask, nil]
      end
    end

    # The page's answer to the chat's question (allow: whether the user
    # allowed it), when id is its id and it came through the connection it
    # was asked on (still the tab's), and the block (given the question)
    # says yes: [question, :allowed, :declined or :expired], settled once;
    # nil when nothing was settled. Declined and expired set the question
    # aside for its session (set_aside) in the same step.
    def answer_live(chat_id, id, allow:, tab:, generation:)
      return nil unless id.is_a?(String) && id.match?(LIVE_ID)

      @lock.synchronize do
        ask = @asks[chat_id]
        next nil unless ask && Consent::Store.same?(ask.id, id) && ask.tab == tab && ask.generation == generation

        if expired?(ask)
          @asks.delete(chat_id)
          set_aside(ask)
          next [ask, :expired]
        end
        next nil if block_given? && !yield(ask)
        next nil unless Connections.live?(Connections.of(tab, generation), chat_id)

        @asks.delete(chat_id)
        unless allow
          set_aside(ask)
          next [ask, :declined]
        end
        next nil unless allowable?(chat_id)

        allow_locked(chat_id)
        [ask, :allowed]
      end
    end

    # Takes the chat's question away and returns it; nil when there is
    # none, or the block (given it) says no. id: only the question of that
    # id. aside: it is set aside for its session too (it ran out).
    def close_live(chat_id, id: :any, aside: false)
      @lock.synchronize do
        ask = @asks[chat_id]
        next nil unless ask && (id == :any || ask.id == id)
        next nil if block_given? && !yield(ask)

        set_aside(ask) if aside
        @asks.delete(chat_id)
      end
    end

    def expired?(ask)
      live_clock - ask.made >= LIVE_SECONDS
    end

    # The question's session does not ask again until the user speaks
    # words in a later turn (bridge[:spoken_n]).
    def set_aside(ask)
      ask.bridge[:code_run_set_aside] = ask.bridge[:spoken_n].to_i if ask.bridge
    end

    def live_ask(chat_id)
      @lock.synchronize { @asks[chat_id] }
    end

    def allow!(chat_id)
      @lock.synchronize { allow_locked(chat_id) }
    end

    def allow_locked(chat_id)
      @allowed.delete(chat_id)
      @allowed[chat_id] = true
      @allowed.shift while @allowed.size > CHATS
    end

    # Forgets that chat_id was allowed, its offer and its live question.
    def forget(chat_id)
      @lock.synchronize do
        @allowed.delete(chat_id)
        @asks.delete(chat_id)
      end
      STORE.decline(chat_id)
    end

    def clear!
      @lock.synchronize do
        @allowed.clear
        @asks.clear
      end
      STORE.clear!
    end
  end
end

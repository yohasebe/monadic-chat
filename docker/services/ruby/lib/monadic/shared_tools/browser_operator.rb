# frozen_string_literal: true

require 'set'

module MonadicSharedTools
  # Who acts on a chat's browser: its tools, or the user from the work
  # screen, one at a time.
  #
  # The user operates the browser through one work screen stream at a time
  # (claim gives an operation number). A tool reserves the browser before it
  # takes the chat's op_lock (BrowserOwner.acting): from then on no input is
  # taken, the operation is being revoked, and the tool waits until the
  # stream says what it pressed was let go (released). A stream that could
  # not let go leaves the browser unusable for the user and for tools,
  # except those that close or replace it (recovery), until the chat's
  # browser is gone (forget).
  #
  # Each reservation has a token of its own; the browser is the user's
  # again only when none is left. State changes are short and under one
  # lock; a tool waits (ConditionVariable) outside every other lock, on the
  # state, not on a signal. The stream learns of a revocation by asking
  # (revoking?), never from another thread.
  #
  # While a reply of the chat runs (reply_begins until reply_ends), the
  # user does not operate its browser: the operation is revoked when the
  # reply is accepted, and no new one is given until every reply of the
  # chat has ended. A tool of a reply that has ended (a job that runs on)
  # does not take the browser from the user operating it (Late).
  #
  # Accepted inputs are counted (acted), with the page the browser shows
  # after them (page_seen); the next request tells the agent once
  # (pending_notice, consume). What was typed is never kept.
  module BrowserOperator
    class Unreleased < StandardError
      def initialize(msg = 'What the user pressed in this browser could not be let go. ' \
                           'Close the browser and open it again.')
        super
      end
    end

    # A tool of a reply that has ended, while the user operates the browser.
    class Late < Unreleased
      def initialize(msg = 'The user is operating this browser now, and the reply that asked for this has ended.')
        super
      end
    end

    # Seconds a tool waits for the user's operation to end.
    RELEASE_LIMIT = 1.5
    # Characters of the page's address and title kept for the notice.
    PAGE_CHARS = 2000

    State = Struct.new(:instance, :status, :op, :owner, :tokens, :acted, :consumed, :replies, :url, :title)

    @lock = Mutex.new
    @changed = ConditionVariable.new
    @states = {}
    # The chat of each reply running (request id => chat).
    @replies = {}
    @serial = 0
    # The user may operate a browser only when this is on (the work screen
    # itself is not available in development mode: WorkScreen.available?).
    @enabled = true

    module_function

    def enabled?
      @enabled
    end

    # For tests.
    def enabled=(value)
      @enabled = value
    end

    # The user asks to operate the chat's browser (instance) through owner:
    # an operation number, or why not (:disabled, :replying, :busy, :taken,
    # :unavailable).
    def claim(chat, instance, owner)
      return :disabled unless enabled?

      @lock.synchronize do
        state = @states[chat]
        if state
          next :replying unless state.replies.empty?
          next :busy unless state.tokens.empty?
          next :unavailable if state.status == :unavailable
          next :busy if state.status == :revoking
          if state.status == :active
            next state.owner.equal?(owner) && state.instance == instance ? state.op : :taken
          end
          # Another browser of the chat: what was counted was of the one before.
          start_browser(state, instance) if state.instance != instance
        else
          state = @states[chat] = fresh(instance)
        end

        state.status = :active
        state.op = (@serial += 1)
        state.owner = owner
        state.op
      end
    end

    # Whether an input of op may go to the browser now.
    def accept?(chat, op)
      @lock.synchronize { active?(@states[chat], op) }
    end

    # An input of op was taken: counted for the agent. False when op no
    # longer holds.
    def acted(chat, op)
      @lock.synchronize do
        state = @states[chat]
        next false unless active?(state, op)

        state.acted += 1
        true
      end
    end

    # Whether op is being revoked (a tool reserved the browser): the stream
    # stops taking input and lets go of what it pressed. A stream that finds
    # accept? false for any other reason stops as well (a wait that timed
    # out leaves the browser unavailable, no longer revoking).
    def revoking?(chat, op)
      @lock.synchronize do
        state = @states[chat]
        !!(state && state.op == op && state.status == :revoking)
      end
    end

    # The user ends op (or the stream does): it lets go of what it pressed
    # next, then says released.
    def ending(chat, op)
      @lock.synchronize do
        state = @states[chat]
        state.status = :revoking if state && state.op == op && state.status == :active
      end
    end

    # The stream let go of what op pressed (ok), or could not tell (not ok).
    def released(chat, op, ok:)
      @lock.synchronize do
        state = @states[chat]
        next unless state && state.op == op && %i[active revoking].include?(state.status)

        state.status = ok ? :idle : :unavailable
        state.owner = nil
        @changed.broadcast
      end
    end

    # A reply of the chat was accepted (request): the user's operation is
    # revoked (the stream lets go of what it pressed) and none is given
    # until every reply of the chat has ended.
    def reply_begins(chat, request)
      return unless chat && request

      @lock.synchronize do
        state = (@states[chat] ||= fresh(nil))
        state.replies << request
        @replies[request] = chat
        state.status = :revoking if state.status == :active
      end
    end

    # The reply (request) ended, however it ended.
    def reply_ends(request)
      @lock.synchronize do
        chat = @replies.delete(request)
        state = chat && @states[chat]
        next unless state

        state.replies.delete(request)
        @states.delete(chat) if idle_without_browser?(state)
      end
    end

    # Whether a reply of the chat is running.
    def replying?(chat)
      @lock.synchronize { !!@states[chat]&.replies&.any? }
    end

    # Whether the user operates the chat's browser now.
    def operating?(chat)
      @lock.synchronize { @states[chat]&.status == :active }
    end

    # Whether a reply of the chat runs or a tool holds its browser.
    def taken?(chat)
      @lock.synchronize do
        state = @states[chat]
        !!state && (state.replies.any? || state.tokens.any?)
      end
    end

    # A tool reserves the chat's browser: a token for done. request: the
    # reply the tool works for; one that has ended does not take the
    # browser from the user operating it (Late).
    def reserve(chat, request: nil)
      @lock.synchronize do
        state = (@states[chat] ||= fresh(nil))
        raise Late if request && state.status == :active && !state.replies.include?(request)

        token = Object.new
        state.tokens << token
        state.status = :revoking if state.status == :active
        token
      end
    end

    # Waits until the user's operation has ended: :released, :unavailable,
    # or :timeout (which is not a release: the browser is then unavailable).
    def await_released(chat, timeout: RELEASE_LIMIT)
      deadline = clock + timeout
      @lock.synchronize do
        loop do
          state = @states[chat]
          break :released if state.nil? || state.status == :idle
          break :unavailable if state.status == :unavailable

          left = deadline - clock
          if left <= 0
            state.status = :unavailable
            state.owner = nil
            @changed.broadcast
            break :timeout
          end
          @changed.wait(@lock, left)
        end
      end
    end

    def done(chat, token)
      @lock.synchronize do
        state = @states[chat]
        state&.tokens&.delete(token)
      end
    end

    # Runs the block as the chat's tool: the user's operation ends first.
    # A tool that is not a recovery is refused (Unreleased) when it could
    # not end.
    def as_tool(chat, recovery: false, request: nil)
      token = reserve(chat, request: request)
      result = await_released(chat)
      raise Unreleased if result != :released && !recovery

      yield
    ensure
      done(chat, token) if token
    end

    # The page the chat's browser (instance) showed after the user's
    # inputs: its address and title as the browser said them, for the
    # notice (shaped when told). Kept only while inputs are counted on it.
    def page_seen(chat, instance, url:, title:)
      @lock.synchronize do
        state = @states[chat]
        next unless state && state.instance == instance && state.acted.positive?

        state.url = url.to_s[0, PAGE_CHARS]
        state.title = title.to_s[0, PAGE_CHARS]
      end
    end

    Notice = Struct.new(:instance, :count, :url, :title)

    # What to tell the agent of the inputs taken on the chat's browser since
    # it was last told (a Notice), or nil.
    def pending_notice(chat)
      @lock.synchronize do
        state = @states[chat]
        state && state.acted > state.consumed ? Notice.new(state.instance, state.acted, state.url, state.title) : nil
      end
    end

    # The agent was told notice; one of another browser tells nothing here.
    def consume(chat, notice)
      @lock.synchronize do
        state = @states[chat]
        next unless state && notice && state.instance == notice.instance

        state.consumed = [state.consumed, notice.count].max
      end
    end

    # The chat's browser is gone: what was held for it goes too.
    def forget(chat)
      @lock.synchronize do
        state = @states[chat]
        next unless state

        # A tool still waiting keeps its reservation, a reply running its
        # place.
        if state.tokens.empty? && state.replies.empty?
          @states.delete(chat)
        else
          start_browser(state, nil)
        end
        @changed.broadcast
      end
    end

    # For tests.
    def reset!
      @lock.synchronize do
        @states.clear
        @replies.clear
        @serial = 0
        @changed.broadcast
      end
    end

    def clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def fresh(instance)
      State.new(instance, :idle, nil, nil, [], 0, 0, Set.new, nil, nil)
    end

    def idle_without_browser?(state)
      state.instance.nil? && state.status == :idle && state.tokens.empty? && state.replies.empty?
    end

    # The state is of browser instance from now on: nothing of the one
    # before stays but the tools' reservations.
    def start_browser(state, instance)
      state.instance = instance
      state.status = :idle
      state.op = nil
      state.owner = nil
      state.acted = 0
      state.consumed = 0
      state.url = nil
      state.title = nil
    end

    def active?(state, op)
      !!(state && state.op == op && state.status == :active)
    end
  end
end

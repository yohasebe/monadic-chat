# frozen_string_literal: true

require 'digest'
require 'json'

module Monadic
  module Workbench
    # A request that costs (an analysis or a generation sent to a provider)
    # is placed as an order, so that it is sent once:
    #   - a second call for the same order, while the first runs, waits for
    #     it and takes its outcome;
    #   - an order whose outcome was lost after it was sent (:unknown) is
    #     not sent again in the same turn; a later turn may place it again;
    #   - an order that was not sent, or was answered with an error, may be
    #     placed again.
    # What a finished order made is kept by its tool (RunRecord), which
    # looks there before it places one. Orders are of this process only.
    module Orders
      # status: :done (value: what it made), :not_sent or :refused (value:
      # why; it may be placed again), :unknown (value: why).
      Outcome = Struct.new(:status, :value) do
        def done? = status == :done
        def unknown? = status == :unknown
      end

      LOCK = Mutex.new
      RUNNING = {}
      UNKNOWN = {}
      # Lost outcomes remembered (the oldest forgotten beyond this).
      UNKNOWN_KEPT = 256

      module_function

      # The key of an order: what it is of (chat, tool, input version,
      # destination, effective arguments), as a Hash.
      def key(parts)
        Digest::SHA256.hexdigest(JSON.generate(parts.sort_by { |name, _| name.to_s }))
      end

      # Runs the block (which sends and returns an Outcome) unless the same
      # order is running, whose outcome is then returned, or was lost in
      # this turn (turn: the reply's request id), which is said as :unknown
      # without sending. An exception in the block counts as :unknown: it
      # may have been sent.
      def place(key, turn:)
        entry = LOCK.synchronize do
          return Outcome.new(:unknown, nil) if turn && UNKNOWN[key] == turn

          running = RUNNING[key]
          if running
            running[:done].wait(LOCK) until running[:outcome]
            return running[:outcome]
          end
          RUNNING[key] = { done: ConditionVariable.new, outcome: nil }
        end

        outcome = begin
          yield
        rescue StandardError => e
          Outcome.new(:unknown, e.message)
        end
        outcome = Outcome.new(:unknown, nil) unless outcome.is_a?(Outcome)
        settle(key, entry, outcome, turn)
      end

      def settle(key, entry, outcome, turn)
        LOCK.synchronize do
          RUNNING.delete(key)
          UNKNOWN.delete(key)
          if outcome.unknown? && turn
            UNKNOWN[key] = turn
            UNKNOWN.shift while UNKNOWN.size > UNKNOWN_KEPT
          end
          entry[:outcome] = outcome
          entry[:done].broadcast
        end
        outcome
      end
      private_class_method :settle

      def reset!
        LOCK.synchronize do
          RUNNING.clear
          UNKNOWN.clear
        end
      end
    end
  end
end

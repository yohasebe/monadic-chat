# frozen_string_literal: true

require_relative 'cdp'
require_relative 'safeguards'

module Monadic
  module WorkScreen
    # Back and Forward from the work screen: the page names only a
    # direction, and the entry gone to is the browser's own, one before or
    # after the current one in its history.
    #
    # Only METHODS are sent, with only the parameters PARAMS lists
    # (checked!: Cdp#command takes any method, so the limit is kept here,
    # apart from Input::METHODS). An entry whose address may not be loaded
    # (Safeguards.loadable?) is not gone to: a page kept by the browser
    # may come back without a request the safeguards see. Failures are
    # fixed reasons, never the browser's words, nor an entry's address or
    # title.
    module History
      class Refused < StandardError
        def initialize(msg = 'not a history step the work screen takes')
          super
        end
      end

      READ = 'Page.getNavigationHistory'
      GO = 'Page.navigateToHistoryEntry'
      METHODS = [READ, GO].freeze
      PARAMS = { READ => [], GO => %i[entryId] }.freeze
      DIRECTIONS = { 'back' => -1, 'forward' => 1 }.freeze
      # Reasons a step is not taken that leave the operation as it is.
      REFUSALS = %w[history_end history_blocked].freeze
      COMMAND_LIMIT = 2

      module_function

      # Raises Refused unless method is one of METHODS with exactly its own
      # parameters.
      def checked!(method, params)
        raise Refused unless METHODS.include?(method) && params.is_a?(Hash)
        raise Refused unless params.keys.sort == PARAMS.fetch(method).sort
        raise Refused if method == GO && !params[:entryId].is_a?(Integer)

        true
      end

      # The only place a command of a history step is sent.
      def command(cdp, target, method, params)
        checked!(method, params)
        cdp.command(method, params, session_id: target, timeout: COMMAND_LIMIT)
      end

      # [entries, current index] as the browser says them, or nil.
      def read(cdp, target)
        result = command(cdp, target, READ, {})
        entries, index = result.values_at('entries', 'currentIndex') if result.is_a?(Hash)
        return nil unless entries.is_a?(Array) && index.is_a?(Integer) && index.between?(0, entries.size - 1)

        [entries, index]
      end

      # The entry one step in direction from the current one, while it may
      # be gone to, or nil.
      def target_entry(history, direction)
        entries, index = history
        at = index + DIRECTIONS.fetch(direction)
        entry = at.negative? ? nil : entries[at]
        entry.is_a?(Hash) && entry['id'].is_a?(Integer) ? entry : nil
      end

      def loadable?(entry)
        Safeguards.loadable?(entry['url'])
      end

      # Whether a step back and a step forward may be taken now:
      # { back:, forward: }, both false when the browser does not say.
      def state(cdp, target)
        history = read(cdp, target)
        DIRECTIONS.keys.to_h do |direction|
          entry = history && target_entry(history, direction)
          [direction == 'back' ? :back : :forward, !!(entry && loadable?(entry))]
        end
      rescue StandardError
        { back: false, forward: false }
      end

      # Takes one step in direction, while allowed says the step may still
      # go: :ok, :dropped (it may no longer go), or why not ('history_end',
      # 'history_blocked', 'timeout', 'refused', 'failed').
      def go(cdp, target, direction, allowed:)
        raise Refused unless DIRECTIONS.key?(direction)

        history = read(cdp, target)
        return 'failed' unless history

        entry = target_entry(history, direction)
        return 'history_end' unless entry
        return 'history_blocked' unless loadable?(entry)
        return :dropped unless allowed.call

        command(cdp, target, GO, { entryId: entry['id'] })
        :ok
      rescue Cdp::Timeout
        'timeout'
      rescue Refused
        'refused'
      rescue StandardError
        'failed'
      end
    end
  end
end

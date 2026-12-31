# frozen_string_literal: true

require_relative 'app_hand'
require_relative 'app_parts'

module Monadic
  module WorkScreen
    # Does the steps of AppSteps one after another on the page AppCheck
    # opened, and says of each what came of it (result):
    #
    # - done: the page was given it; what the page showed then is told, also
    #   when that is nothing new;
    # - not_done: the page was not given it;
    # - not_taken: the page was given it and did not keep it;
    # - sent: the page was given it, and what came of it is not known.
    #
    # Nothing is done twice. After a step that was not done or not taken, or
    # once the page is another, the others are not done.
    #
    # check says how the page is: shown (a number, another for each document
    # it shows), loading?, moving?, left?, read_events (what the browser said
    # until now was taken), said_until_now, said_since, answering(step,
    # dialogs), remaining.
    class AppOperation
      # Seconds: a step is watched, at least and at most, until nothing has
      # changed for STILL; a part comes to rest once scrolled to; a page that
      # goes elsewhere gets there; one answer of the page.
      LEAST = 0.2
      MOST = 1
      STILL = 0.15
      REST = 0.6
      MOVE_LIMIT = 5
      ANSWER_LIMIT = 3
      TICK = 0.05
      # What has to be left to begin a step, and what is kept for the picture.
      NEEDED = 8
      KEPT = 3
      # Pixels a part may move and be at rest.
      SWAY = 2
      # Characters told: of what changed by a step; of that and of the errors
      # and the dialogs by all steps.
      STEP_CHARS = 300
      ALL_CHARS = 4000
      ERRORS = 3

      PROBLEMS = {
        'gone' => 'It was no longer on the page.',
        'changed' => 'It became another part before it was operated.',
        'disabled' => 'It is disabled.',
        'read_only' => 'It is read only.'
      }.freeze
      NO_ANSWER = 'It was given to the page, and then the page did not answer: a script may never end.'
      NO_ANSWER_BEFORE = 'The page stopped answering before it was given: a script may never end.'
      TIME = 'The time for the check ran out.'
      ANOTHER = 'The page loaded itself again: it begins anew.'
      LEFT = 'The page went elsewhere, which is not opened, or crashed.'
      LOST = 'The browser was lost after it was given.'
      LOST_BEFORE = 'The browser was lost before it was given.'
      TRANSPARENT = 'It was transparent before the pointer was on it: the user may not see it.'
      RESELECTED = 'The page changed what is selected in it: what is typed would not take the place of what it has.'
      UNREAD = 'What the page said was not all read: errors and dialogs may be missing here.'
      UNSURE = 'The page began to load something and did not finish.'
      OTHERWISE = 'The field holds something else than was given.'
      EARLIER = 'A step before it did not succeed.'

      # Why the page did not get, or did not keep, what step gives.
      class Stop < StandardError
        attr_reader :more

        def initialize(why, more = {})
          @more = more
          super(why)
        end
      end

      class OutOfTime < StandardError; end

      # told: where what became of each step goes, as it is known.
      def initialize(page, check, steps, told)
        @page = page
        @check = check
        @steps = steps
        @told = told
        @chars = ALL_CHARS
      end

      # Raises Cdp::Error once the browser is lost, with every step told of.
      def run
        @document = @check.shown
        @steps.each_with_index do |step, index|
          # A field may be a password field: its text is told once that is known.
          value = step.value unless step.action == 'fill'
          @told << (@now = { step: index + 1, action: step.action, target: step.target, value: value, seconds: step.seconds }.compact)
          why = done(step)
          next unless why

          rest = (index + 2..@steps.size).to_a
          @told << { steps: rest, result: 'not_done', why: why } if rest.any?
          break
        end
        raise @lost if @lost
      end

      private

      # Does step; why the others are not to be done, or nil. What the page
      # said meanwhile is told however it ended.
      def done(step)
        @given = false
        @said = @check.said_until_now
        @dialogs = []
        why = attempt(step)
        tell_said
        why
      end

      def attempt(step)
        raise OutOfTime unless @check.remaining > NEEDED + step.seconds.to_f

        @hand ||= AppHand.new(@page, method(:limit))
        part = part(step) if step.target
        @hand.ask('mark', part)
        before = part && @hand.ask('state', part)
        @check.read_events
        @said = @check.said_until_now
        @check.answering(step, @dialogs) do
          operate(step, part)
          watch(part, step.seconds)
        end
        tell(step, part, before)
      rescue Stop, AppParts::NotFound => e
        @now.merge!(result: @given ? 'not_taken' : 'not_done', why: e.message, **e.more)
        EARLIER
      rescue OutOfTime
        unknown(TIME, TIME)
      rescue Cdp::Timeout
        unknown(NO_ANSWER, NO_ANSWER_BEFORE)
      rescue Cdp::Error => e
        # The page a command was for went away under it, or the browser did.
        by_now
        where = elsewhere
        return moved(where) if where

        @lost = e
        unknown(LOST, LOST_BEFORE)
      end

      def unknown(given, not_given)
        @now[:result] = @given ? 'sent' : 'not_done'
        @now[:why] = @given ? given : not_given
      end

      def moved(where)
        @now[:result] = if !@given then 'not_done'
                        elsif where == UNSURE then 'sent'
                        else 'done'
                        end
        @now[:page] = where
      end

      # What the page is now that it is not the one the steps began on, or
      # nil when it is that one. Waits, until @by, for one on its way.
      def elsewhere
        sleep(TICK) while on_its_way? && clock < @by && @check.remaining > KEPT
        return LEFT if @check.left?
        return UNSURE if on_its_way?

        ANOTHER if @check.shown != @document
      end

      def on_its_way? = !@check.left? && (@check.loading? || @check.moving?)

      # The time by which a page on its way has to be there.
      def by_now(most = 0) = @by = clock + most + MOVE_LIMIT

      # Seconds the page has for an answer.
      def limit
        left = @check.remaining - KEPT
        raise OutOfTime unless left.positive?

        [left, ANSWER_LIMIT].min
      end

      # The place in the script's list of the part step means.
      def part(step)
        part = AppParts.new(@hand.ask('list', step.target)).find(step)
        # What a password field is given is not told again.
        @now[:value] = step.value if step.action == 'fill' && !part['secret']
        @now[:note] = TRANSPARENT if part['transparent']
        part['index']
      end

      def operate(step, part)
        case step.action
        when 'press'
          point = place(part)
          give { @hand.press(*point) }
        when 'fill' then fill(part, step.value)
        when 'choose' then choose(part, step.value)
        when 'set' then set(part, step.value)
        when 'key' then key(part, step.value)
        when 'wait' then @given = true
        end
      end

      # From here on the page may have been given it, whatever comes back.
      def give
        limit
        @given = true
        yield
      end

      # Where to press part, with the pointer there already: what a page
      # changes when it is pointed at is changed before it is looked at last.
      def place(part)
        point = spot(part)
        @hand.point_at(*point)
        refuse(@hand.ask('at', part, *point))
        point
      end

      # The point to press, once the part has come to rest there.
      def spot(part)
        by = clock + REST
        last = nil
        loop do
          found = @hand.ask('spot', part)
          refuse(found)
          point = found.values_at('x', 'y')
          return point if last && point.zip(last).all? { |now, was| (now - was).abs <= SWAY }
          raise Stop, 'It does not come to rest.' if clock > by

          last = point
          sleep(TICK)
        end
      end

      def refuse(found)
        return unless (problem = found['problem'])

        raise Stop, PROBLEMS[problem] || "Something covers it#{": #{found['by']}" unless found['by'].to_s.empty?}."
      end

      def fill(part, value)
        @hand.press(*place(part))
        raise Stop, 'It did not take the typing: another part has the focus.' unless @hand.ask('holds', part) || @hand.ask('focus', part)

        @hand.ask('selectAll', part)
        raise Stop, RESELECTED unless @hand.ask('selected', part)

        give { @hand.type(value) }
        took = @hand.ask('typed', part, value)
        return if took['same'] || took['gone']
        raise Stop.new('The field did not take it.', took.slice('has').transform_keys(&:to_sym)) if took['refused']

        @now[:note] = OTHERWISE
      end

      def choose(part, value)
        spot(part)
        said = give { @hand.ask('choose', part, value) }
        return if said['found'] == 1

        @given = false
        raise Stop.new(said['found'].zero? ? 'It has no such choice.' : 'It has that choice more than once.', choices: said['options'])
      end

      def set(part, value)
        spot(part)
        give { @hand.ask('put', part, value) }
      end

      def key(part, name)
        raise Stop, 'It cannot have the focus.' if part && !@hand.ask('focus', part)

        give { @hand.key(name) }
      end

      # Until the page has been still for a moment, or seconds are over.
      def watch(part, seconds)
        begun = clock
        least = seconds || LEAST
        most = [seconds.to_f, MOST].max
        by_now(most)
        sign = nil
        since = begun
        while @check.shown == @document && !@check.loading? && !@check.left? && clock < @by
          now = [@hand.ask('changed', part, 0)['sign'], @hand.ask('state', part)]
          since = clock if now != sign
          sign = now
          past = clock - begun
          break if past >= least && !@check.moving? && (past >= most || clock - since >= STILL)

          sleep(TICK)
        end
      end

      # What came of the step; why the others are not to be done, or nil.
      def tell(step, part, before)
        where = elsewhere
        return moved(where) if where

        kept = %w[fill choose set].include?(step.action) ? @hand.ask('kept', part) : true
        state = @hand.ask('state', part) if part
        tell_changed(@hand.ask('changed', part, [STEP_CHARS, @chars].min), quiet: state == before)
        @now[:now] = state || 'no longer on the page' if part && state != {}
        raise Stop, 'It did not keep what it was given.' if kept == false

        @now[:result] = 'done'
        nil
      end

      def tell_changed(changed, quiet:)
        lines = { appeared: changed['appeared'], gone: changed['gone'] }.reject { |_, list| list.empty? }
        lines.each_value { |list| list.each { |line| room(line) } }
        @now.merge!(lines)
        @now[:more_changed] = true unless changed['whole']
        return unless quiet && lines.empty? && changed['whole'] && @dialogs.empty?

        @now[:changed] = if changed['moved'] then 'only the order of what is shown'
                         elsif changed['partial'] then 'nothing in the part of the page that was compared'
                         else 'nothing that can be told from the text'
                         end
      end

      # What came of the step stays told when the rest cannot be read.
      def tell_said
        begin
          @check.read_events
        rescue Cdp::Error => e
          @now[:unread] = UNREAD
          @lost ||= e unless e.is_a?(Cdp::Timeout)
        end
        since = @check.said_since(@said)
        @now[:javascript_errors] = since.first(ERRORS).map { |error| room(error) } if since.any?
        @now[:dialogs] = @dialogs.map { |dialog| dialog.merge(message: room(dialog[:message])) } if @dialogs.any?
      end

      # As much of text as there is room for in what all steps tell.
      def room(text)
        had = @chars
        @chars = [had - text.length, 0].max
        text.length > had ? "#{text[0, had]}…" : text
      end

      def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end

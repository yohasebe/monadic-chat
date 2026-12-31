# frozen_string_literal: true

require 'async'
require 'base64'
require_relative 'cdp'
require_relative 'sealed_page'
require_relative 'check_findings'
require_relative 'app_operation'

module Monadic
  module WorkScreen
    # Opens a web application the AI made as the work screen runs it
    # (SealedPage), in a page and a browser session of its own, watches it
    # for a moment, does the steps it is given (AppSteps), and says what came
    # of it. Without steps it presses nothing.
    #
    # The page is code a model wrote: it may never end a script, load itself
    # over and over, open dialogs without end, write more than can be read,
    # or go elsewhere. One task reads the browser's events and answers them
    # for as long as the check lasts; the steps wait for nothing without a
    # limit. What could not be looked at is left out of the result: it is
    # not the same as nothing found.
    class AppCheck
      # The check did not run.
      class Unavailable < StandardError; end
      # The page did not come to be looked at, which the result says.
      class Stopped < StandardError; end

      WIDTH = 1280
      HEIGHT = 900
      # Seconds: to be made ready, to load, to be watched once loaded, to
      # stay loaded that long (a page may load itself again), for one answer
      # of the page, and for the whole from the load on.
      SETUP_LIMIT = 15
      LOAD_LIMIT = 20
      WATCH = 2
      SETTLE_LIMIT = 10
      ANSWER_LIMIT = 3
      TOTAL_LIMIT = 40
      TOTAL_WITH_STEPS = 60
      # A dialog that comes back again and again is accepted so many times.
      ACCEPTED = 3
      DIALOGS_TOLD = 5
      DIALOG_CHARS = 200
      TICK = 0.05
      EVENT_LIMIT = 4096
      WORLD_NAME = 'monadic-app-check'
      COUNTS = <<~JS.gsub(/\s+/, ' ').strip.freeze
        (() => { const count = what => document.querySelectorAll(what).length; return {
          'form(s)': count('form'),
          'button(s)': count('button, input[type="button"], input[type="submit"]'),
          'interactive element(s)': count('input, textarea, select, button, a[href]')
        }; })()
      JS

      ENDLESS = 'a script may never end.'
      CUT = 'The browser ended the check before it was done (the page may have written more than can be read). ' \
            'What is missing here was not looked at.'
      NOT_COUNTED = 'What is on the page could not be counted.'
      NO_PICTURE = 'No picture of the page could be taken.'
      CRASHED = 'The page crashed: what it shows was not looked at.'
      LEFT = 'The page left the application or loaded itself again and again: what it shows was not looked at.'

      # steps: AppSteps.read's.
      def self.run(session, html, steps: nil, connector: ->(url) { Cdp.open(url, event_limit: EVENT_LIMIT) })
        new(session, html, steps, connector).run
      end

      def initialize(session, html, steps, connector)
        @session = session
        @steps = steps
        @load = SealedPage::Load.new(html)
        @connector = connector
        @address = SealedPage.new_address
        @found = CheckFindings.new(@address)
        @result = { loaded: false, errors: [] }
        # The document the page shows: counted each time it is given.
        @shown = 0
        @left = nil
        @failed = []
        @marks = @passed = 0
      end

      # { loaded:, errors:, load_ms:, javascript_errors:, requests_outside:,
      # warnings:, elements:, steps:, picture: (PNG) }, without what was not looked
      # at; raises Unavailable.
      def run
        raise Unavailable, 'The page is too large to open.' if @load.html.bytesize > SealedPage::HTML_LIMIT

        checked = Thread.new { Sync { |task| check(task) } }
        checked.report_on_exception = false
        checked.value
      rescue Cdp::Error, SealedPage::Failed, KeyError, Async::TimeoutError
        raise Unavailable, 'The browser could not be made ready for it.'
      end

      # What AppOperation asks of the page, and what it needs heard.

      # How many documents the page has shown; whether the newest is still
      # loading; whether the page is not the application any more.
      attr_reader :shown

      def loading? = @loaded_at.nil?
      def left? = !@left.nil?

      # Whether the page has begun to go elsewhere, or to load itself again.
      def moving? = @moving

      # As caught_up, also for a page that is gone: raises Cdp::Timeout when
      # what the browser said is not read in the time an answer may take.
      def read_events
        @marks += 1
        @cdp.mark(:passed)
        by = clock + answer_limit
        until @passed >= @marks
          raise Cdp::Error, 'closed' if @cdp.closed?
          raise Cdp::Timeout, 'events' if clock > by

          sleep(TICK)
        end
      end

      def said_until_now = @found.tally
      def said_since(said) = @found.errors_since(said)

      # Answers the dialogs that open during the block as step says, and
      # puts them in dialogs.
      def answering(step, dialogs)
        @answer = step.dialog == 'accept' ? { text: step.answer_text, left: ACCEPTED } : nil
        @dialogs = dialogs
        yield
      ensure
        @answer = @dialogs = nil
      end

      def remaining = [@ends - clock, 0].max

      private

      def answer_limit = remaining.clamp(0.1, ANSWER_LIMIT)

      # What the browser said until now is read before what comes next.
      def caught_up
        @marks += 1
        @cdp.mark(:passed)
        wait(ANSWER_LIMIT, LEFT) { @passed >= @marks }
      end

      def check(task)
        @cdp = @connector.call(WorkScreen.cdp_url(@session))
        @page = SealedPage.new(@cdp, @address, refused: @found.method(:refused))
        task.with_timeout(SETUP_LIMIT) do
          @page.prepare
          listen
        end
        # An event that cannot be read ends the check: nothing after it is
        # heard.
        reader = task.async do
          read until @cdp.closed?
        rescue StandardError
          @cdp.close
        end
        @ends = clock + (@steps ? TOTAL_WITH_STEPS : TOTAL_LIMIT)
        look
        @result
      ensure
        reader&.stop
        @cdp&.close
      end

      # Everything the page says is heard from its first script on.
      def listen
        @page.command('Emulation.setDeviceMetricsOverride', width: WIDTH, height: HEIGHT, deviceScaleFactor: 1, mobile: false)
        %w[Inspector.enable Runtime.enable Log.enable Audits.enable].each { |method| @page.command(method) }
      end

      def look
        begun = clock
        @page.load(@load)
        wait(LOAD_LIMIT, "The page did not finish loading in #{LOAD_LIMIT} seconds: #{ENDLESS}") { @loaded_at }
        @result[:loaded] = true
        @result[:load_ms] = ((@loaded_at - begun) * 1000).round
        settle
        operate if @steps
        collect
        heard
      rescue Stopped => e
        @result[:errors] << e.message
        heard
      rescue Cdp::Timeout
        @result[:errors] << (@left || "The page stopped answering: #{ENDLESS}")
        heard
      rescue Cdp::Error
        raise unless @cdp.closed?

        cut
      end

      def settle
        wait(SETTLE_LIMIT, LEFT) { @loaded_at && clock - @loaded_at >= WATCH }
      end

      # A page the steps made load itself again is looked at once it is there.
      def operate
        document = @shown
        AppOperation.new(@page, self, @steps, @result[:steps] = []).run
        settle if @shown != document || @loaded_at.nil?
      end

      # What was said until now, which is all of it only while the browser
      # is there.
      def heard
        return cut if @cdp.closed?

        @result.merge!(javascript_errors: @found.errors, requests_outside: @found.requests, warnings: @found.warnings)
      end

      # Whether a page not loaded by then would have been is not known.
      def cut
        @result.delete(:loaded) unless @result[:loaded]
        @result[:errors] << CUT
      end

      # What the page shows, of one document: none when it became another
      # meanwhile.
      def collect
        document = @shown
        seen = { elements: part(NOT_COUNTED) { counted }, picture: part(NO_PICTURE) { picture } }.compact
        # What the browser said of the page until then is read first.
        caught_up
        raise Stopped, @left || LEFT if @left || @loaded_at.nil? || @shown != document

        @result.merge!(seen)
        @result[:errors].concat(@failed)
      end

      # What the block gives, or nil when the browser refuses that one thing
      # (failure says so).
      def part(failure)
        yield
      rescue Cdp::Timeout
        raise
      rescue Cdp::Error
        raise if @cdp.closed?

        @failed << failure
        nil
      end

      def picture
        data = @page.command('Page.captureScreenshot', within: answer_limit, format: 'png')['data']
        raise Cdp::Error, 'no picture' if data.to_s.empty?

        Base64.decode64(data)
      end

      # Counted in a world of its own, whose functions the page cannot have
      # replaced.
      def counted
        world = @page.command('Page.createIsolatedWorld', within: answer_limit, frameId: @page.window,
                                                          worldName: WORLD_NAME, grantUniveralAccess: false)
        said = @page.command('Runtime.evaluate', within: answer_limit, expression: COUNTS, returnByValue: true, silent: true,
                                                 contextId: world['executionContextId'])
        counts = said.dig('result', 'value')
        raise Cdp::Error, 'not counted' if said['exceptionDetails'] || !counts.is_a?(Hash)

        counts.filter_map do |what, count|
          count = count.to_i
          { 'test' => "Found #{count} #{what}", 'passed' => true, 'count' => count } if count.positive?
        end
      end

      # Waits until the block holds, limit seconds at most (Stopped, with
      # late).
      def wait(limit, late)
        by = clock + [limit, remaining].min
        until yield
          raise Cdp::Error, 'closed' if @cdp.closed?
          raise Stopped, @left if @left
          raise Stopped, late if clock > by

          sleep(TICK)
        end
      end

      def read
        event = @cdp.next_event(TICK)
        @passed += 1 if event == :passed
        return unless event.is_a?(Hash)

        if @page.own_event?(event)
          @found.take(event)
          close_dialog(event) if event['method'] == 'Page.javascriptDialogOpening'
          @found.file_asked if event['method'] == 'Page.fileChooserOpened'
          return leave(CRASHED) if event['method'] == 'Inspector.targetCrashed'

          moves(event)
        end
        became(@page.handle(event))
      end

      def moves(event)
        return unless event.dig('params', 'frameId') == @page.window

        case event['method']
        when 'Page.frameStartedLoading', 'Page.frameRequestedNavigation' then @moving = true
        when 'Page.frameStoppedLoading' then @moving = false
        end
      end

      # Once left, the page is not the application again.
      def became(state)
        return if @left

        case state
        when :shown
          @shown += 1
          @loaded_at = nil
        when :loaded
          @page.finish
          @loaded_at = clock
        when :left, :not_given, :closed then leave(LEFT)
        end
      end

      # The application is not there any more, and why.
      def leave(why)
        @left ||= why
        @found.finish
      end

      # Closed, but for a question of the application (confirm, prompt) that
      # the step being done answers.
      def close_dialog(event)
        type, message = event['params'].values_at('type', 'message')
        # Closed, it keeps the page where it is.
        @moving = false if type == 'beforeunload'
        accepted = @answer && @answer[:left].positive? && %w[confirm prompt].include?(type)
        @found.dialog(type, accepted: accepted)
        if @dialogs && @dialogs.size < DIALOGS_TOLD
          @dialogs << { type: type, message: message.to_s[0, DIALOG_CHARS], answer: accepted ? 'accepted' : 'closed' }
        end
        return @page.notify('Page.handleJavaScriptDialog', accept: false) unless accepted

        @answer[:left] -= 1
        @page.notify('Page.handleJavaScriptDialog', accept: true, promptText: @answer[:text].to_s)
      end

      def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end

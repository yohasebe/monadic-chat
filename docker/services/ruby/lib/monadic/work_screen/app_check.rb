# frozen_string_literal: true

require 'async'
require 'base64'
require_relative 'cdp'
require_relative 'sealed_page'
require_relative 'check_findings'

module Monadic
  module WorkScreen
    # Opens a web application the AI made as the work screen runs it
    # (SealedPage), in a page and a browser session of its own, watches it
    # for a moment, and says what came of it. It presses nothing.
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

      def self.run(session, html, connector: ->(url) { Cdp.open(url, event_limit: EVENT_LIMIT) })
        new(session, html, connector).run
      end

      def initialize(session, html, connector)
        @session = session
        @load = SealedPage::Load.new(html)
        @connector = connector
        @address = SealedPage.new_address
        @found = CheckFindings.new(@address)
        @result = { loaded: false, errors: [] }
        # The document the page shows: counted each time it is given.
        @shown = 0
        @left = nil
        @failed = []
      end

      # { loaded:, errors:, load_ms:, javascript_errors:, requests_outside:,
      # warnings:, elements:, picture: (PNG) }, without what was not looked
      # at; raises Unavailable.
      def run
        raise Unavailable, 'The page is too large to open.' if @load.html.bytesize > SealedPage::HTML_LIMIT

        checked = Thread.new { Sync { |task| check(task) } }
        checked.report_on_exception = false
        checked.value
      rescue Cdp::Error, SealedPage::Failed, KeyError, Async::TimeoutError
        raise Unavailable, 'The browser could not be made ready for it.'
      end

      private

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
        @ends = clock + TOTAL_LIMIT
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
        wait(SETTLE_LIMIT, LEFT) { @loaded_at && clock - @loaded_at >= WATCH }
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
        @cdp.mark(:collected)
        wait(ANSWER_LIMIT, LEFT) { @collected }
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
        @collected = true if event == :collected
        return unless event.is_a?(Hash)

        if @page.own_event?(event)
          @found.take(event)
          close_dialog(event) if event['method'] == 'Page.javascriptDialogOpening'
          return leave(CRASHED) if event['method'] == 'Inspector.targetCrashed'
        end
        became(@page.handle(event))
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

      def close_dialog(event)
        @found.dialog(event.dig('params', 'type'))
        @page.notify('Page.handleJavaScriptDialog', accept: false)
      end

      def remaining = [@ends - clock, 0].max

      def answer_limit = remaining.clamp(0.1, ANSWER_LIMIT)

      def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end

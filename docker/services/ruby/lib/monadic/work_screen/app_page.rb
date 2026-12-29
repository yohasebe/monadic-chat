# frozen_string_literal: true

require 'digest'
require_relative 'cdp'
require_relative 'sealed_page'

module Monadic
  module WorkScreen
    # A web application the AI made, running in a chat's browser without a
    # network (SealedPage), for as long as this connection lasts.
    class AppPage
      POLICY, WEBRTC_POLICY, HTML_LIMIT, AGAIN_LIMIT =
        SealedPage::POLICY, SealedPage::WEBRTC_POLICY, SealedPage::HTML_LIMIT, SealedPage::AGAIN_LIMIT
      SETUP_LIMIT = 10
      LOAD_LIMIT = 20
      EVENT_LIMIT = 4096
      TICK = 0.05

      # The page was not opened, or could not be loaded.
      class Failed < StandardError; end

      # Whether the page is what the work screen shows: who sees it answers
      # its dialogs. Those of one that is behind, or still loading, are
      # closed here (its scripts wait for them).
      attr_writer :in_front

      # Whether the project has another version than the one shown
      # (AppVersions), until one is loaded.
      attr_accessor :newer

      # name, path: the application's and its file's (ProjectPage).
      attr_reader :address, :name, :path

      # A page of session's browser showing html; raises Failed.
      def self.open(session, html, name: nil, path: nil, connector: ->(url) { Cdp.open(url, event_limit: EVENT_LIMIT) })
        new(session, name: name, path: path, connector: connector).tap { |page| page.start(html) }
      end

      def initialize(session, connector:, name: nil, path: nil)
        @name = name
        @path = path
        @session = session
        @connector = connector
        @address = SealedPage.new_address
        @calls = Thread::Queue.new
        @stop = false
        @alive = false
        @end_lock = Mutex.new
        @ended = false
      end

      def window = @sealed&.window
      def context = @sealed&.context

      def start(html)
        ready = Thread::Queue.new
        @thread = Thread.new { run(ready) }
        @thread.report_on_exception = false
        raise Failed, 'The application could not be opened.' unless ready.pop(timeout: SETUP_LIMIT + 1)

        show(html)
      rescue Failed
        close
        raise
      end

      # Loads html in the page, in place of what it shows. Its storage
      # stays; the state of its scripts does not. One that fails leaves the
      # page running (alive?) with what it shows then.
      def show(html)
        raise Failed, 'The application is too large to open.' if html.bytesize > HTML_LIMIT
        raise Failed, 'The application is closed.' unless alive?

        load = SealedPage::Load.new(html, Thread::Queue.new)
        # Until it is loaded, what the page shows is not known.
        @shown = nil
        @calls << load
        unless load.reply.pop(timeout: LOAD_LIMIT)
          load.given_up = true
          raise Failed, 'The application did not finish loading.'
        end

        @used = false
        @newer = false
        @shown = Digest::SHA256.digest(html)
      end

      # The user acted on the version shown: it is not replaced by itself
      # from then on, also once they let go of it.
      def used!
        @used = true
      end

      def used?
        !!@used
      end

      # Whether html is what the page shows.
      def shows?(html)
        @shown == Digest::SHA256.digest(html)
      end

      def alive?
        @alive && @thread&.alive?
      end

      # Runs the block once the page has ended, however it did (at once when
      # it has already).
      def on_end(&block)
        ended = @end_lock.synchronize do
          @on_end = block
          @ended
        end
        yield if ended
      end

      # The page ends soon, with its context and its storage.
      def stop
        @stop = true
      end

      # The page is closed: stop, waited for.
      def close
        stop
        @thread&.join(SETUP_LIMIT) unless Thread.current == @thread
      end

      private

      def run(ready)
        Sync do
          @cdp = @connector.call(WorkScreen.cdp_url(@session))
          @sealed = SealedPage.new(@cdp, @address)
          @sealed.prepare
          @alive = true
          ready << true
          until @stop || @cdp.closed?
            @sealed.give_up if @sealed.loading&.given_up
            close_dialog if @dialog && (@sealed.loading || !@in_front)
            load_next if @sealed.loading.nil? && !@calls.empty?
            event = @cdp.next_event(TICK)
            handle(event) if event.is_a?(Hash)
          end
        rescue StandardError
          ready << false
        ensure
          @alive = false
          loaded(false)
          @cdp&.close
        end
      ensure
        ended
      end

      def ended
        block = @end_lock.synchronize { @ended = true; @on_end }
        block&.call
      end

      def load_next
        load = @calls.pop
        @sealed.load(load) unless load.given_up
      end

      def loaded(done)
        @sealed&.finish&.reply&.push(done)
      end

      def handle(event)
        dialog(event) if @sealed.own_event?(event)
        case @sealed.handle(event)
        when :loaded then loaded(true)
        when :not_given then loaded(false)
        when :closed then @stop = true
        when :left
          @shown = nil
          loaded(false)
        end
      end

      def dialog(event)
        case event['method']
        when 'Page.javascriptDialogOpening' then @dialog = event.dig('params', 'type').to_s
        when 'Page.javascriptDialogClosed' then @dialog = false
        end
      end

      def close_dialog
        # One that asks whether to leave the page: the load begun here goes on.
        leave = @dialog == 'beforeunload' && !@sealed.loading.nil?
        @dialog = false
        @sealed.notify('Page.handleJavaScriptDialog', accept: leave)
      end
    end
  end
end

# frozen_string_literal: true

require 'base64'
require 'digest'
require 'securerandom'
require_relative 'cdp'
require_relative 'page_info'

module Monadic
  module WorkScreen
    # A web application the AI made, running in a chat's browser without a
    # network: a page in a browser context of its own (its storage and its
    # proxy are apart from the chat's other page), given the HTML the server
    # read at an address that exists nowhere.
    #
    # What keeps it off the network, each for the whole life of the page:
    #
    # - the context's proxy, which is not there (every request and socket);
    # - every request is paused (Fetch): only the page's own document is
    #   answered, for a load the server began or the page loading itself
    #   again (with what the server gave it last); the rest fail;
    # - the policy the document is given (POLICY), which also keeps it from
    #   opening windows and downloading;
    # - WebRTC, which none of these stop: the browser is started with
    #   WEBRTC_POLICY (browser_args.py), which it is asked about here, and
    #   its names are taken from the page before a script of it runs.
    #
    # The page lives as long as this connection: the browser drops the
    # context when it ends (disposeOnDetach). A page for which any of this
    # could not be set up is not opened.
    class AppPage
      PROXY = 'http://127.0.0.1:9'
      # Requests to this machine go to the proxy too.
      BYPASS = '<-loopback>'
      POLICY = [
        "default-src 'none'", "script-src 'unsafe-inline' 'unsafe-eval' blob:", "style-src 'unsafe-inline'",
        'img-src data: blob:', 'media-src data: blob:', 'font-src data:', 'connect-src data: blob:',
        'worker-src blob:', "form-action 'none'", "base-uri 'none'",
        'sandbox allow-scripts allow-same-origin allow-forms allow-modals'
      ].join('; ').freeze
      WEBRTC_POLICY = '--webrtc-ip-handling-policy=disable_non_proxied_udp'
      WITHOUT_WEBRTC = <<~JS.freeze
        for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'WebTransport'])
          delete globalThis[name];
      JS
      HTML_LIMIT = 5 * 1024 * 1024
      SETUP_LIMIT = 10
      LOAD_LIMIT = 20
      EVENT_LIMIT = 4096
      # The page may load itself again this many times in a row, each within
      # AGAIN_GAP seconds of the one before.
      AGAIN_LIMIT = 5
      AGAIN_GAP = 1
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
      attr_reader :window, :context, :address, :name, :path

      # A page of session's browser showing html; raises Failed.
      def self.open(session, html, name: nil, path: nil, connector: ->(url) { Cdp.open(url, event_limit: EVENT_LIMIT) })
        new(session, name: name, path: path, connector: connector).tap { |page| page.start(html) }
      end

      def initialize(session, connector:, name: nil, path: nil)
        @name = name
        @path = path
        @session = session
        @connector = connector
        @address = "https://#{SecureRandom.hex(8)}#{PageInfo::APP_DOMAIN}/"
        @calls = Thread::Queue.new
        @loading = nil
        @stop = false
        @alive = false
        @end_lock = Mutex.new
        @ended = false
      end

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

      # One load of the page: given, once the browser took the document for
      # it; shown, once that document is the page's; given_up, when it took
      # too long and what comes of it is not waited for.
      Load = Struct.new(:html, :reply, :given, :shown, :given_up)

      # Loads html in the page, in place of what it shows. Its storage
      # stays; the state of its scripts does not. One that fails leaves the
      # page running (alive?) with what it shows then.
      def show(html)
        raise Failed, 'The application is too large to open.' if html.bytesize > HTML_LIMIT
        raise Failed, 'The application is closed.' unless alive?

        load = Load.new(html, Thread::Queue.new)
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
          setup
          @alive = true
          ready << true
          until @stop || @cdp.closed?
            give_up if @loading&.given_up
            close_dialog if @dialog && (@loading || !@in_front)
            load_next if @loading.nil? && !@calls.empty?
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

      def setup
        switches = @cdp.command('Browser.getBrowserCommandLine')['arguments']
        raise Failed unless Array(switches).include?(WEBRTC_POLICY)

        @context = @cdp.command('Target.createBrowserContext',
                                { disposeOnDetach: true, proxyServer: PROXY, proxyBypassList: BYPASS })
                       .fetch('browserContextId')
        @cdp.command('Browser.setDownloadBehavior', { behavior: 'deny', browserContextId: @context })
        @window = @cdp.command('Target.createTarget', { url: 'about:blank', browserContextId: @context })
                      .fetch('targetId')
        @page = @cdp.command('Target.attachToTarget', { targetId: @window, flatten: true }).fetch('sessionId')
        page('Page.enable')
        page('Fetch.enable', patterns: [{ urlPattern: '*' }])
        page('Page.addScriptToEvaluateOnNewDocument', source: WITHOUT_WEBRTC)
        @cdp.command('Target.setDiscoverTargets', { discover: true })
      end

      def page(method, **params)
        @cdp.command(method, params, session_id: @page)
      end

      def load_next
        load = @calls.pop
        return if load.given_up

        @loading = load
        @again = 0
        @cdp.notify('Page.navigate', { url: @address }, session_id: @page)
      end

      def give_up
        @cdp.notify('Page.stopLoading', {}, session_id: @page)
        @loading = nil
      end

      def loaded(done)
        @loading&.reply&.push(done)
        @loading = nil
      end

      def handle(event)
        params = event['params'].is_a?(Hash) ? event['params'] : {}
        case event['method']
        when 'Target.targetCreated' then other_window(params['targetInfo'])
        when 'Target.targetDestroyed' then @stop = true if params['targetId'] == @window
        when 'Fetch.requestPaused' then answer(params) if event['sessionId'] == @page
        when 'Page.javascriptDialogOpening' then @dialog = params['type'].to_s if event['sessionId'] == @page
        when 'Page.javascriptDialogClosed' then @dialog = false if event['sessionId'] == @page
        when 'Page.frameNavigated' then navigated(params['frame']) if event['sessionId'] == @page
        when 'Page.loadEventFired' then loaded(true) if event['sessionId'] == @page && @loading&.shown
        end
      end

      # The page became the document given, or an error page in its place.
      def navigated(frame)
        return unless frame.is_a?(Hash) && frame['id'] == @window

        if frame['unreachableUrl'] || frame['url'] != @address
          @shown = nil
          return loaded(false)
        end
        return unless @loading&.given

        @loading.shown = true
        @html = @loading.html
      end

      def close_dialog
        # One that asks whether to leave the page: the load begun here goes on.
        leave = @dialog == 'beforeunload' && !@loading.nil?
        @dialog = false
        @cdp.notify('Page.handleJavaScriptDialog', { accept: leave }, session_id: @page)
      end

      # The application has one page: another it managed to open is closed.
      def other_window(info)
        return unless info.is_a?(Hash) && info['type'] == 'page' && info['browserContextId'] == @context
        return if info['targetId'] == @window

        @cdp.notify('Target.closeTarget', { targetId: info['targetId'] })
      end

      # The document of a load begun here is given once, and again to the
      # page loading itself; nothing else is.
      def answer(params)
        if !own?(params) then refuse(params)
        elsif @loading && !@loading.given && !@loading.given_up
          @loading.given = true
          give(params['requestId'], @loading.html)
        elsif again?
          give(params['requestId'], @html)
        else
          refuse(params)
        end
      end

      def refuse(params)
        @cdp.notify('Fetch.failRequest', { requestId: params['requestId'], errorReason: 'BlockedByClient' },
                    session_id: @page)
      end

      def give(request, html)
        @given_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        page('Fetch.fulfillRequest', requestId: request, responseCode: 200, responseHeaders: headers,
                                     body: Base64.strict_encode64(html))
      rescue Cdp::Error
        loaded(false)
      end

      # Whether the page may load itself again now (it has been shown, and is
      # not doing so over and over).
      def again?
        return false unless @html && !(@loading && !@loading.shown)

        @again = Process.clock_gettime(Process::CLOCK_MONOTONIC) - @given_at < AGAIN_GAP ? @again + 1 : 1
        @again <= AGAIN_LIMIT
      end

      # A request of the page itself for its own address.
      def own?(params)
        params['resourceType'] == 'Document' && params['frameId'] == @window &&
          params.dig('request', 'method') == 'GET' && params.dig('request', 'url') == @address
      end

      def headers
        [{ name: 'Content-Type', value: 'text/html; charset=utf-8' },
         { name: 'Content-Security-Policy', value: POLICY },
         { name: 'Referrer-Policy', value: 'no-referrer' }]
      end
    end
  end
end

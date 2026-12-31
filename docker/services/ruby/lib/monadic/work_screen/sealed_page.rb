# frozen_string_literal: true

require 'base64'
require 'securerandom'
require_relative 'cdp'
require_relative 'page_info'

module Monadic
  module WorkScreen
    # A page without a network, in a browser context of its own (its storage
    # and its proxy are apart from every other page), given the HTML the
    # server holds at an address that exists nowhere: a web application the
    # AI made, run for the user (AppPage) or checked (AppCheck).
    #
    # What keeps it off the network, each for the whole life of the page:
    #
    # - the context's proxy, which is not there (every request and socket);
    # - every request is paused (Fetch): only the page's own document is
    #   answered, for a load begun here or the page loading itself again
    #   (with what it was given last); the rest fail;
    # - the policy the document is given (POLICY), which also keeps it from
    #   opening windows and downloading;
    # - its file chooser, which is cancelled;
    # - WebRTC, which none of these stop: the browser is started with
    #   WEBRTC_POLICY (browser_args.py), which it is asked about here, and
    #   its names are taken from the page before a script of it runs.
    #
    # The browser drops the context when the connection ends
    # (disposeOnDetach). A page for which any of this could not be set up is
    # given nothing (prepare raises).
    #
    # The one who holds the connection reads its events and hands each to
    # handle.
    class SealedPage
      PROXY = 'http://127.0.0.1:9'
      # Requests to this machine go to the proxy too.
      BYPASS = '<-loopback>'
      POLICY = [
        "default-src 'none'", "script-src 'unsafe-inline' 'unsafe-eval' blob:", "style-src 'unsafe-inline'",
        'img-src data: blob:', 'media-src data: blob:', 'font-src data:', 'connect-src data: blob:',
        'worker-src blob:', "form-action 'none'", "base-uri 'none'",
        'sandbox allow-scripts allow-same-origin allow-forms allow-modals'
      ].join('; ').freeze
      PERMISSIONS = 'language-model=(), translator=(), summarizer=()'
      WEBRTC_POLICY = '--webrtc-ip-handling-policy=disable_non_proxied_udp'
      WITHOUT_WEBRTC = <<~JS.freeze
        for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'WebTransport'])
          delete globalThis[name];
      JS
      HTML_LIMIT = 5 * 1024 * 1024
      # The page may load itself again this many times in a row, each within
      # AGAIN_GAP seconds of the one before.
      AGAIN_LIMIT = 5
      AGAIN_GAP = 1

      # The page could not be set up.
      class Failed < StandardError; end

      # One load of the page: given, once the browser took the document for
      # it; shown, once that document is the page's; given_up, when it took
      # too long and what comes of it is not waited for. reply is for the
      # one who began it.
      Load = Struct.new(:html, :reply, :given, :shown, :given_up)

      # window, context: the browser's names for the page and its context;
      # loading: the load begun here that has not ended (finish), or nil.
      attr_reader :window, :context, :loading

      def self.new_address
        "https://#{SecureRandom.hex(8)}#{PageInfo::APP_DOMAIN}/"
      end

      # refused: told of each request that is not answered (its params).
      def initialize(cdp, address, refused: nil)
        @cdp = cdp
        @address = address
        @refused = refused
      end

      # The page, blank, with everything that keeps it apart.
      def prepare
        switches = @cdp.command('Browser.getBrowserCommandLine')['arguments']
        raise Failed unless Array(switches).include?(WEBRTC_POLICY)

        @context = @cdp.command('Target.createBrowserContext',
                                { disposeOnDetach: true, proxyServer: PROXY, proxyBypassList: BYPASS })
                       .fetch('browserContextId')
        @cdp.command('Browser.setDownloadBehavior', { behavior: 'deny', browserContextId: @context })
        @window = @cdp.command('Target.createTarget', { url: 'about:blank', browserContextId: @context })
                      .fetch('targetId')
        @page = @cdp.command('Target.attachToTarget', { targetId: @window, flatten: true }).fetch('sessionId')
        command('Page.enable')
        command('Fetch.enable', patterns: [{ urlPattern: '*' }])
        command('Page.setInterceptFileChooserDialog', enabled: true, cancel: true)
        command('Page.addScriptToEvaluateOnNewDocument', source: WITHOUT_WEBRTC)
        @cdp.command('Target.setDiscoverTargets', { discover: true })
      end

      # A command to the page, answered within that many seconds.
      def command(method, within: 10, **params)
        @cdp.command(method, params, session_id: @page, timeout: within)
      end

      def notify(method, **params)
        @cdp.notify(method, params, session_id: @page)
      end

      # Whether event is of this page.
      def own_event?(event)
        event['sessionId'] == @page
      end

      # Begins load (a Load).
      def load(load)
        @loading = load
        @again = 0
        notify('Page.navigate', url: @address)
      end

      def give_up
        notify('Page.stopLoading')
        @loading = nil
      end

      # The load begun here has ended, however it did: it, or nil.
      def finish
        @loading.tap { @loading = nil }
      end

      # Answers what the page asks for, and says what became of it: :shown
      # (a document given here is the page's), :loaded (it finished
      # loading), :left (the page is something else), :not_given (the
      # browser did not take the document), :closed, or nil.
      def handle(event)
        params = event['params'].is_a?(Hash) ? event['params'] : {}
        case event['method']
        when 'Target.targetCreated' then other_window(params['targetInfo'])
        when 'Target.targetDestroyed' then return :closed if params['targetId'] == @window
        when 'Fetch.requestPaused' then return answer(params) if own_event?(event)
        when 'Page.frameNavigated' then return navigated(params['frame']) if own_event?(event)
        when 'Page.loadEventFired' then return :loaded if own_event?(event) && (@loading.nil? || @loading.shown)
        end
        nil
      end

      private

      # The page became the document given, or an error page in its place.
      def navigated(frame)
        return unless frame.is_a?(Hash) && frame['id'] == @window
        return :left if frame['unreachableUrl'] || frame['url'] != @address

        if @loading&.given
          @loading.shown = true
          @html = @loading.html
        end
        :shown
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
        notify('Fetch.failRequest', requestId: params['requestId'], errorReason: 'BlockedByClient')
        @refused&.call(params)
        nil
      end

      def give(request, html)
        @given_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        command('Fetch.fulfillRequest', requestId: request, responseCode: 200, responseHeaders: headers,
                                        body: Base64.strict_encode64(html))
        nil
      rescue Cdp::Error
        :not_given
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
         { name: 'Permissions-Policy', value: PERMISSIONS },
         { name: 'Referrer-Policy', value: 'no-referrer' }]
      end
    end
  end
end

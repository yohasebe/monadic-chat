# frozen_string_literal: true

require 'uri'
require_relative 'cdp'

module Monadic
  module WorkScreen
    # What keeps the browser, while the user may operate it, where the
    # agent's tools may take it: a page is loaded only from an http(s)
    # address (as the tools' navigation requires), a main frame that comes
    # to any other is taken back to a blank page, downloads are denied, and
    # a file chooser is not opened.
    #
    # setup! asks the browser for this on the stream's target; a browser
    # that does not take all of it is not operated. event tells what a CDP
    # event means for the stream, and answers the requests the browser
    # paused (Fetch) at once, without waiting.
    module Safeguards
      SCHEMES = %w[http https].freeze
      # A main frame may also show the blank page and the error page of a
      # load refused here.
      SHOWN = %w[about chrome-error].freeze
      BLANK = 'about:blank'
      DOCUMENTS = [{ urlPattern: '*', resourceType: 'Document', requestStage: 'Request' }].freeze
      SETUP_LIMIT = 5

      module_function

      # True when the browser took every safeguard.
      def setup!(cdp, target)
        cdp.command('Page.enable', {}, session_id: target, timeout: SETUP_LIMIT)
        cdp.command('Fetch.enable', { patterns: DOCUMENTS }, session_id: target, timeout: SETUP_LIMIT)
        intercept_file_chooser(cdp, target)
        cdp.command('Browser.setDownloadBehavior', { behavior: 'deny', eventsEnabled: true }, timeout: SETUP_LIMIT)
        true
      rescue Cdp::Error
        false
      end

      # The chooser is closed with nothing chosen where the browser can;
      # otherwise it is only not shown.
      def intercept_file_chooser(cdp, target)
        cdp.command('Page.setInterceptFileChooserDialog', { enabled: true, cancel: true },
                    session_id: target, timeout: SETUP_LIMIT)
      rescue Cdp::Timeout
        raise
      rescue Cdp::Error
        cdp.command('Page.setInterceptFileChooserDialog', { enabled: true }, session_id: target, timeout: SETUP_LIMIT)
      end

      def loadable?(url)
        SCHEMES.include?(scheme(url))
      end

      def shown?(url)
        loadable?(url) || SHOWN.include?(scheme(url))
      end

      def scheme(url)
        URI.parse(url.to_s).scheme&.downcase
      rescue URI::InvalidURIError
        nil
      end

      # What event means for the stream on target: :navigated (its main
      # frame shows another page), :left (and that page is not one it may
      # show: it is taken back to a blank page), :new_window,
      # :file_chooser, :download, :dialog_opened (with the dialog's params),
      # :dialog_closed, or nil. A paused request is let go on or failed here.
      def event(cdp, event, target)
        return nil unless event.is_a?(Hash)

        params = event['params'].is_a?(Hash) ? event['params'] : {}
        case event['method']
        when 'Fetch.requestPaused'
          answer_paused(cdp, params, event['sessionId'])
          nil
        when 'Browser.downloadWillBegin' then :download
        else
          return nil unless event['sessionId'] == target

          page_event(cdp, event['method'], params, target)
        end
      end

      def page_event(cdp, method, params, target)
        case method
        when 'Page.frameNavigated'
          frame = params['frame']
          return nil unless frame.is_a?(Hash) && frame['parentId'].nil?
          return :navigated if shown?(frame['url'])

          cdp.notify('Page.navigate', { url: BLANK }, session_id: target)
          :left
        when 'Page.windowOpen' then :new_window
        when 'Page.fileChooserOpened' then :file_chooser
        when 'Page.javascriptDialogOpening' then :dialog_opened
        when 'Page.javascriptDialogClosed' then :dialog_closed
        end
      end

      def answer_paused(cdp, params, session)
        id = params['requestId']
        return unless id.is_a?(String)

        if loadable?(params.dig('request', 'url'))
          cdp.notify('Fetch.continueRequest', { requestId: id }, session_id: session)
        else
          cdp.notify('Fetch.failRequest', { requestId: id, errorReason: 'BlockedByClient' }, session_id: session)
        end
      end
    end
  end
end

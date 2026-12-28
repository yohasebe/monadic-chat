# frozen_string_literal: true

require 'json'
require_relative 'page_info'
require_relative '../shared_tools/browser_owner'
require_relative '../shared_tools/browser_operator'

module Monadic
  module WorkScreen
    # The main text of the page the chat's browser shows, read for the
    # user's message box when the user asks (the browser item's menu): the
    # browser's own page, as it is, by web_navigator.py's fixed page_text
    # action on the same session (no selector, script or option from the
    # page or a model; only the length, CHARS). Taken under the same turns
    # as the user's input: not while a reply runs or a tool holds the
    # browser, and not where there is no work screen. Any page the user has
    # open there is read (the user chose it): no address is refused here.
    #
    # The answer goes to the page only: { title:, url:, text: } (the title
    # and address shaped as a look gives them, the text at most CHARS), or
    # { error: } with one of FAILURES. Nothing of the page is logged.
    module PageText
      ACTION = 'page_text'
      CHARS = 50_000
      LIMIT = 30
      FAILURES = %w[unavailable replying browser_busy no_browser fetch_failed fetch_empty].freeze

      module_function

      def read(chat)
        return { error: 'unavailable' } unless WorkScreen.available?

        operator = MonadicSharedTools::BrowserOperator
        return { error: 'replying' } if operator.replying?(chat)
        return { error: 'browser_busy' } if operator.taken?(chat)

        owner = MonadicSharedTools::BrowserOwner
        view = owner.view(chat) or return { error: 'no_browser' }
        # What WebDriver reads is the page behind it.
        return { error: 'unavailable' } if view.app

        lock = owner.op_lock(chat)
        return { error: 'browser_busy' } unless lock.try_lock

        output = begin
          # What is shown may have changed before the lock was taken.
          return { error: 'unavailable' } unless owner.view(chat) == view

          owner.navigator(argv(view.session), timeout: LIMIT, capture: false, log: false)
        ensure
          lock.unlock
        end
        answer(output)
      rescue StandardError => e
        Monadic::Utils::ExtraLogger.log { "[PageText] not read: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
        { error: 'fetch_failed' }
      end

      # What web_navigator.py is run with: the action, the length and the
      # session, nothing else.
      def argv(session)
        ['--action', ACTION, '--limit', CHARS.to_s, '--managed', '--session-id', session.to_s]
      end

      def answer(output)
        result = JSON.parse(output.to_s)
        return { error: 'fetch_failed' } unless result.is_a?(Hash) && result['success'] == true && result['text'].is_a?(String)

        text = result['text'][0, CHARS].strip
        return { error: 'fetch_empty' } if text.empty?

        { title: PageInfo.title(result['title']), url: PageInfo.address(result['url']), text: text }
      rescue JSON::ParserError
        { error: 'fetch_failed' }
      end
    end
  end
end

# frozen_string_literal: true

require_relative 'browser_owner'
require_relative '../utils/public_address'
require_relative 'browser_guard'

module MonadicSharedTools
  # Opens an address in the chat's browser on the work screen: the user's
  # address bar there (WorkbenchHandler) and open_in_browser
  # (BrowserTools). The browser is started when the chat has none open,
  # watched while it acts (BrowserGuard); no screenshot is taken.
  module PageOpener
    include MonadicHelper
    include Monadic::Utils::SeleniumHelper

    # Cache for container availability check (reduces docker ps calls)
    @availability_cache ||= { ts: Time.at(0), available: false }

    # Check if Selenium and Python containers are available
    # Results are cached for 10 seconds to reduce docker ps overhead
    def self.available?
      # Return cached result if still valid (10 second TTL)
      if (Time.now - @availability_cache[:ts]) <= 10
        return @availability_cache[:available]
      end

      # Perform actual check
      containers = `docker ps --format "{{.Names}}"`
      selenium_available = containers.include?("monadic-chat-selenium-container") || containers.include?("monadic_selenium")
      python_available = containers.include?("monadic-chat-python-container") || containers.include?("monadic_python")
      available = selenium_available && python_available

      # Update cache
      @availability_cache = { ts: Time.now, available: available }

      available
    end

    # [board, token] of the running reply's one address in chat, nil when no
    # reply of that chat runs here (the user's button takes its own), or
    # [reason, nil] when the reply opened one already (or cannot place one).
    def reply_url_slot(chat)
      return nil unless defined?(Monadic::Workspace::RequestContext) && defined?(Monadic::Workbench::Board)

      request = Monadic::Workspace::RequestContext.current
      return nil unless request && request.chat_id == chat

      board = Monadic::Workbench::Board.for(chat)
      origin = { actor: 'agent', source: 'browser', request_id: request.request_id }
      [board, board.reserve_slot('url', origin: origin, epoch: Monadic::Workspace::Chats.epoch(chat))]
    rescue Monadic::Workbench::Board::Refused => e
      ["❌ #{e.message.sub(/\A./, &:upcase)}."]
    end

    # Starts the chat's browser on url, in place of the one it has.
    def start_on_page(url:)
      if error = check_selenium_or_error
        return error
      end

      unless url =~ /\A#{URI::regexp(['http', 'https'])}\z/
        return { success: false, error: "Invalid URL format. Please provide a valid HTTP or HTTPS URL." }
      end
      if refusal = browser_address_refusal(url)
        return refusal
      end

      chat, epoch = BrowserOwner.current_work
      return browser_state_error(:no_chat) unless chat

      # In a reply, the reply's one address is taken before the browser it
      # has is closed (and given back when no page opens).
      board, slot = reply_url_slot(chat)
      return { success: false, error: board } if board.is_a?(String)

      result = BrowserOwner.acting(chat, recovery: true) do
        # A new start replaces the chat's browser: the old one is closed
        # first (its item goes from the work screen).
        Monadic::Workbench::PagePictures.before_close(chat) if defined?(Monadic::Workbench::PagePictures)
        previous = BrowserOwner.release(chat, epoch)
        BrowserOwner.close_quietly(previous) if previous

        code = BrowserOwner.begin_start(chat, epoch)
        next browser_state_error(code) unless code == :ok

        started = nil
        kept = false
        # The browser starts on a blank page; the address is opened once
        # the browser is watched (BrowserGuard).
        begin
          started = navigator_result(BrowserOwner.navigator(['--action', 'start', '--managed'], capture: false))
        ensure
          kept = BrowserOwner.finish_start(chat, started && started[:success] ? started[:session_id] : nil, epoch,
                                           window: started && started[:window])
        end
        next started.merge(success: false, error: started[:error] || "The browser did not start.") unless started[:success] && started[:session_id]

        unless kept
          # The chat was replaced while the browser started: close what it made.
          BrowserOwner.close_later(started[:session_id])
          next browser_state_error(:replaced)
        end
        opened = guarded_navigation(chat, started[:session_id], ['--action', 'navigate', '--url', url.to_s])
        unless opened[:success]
          # Nothing is left open where the page was not.
          session = BrowserOwner.release(chat, epoch)
          BrowserOwner.close_quietly(session) if session
          next opened
        end
        BrowserOwner.note_window(chat, started[:session_id], opened[:window])
        started.merge(opened.slice(:page_info, :window))
      end
      # The address is taken only while the browser starts.
      board&.release_slot('url', slot)
      return result unless result[:success]

      placed = Monadic::WorkScreen.browser_opened(chat) if defined?(Monadic::WorkScreen)
      Monadic::Workbench::PagePictures.note(chat, result) if defined?(Monadic::Workbench::PagePictures)

      response = { success: true, page_info: result[:page_info] }
      response[:work_screen] = Monadic::WorkScreen::FULL_NOTE if placed == :full
      response
    end

    # Opens url in the chat's browser on the work screen, as the address
    # bar there does and as open_in_browser does: the browser open in Now
    # goes to it; otherwise a browser is started there. The navigator's
    # result (success, page_info, window), or a refusal.
    def open_page(url)
      chat, = BrowserOwner.current_work
      return browser_state_error(:no_chat) unless chat

      PageOpener.live_browser?(chat) ? go_to_page(url: url) : start_on_page(url: url)
    end

    # Whether the chat's browser is open in Now on its work screen.
    def self.live_browser?(chat)
      board = Monadic::Workspace::Ids.valid?(:chat, chat) && Monadic::Workbench::Board.existing(chat)
      !!(board && board.snapshot[:items].find do |item|
        item[:kind] == 'browser' && item[:place] == 'current' && item[:status] == 'open'
      end)
    end

    # Opens url in the chat's open browser.
    def go_to_page(url:)
      if error = check_selenium_or_error
        return error
      end

      unless url =~ /\A#{URI::regexp(['http', 'https'])}\z/
        return { success: false, error: "Invalid URL format. Please provide a valid HTTP or HTTPS URL." }
      end
      if refusal = browser_address_refusal(url)
        return refusal
      end

      result = run_navigator(['--action', 'navigate', '--url', url.to_s])
      return result unless result[:success]

      { success: true, page_info: result[:page_info] }
    end

    private

    # Runs a web_navigator action (args, an Array) on the browser this chat
    # owns, naming its WebDriver session (see BrowserOwner).
    def run_navigator(action_args)
      chat, epoch = BrowserOwner.current_work
      return browser_state_error(:no_chat) unless chat

      BrowserOwner.acting(chat) do
        session_id = BrowserOwner.session_for(chat, epoch)
        next browser_state_error(BrowserOwner.replaced?(chat, epoch) ? :replaced : :none) unless session_id

        result = guarded_navigation(chat, session_id, action_args)
        # The chat was replaced meanwhile: what the action saw is not its own.
        next browser_state_error(:replaced) unless BrowserOwner.holds?(chat, session_id, epoch)

        BrowserOwner.note_window(chat, session_id, result[:window])
        Monadic::Workbench::PagePictures.note(chat, result) if defined?(Monadic::Workbench::PagePictures)
        result
      end
    end

    ADDRESS_ERRORS = {
      blocked_address: "This address is on a local or private network, which the browser tools do not open. " \
                       "The user can open it from the address bar of the browser on the work screen.",
      internal_address: "This address is one of Monadic Chat's own services, which the browser does not open.",
      local_page: "The browser shows a page on a local or private network that the user opened. The browser " \
                  "tools do not act on it or read it; the user can go to another page or close the browser.",
      unguarded: "The browser service is not available right now. This action was not run. " \
                 "Retry in a moment; if it persists, restart Monadic Chat."
    }.freeze
    ADDRESS_CODES = { blocked_address: "blocked_address", internal_address: "blocked_address",
                      local_page: "local_page", unguarded: "browser_unavailable" }.freeze

    def address_error(code)
      { success: false, error_code: ADDRESS_CODES.fetch(code), error: ADDRESS_ERRORS.fetch(code) }
    end

    # Why the browser does not open url (PublicAddress, on the host as the
    # browser parses it), or nil: Monadic Chat's own services for everyone,
    # any address that is not public for the AI. The user may open those
    # from the work screen (workbench_opener).
    def browser_address_refusal(url)
      host = Monadic::Utils::PublicAddress.host_of(url)
      return address_error(:internal_address) if host && Monadic::Utils::PublicAddress.internal?(host)
      return nil if Thread.current[:workbench_opener]

      host && Monadic::Utils::PublicAddress.public?(host) ? nil : address_error(:blocked_address)
    end

    # Runs a web_navigator action on the chat's browser (session_id) while
    # it is watched (BrowserGuard, where the browser can be watched): the
    # AI's action is refused while a page the user opened on a local
    # address is shown, and an action during which a page was stopped
    # gives nothing of it.
    def guarded_navigation(chat, session_id, action_args)
      user = Thread.current[:workbench_opener]
      args = [*action_args, '--managed', '--session-id', session_id]
      code, result = MonadicSharedTools::BrowserGuard.guarded(chat, session_id, user: !!user) do
        navigator_result(BrowserOwner.navigator(args, capture: false))
      end
      return result unless code
      return address_error(code) unless result

      address_error(code).merge(window: result[:window])
    end

    BROWSER_STATE_ERRORS = {
      no_chat: ["browser_no_chat", "The browser tools are used from a chat."],
      none: ["browser_not_started", "No browser session is open."],
      chats_full: ["browser_chats_full", "Other conversations have every browser a conversation can keep open. " \
                                         "This action was not run. Retry when one of them has finished."],
      full: ["browser_full", "No browser is free right now: every browser session is in use. " \
                             "This action was not run. Retry when one has finished."],
      unavailable: ["browser_unavailable", "The browser service is not available right now. This action was not run. " \
                                           "Retry in a moment; if it persists, restart Monadic Chat."],
      replaced: ["browser_replaced", "This conversation was replaced; its browser is no longer its own. This action was not run."]
    }.freeze

    def browser_state_error(code)
      error_code, message = BROWSER_STATE_ERRORS.fetch(code)
      { success: false, error_code: error_code, error: message }
    end

    NAVIGATOR_FAILED = { success: false, error_code: "browser_action_failed",
                         error: "The browser did not answer this action." }.freeze

    # The navigator's JSON answer; a fixed failure for anything else.
    def navigator_result(output)
      json_match = output.to_s.match(/\{.+\}/m)
      return NAVIGATOR_FAILED.dup unless json_match

      JSON.parse(json_match[0], symbolize_names: true)
    rescue JSON::ParserError
      NAVIGATOR_FAILED.dup
    end
  end
end

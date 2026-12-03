# frozen_string_literal: true

require_relative 'browser_owner'
require_relative '../utils/shared_path_guard'
require_relative '../utils/tool_image_utils'
require_relative '../workbench/chat_output'
require_relative '../utils/public_address'
require_relative 'browser_guard'
require_relative 'response_report'
require_relative '../utils/extra_logger'

module MonadicSharedTools
  module WebAutomation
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

    TOOLS = [
      {
        type: "function",
        function: {
          name: "capture_viewport_screenshots",
          description: "Capture a web page as multiple viewport-sized screenshots",
          parameters: {
            type: "object",
            properties: {
              url: {
                type: "string",
                description: "The URL of the web page to capture"
              },
              viewport_width: {
                type: "integer",
                description: "Width of the viewport in pixels (default: 1920)"
              },
              viewport_height: {
                type: "integer",
                description: "Height of the viewport in pixels (default: 1080)"
              },
              overlap: {
                type: "integer",
                description: "Number of pixels to overlap between screenshots (default: 100)"
              },
              preset: {
                type: "string",
                description: "Use preset viewport sizes: desktop, tablet, mobile, or print"
              }
            },
            required: ["url"]
          }
        }
      },
      {
        type: "function",
        function: {
          name: "list_captured_screenshots",
          description: "List all screenshots captured in the current session",
          parameters: {
            type: "object",
            properties: {},
            required: []
          }
        }
      },
      {
        type: "function",
        function: {
          name: "get_viewport_presets",
          description: "Get available viewport preset dimensions",
          parameters: {
            type: "object",
            properties: {},
            required: []
          }
        }
      },
    ].freeze

    INTERACTIVE_TOOLS = [
      {
        type: "function",
        function: {
          name: "start_browser",
          description: "Start an interactive browser session and navigate to a URL. Runs in headless mode by default (screenshots are returned as images). Set headless to false for live viewing via noVNC at http://localhost:7900.",
          parameters: {
            type: "object",
            properties: {
              url: {
                type: "string",
                description: "The URL to open in the browser"
              },
              headless: {
                type: "boolean",
                description: "Run in headless mode (default: true). Set to false for live noVNC viewing."
              }
            },
            required: ["url"]
          }
        }
      },
      {
        type: "function",
        function: {
          name: "browser_navigate",
          description: "Navigate the interactive browser to a new URL within the existing session.",
          parameters: {
            type: "object",
            properties: {
              url: {
                type: "string",
                description: "The URL to navigate to"
              }
            },
            required: ["url"]
          }
        }
      },
      {
        type: "function",
        function: {
          name: "browser_click",
          description: "Click an element on the page identified by a CSS selector.",
          parameters: {
            type: "object",
            properties: {
              selector: {
                type: "string",
                description: "CSS selector of the element to click (e.g., '#submit-btn', '.nav-link', 'button:nth-of-type(2)')"
              },
              description: {
                type: "string",
                description: "Brief description of what is being clicked (for user context)"
              }
            },
            required: ["selector"]
          }
        }
      },
      {
        type: "function",
        function: {
          name: "browser_type",
          description: "Type text into an input field identified by a CSS selector.",
          parameters: {
            type: "object",
            properties: {
              selector: {
                type: "string",
                description: "CSS selector of the input element"
              },
              text: {
                type: "string",
                description: "Text to type into the element"
              }
            },
            required: ["selector", "text"]
          }
        }
      },
      {
        type: "function",
        function: {
          name: "browser_screenshot",
          description: "Take a screenshot of the current browser page.",
          parameters: {
            type: "object",
            properties: {},
            required: []
          }
        }
      },
      {
        type: "function",
        function: {
          name: "browser_get_page_info",
          description: "Get the current page title, URL, and a list of interactive elements (links, buttons, inputs) with their CSS selectors.",
          parameters: {
            type: "object",
            properties: {},
            required: []
          }
        }
      },
      {
        type: "function",
        function: {
          name: "browser_scroll",
          description: "Scroll the browser page. Supports relative scrolling (up/down by pixel amount) and absolute scrolling (top/bottom to jump to page extremes).",
          parameters: {
            type: "object",
            properties: {
              direction: {
                type: "string",
                enum: ["up", "down", "top", "bottom"],
                description: "Scroll direction: 'up'/'down' for relative scrolling, 'top'/'bottom' to jump to page extremes (default: down)"
              },
              amount: {
                type: "integer",
                description: "Scroll amount in pixels for up/down directions (default: 500, ignored for top/bottom)"
              }
            },
            required: []
          }
        }
      },
      {
        type: "function",
        function: {
          name: "browser_press_key",
          description: "Send a key press to the browser. Optionally focus an element first by CSS selector. Useful for submitting forms (Enter), closing dialogs (Escape), tab navigation (Tab), and menu navigation (Arrow keys).",
          parameters: {
            type: "object",
            properties: {
              key: {
                type: "string",
                enum: ["Enter", "Escape", "Tab", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Backspace", "Space"],
                description: "The key to press"
              },
              selector: {
                type: "string",
                description: "Optional CSS selector of an element to focus before pressing the key"
              }
            },
            required: ["key"]
          }
        }
      },
      {
        type: "function",
        function: {
          name: "browser_select",
          description: "Select an option from a <select> dropdown element. Match by value or visible text. If no match is found, returns the list of available options.",
          parameters: {
            type: "object",
            properties: {
              selector: {
                type: "string",
                description: "CSS selector of the <select> element"
              },
              value: {
                type: "string",
                description: "Option value to select (matches the 'value' attribute)"
              },
              text: {
                type: "string",
                description: "Option text to select (partial match on visible text)"
              }
            },
            required: ["selector"]
          }
        }
      },
      {
        type: "function",
        function: {
          name: "browser_back",
          description: "Navigate back in the browser history (like clicking the browser's Back button).",
          parameters: {
            type: "object",
            properties: {},
            required: []
          }
        }
      },
      {
        type: "function",
        function: {
          name: "browser_forward",
          description: "Navigate forward in the browser history (like clicking the browser's Forward button).",
          parameters: {
            type: "object",
            properties: {},
            required: []
          }
        }
      },
      {
        type: "function",
        function: {
          name: "annotate_elements",
          description: "Annotate candidate elements with numbered labels on the current page screenshot. Use this when the user's instruction is ambiguous and you need to ask which element they mean. Returns an annotated screenshot showing numbered labels on each candidate element.",
          parameters: {
            type: "object",
            properties: {
              selectors: {
                type: "array",
                items: { type: "string" },
                description: "Array of CSS selectors for candidate elements (max 9). Get these from browser_get_page_info."
              }
            },
            required: ["selectors"]
          }
        }
      },
      {
        type: "function",
        function: {
          name: "stop_browser",
          description: "Stop the interactive browser session and close the browser.",
          parameters: {
            type: "object",
            properties: {},
            required: []
          }
        }
      }
    ].freeze

    def self.tools
      TOOLS + INTERACTIVE_TOOLS
    end

    # Track screenshots for the current session
    def initialize_session
      @captured_screenshots = []
    end

    def capture_viewport_screenshots(url:, viewport_width: nil, viewport_height: nil, overlap: nil, preset: nil,
                                     session: nil, workbench: nil)
      # Check if Selenium is available
      if error = check_selenium_or_error
        return error
      end

      # Validate URL
      unless url =~ /\A#{URI::regexp(['http', 'https'])}\z/
        return { success: false, error: "Invalid URL format. Please provide a valid HTTP or HTTPS URL." }
      end
      if refusal = browser_address_refusal(url)
        return refusal
      end

      # The captures go in a run folder of the chat, never the top of the
      # shared folder.
      app_name = session.respond_to?(:[]) ? session.dig(:parameters, 'app_name') : nil
      job = Monadic::Workbench::ChatOutput.run_folder(session: session, workbench: workbench,
                                                      app_name: app_name || self.class.name)
      return { success: false, error: "There is no chat folder to keep the screenshots in." } unless job

      argv = ["viewport_capturer.py", url.to_s,
              "-o", File.join(Monadic::Utils::SharedPathGuard::CONTAINER_ROOT, job[:relative])]
      if preset
        argv.push("--preset", preset.to_s)
      else
        argv.push("-w", viewport_width.to_i.to_s) if viewport_width
        argv.push("--height", viewport_height.to_i.to_s) if viewport_height
      end
      argv.push("--overlap", overlap.to_i.to_s) if overlap

      # Execute capture, in a browser slot of its own
      output = begin
        BrowserOwner.with_job do
          stdout, stderr, = Monadic::Shell.exec(container: :python, argv: argv, timeout: CAPTURE_TIMEOUT, log: false)
          [stdout.to_s, stderr.to_s]
        end
      rescue BrowserOwner::Refused => e
        return { success: false, error: e.message }
      rescue Monadic::Shell::TimedOut, SystemCallError
        return { success: false, error_code: "capture_failed", error: CAPTURE_FAILED }
      end
      output, report = output

      # Check if the command succeeded by looking for SUCCESS or ERROR in output
      if output.include?("SUCCESS:")
        # Parse output to extract screenshot filenames
        output_lines = output.split("\n")
        screenshots = output_lines.select { |line| line.strip.start_with?("- ") }
                                 .map { |line| File.join(job[:relative], File.basename(line.strip[2..-1])) }
        # A page any answer of which came from a local or private address
        # (a redirect, a name that resolved there, the page's own requests)
        # leaves nothing.
        unless ResponseReport.public?(stdout: output, stderr: report)
          discard_captures({ screenshots: screenshots })
          Monadic::Utils::ExtraLogger.log { "[WebAutomation] Capture refused: an answer was not from a public address" }
          return address_error(:blocked_address)
        end

        # The model is given the first one; the captures are in the chat's
        # run folder and shown on the work screen.
        view = model_view_of(screenshots.first)
        shown = show_captures(screenshots, workbench)

        # Store in session
        @captured_screenshots ||= []
        @captured_screenshots.concat(screenshots)

        response = {
          success: true,
          message: "Successfully captured #{screenshots.length} screenshots.",
          screenshots: screenshots,
          filenames: screenshots.join("\n"),
          work_screen: shown ? CAPTURES_SHOWN_NOTE : CAPTURES_NOTE
        }
        response[:_image] = view || screenshots.first if screenshots.first

        response
      else
        { success: false, error_code: "capture_failed", error: CAPTURE_FAILED }
      end
    end

    CAPTURE_TIMEOUT = 300
    CAPTURE_FAILED = "The page could not be captured."

    def list_captured_screenshots
      @captured_screenshots ||= []

      if @captured_screenshots.empty?
        {
          success: true,
          message: "No screenshots have been captured in this session yet.",
          screenshots: []
        }
      else
        {
          success: true,
          message: "Found #{@captured_screenshots.length} screenshots in this session",
          screenshots: @captured_screenshots,
          work_screen: CAPTURES_NOTE
        }
      end
    end

    def get_viewport_presets
      presets = {
        desktop: {
          width: 1920,
          height: 1080,
          description: "Standard desktop/laptop screen"
        },
        tablet: {
          width: 1024,
          height: 768,
          description: "iPad landscape orientation"
        },
        mobile: {
          width: 375,
          height: 812,
          description: "iPhone X/11/12 dimensions"
        },
        print: {
          width: 794,
          height: 1123,
          description: "A4 paper size at 96 DPI"
        }
      }

      {
        success: true,
        presets: presets,
        message: "Available viewport presets with their dimensions"
      }
    end

    # Interactive browser methods

    MAX_BROWSER_ACTIONS = 20
    MAX_CONSECUTIVE_SAME_ACTION = 3

    def browser_action_guard!(action_name = nil)
      @browser_action_count ||= 0
      @browser_action_count += 1

      # Check total action limit
      if @browser_action_count > MAX_BROWSER_ACTIONS
        return {
          success: false,
          error: "Action limit reached (#{MAX_BROWSER_ACTIONS} actions). Call stop_browser to end the session, then start_browser to begin a new one.",
          action_count: @browser_action_count
        }
      end

      # Check consecutive same-action limit
      if action_name
        @browser_last_action ||= nil
        @browser_consecutive_count ||= 0

        if action_name == @browser_last_action
          @browser_consecutive_count += 1
        else
          @browser_last_action = action_name
          @browser_consecutive_count = 1
        end

        if @browser_consecutive_count > MAX_CONSECUTIVE_SAME_ACTION
          return {
            success: false,
            error: "Same action '#{action_name}' called #{@browser_consecutive_count} times consecutively. Try a different approach: use browser_screenshot to see the current page, or ask the user which element to interact with.",
            suggestion: "If you cannot find the right element, ask the user for guidance instead of retrying.",
            actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
          }
        end
      end

      nil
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

    def start_browser(url:, headless: true)
      if error = check_selenium_or_error
        return error
      end

      unless url =~ /\A#{URI::regexp(['http', 'https'])}\z/
        return { success: false, error: "Invalid URL format. Please provide a valid HTTP or HTTPS URL." }
      end
      if refusal = browser_address_refusal(url)
        return refusal
      end

      # Reset all counters on new session
      @browser_action_count = 0
      @browser_last_action = nil
      @browser_consecutive_count = 0

      # Normalize headless parameter: LLM may send string "false" which is truthy in Ruby
      headless = headless.to_s != "false"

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

        headless_flag = headless ? "true" : "false"
        started = nil
        kept = false
        # The browser starts on a blank page; the address is opened once
        # the browser is watched (BrowserGuard).
        begin
          started = navigator_result(BrowserOwner.navigator(['--action', 'start', '--managed',
                                                             '--headless', headless_flag]), chat)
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
        started.merge(opened.slice(:screenshot, :page_info, :window))
      end
      # The address is taken only while the browser starts.
      board&.release_slot('url', slot)
      return result unless result[:success]

      placed = Monadic::WorkScreen.browser_opened(chat) if defined?(Monadic::WorkScreen)
      Monadic::Workbench::PagePictures.note(chat, result) if defined?(Monadic::Workbench::PagePictures)

      # Build response
      response = {
        success: true,
        page_info: result[:page_info],
        actions_remaining: MAX_BROWSER_ACTIONS
      }
      response[:work_screen] = Monadic::WorkScreen::FULL_NOTE if placed == :full

      if headless
        response[:message] = "Browser session started in headless mode (max #{MAX_BROWSER_ACTIONS} actions). Screenshots are returned as images."
      else
        response[:message] = "Browser session started (max #{MAX_BROWSER_ACTIONS} actions). Users can watch at: http://localhost:7900"
        response[:novnc_url] = "http://localhost:7900"
        # Where the page is on the desktop the user sees (browser_display.py)
        response[:display] = result[:display] if result[:display]
      end

      attach_screenshot!(response, result)

      response
    end

    # Opens url in the chat's browser on the work screen, as the address
    # bar there does and as open_in_browser does: the browser open in Now
    # goes to it; otherwise a browser is started there. The navigator's
    # result (success, page_info, window), or a refusal; no screenshot is
    # taken.
    def open_page(url)
      @browser_no_picture = true
      chat, = BrowserOwner.current_work
      return browser_state_error(:no_chat) unless chat

      WebAutomation.live_browser?(chat) ? browser_navigate(url: url) : start_browser(url: url)
    end

    # Whether the chat's browser is open in Now on its work screen.
    def self.live_browser?(chat)
      board = Monadic::Workspace::Ids.valid?(:chat, chat) && Monadic::Workbench::Board.existing(chat)
      !!(board && board.snapshot[:items].find do |item|
        item[:kind] == 'browser' && item[:place] == 'current' && item[:status] == 'open'
      end)
    end

    def browser_navigate(url:)
      if limit_error = browser_action_guard!("navigate")
        return limit_error
      end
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

      response = {
        success: true,
        message: "Navigated to #{result.dig(:page_info, :url) || url}",
        page_info: result[:page_info],
        actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
      }

      attach_screenshot!(response, result)

      response
    end

    def browser_click(selector:, description: nil)
      if limit_error = browser_action_guard!("click")
        return limit_error
      end
      if error = check_selenium_or_error
        return error
      end

      result = run_navigator(['--action', 'click', '--selector', selector.to_s])
      return result unless result[:success]

      response = {
        success: true,
        message: "Clicked element: #{description || selector}",
        page_info: result[:page_info],
        actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
      }

      attach_screenshot!(response, result)

      response
    end

    def browser_type(selector:, text:)
      if limit_error = browser_action_guard!("type")
        return limit_error
      end
      if error = check_selenium_or_error
        return error
      end

      result = run_navigator(['--action', 'type', '--selector', selector.to_s, '--text', text.to_s])
      return result unless result[:success]

      response = {
        success: true,
        message: "Typed text into #{selector}",
        page_info: result[:page_info],
        actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
      }

      attach_screenshot!(response, result)

      response
    end

    def browser_screenshot(session: nil, workbench: nil)
      if limit_error = browser_action_guard!("screenshot")
        return limit_error
      end
      if error = check_selenium_or_error
        return error
      end

      result = run_navigator(['--action', 'screenshot'])
      return result unless result[:success]

      response = {
        success: true,
        message: "Screenshot captured.",
        actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
      }

      # Asked for: a copy is kept in the chat's folder, for the user to be
      # shown when they want it.
      view = model_view_of(result[:screenshot])
      kept = keep_captures([result[:screenshot]].compact, session, workbench).first
      if kept && kept != result[:screenshot]
        response[:screenshot] = kept
        response[:work_screen] = CAPTURES_NOTE
      end
      response[:_image] = view || result[:screenshot] if result[:screenshot]
      response[:work_screen] ||= SCREENSHOT_NOTE

      response
    end

    def browser_get_page_info
      if limit_error = browser_action_guard!("get_page_info")
        return limit_error
      end
      if error = check_selenium_or_error
        return error
      end

      result = run_navigator(['--action', 'get_page_info'])
      return result unless result[:success]

      {
        success: true,
        page_info: result[:page_info],
        actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
      }
    end

    def browser_scroll(direction: "down", amount: 500)
      if limit_error = browser_action_guard!("scroll")
        return limit_error
      end
      if error = check_selenium_or_error
        return error
      end

      result = run_navigator(['--action', 'scroll', '--direction', direction.to_s, '--amount', amount.to_i.to_s])
      return result unless result[:success]

      scroll_msg = %w[top bottom].include?(direction) ? "Scrolled to #{direction} of page" : "Scrolled #{direction} by #{amount}px"
      response = {
        success: true,
        message: scroll_msg,
        scroll: result[:scroll],
        page_info: result[:page_info],
        actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
      }

      attach_screenshot!(response, result)

      response
    end

    def browser_press_key(key:, selector: nil)
      if limit_error = browser_action_guard!("press_key")
        return limit_error
      end
      if error = check_selenium_or_error
        return error
      end

      cmd = ['--action', 'press_key', '--key', key.to_s]
      cmd.push('--selector', selector.to_s) if selector

      result = run_navigator(cmd)
      return result unless result[:success]

      response = {
        success: true,
        message: "Pressed key: #{key}#{selector ? " on #{selector}" : ""}",
        page_info: result[:page_info],
        actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
      }

      attach_screenshot!(response, result)

      response
    end

    def browser_select(selector:, value: nil, text: nil)
      unless value || text
        return { success: false, error: "Either 'value' or 'text' parameter is required for browser_select." }
      end

      if limit_error = browser_action_guard!("select")
        return limit_error
      end
      if error = check_selenium_or_error
        return error
      end

      cmd = ['--action', 'select', '--selector', selector.to_s]
      cmd.push('--value', value.to_s) if value
      cmd.push('--text', text.to_s) if text

      result = run_navigator(cmd)
      return result unless result[:success]

      response = {
        success: true,
        message: "Selected option in #{selector}",
        selected: result[:selected],
        page_info: result[:page_info],
        actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
      }

      attach_screenshot!(response, result)

      response
    end

    def browser_back
      if limit_error = browser_action_guard!("back")
        return limit_error
      end
      if error = check_selenium_or_error
        return error
      end

      result = run_navigator(['--action', 'back'])
      return result unless result[:success]

      response = {
        success: true,
        message: "Navigated back",
        page_info: result[:page_info],
        actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
      }

      attach_screenshot!(response, result)

      response
    end

    def browser_forward
      if limit_error = browser_action_guard!("forward")
        return limit_error
      end
      if error = check_selenium_or_error
        return error
      end

      result = run_navigator(['--action', 'forward'])
      return result unless result[:success]

      response = {
        success: true,
        message: "Navigated forward",
        page_info: result[:page_info],
        actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
      }

      attach_screenshot!(response, result)

      response
    end

    def annotate_elements(selectors:)
      if limit_error = browser_action_guard!("annotate_elements")
        return limit_error
      end
      if error = check_selenium_or_error
        return error
      end

      selectors_json = selectors.take(9).to_json
      result = run_navigator(['--action', 'annotate_elements', '--selectors', selectors_json])
      return result unless result[:success]

      response = {
        success: true,
        message: "Annotated #{result[:element_count]} elements with numbered labels.",
        elements: result[:elements],
        actions_remaining: MAX_BROWSER_ACTIONS - @browser_action_count
      }

      attach_screenshot!(response, result)

      response
    end

    def stop_browser
      chat, epoch = BrowserOwner.current_work
      return browser_state_error(:no_chat) unless chat

      BrowserOwner.acting(chat, recovery: true) do
        next browser_state_error(:replaced) if BrowserOwner.replaced?(chat, epoch)

        # Its item goes from the work screen.
        Monadic::Workbench::PagePictures.before_close(chat) if defined?(Monadic::Workbench::PagePictures)
        session_id = BrowserOwner.release(chat, epoch)
        next { success: true, message: "No browser session is open." } unless session_id
        next { success: true, message: "Browser session ended." } if BrowserOwner.close_quietly(session_id)

        { success: false, error: "The browser could not be closed now. It is no longer this conversation's, " \
                                 "and Selenium closes it once it has been unused for a while." }
      end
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
    # gives nothing of it (what it saved is removed). The user's opening
    # takes no screenshot: no one sees it.
    def guarded_navigation(chat, session_id, action_args)
      user = Thread.current[:workbench_opener]
      args = [*action_args, '--managed', '--session-id', session_id]
      args << '--no-picture' if user || @browser_no_picture
      code, result = MonadicSharedTools::BrowserGuard.guarded(chat, session_id, user: !!user) do
        navigator_result(BrowserOwner.navigator(args), chat)
      end
      return result unless code
      return address_error(code) unless result

      discard_captures(result)
      address_error(code).merge(window: result[:window])
    end

    # Removes what a navigator action saved (its screenshots and SVGs).
    def discard_captures(result)
      folder = Monadic::Utils::Environment.shared_volume
      [result[:screenshot], result[:svg_file], *Array(result[:screenshots])].compact.each do |path|
        Monadic::Utils::SharedPathGuard.delete_file!(File.join(folder, path))
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
        nil
      end
    end

    BROWSER_STATE_ERRORS = {
      no_chat: ["browser_no_chat", "The browser tools are used from a chat."],
      none: ["browser_not_started", "No browser session is open. Call start_browser first."],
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

    # The navigator's answer, with the names of what it saved turned into
    # their paths in the chat's capture folder (BrowserOwner.capture_dir).
    def navigator_result(output, chat)
      result = parse_navigator_response(output.to_s)
      %i[screenshot svg_file].each do |key|
        result[key] = BrowserOwner.capture_path(result[key], chat) if result[key]
      end
      result[:screenshots] = Array(result[:screenshots]).filter_map { |name| BrowserOwner.capture_path(name, chat) } if result[:screenshots]
      result
    end

    NAVIGATOR_FAILED = { success: false, error_code: "browser_action_failed",
                         error: "The browser did not answer this action." }.freeze

    # The navigator's JSON answer; a fixed failure for anything else.
    def parse_navigator_response(output)
      json_match = output.match(/\{.+\}/m)
      return NAVIGATOR_FAILED.dup unless json_match

      JSON.parse(json_match[0], symbolize_names: true)
    rescue JSON::ParserError
      NAVIGATOR_FAILED.dup
    end

    # The chat shows no screenshots: the user watches the browser on the
    # work screen.
    SCREENSHOT_NOTE = 'This screenshot is for you to see; the chat does not show it. ' \
                      'The user sees the browser on the work screen.'
    CAPTURES_NOTE = 'The chat does not show these screenshots; they are in the shared folder. ' \
                    'When the user wants to see one, show it with show_on_workbench.'
    CAPTURES_SHOWN_NOTE = 'These screenshots are shown on the work screen beside the chat; the chat does not ' \
                          'show them. In your reply, do not put them in the text.'

    # The screenshot an action took: the model gets it, under a name by
    # which it is removed once read (ToolImageUtils); the chat does not
    # show it, and nothing of it stays in the shared folder.
    def attach_screenshot!(response, result)
      shot = result[:screenshot]
      return unless shot

      Monadic::Utils::ToolImageUtils.sweep_for_model
      response[:_image] = Monadic::Utils::ToolImageUtils.for_model!(shot) || shot
      response[:work_screen] ||= SCREENSHOT_NOTE
    end

    # A copy of a screenshot (a name directly in the shared folder) for the
    # model to see, removed once read; nil when it cannot be made.
    def model_view_of(shot)
      return nil unless Monadic::Utils::ToolImageUtils.tool_image_path?(shot)

      folder = Monadic::Utils::Environment.data_path
      view = File.join(File.dirname(shot), Monadic::Utils::ToolImageUtils.for_model_name).delete_prefix("./")
      Monadic::Utils::ToolImageUtils.sweep_for_model
      Monadic::Utils::SharedPathGuard.copy_file!(File.join(folder, shot), File.join(folder, view))
      view
    rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
      nil
    end

    # Shows captures kept in the chat's folder on the work screen, the
    # first one last so that it is the one in view; true when every one is
    # shown.
    def show_captures(paths, workbench)
      kept = paths.select { |path| path.is_a?(String) && File.basename(path) != path }
      return false if kept.empty? || kept.length != paths.length

      kept.reverse.map { |path| Monadic::Workbench::ChatOutput.show(path, workbench) }.all?
    end

    # Moves screenshots a capture left directly in the shared folder into a
    # run folder of the chat; returns their paths there (the names as they
    # were, without a chat or when one cannot be moved).
    def keep_captures(names, session, workbench)
      return names if names.empty?

      app_name = session.respond_to?(:[]) ? session.dig(:parameters, 'app_name') : nil
      job = Monadic::Workbench::ChatOutput.run_folder(session: session, workbench: workbench,
                                                      app_name: app_name || self.class.name)
      return names unless job

      folder = Monadic::Utils::Environment.data_path
      names.map do |name|
        next name unless Monadic::Utils::ToolImageUtils.tool_image_path?(name)

        kept = File.join(job[:relative], File.basename(name))
        Monadic::Utils::SharedPathGuard.rename_file!(File.join(folder, name), File.join(folder, kept))
        kept
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
        name
      end
    end
  end
end

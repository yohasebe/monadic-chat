# frozen_string_literal: true

require 'async'
require_relative 'cdp'
require_relative 'input'
require_relative 'history'
require_relative 'safeguards'
require_relative 'viewport'
require_relative 'page_info'
require_relative '../utils/public_address'

module Monadic
  module WorkScreen
    # The AI's steps on a chat's browser beside opening an address: pressing
    # a link or a button by its text, scrolling, and a step in the browser's
    # own history. Each runs on a CDP connection of its own (as Snapshot),
    # attached to the window the tools act on, in a reactor of its own on
    # the calling thread; the binding is checked before attaching, once
    # attached and before an input is sent.
    #
    # The page's links and buttons are read by CONTROLS, a script that takes
    # no arguments, in a world of its own beside the page's
    # (Page.createIsolatedWorld): the expression is EXPRESSION and nothing
    # else, so nothing the model or the page writes goes into what runs.
    # The text the model gives is matched on the server (Matching), exactly
    # after normalising both sides.
    #
    # Only METHODS are sent, with exactly the parameters PARAMS lists and
    # the values checked! allows (Cdp#command takes any method, so the limit
    # is kept here). No keyboard input is among them. A history step goes
    # through History, with its own list.
    #
    # Failures are fixed codes (FAILURES), never the browser's words, nor a
    # page's text or address. Nothing a page answers is logged.
    module PageControls
      class Refused < StandardError
        def initialize(msg = 'not a command the AI browser tools send')
          super
        end
      end

      # A step that did not happen: code is one of FAILURES.
      class Failed < StandardError
        attr_reader :code

        def initialize(code)
          @code = code
          super(code)
        end
      end

      ATTACH = 'Target.attachToTarget'
      INFO = 'Target.getTargetInfo'
      DETACH = 'Target.detachFromTarget'
      ENABLE = 'Page.enable'
      FRAMES = 'Page.getFrameTree'
      METRICS = 'Page.getLayoutMetrics'
      WORLD = 'Page.createIsolatedWorld'
      EVALUATE = 'Runtime.evaluate'
      DOWNLOADS = 'Browser.setDownloadBehavior'
      CHOOSER = 'Page.setInterceptFileChooserDialog'
      DIALOG = 'Page.handleJavaScriptDialog'
      MOUSE = Input::MOUSE
      METHODS = [ATTACH, INFO, DETACH, ENABLE, FRAMES, METRICS, WORLD, EVALUATE, DOWNLOADS, CHOOSER, DIALOG,
                 MOUSE].freeze
      PARAMS = {
        ATTACH => %i[targetId flatten],
        INFO => %i[targetId],
        DETACH => %i[sessionId],
        ENABLE => [],
        FRAMES => [],
        METRICS => [],
        WORLD => %i[frameId worldName grantUniveralAccess],
        EVALUATE => %i[expression contextId returnByValue awaitPromise silent timeout],
        DOWNLOADS => %i[behavior],
        CHOOSER => %i[enabled cancel],
        DIALOG => %i[accept]
      }.freeze
      # The parameters of each kind of mouse event sent.
      MOUSE_PARAMS = {
        'mouseMoved' => %i[type x y modifiers button buttons clickCount],
        'mousePressed' => %i[type x y modifiers button buttons clickCount],
        'mouseReleased' => %i[type x y modifiers button buttons clickCount],
        'mouseWheel' => %i[type x y modifiers deltaX deltaY]
      }.freeze
      # Sent to the browser, not to the page (no session).
      BROWSER_LEVEL = [ATTACH, INFO, DETACH, DOWNLOADS].freeze
      WORLD_NAME = 'monadic-work-screen-controls'

      FAILURES = %w[browser_unavailable page_timeout not_found ambiguous page_changed not_pressable
                    history_end history_blocked].freeze

      # Controls read at most, and the limits of what each may say.
      CONTROLS_LIMIT = 300
      TEXT_CHARS = 200
      HREF_CHARS = 2000
      # Candidates the model is shown.
      CANDIDATES = 10
      # Pixels a control's centre may move between the reading it was found
      # in and the one just before it is pressed.
      DRIFT = 8
      # Seconds: a command, the connection, what is kept for closing, a
      # step's limit, and the wait after a press or a history step (for a
      # navigation to begin, and for it to end).
      COMMAND_LIMIT = 5
      CLEANUP = 3
      STEP_LIMIT = 25
      QUIET = 1.5
      LOAD_LIMIT = 10
      # Milliseconds the script may take.
      EVALUATE_LIMIT = 1000
      # Wheel events a scroll to the top or the bottom sends at most, and
      # the seconds the page is given to move after each.
      WHEELS = 10
      SCROLL_PAUSE = 0.15
      AMOUNTS = { 'page' => 0.9, 'half' => 0.5 }.freeze
      DIRECTIONS = %w[down up top bottom].freeze

      # The script: the links and buttons visible in the viewport, in
      # document order (main frame only). For each, kind (link: an a or
      # area with an address; button: any other), its text (cut to
      # TEXT_CHARS), its visible box in the viewport's CSS pixels, and for
      # a link its address (resolved), whether it opens a new window and
      # whether it downloads.
      CONTROLS = <<~JS.gsub(/\s*\n\s*/, ' ').strip.freeze
        (function () {
          var vw = window.innerWidth, vh = window.innerHeight;
          var found = document.querySelectorAll('a[href], area[href], button, input[type=submit], input[type=button], input[type=reset], input[type=image], summary, [role=button], [role=link]');
          var out = [];
          for (var i = 0; i < found.length && out.length < #{CONTROLS_LIMIT}; i++) {
            var el = found[i];
            if (el.disabled) continue;
            if (!el.getClientRects().length) continue;
            var r = el.getBoundingClientRect();
            var left = Math.max(r.left, 0), top = Math.max(r.top, 0);
            var right = Math.min(r.right, vw), bottom = Math.min(r.bottom, vh);
            if (right - left < 1 || bottom - top < 1) continue;
            var style = getComputedStyle(el);
            if (style.visibility !== 'visible' || parseFloat(style.opacity) === 0) continue;
            var hit = document.elementFromPoint((left + right) / 2, (top + bottom) / 2);
            if (!hit || (hit !== el && !el.contains(hit))) continue;
            var img = el.querySelector ? el.querySelector('img[alt]') : null;
            var text = (el.innerText || '').trim() || el.getAttribute('aria-label') || (typeof el.value === 'string' ? el.value : '') || (img ? img.getAttribute('alt') : '') || el.getAttribute('title') || '';
            text = String(text).replace(/\\s+/g, ' ').trim().slice(0, #{TEXT_CHARS});
            if (!text) continue;
            var entry = { text: text, x: left, y: top, w: right - left, h: bottom - top };
            if ((el.tagName === 'A' || el.tagName === 'AREA') && el.href) {
              entry.kind = 'link';
              entry.href = String(el.href).slice(0, #{HREF_CHARS});
              entry.newWindow = String(el.target || '').toLowerCase() === '_blank';
              entry.download = el.hasAttribute('download');
            } else {
              entry.kind = 'button';
            }
            out.push(entry);
          }
          return { view: { w: vw, h: vh }, controls: out };
        })
      JS
      EXPRESSION = "#{CONTROLS}()".freeze

      # What CONTROLS gave of one control. kind: what the AI may do with it
      # (Matching.kind_of): 'link' (a plain navigation to a web address) or
      # 'button' (anything else).
      Control = Struct.new(:kind, :text, :x, :y, :w, :h, :href, :new_window, :download, keyword_init: true) do
        def center
          [(x + (w / 2.0)).floor, (y + (h / 2.0)).floor]
        end
      end
      Reading = Struct.new(:width, :height, :controls)

      module_function

      # Raises Refused unless method is one of METHODS with exactly its own
      # parameters, of the values allowed. world: the context id of the
      # isolated world made on this connection (an expression runs there
      # only).
      def checked!(method, params, world: nil)
        raise Refused unless METHODS.include?(method) && params.is_a?(Hash)
        return mouse_checked!(params) if method == MOUSE
        raise Refused unless params.keys.sort == PARAMS.fetch(method).sort

        case method
        when WORLD
          raise Refused unless params[:worldName] == WORLD_NAME && params[:grantUniveralAccess] == false &&
                               params[:frameId].is_a?(String)
        when EVALUATE
          raise Refused unless params[:expression].is_a?(String) && params[:expression] == EXPRESSION
          raise Refused unless world.is_a?(Integer) && params[:contextId].is_a?(Integer) && params[:contextId] == world
          raise Refused unless params[:returnByValue] == true && params[:awaitPromise] == false
        when DOWNLOADS
          raise Refused unless params[:behavior] == 'deny'
        when CHOOSER
          raise Refused unless params[:enabled] == true && params[:cancel] == true
        when DIALOG
          raise Refused unless [true, false].include?(params[:accept])
        when ATTACH
          raise Refused unless params[:flatten] == true
        end
        true
      end

      def mouse_checked!(params)
        keys = MOUSE_PARAMS[params[:type]]
        raise Refused unless keys && params.keys.sort == keys.sort
        raise Refused unless finite?(params[:x]) && finite?(params[:y])
        if params[:type] == 'mouseWheel'
          raise Refused unless [params[:deltaX], params[:deltaY]].all? { |d| finite?(d) && d.abs <= Input::WHEEL_LIMIT }
        else
          raise Refused unless params[:button] == 'left' && params[:clickCount] == 1
        end
        Input.checked!(MOUSE, params)
      rescue Input::Refused
        raise Refused
      end

      def finite?(value)
        value.is_a?(Numeric) && value.to_f.finite?
      end

      def clock
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      # Opens a connection to binding's browser, attaches to its window and
      # yields a Page; detaches and closes however it ends. Raises Failed.
      # connector: (url, connect_limit, close_by) → a Cdp.
      def with_page(binding, connector: ->(url, limit, close_by) { Cdp.open(url, connect_limit: limit, close_by: close_by) })
        deadline = clock + STEP_LIMIT
        Sync do
          page = nil
          begin
            holds!(binding)
            cdp = begin
              connector.call(WorkScreen.cdp_url(binding.session), [Cdp::CONNECT_LIMIT, STEP_LIMIT].min, deadline + CLEANUP)
            rescue Cdp::Error
              raise Failed, 'browser_unavailable'
            end
            page = Page.new(cdp, binding, deadline)
            page.attach!
            yield page
          ensure
            page&.close
          end
        end
      end

      # Raises Failed unless binding still holds.
      def holds!(binding)
        raise Failed, 'browser_unavailable' if binding.broken
      end

      # One attachment to the window of a binding, on cdp.
      class Page
        attr_reader :cdp, :target, :binding, :world, :main_frame, :sent

        def initialize(cdp, binding, deadline)
          @cdp = cdp
          @binding = binding
          @deadline = deadline
          @target = nil
          @world = nil
          @main_frame = nil
        end

        # The only place a command of these steps is sent.
        def command(method, params)
          PageControls.checked!(method, params, world: @world)
          left = @deadline - PageControls.clock
          raise Failed, 'page_timeout' unless left.positive?

          session = BROWSER_LEVEL.include?(method) ? nil : @target
          @cdp.command(method, params, session_id: session, timeout: [left, COMMAND_LIMIT].min)
        rescue Cdp::Timeout
          raise Failed, 'page_timeout'
        rescue Cdp::Error
          raise Failed, 'browser_unavailable'
        end

        def attach!
          @target = command(ATTACH, { targetId: @binding.window, flatten: true })['sessionId']
          raise Failed, 'browser_unavailable' unless @target.is_a?(String)

          PageControls.holds!(@binding)
          command(ENABLE, {})
          frame = command(FRAMES, {}).dig('frameTree', 'frame')
          raise Failed, 'browser_unavailable' unless frame.is_a?(Hash) && frame['id'].is_a?(String)

          @main_frame = frame['id']
          @document = frame['loaderId'].is_a?(String) ? frame['loaderId'] : nil
        end

        # The document loaded in the window when the page was attached, as
        # the browser names it (another after a move or a reload), or nil.
        attr_reader :document

        def close
          return unless @cdp

          begin
            command(DETACH, { sessionId: @target }) if @target && (@deadline + CLEANUP - PageControls.clock).positive?
          rescue Failed, Refused
            nil
          ensure
            @cdp.close(limit: CLEANUP)
          end
        end

        # The page's address and title, as the browser says them: [url, title].
        def info
          found = command(INFO, { targetId: @binding.window })['targetInfo']
          found.is_a?(Hash) ? [found['url'].to_s, found['title'].to_s] : ['', '']
        end

        # What CONTROLS reads now: a Reading (no controls when the answer is
        # not of the shape it gives).
        def read
          @world = make_world
          result = command(EVALUATE, { expression: EXPRESSION, contextId: @world, returnByValue: true,
                                       awaitPromise: false, silent: true, timeout: EVALUATE_LIMIT })
          Matching.reading(result)
        end

        def make_world
          result = command(WORLD, { frameId: @main_frame, worldName: WORLD_NAME, grantUniveralAccess: false })
          id = result['executionContextId']
          raise Failed, 'browser_unavailable' unless id.is_a?(Integer)

          id
        end

        # Downloads denied and the file chooser closed, before every press.
        def safeguard!
          command(DOWNLOADS, { behavior: 'deny' })
          command(CHOOSER, { enabled: true, cancel: true })
        end

        # Presses at (x, y) of the viewport: moved, pressed, released.
        def click(x, y)
          PageControls.holds!(@binding)
          base = { x: x, y: y, modifiers: 0, button: 'left', clickCount: 1 }
          command(MOUSE, base.merge(type: 'mouseMoved', buttons: 0))
          command(MOUSE, base.merge(type: 'mousePressed', buttons: 1))
          command(MOUSE, base.merge(type: 'mouseReleased', buttons: 0))
        end

        def wheel(x, y, delta)
          PageControls.holds!(@binding)
          command(MOUSE, { type: 'mouseWheel', x: x, y: y, modifiers: 0, deltaX: 0,
                           deltaY: delta.clamp(-Input::WHEEL_LIMIT, Input::WHEEL_LIMIT) })
        end

        def scroll_position
          Viewport.scroll(command(METRICS, {}))
        end

        def viewport
          Viewport.read(command(METRICS, {}))
        end

        # After a press or a history step: waits for the main frame to go
        # to another page (at most LOAD_LIMIT seconds), or QUIET seconds
        # when nothing begins. A dialog that opens is closed: an alert
        # accepted, any other (confirm, prompt, beforeunload) dismissed.
        # { navigated:, dialog: }.
        def settle_page
          started = false
          navigated = false
          dialog = false
          until_quiet = PageControls.clock + QUIET
          until_load = PageControls.clock + LOAD_LIMIT
          loop do
            now = PageControls.clock
            limit = started ? until_load : until_quiet
            break if now >= limit || now >= @deadline

            event = @cdp.next_event([limit, @deadline].min - now)
            break if event.nil? && @cdp.closed?
            next unless event.is_a?(Hash) && event['sessionId'] == @target

            params = event['params'].is_a?(Hash) ? event['params'] : {}
            case event['method']
            when 'Page.javascriptDialogOpening'
              dialog = true
              command(DIALOG, { accept: params['type'] == 'alert' })
            when 'Page.frameStartedLoading', 'Page.frameRequestedNavigation'
              started = true if params['frameId'] == @main_frame
            when 'Page.frameNavigated'
              frame = params['frame']
              if frame.is_a?(Hash) && frame['parentId'].nil?
                started = true
                navigated = true
              end
            when 'Page.loadEventFired'
              break if started
            when 'Page.frameStoppedLoading'
              break if started && params['frameId'] == @main_frame
            end
          end
          { navigated: navigated, dialog: dialog }
        end
      end

      # What the server makes of CONTROLS's answer and of the text the
      # model gives.
      module Matching
        KINDS = %w[link button].freeze
        ENTRY_KEYS = %w[text x y w h kind href newWindow download].freeze

        module_function

        # Text as it is compared: NFKC, white space collapsed and trimmed,
        # case-folded.
        def normalize(text)
          text.to_s.encode('UTF-8', invalid: :replace, undef: :replace).unicode_normalize(:nfkc)
              .gsub(/[[:space:]]+/, ' ').strip.downcase(:fold)
        end

        # A Reading of the evaluate result, or one with no controls when it
        # is not of the shape CONTROLS gives.
        def reading(result)
          value = result.is_a?(Hash) && !result.key?('exceptionDetails') ? result.dig('result', 'value') : nil
          view = value.is_a?(Hash) ? value['view'] : nil
          entries = value.is_a?(Hash) ? value['controls'] : nil
          width = view.is_a?(Hash) ? view['w'] : nil
          height = view.is_a?(Hash) ? view['h'] : nil
          unless positive?(width) && positive?(height) && entries.is_a?(Array) && entries.size <= CONTROLS_LIMIT
            return Reading.new(1, 1, [])
          end

          controls = entries.map { |entry| control(entry) }
          controls = [] if controls.any?(&:nil?)
          Reading.new(width, height, controls)
        end

        def control(entry)
          return nil unless entry.is_a?(Hash) && (entry.keys - ENTRY_KEYS).empty?

          text, kind = entry.values_at('text', 'kind')
          return nil unless text.is_a?(String) && !text.empty? && text.length <= TEXT_CHARS && KINDS.include?(kind)

          box = entry.values_at('x', 'y', 'w', 'h')
          return nil unless box.all? { |v| PageControls.finite?(v) } && box[2].positive? && box[3].positive?

          href = entry['href']
          return nil unless href.nil? || (href.is_a?(String) && href.length <= HREF_CHARS)
          return nil unless [entry['newWindow'], entry['download']].all? { |v| v.nil? || v == true || v == false }

          Control.new(kind: kind_of(kind, href, entry['download'] == true), text: text, x: box[0], y: box[1],
                      w: box[2], h: box[3], href: kind == 'link' ? href : nil,
                      new_window: entry['newWindow'] == true, download: entry['download'] == true)
        end

        # A link is a plain navigation (the AI presses it freely) only when
        # it goes to an http(s) address and downloads nothing; any other is
        # a button (pressed only with the user's agreement), but for an
        # address of another scheme that is not a script (mailto:, file:,
        # data:...), which is not pressed at all.
        def kind_of(kind, href, download)
          return 'button' unless kind == 'link'

          scheme = Monadic::WorkScreen::Safeguards.scheme(href)
          return 'link' if Safeguards::SCHEMES.include?(scheme) && !download
          return 'button' if scheme == 'javascript' || download

          'other'
        end

        def positive?(value)
          PageControls.finite?(value) && value.positive?
        end

        # The controls whose text is text (normalised, exactly) and, when
        # kind is given, of that kind, in document order.
        def matches(controls, text, kind = nil)
          wanted = normalize(text)
          controls.select { |c| normalize(c.text) == wanted && (kind.nil? || c.kind == kind || (kind == 'link' && c.kind == 'other')) }
        end

        # The one control text names: [control, occurrence], or raises
        # Failed ('not_found', 'ambiguous'). occurrence: the n-th of the
        # matches (1-based). Without it, several matches are one control
        # when they are all links to the same address.
        def resolve(controls, text, kind: nil, occurrence: nil)
          found = matches(controls, text, kind)
          raise Failed, 'not_found' if found.empty?

          if occurrence
            raise Failed, 'not_found' unless occurrence.is_a?(Integer) && occurrence.between?(1, found.size)

            return [found[occurrence - 1], occurrence]
          end
          return [found.first, 1] if found.size == 1
          if found.all? { |c| c.kind == 'link' && c.href && c.href == found.first.href }
            return [found.first, 1]
          end

          raise Failed, 'ambiguous'
        end

        # What the model is shown of the controls (data, not instructions):
        # at most CANDIDATES, those that match text (ambiguous) or that
        # contain it or are contained in it, then the first ones; each with
        # its text, kind, its occurrence among those of the same text and
        # kind, and where it is in the view. No addresses or boxes.
        def candidates(reading, text = nil)
          wanted = normalize(text)
          near = reading.controls.select do |c|
            have = normalize(c.text)
            !wanted.empty? && (have.include?(wanted) || wanted.include?(have))
          end
          chosen = (near + reading.controls).uniq.first(CANDIDATES)
          chosen.map do |c|
            same = reading.controls.select { |o| o.kind == c.kind && normalize(o.text) == normalize(c.text) }
            { text: c.text[0, TEXT_CHARS], kind: c.kind == 'other' ? 'link' : c.kind,
              occurrence: same.index(c) + 1, position: position(c, reading.height) }
          end
        end

        def position(control, height)
          _, y = control.center
          return 'top' if y < height / 3.0
          return 'middle' if y < height * 2 / 3.0

          'bottom'
        end

        # The control of reading that is the one found before (the same
        # kind, text and occurrence), with its centre within DRIFT pixels
        # of before's; raises Failed('page_changed') otherwise.
        def again(reading, before, occurrence)
          same = matches(reading.controls, before.text).select { |c| c.kind == before.kind }
          now = same[occurrence - 1]
          raise Failed, 'page_changed' unless now

          bx, by = before.center
          nx, ny = now.center
          raise Failed, 'page_changed' if (bx - nx).abs > DRIFT || (by - ny).abs > DRIFT

          now
        end

        # The point pressed: the control's centre, within the viewport.
        def point(control, reading)
          x, y = control.center
          [x.clamp(0, [reading.width.floor - 1, 0].max), y.clamp(0, [reading.height.floor - 1, 0].max)]
        end
      end
    end
  end
end

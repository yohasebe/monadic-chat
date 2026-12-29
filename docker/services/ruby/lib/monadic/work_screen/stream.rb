# frozen_string_literal: true

require 'json'
require 'async'
require 'async/queue'
require_relative 'tokens'
require_relative 'cdp'
require_relative 'browser_binding'
require_relative 'viewport'
require_relative 'input'
require_relative 'relay'
require_relative 'history'
require_relative 'cursor'
require_relative 'safeguards'
require_relative 'page_info'
require_relative 'components'
require_relative 'freeze'
require_relative '../shared_tools/browser_guard'
require_relative '../shared_tools/browser_owner'
require_relative '../workspace/chats'
require_relative '../workbench/browser_marks'

module Monadic
  module WorkScreen
    # One work screen socket: the page of a tab watches its chat's browser.
    #
    # The page first shows its pass (Tokens); nothing is sent before that.
    # A tab has one work screen socket at a time: a newer one closes the
    # older. On subscribe the stream is bound to the tab's live connection,
    # the chat it is in then, the chat's epoch, the browser instance the
    # page selected (a subscribe names it; another browser of the chat is
    # not shown in its place) and the window the tools act on, and is checked against them again every
    # CHECK seconds and before each frame. When only the window changed, the
    # same browser is shown again on its new window (or waited for while the
    # window is not known); any other change ends the stream, with the
    # reason. A new subscribe binds afresh.
    #
    # Frames: the page gets at most one frame it has not drawn
    # (frame-consumed), no more than one per INTERVAL, always the newest.
    # What is sent to the page is written by a task of its own, so a page
    # that does not read cannot hold up the checks; a write that does not
    # finish within WRITE_LIMIT, or too many waiting, closes the socket. A
    # frame or a live state still waiting is dropped once its stream has
    # stopped or its binding no longer holds.
    #
    # Operation (only while BrowserOperator is enabled): the page sends the
    # user's inputs on a frame it drew (stream, n). The first one that
    # starts something (a press, a wheel turn, a key, text) claims the
    # chat's browser for this stream (BrowserOperator.claim); inputs go to
    # the same target through a Relay, only while the claim holds, the
    # binding holds and the frame is one the page may still act on
    # (input_stale otherwise). A step Back or Forward (history) is taken as
    # an input is, on a frame drawn, and goes through the same relay to
    # History; the page is told whether a step either way may be taken
    # (history: two booleans), whether the main frame is loading
    # (loading), and where the viewport is down the page (scroll: three
    # numbers, read with Page.getLayoutMetrics at most every SCROLL_GAP,
    # after a navigation, an input or a frame scrolled otherwise, and every
    # SCROLL_CHECK), and, while the user operates it and hovers, the
    # pointer's shape there (cursor: one of Cursor::KEYWORDS, read at most
    # every CURSOR_GAP at the newest place), and the address its main frame
    # shows (address: the user's own address bar; PageInfo.href, also kept
    # on the board to open the page again), nothing else of the browser's
    # history or page. A hover is not counted as the user's operation. The operation ends when the user ends it, a
    # reply of the chat begins or a tool reserves the browser, the input
    # fails, or the stream stops: what was pressed is let go on the same
    # target first, then BrowserOperator is told. While the browser may be
    # operated it is kept to what the tools may do (Safeguards), and a
    # JavaScript dialog is shown on the page and answered by the user (OK,
    # with the text typed for a prompt, or Cancel). It is dismissed after
    # DIALOG_LIMIT, when a reply begins or a tool reserves the browser, or
    # when the stream stops (an alert is accepted). Refusals name a fixed
    # reason; nothing typed, and no word of the browser's, is logged or sent
    # back.
    #
    # Marking (freeze): the page may freeze a frame it drew (stream, n) to
    # mark parts of it, while the page is not loading, no reply of the chat
    # runs, no dialog is open and the browser shows no page on an address
    # that is not public (the page is told whether it does: local). The frame is the stream's own (one of the
    # last SENT_KEPT it sent, never one from the page), held in Freeze for
    # the tab with the page's address and title as the browser says them
    # then. While it is held no frame is sent and no input is taken; it is
    # let go when the page goes back to live (resume), the stream stops, a
    # reply begins, or the tab's next message takes it, and the page is
    # told when it went otherwise than by its own resume.
    class Stream
      AUTH_LIMIT = 5
      # Bytes of the first message, which shows the page's token.
      AUTH_BYTES = 256
      INTERVAL = 0.125
      CHECK = 0.5
      # Seconds an application's window may be gone before its owner says so.
      APP_GONE = 3
      # Times in a row the connection to an application that goes on is made
      # again, each within LOST_GAP seconds of the one before.
      LOST_LIMIT = 3
      LOST_GAP = 60
      CONSUME_LIMIT = 15
      WRITE_LIMIT = 10
      OUTBOX_LIMIT = 8
      # Seconds a stopped stream gets to close its CDP connection.
      STOP_LIMIT = 5
      INBOUND_LIMIT = 8 * 1024
      # Base64 characters of one frame.
      FRAME_LIMIT = 2_000_000
      MAX_WIDTH = 1280
      MAX_HEIGHT = 900
      # Drawn frames the page may act on: the newest, and the ones sent
      # within TRANSFORM_AGE (as many as are sent in that time are kept).
      TRANSFORM_AGE = 10
      TRANSFORMS = (TRANSFORM_AGE / INTERVAL).ceil
      # Seconds a JavaScript dialog stays open, and characters of its text
      # shown.
      DIALOG_LIMIT = 30
      DIALOG_CHARS = 200
      DIALOG_KINDS = %w[alert confirm prompt beforeunload].freeze
      # Seconds after an input during which the page's address and title
      # are read for the agent's notice.
      PAGE_WATCH = 5
      # Seconds a refusal for the same reason is not sent again.
      REFUSAL_GAP = 0.5
      # Seconds between reads of where the page is scrolled, at the least
      # and at the most.
      SCROLL_GAP = 0.25
      SCROLL_CHECK = 2
      # Seconds between reads of the pointer's shape.
      CURSOR_GAP = 0.1
      # Frames sent that a freeze may name (the one drawn, and the one that
      # may be on its way).
      SENT_KEPT = 2

      # The stream the page may operate: its binding, number, CDP connection
      # and target, the relay, and whether the browser took the safeguards.
      Live = Struct.new(:binding, :stream, :cdp, :target, :relay, :operable)

      Binding = BrowserBinding

      @viewers = {}
      @viewers_lock = Mutex.new

      # The tab's work screen socket is now stream; the one before it is
      # closed.
      def self.claim(tab, stream)
        previous = @viewers_lock.synchronize do
          old = @viewers[tab]
          @viewers[tab] = stream
          old
        end
        previous&.close unless previous.equal?(stream)
      end

      def self.leave(tab, stream)
        @viewers_lock.synchronize { @viewers.delete(tab) if @viewers[tab].equal?(stream) }
      end

      # For tests.
      def self.reset!
        @viewers_lock.synchronize { @viewers.clear }
      end

      def initialize(socket, connector: ->(url) { Cdp.open(url) }, cdp_url: WorkScreen.method(:cdp_url))
        @socket = socket
        @connector = connector
        @cdp_url = cdp_url
        @stream = 0
        @frame = 0
        @task = nil
        @current = nil
        @outstanding = nil
        @outbox = Async::Queue.new
        @broken = false
        @live = nil
        @op = nil
        @dialog = nil
        @dialogs = 0
        @refused = {}
        @shown = nil
        @sent_frames = {}
        @frozen = nil
      end

      def run
        @writer = Async { write_all }
        @grant = authenticate
        return unless @grant

        self.class.claim(@grant.tab, self)
        while (message = read_message)
          case message['type']
          when 'subscribe' then start_stream(message['browser'])
          when 'unsubscribe' then stop_stream(notify: 'idle')
          when 'frame-consumed' then consumed(message)
          when 'mouse', 'wheel', 'key', 'text', 'history' then input(message)
          when 'operation-end' then user_ends(message)
          when 'dialog-answer' then dialog_answer(message)
          when 'freeze' then freeze(message)
          when 'components' then components(message)
          when 'resume' then resume(message)
          else break # a second auth
          end
        end
      ensure
        stop_stream
        let_go_frozen
        self.class.leave(@grant.tab, self) if @grant
        @writer&.stop
      end

      # Ends this socket (a newer one took the tab, or the page does not read).
      def close
        @broken = true
        @socket.close
      end

      private

      def authenticate
        message = parse(@socket.read_first(limit: AUTH_BYTES, seconds: AUTH_LIMIT))
        message && message['type'] == 'auth' ? Tokens.redeem(message['token']) : nil
      end

      # The next message the page sent, or nil when the socket closed or the
      # page sent something that is not one of its messages.
      def read_message
        text = @socket.read
        return nil if text.nil? || text.bytesize > INBOUND_LIMIT

        parse(text)
      end

      def parse(text)
        return nil unless text

        message = JSON.parse(text)
        return nil unless message.is_a?(Hash) && valid?(message)

        message
      rescue JSON::ParserError
        nil
      end

      FIELDS = {
        'auth' => %w[token],
        'subscribe' => %w[browser],
        'unsubscribe' => [],
        'frame-consumed' => %w[stream n],
        'mouse' => %w[stream n action x y clicks modifiers buttons],
        'wheel' => %w[stream n x y dx dy modifiers],
        'key' => %w[stream n action key modifiers],
        'text' => %w[stream n text],
        'history' => %w[stream n direction],
        'operation-end' => %w[stream],
        'dialog-answer' => %w[stream id accept text],
        'freeze' => %w[stream n ask],
        'components' => %w[stream ask n marks],
        'resume' => %w[stream]
      }.freeze

      # Only the page's messages, each with exactly its own fields.
      def valid?(message)
        fields = FIELDS[message['type']]
        return false unless fields && message.keys.sort == (['type'] + fields).sort
        return false unless (fields & %w[stream n ask]).all? { |k| count?(message[k]) }

        case message['type']
        when 'auth' then message['token'].is_a?(String)
        when 'subscribe' then message['browser'].is_a?(Integer) && message['browser'].between?(1, 2**31)
        when 'mouse'
          %w[down move up].include?(message['action']) && place?(message) && modifiers?(message['modifiers']) &&
            message['clicks'].is_a?(Integer) && Input::CLICKS.cover?(message['clicks']) && buttons?(message)
        when 'wheel'
          place?(message) && modifiers?(message['modifiers']) && message.values_at('dx', 'dy').all? { |v| Input.finite?(v) }
        when 'key'
          %w[down up].include?(message['action']) && Input::KEYS.key?(message['key']) && modifiers?(message['modifiers'])
        when 'text' then message['text'].is_a?(String)
        when 'history' then History::DIRECTIONS.key?(message['direction'])
        when 'dialog-answer'
          count?(message['id']) && [true, false].include?(message['accept']) && message['text'].is_a?(String) &&
            message['text'].length <= Input::TEXT_CHARS
        when 'components' then message['marks'].is_a?(Array)
        else true
        end
      end

      # The button held: pressed on a press, let go on a release, either on
      # a move (none: a hover).
      def buttons?(message)
        case message['action']
        when 'down' then message['buttons'] == 1
        when 'up' then message['buttons'].is_a?(Integer) && message['buttons'].zero?
        else [0, 1].include?(message['buttons'])
        end
      end

      def count?(value)
        value.is_a?(Integer) && value.between?(0, 2**31)
      end

      # A place on the drawn frame, as fractions of it.
      def place?(message)
        message.values_at('x', 'y').all? { |v| Input.finite?(v) && v.between?(0, 1) }
      end

      def modifiers?(value)
        value.is_a?(Integer) && value.between?(0, 15) && (value & ~Input::MODIFIERS).zero?
      end

      def consumed(message)
        return unless @outstanding && message['stream'] == @stream && message['n'] == @outstanding

        @outstanding = nil
      end

      # instance: the browser the page selected.
      def start_stream(instance)
        stop_stream
        unless WorkScreen.available?
          send_state('ended', reason: 'unavailable')
          return
        end
        binding = bind
        return send_state('waiting', reason: 'no_browser') unless binding
        # The chat's browser is another one now: the one selected closed.
        return send_state('ended', reason: 'browser_closed', browser: instance) unless binding.instance == instance

        @task = Async { watch(binding) }
      end

      # Stops the stream and waits (STOP_LIMIT at most) until its CDP
      # connection is closed, so the next one does not overlap it.
      def stop_stream(notify: nil)
        task = @task
        @task = nil
        @outstanding = nil
        if task
          task.stop
          begin
            Async::Task.current.with_timeout(STOP_LIMIT) { task.wait }
          rescue StandardError
            nil
          end
        end
        send_state(notify) if notify
      end

      # The chat's browser as the tab's live connection sees it now, or nil.
      # Its window may not be known yet.
      def bind
        return nil unless WebSocketHelper.live_generation(@grant.tab) == @grant.generation

        session = WebSocketHelper.live_session(@grant.tab)
        chat = session && session[Monadic::Workspace::Chats::SESSION_KEY]
        view = chat && MonadicSharedTools::BrowserOwner.view(chat)
        return nil unless view

        Binding.of(view, @grant.tab, @grant.generation)
      end

      # Why binding no longer holds (:connection, :chat, :replaced,
      # :browser_closed, or :window when only what it shows changed), or nil.
      def check(binding, view = MonadicSharedTools::BrowserOwner.view(binding.chat))
        binding.broken(view)
      end

      # Shows the browser while the binding holds. When only what it shows
      # changed, the same browser is shown on its window of then.
      def watch(binding)
        lost = 0
        loop do
          began = clock
          reason = binding.window ? stream_once(binding) : await_window(binding)
          reason = after_application(binding) if reason == :browser_gone && binding.app
          # The application goes on: only this connection to it was lost.
          if reason == :browser_gone && binding.app&.alive?
            lost = clock - began > LOST_GAP ? 1 : lost + 1
            next if lost <= LOST_LIMIT
          end
          if reason == :window
            view = MonadicSharedTools::BrowserOwner.view(binding.chat)
            reason = check(binding, view) || :browser_gone
            if reason == :window
              binding = Binding.of(view, binding.tab, binding.generation)
              next
            end
          end

          send_state('ended', reason: reason.to_s, binding: binding)
          # The browser may have closed without a close here (Selenium was
          # restarted): the chat stops holding it once Selenium says so.
          MonadicSharedTools::BrowserOwner.confirm_gone_later(binding.chat, binding.session) if reason == :browser_gone
          break unless reason == :browser_gone && binding.app

          # What it shows next is shown again, once it is another.
          sleep CHECK until (reason = check(binding))
          break unless reason == :window

          binding = Binding.of(MonadicSharedTools::BrowserOwner.view(binding.chat) || break, binding.tab, binding.generation)
          lost = 0
        end
      end

      # The window of an application is gone: why, as the browser's owner
      # learns of it (the application was closed, or another took its
      # place), or :browser_gone when it says nothing within APP_GONE.
      def after_application(binding)
        by = clock + APP_GONE
        until (reason = check(binding))
          return :browser_gone if clock >= by

          sleep INTERVAL
        end
        reason
      end

      # The browser is the chat's, but the window its tools act on is not
      # known: nothing is shown until it is.
      def await_window(binding)
        send_state('waiting', reason: 'no_window', binding: binding)
        loop do
          reason = check(binding)
          return reason if reason

          sleep CHECK
        end
      end

      def stream_once(binding)
        @stream += 1
        stream = @current = @stream
        @outstanding = nil
        @transforms = {}
        @nav = 0
        @loading = false
        @main_frame = nil
        @scroll = nil
        @scroll_due = true
        @scroll_at = nil
        @scroll_offset = nil
        @cursor = nil
        @cursor_point = nil
        @cursor_at = nil
        @cursor_world = nil
        @sent_frames = {}
        @local = false
        @newer = false
        cdp = @connector.call(@cdp_url.call(binding.session))
        target = cdp.command('Target.attachToTarget', { targetId: binding.window, flatten: true })['sessionId']
        reason = check(binding)
        return reason if reason

        @shown = { binding: binding, stream: stream, cdp: cdp, target: target }

        live = operable(binding, stream, cdp, target)
        send_state('live', binding: binding, stream: stream)
        address_later(cdp, binding, stream)
        history_later(live) if live&.operable
        latest, transform = first_frame(cdp, target)
        cdp.command('Page.startScreencast',
                    { format: 'jpeg', quality: 60, maxWidth: MAX_WIDTH, maxHeight: MAX_HEIGHT },
                    session_id: target)
        frames(cdp, target, binding, stream, latest, transform, live)
      rescue Cdp::Error
        check(binding) || :browser_gone
      ensure
        @current = nil if @current == stream
        @shown = nil if @shown && @shown[:stream] == stream
        let_go_frozen
        # A stop arriving meanwhile waits until what the user pressed is let
        # go and the connection is closed.
        Async::Task.current.defer_stop do
          leave_operation(live) if live
          if cdp
            cdp.notify('Page.stopScreencast', {}, session_id: target) if target
            cdp.close
          end
        end
      end

      def frames(cdp, target, binding, stream, latest, transform, live)
        checked = sent = clock
        loop do
          event = cdp.next_event(INTERVAL)
          return :browser_gone if event.nil? && cdp.closed?

          if event == :frame
            frame = cdp.latest_frame
            if frame && frame[:session] == target && (data = image(frame[:data]))
              latest = data
              transform = Input.from_metadata(frame[:metadata], @nav, clock)
              scrolled(frame[:metadata])
            end
          elsif event && gone?(event, target)
            return :browser_gone
          elsif event && live
            page_event(live, event)
          end

          now = clock
          watch_operation(live, now) if live
          watch_scroll(live, now) if live&.operable
          watch_cursor(live, now) if live
          if now - checked >= CHECK
            checked = now
            reason = check(binding)
            return reason if reason

            watch_page(live, now) if live
            watch_local(binding, stream)
            watch_newer(binding, stream)
            MonadicSharedTools::BrowserOwner.app_seen(binding.chat)
          end
          return :slow if @outstanding && now - sent > CONSUME_LIMIT

          watch_frozen(binding, stream) if @frozen
          next unless latest && @outstanding.nil? && @frozen.nil? && now - sent >= INTERVAL

          reason = check(binding)
          return reason if reason

          @frame += 1
          @outstanding = @frame
          sent = now
          remember(@frame, transform)
          @sent_frames[@frame] = latest
          @sent_frames.shift while @sent_frames.size > SENT_KEPT
          write({ type: 'frame', browser: binding.instance, stream: stream, n: @frame, data: latest },
                stream: stream, binding: binding)
          latest = nil
        end
      end

      def image(data)
        data.is_a?(String) && data.bytesize <= FRAME_LIMIT ? data : nil
      end

      def gone?(event, target)
        case event['method']
        when 'Target.detachedFromTarget' then event.dig('params', 'sessionId') == target
        when 'Inspector.detached', 'Inspector.targetCrashed' then event['sessionId'] == target
        else false
        end
      end

      # A still of the page as it is, at the screencast's size: a page that
      # does not repaint sends no screencast frame.
      # No still when the viewport is not known: the screencast's frames
      # come instead. [image, transform] (the viewport it shows), or nils.
      def first_frame(cdp, target)
        view = Viewport.read(cdp.command('Page.getLayoutMetrics', {}, session_id: target, timeout: 5))
        return [nil, nil] unless view

        # No larger than the screencast's frames.
        scale = Viewport.scale(view, max_width: MAX_WIDTH, max_height: MAX_HEIGHT).clamp(0.1, 1.0)
        shot = cdp.command('Page.captureScreenshot',
                           { format: 'jpeg', quality: 60,
                             clip: { x: view[:x], y: view[:y], width: view[:width], height: view[:height], scale: scale } },
                           session_id: target, timeout: 5)
        data = image(shot['data'])
        [data, data && Input.from_viewport(view, @nav, clock)]
      rescue Cdp::Error
        [nil, nil]
      end

      # Frame n was sent showing transform (nil when the browser did not
      # say what it shows: the page cannot act on it).
      def remember(n, transform)
        return unless transform

        @transforms[n] = transform
        @transforms.shift while @transforms.size > TRANSFORMS
      end

      # The transform of drawn frame n, while the page may act on it: of
      # the page shown now, at the size of the newest frame, and the newest
      # or sent within TRANSFORM_AGE. nil otherwise.
      def transform_for(n)
        transform = @transforms[n]
        newest = @transforms.values.last
        return nil unless transform && transform.nav == @nav && transform.same_view?(newest)
        return nil unless transform.equal?(newest) || clock - transform.at <= TRANSFORM_AGE

        transform
      end

      # The stream as the page may operate it, or nil (operation is off).
      # A browser that does not take the safeguards is shown, not operated.
      def operable(binding, stream, cdp, target)
        return nil unless MonadicSharedTools::BrowserOperator.enabled?

        live = Live.new(binding, stream, cdp, target, nil, Safeguards.setup!(cdp, target))
        live.relay = Relay.new(cdp, target,
                               allowed: -> { input_allowed?(live) },
                               on_sending: ->(_kind) { live.binding.app&.used! },
                               on_sent: ->(kind) { sent_input(live) unless kind == :hover },
                               on_failed: ->(reason) { input_failed(live, reason) },
                               on_refused: ->(reason) { refuse(reason, { 'stream' => live.stream }) }).start
        @live = live
      end

      def input_allowed?(live)
        !!(@op && @live.equal?(live) && @dialog.nil? &&
           MonadicSharedTools::BrowserOperator.accept?(live.binding.chat, @op) && check(live.binding).nil?)
      end

      # An input the relay sent: counted for the agent, and the browser is
      # in use (only an input sent keeps it from closing when idle).
      def sent_input(live)
        binding = live.binding
        return unless @op && MonadicSharedTools::BrowserOperator.acted(binding.chat, @op)

        MonadicSharedTools::BrowserOwner.holds?(binding.chat, binding.session, binding.epoch)
        @page_until = clock + PAGE_WATCH
        @scroll_due = true
      end

      # An input from the page (a message valid? took).
      def input(message)
        return refuse('disabled', message) unless MonadicSharedTools::BrowserOperator.enabled?
        return refuse('frozen', message) if Freeze.held?(@frozen)

        live = @live
        return refuse('not_live', message) unless live && message['stream'] == live.stream && @current == live.stream
        return refuse('unavailable', message) unless live.operable

        problem = message['type'] == 'text' && Input.text_problem(message['text'])
        return refuse(problem, message) if problem
        return refuse('dialog', message) if @dialog
        return refuse('changed', message) if check(live.binding)

        transform = transform_for(message['n'])
        unless transform
          # A release on a frame no longer shown still lets go; a pointer
          # only passing over one (no button held) is dropped unsaid.
          return end_operation(live, 'input_stale') if letting_go?(message)
          return nil if hovering?(message)

          return refuse('input_stale', message)
        end
        return unless operating?(live, message)

        queued = if message['type'] == 'history'
                   live.relay.push_history(message['direction'])
                 else
                   kind, commands = Input.commands(message, transform)
                   return unless follows?(kind, message)

                   hovered(commands, transform) if kind == :hover
                   live.relay.push(kind, commands)
                 end
        end_operation(live, 'overflow') unless queued
      rescue Input::Refused
        refuse('refused', message)
      end

      def letting_go?(message)
        %w[mouse key].include?(message['type']) && message['action'] == 'up'
      end

      # A pointer moved with no button held: not something the user did.
      def hovering?(message)
        message['type'] == 'mouse' && message['action'] == 'move' && message['buttons'].to_i.zero?
      end

      def starts?(message)
        %w[mouse key].include?(message['type']) ? message['action'] == 'down' : true
      end

      # Whether this stream operates the browser now; the first input that
      # starts something claims it. An input that only goes on with a
      # gesture (a move, a release) claims nothing.
      def operating?(live, message)
        chat = live.binding.chat
        operator = MonadicSharedTools::BrowserOperator
        return true if @op && operator.accept?(chat, @op)

        if @op
          # Being ended: the stream lets go of what was pressed.
          refuse(operator.replying?(chat) ? 'replying' : 'busy', message)
          return false
        end
        return false unless starts?(message)

        result = operator.claim(chat, live.binding.instance, self)
        unless result.is_a?(Integer)
          refuse(result.to_s, message)
          return false
        end

        @op = result
        @held = { button: false, keys: [] }
        write({ type: 'operation', state: 'active', stream: live.stream })
        true
      end

      # Whether an input of kind goes on from what was queued before it: a
      # move or a release only while the button is down, a key's release
      # only while it is down (no hover, nothing let go twice).
      def follows?(kind, message)
        case kind
        when :press then @held[:button] = true
        when :move then @held[:button]
        when :hover then !@held[:button]
        when :release
          return false unless @held[:button]

          @held[:button] = false
          true
        when :key_down
          @held[:keys] |= [message['key']]
          true
        when :key_up then !@held[:keys].delete(message['key']).nil?
        else true
        end
      end

      def user_ends(message)
        live = @live
        end_operation(live, 'user') if live && message['stream'] == live.stream
      end

      # An input the browser did not answer in time ends the operation,
      # unless a dialog is open: the page waits for its answer before it
      # answers the click or key that opened it.
      def input_failed(live, reason)
        return if reason == 'timeout' && @dialog

        end_operation(live, reason)
      end

      # Ends the operation: an open dialog is closed and what was pressed is
      # let go on the same target, then BrowserOperator is told whether it
      # was.
      def end_operation(live, reason)
        op = @op
        return unless op

        @op = nil
        @cursor_point = nil
        @cursor = nil
        chat = live.binding.chat
        MonadicSharedTools::BrowserOperator.ending(chat, op)
        close_dialog(live) if @dialog
        ok = live.relay.release!
        MonadicSharedTools::BrowserOperator.released(chat, op, ok: ok)
        write({ type: 'operation', state: 'ended', reason: reason, stream: live.stream })
        refresh_page(live)
      end

      # The stream stops: what was pressed is let go and an open dialog
      # closed before the connection closes.
      def leave_operation(live)
        end_operation(live, 'stopped')
        close_dialog(live) if @dialog
        live.relay&.stop
        @live = nil if @live.equal?(live)
      end

      # Each turn of the stream: an operation that no longer holds (a reply
      # began, a tool reserved the browser, the browser is unavailable) is
      # ended; a dialog is closed after DIALOG_LIMIT, or when a reply or a
      # tool takes the browser.
      def watch_operation(live, now)
        chat = live.binding.chat
        operator = MonadicSharedTools::BrowserOperator
        end_operation(live, operator.replying?(chat) ? 'replying' : 'busy') if @op && !operator.accept?(chat, @op)
        return unless @dialog

        close_dialog(live) if now - @dialog[:at] >= DIALOG_LIMIT || operator.taken?(chat)
      end

      # A CDP event while the page may operate the browser.
      def page_event(live, event)
        return if loading_event(live, event)

        case Safeguards.event(live.cdp, event, live.target)
        when :navigated
          @nav += 1
          @scroll_due = true
          @cursor_world = nil
          main_frame(event)
          addressed(live.binding, live.stream, event.dig('params', 'frame', 'url'))
          history_later(live)
        when :left
          @nav += 1
          @cursor_world = nil
          main_frame(event)
          addressed(live.binding, live.stream, nil)
          history_later(live)
          notice(live, 'blocked')
          end_operation(live, 'blocked')
        when :new_window then notice(live, 'new_window')
        when :file_chooser then notice(live, 'file_chooser')
        when :download then notice(live, 'download_denied')
        when :dialog_opened then open_dialog(live, event['params'])
        when :dialog_closed then dialog_gone(live)
        end
      end

      LOADING = { 'Page.frameStartedLoading' => true, 'Page.frameStoppedLoading' => false }.freeze

      # Whether event was the main frame starting or stopping to load, or
      # going to another place in its page; the page is told of the first
      # two (loading), and whether a step either way may be taken then.
      def loading_event(live, event)
        return false unless event.is_a?(Hash) && event['sessionId'] == live.target

        params = event['params'].is_a?(Hash) ? event['params'] : {}
        method = event['method']
        return false unless LOADING.key?(method) || method == 'Page.navigatedWithinDocument'
        return true unless params['frameId'] == (@main_frame || live.binding.window)

        if method == 'Page.navigatedWithinDocument'
          history_later(live)
        elsif @loading != LOADING[method]
          @loading = LOADING[method]
          write({ type: 'loading', stream: live.stream, loading: @loading }, stream: live.stream, binding: live.binding)
        end
        true
      end

      # Reads, off the stream's loop, the address the window shows as the
      # stream starts.
      def address_later(cdp, binding, stream)
        Async do
          info = cdp.command('Target.getTargetInfo', { targetId: binding.window }, timeout: Relay::COMMAND_LIMIT)['targetInfo']
          addressed(binding, stream, info.is_a?(Hash) ? info['url'] : nil)
        rescue StandardError
          nil
        end
      end

      # The main frame shows url: the page is told its address (empty for
      # one that is not a web page), and the board keeps it to open the page
      # again (Board#note_href, on a thread of its own: the board's lock is
      # not waited for in the server's loop).
      def addressed(binding, stream, url)
        href = PageInfo.href(url)
        write({ type: 'address', stream: stream, url: href.to_s }, stream: stream, binding: binding)
        return unless href

        Thread.new do
          Monadic::Workbench::Board.existing(binding.chat)&.note_href(binding.instance, href)
        rescue StandardError
          nil
        end
      end

      # The application the browser runs, for the page's bar: its name, its
      # file and whether it is what this stream shows; nil with none.
      def running_app(binding)
        app = MonadicSharedTools::BrowserOwner.app_of(binding.chat)
        app && { name: app.name, path: app.path, shown: app.equal?(binding.app) }
      end

      # The main frame's id, as a navigation of it says.
      def main_frame(event)
        frame = event.dig('params', 'frame')
        @main_frame = frame['id'] if frame.is_a?(Hash) && frame['parentId'].nil? && frame['id'].is_a?(String)
      end

      # Reads, off the stream's loop, whether a step either way may be
      # taken, and tells the page (once more if asked again meanwhile).
      def history_later(live)
        return @history_again = true if @reading_history

        @reading_history = true
        Async do
          loop do
            @history_again = false
            state = History.state(live.cdp, live.target)
            write({ type: 'history', stream: live.stream, back: state[:back], forward: state[:forward] },
                  stream: live.stream, binding: live.binding)
            break unless @history_again
          end
        ensure
          @reading_history = false
        end
      end

      # A frame that shows the page scrolled elsewhere than the one before.
      def scrolled(metadata)
        offset = metadata.is_a?(Hash) ? metadata['scrollOffsetY'] : nil
        return if offset == @scroll_offset

        @scroll_offset = offset
        @scroll_due = true
      end

      # Reads, off the stream's loop, where the page is scrolled when it may
      # have changed (or SCROLL_CHECK has passed), and tells the page when
      # it did.
      def watch_scroll(live, now)
        return if @reading_scroll
        return if @scroll_at && now - @scroll_at < (@scroll_due ? SCROLL_GAP : SCROLL_CHECK)

        @scroll_due = false
        @scroll_at = now
        @reading_scroll = true
        Async do
          metrics = live.cdp.command('Page.getLayoutMetrics', {}, session_id: live.target, timeout: Relay::COMMAND_LIMIT)
          scroll = Viewport.scroll(metrics)
          if scroll && scroll != @scroll
            @scroll = scroll
            write({ type: 'scroll', stream: live.stream }.merge(scroll), stream: live.stream, binding: live.binding)
          end
        rescue StandardError
          nil
        ensure
          @reading_scroll = false
        end
      end

      # A hover went to the browser's viewport at the place its command
      # names (CSS pixels): the newest place is read next.
      def hovered(commands, transform)
        params = commands.first[1]
        @cursor_point = [params[:x], params[:y], transform.width, transform.height + transform.offset_top]
      end

      # While the user operates the browser, the pointer's shape at the
      # newest place hovered, read off the stream's loop at most every
      # CURSOR_GAP; the page is told when it changed.
      def watch_cursor(live, now)
        return unless @cursor_point && @op && !@reading_cursor
        return if @cursor_at && now - @cursor_at < CURSOR_GAP
        return unless MonadicSharedTools::BrowserOperator.accept?(live.binding.chat, @op)

        point = @cursor_point
        op = @op
        @cursor_point = nil
        @cursor_at = now
        @reading_cursor = true
        Async do
          shape = read_cursor(live, point)
          if @op == op && shape != @cursor
            @cursor = shape
            write({ type: 'cursor', stream: live.stream, cursor: shape }, stream: live.stream, binding: live.binding)
          end
        ensure
          @reading_cursor = false
        end
      end

      # One of Cursor::KEYWORDS; 'default' for any failure. The world is made
      # again when the one kept no longer answers.
      def read_cursor(live, point)
        @cursor_world ||= Cursor.world(live.cdp, live.target, @main_frame || live.binding.window)
        return Cursor::DEFAULT unless @cursor_world

        Cursor.read(live.cdp, live.target, @cursor_world, *point)
      rescue StandardError
        @cursor_world = nil
        Cursor::DEFAULT
      end

      # The page froze the frame it drew (n) to mark parts of it: the
      # stream's own frame is held for the tab (Freeze), with the address
      # and title the browser says now; or the page is told why not.
      def freeze(message)
        shown = @shown
        return freeze_refused('not_live', message) unless shown && message['stream'] == shown[:stream] && @current == shown[:stream]

        binding = shown[:binding]
        return freeze_refused('loading', message) if @loading
        return freeze_refused('replying', message) if MonadicSharedTools::BrowserOperator.replying?(binding.chat)
        return freeze_refused('dialog', message) if @dialog
        return freeze_refused('local_page', message) if MonadicSharedTools::BrowserGuard.local_page?(binding.chat, window: binding.window)
        return freeze_refused('changed', message) if check(binding)

        data = @sent_frames[message['n']] or return freeze_refused('no_frame', message)
        end_operation(@live, 'marking') if @live && @op
        still, parts = binding.app ? still_of(shown) : nil
        info = page_info(shown[:cdp], binding)
        # The stream may have stopped while the page was read.
        return freeze_refused('not_live', message) unless @shown.equal?(shown) && @current == shown[:stream]

        held = Freeze::Held.new(tab: @grant.tab, generation: @grant.generation, chat: binding.chat, epoch: binding.epoch,
                                instance: binding.instance, stream: shown[:stream], n: message['n'], jpeg: still || data,
                                url: info['url'], title: info['title'], window: binding.window,
                                shown: binding.shown, app: binding.app, components: parts, ask: message['ask'])
        let_go_frozen
        @frozen = Freeze.hold(held)
        # A reply that began meanwhile lets go of it at once.
        return watch_frozen(binding, shown[:stream]) if MonadicSharedTools::BrowserOperator.replying?(binding.chat)

        write({ type: 'freeze', state: 'frozen', stream: shown[:stream], n: message['n'], ask: message['ask'], still: still,
                components: !parts.nil? })
      end

      # A still of the application as it is, and the components it shows
      # (Components): what the user marks, in place of the frame drawn. nil
      # for both when the still cannot be taken.
      def still_of(shown)
        cdp, target = shown.values_at(:cdp, :target)
        still, parts = Components.around(cdp, target, @main_frame || shown[:binding].window) do
          image, view = first_frame(cdp, target)
          [image, view&.width, view&.height]
        end
        still && [still, parts]
      end

      # What lies under the marks the page drew on the frame it froze: the
      # page shows it before it is sent, and names it (digest) with the
      # message.
      def components(message)
        held = @frozen
        return unless held&.components && Freeze.held?(held) && message.values_at('stream', 'ask') == [held.stream, held.ask]

        told = Components.under(held.components, Workbench::BrowserMarks.marks_list!(message['marks']))
        write({ type: 'components', stream: held.stream, ask: held.ask, n: message['n'], marks: told.for_page, digest: told.digest })
      rescue Workbench::BrowserMarks::Refused
        nil
      end

      # The page went back to live: its frame is let go.
      def resume(message)
        return unless @frozen && message['stream'] == @frozen.stream

        let_go_frozen
      end

      # A frame held is let go when a reply of the chat runs; once let go
      # otherwise than by the page's resume (its message took it, a reply
      # began), the page is told, and frames are sent again.
      def watch_frozen(binding, stream)
        Freeze.release(@grant.tab, @frozen) if MonadicSharedTools::BrowserOperator.replying?(binding.chat)
        return if Freeze.held?(@frozen)

        ask = @frozen.ask
        @frozen = nil
        write({ type: 'freeze', state: 'resumed', stream: stream, ask: ask }, stream: stream, binding: binding)
      end

      # The page is told when the browser starts or stops showing a page on
      # an address that is not public (BrowserGuard.local_page?): no mark is
      # made on one.
      def watch_local(binding, stream)
        local = MonadicSharedTools::BrowserGuard.local_page?(binding.chat, window: binding.window)
        return if local == @local

        @local = local
        write({ type: 'local', stream: stream, local: local }, stream: stream, binding: binding)
      end

      # The page is told when the application shown has a newer version, and
      # when it has none any more.
      def watch_newer(binding, stream)
        newer = !!binding.app&.newer
        return if newer == @newer

        @newer = newer
        write({ type: 'newer', stream: stream, newer: newer }, stream: stream, binding: binding)
      end

      def let_go_frozen
        return unless @frozen

        Freeze.release(@grant.tab, @frozen)
        @frozen = nil
      end

      def freeze_refused(reason, message)
        write({ type: 'freeze', state: 'refused', reason: reason, stream: message['stream'], ask: message['ask'] })
      end

      # The address and title of the window shown ({} when not read).
      def page_info(cdp, binding)
        info = cdp.command('Target.getTargetInfo', { targetId: binding.window }, timeout: Relay::COMMAND_LIMIT)['targetInfo']
        info.is_a?(Hash) ? info : {}
      rescue Cdp::Error
        {}
      end

      def notice(live, reason)
        write({ type: 'notice', reason: reason, stream: live.stream })
      end

      # A JavaScript dialog opened: its number, its kind, the start of its
      # text and who opened it (the frame's host, as a browser shows it) go
      # to the page only. An answer names the number, so it never reaches
      # a dialog opened after the one the user saw.
      def open_dialog(live, params)
        params = {} unless params.is_a?(Hash)
        kind = DIALOG_KINDS.include?(params['type']) ? params['type'] : 'alert'
        text = params['message'].to_s.encode('UTF-8', invalid: :replace, undef: :replace)
                                .gsub(/[[:cntrl:]]+/, ' ').strip[0, DIALOG_CHARS]
        @dialogs += 1
        @dialog = { at: clock, kind: kind, id: @dialogs }
        write({ type: 'dialog', state: 'open', id: @dialogs, kind: kind, text: text,
                origin: PageInfo.origin(params['url']), stream: live.stream })
      end

      # Closes the open dialog. Unless the user answered it, an alert is
      # accepted and any other dismissed; the text goes only to a prompt.
      def close_dialog(live, accept: nil, text: nil)
        dialog = @dialog
        return unless dialog

        answer = { accept: accept.nil? ? dialog[:kind] == 'alert' : accept }
        answer[:promptText] = text if answer[:accept] && text && dialog[:kind] == 'prompt'
        begin
          live.cdp.command('Page.handleJavaScriptDialog', answer,
                           session_id: live.target, timeout: Relay::COMMAND_LIMIT)
        rescue Cdp::Error
          nil
        end
        dialog_gone(live)
      end

      def dialog_gone(live)
        return unless @dialog

        @dialog = nil
        write({ type: 'dialog', state: 'closed', stream: live.stream })
      end

      def dialog_answer(message)
        live = @live
        return unless live && message['stream'] == live.stream && @dialog && message['id'] == @dialog[:id]

        live.binding.app&.used!
        close_dialog(live, accept: message['accept'], text: message['text'])
      end

      # While the user's inputs are recent, the page the browser shows is
      # read now and then, for the agent's notice.
      def watch_page(live, now)
        return unless @page_until && now < @page_until && !@reading_page

        @reading_page = true
        Async do
          refresh_page(live)
        ensure
          @reading_page = false
        end
      end

      # The address and title of the window the stream shows, as the browser
      # says them now.
      def refresh_page(live)
        info = live.cdp.command('Target.getTargetInfo', { targetId: live.binding.window },
                                timeout: Relay::COMMAND_LIMIT)['targetInfo']
        return unless info.is_a?(Hash)

        # An application is told by its own name.
        app = live.binding.app
        MonadicSharedTools::BrowserOperator.page_seen(live.binding.chat, live.binding.instance,
                                                      url: info['url'], title: app ? app.name : info['title'])
      rescue Cdp::Error
        nil
      end

      # Tells the page why an input was not taken (a fixed reason), once per
      # REFUSAL_GAP for each reason.
      def refuse(reason, message)
        now = clock
        return nil if @refused[reason] && now - @refused[reason] < REFUSAL_GAP

        @refused[reason] = now
        write({ type: 'operation', state: 'refused', reason: reason, stream: message['stream'] })
        nil
      end

      # stream: given for a live state, which is then sent only while that
      # stream holds (as a frame is). It says what is shown: the number of
      # the showing, and the application the browser runs.
      def send_state(state, reason: nil, binding: nil, stream: nil, browser: nil)
        message = { type: 'state', state: state }
        message[:reason] = reason if reason
        message[:browser] = binding ? binding.instance : browser if binding || browser
        message[:stream] = @stream if binding
        message.update({ shown: binding.shown, app: running_app(binding) }.compact) if stream
        write(message, stream: stream, binding: stream && binding)
      end

      Outgoing = Struct.new(:text, :stream, :binding)

      # Queued for the writer; a page that has let OUTBOX_LIMIT pile up is
      # not reading, and its socket is closed.
      def write(message, stream: nil, binding: nil)
        return if @broken
        return close if @outbox.size >= OUTBOX_LIMIT

        @outbox.enqueue(Outgoing.new(JSON.generate(message), stream, binding))
      end

      def write_all
        while (outgoing = @outbox.dequeue)
          next unless current?(outgoing)

          Async::Task.current.with_timeout(WRITE_LIMIT) { @socket.write(outgoing.text) }
        end
      rescue StandardError
        close
      end

      # Whether what was queued may still be sent: a frame or live state
      # only while its stream runs and its binding holds.
      def current?(outgoing)
        return true unless outgoing.stream

        outgoing.stream == @current && check(outgoing.binding).nil?
      end

      def clock
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end

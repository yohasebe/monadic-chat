# frozen_string_literal: true

require 'json'
require 'set'
require_relative '../shell'
require_relative '../workspace/chats'
require_relative '../workspace/folders'
require_relative '../utils/environment'
require_relative '../utils/shared_path_guard'
require_relative 'browser_operator'
require_relative 'browser_guard'

module MonadicSharedTools
  # Who may open a browser session on the Selenium node, so that no request
  # waits in Selenium's queue and no chat reaches another chat's page.
  #
  # - A chat may keep one browser open (on its work screen, and the actions
  #   on it). With two or more slots, one is left for short jobs: at most
  #   total - 1 chats keep one at a time (one chat when there is one slot).
  # - A short job (a diagram preview, a page capture or fetch, a check)
  #   opens a session of its own for the job.
  # - A new session is admitted only while a slot is free. The slots in use
  #   are the chats' browsers, the starts and jobs running, and every other
  #   session Selenium reports (/status): one that failed to close, one
  #   opened elsewhere, or a job's own (counted twice while it runs, unless
  #   the job names it). A session that failed to close keeps its slot this
  #   way until Selenium ends it (SE_NODE_SESSION_TIMEOUT); nothing here
  #   tracks it. When Selenium cannot be asked, no session is opened.
  #
  # A chat's browser is used by one call at a time (op_lock). It is closed
  # when the chat is replaced (Reset, another app, an import, another chat
  # from the history) and when it has been unused for IDLE_LIMIT seconds,
  # on a background worker. Each replacement ends an epoch of the chat
  # (Chats.epoch): work begun in an earlier epoch (current_work, kept from
  # when the work began) opens, uses and closes nothing, even when the chat
  # id comes back (history Continue).
  #
  # Whenever a chat stops holding its browser (closed, replaced, idle, or
  # found gone from Selenium), the listeners (on_closed) are told, outside
  # the lock.
  module BrowserOwner
    IDLE_LIMIT = 300
    TICK = 30
    # Seconds to wait for Selenium's report, and for a close.
    STATUS_TIMEOUT = 10
    CLOSE_TIMEOUT = 30
    # Reports taken again when the slots changed while one was read.
    OBSERVE_TRIES = 3

    # instance: a number of its own for each browser opened, so a browser
    # started again in the same chat is told apart. window: the WebDriver
    # window handle the tools act on (Chromium's CDP target id), as the
    # last tool reported it. app: the application running beside that page
    # (WorkScreen::AppPage), or nil; in_front: whether it is what the work
    # screen shows. shown: a number that is another one each time what the
    # work screen shows is (another window, the application loaded again),
    # and never comes back.
    Browser = Struct.new(:session, :used_at, :instance, :epoch, :window, :app, :in_front, :shown)
    # What the work screen may know of a chat's browser. window: the one it
    # shows, the application's when that is in front (app is then set).
    View = Struct.new(:chat, :epoch, :instance, :session, :window, :app, :shown)

    # A browser session was not opened; the message says why.
    class Refused < StandardError; end

    class Full < Refused
      def initialize(msg = "No browser is free right now: every browser session is in use. Retry when one has finished.")
        super
      end
    end

    class Unavailable < Refused
      def initialize(msg = "The browser service is not available right now. Retry in a moment; " \
                           "if it persists, restart Monadic Chat.")
        super
      end
    end

    @lock = Mutex.new
    @browsers = {}
    @starting = {}
    @jobs = 0
    @job_sessions = Set.new
    # Bumped whenever a slot may have been given up, so that an admission
    # decided on an older report reads Selenium again.
    @revision = 0
    @instances = 0
    # Per chat, kept for good: the lock every caller of the chat waits on.
    @op_locks = {}
    @runner = nil
    @closed_listeners = []
    @shown_listeners = []
    @shown = 0
    # Chat id => the number of the user's newest request (app_asked).
    @asked = {}
    # An application whose browser was closed for being unused: that browser
    # and its file.
    Left = Struct.new(:epoch, :instance, :path)
    # Chat id => the Left of the application its browser showed when it was
    # closed for being unused, until the chat has a browser again or the user
    # asks for something else.
    @idle = {}
    @asks = 0
    @queue = Queue.new
    @worker = nil
    @last_reap = 0

    module_function

    def clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    # The chat the current work is done for and its epoch when the work
    # began: [chat, epoch], or [nil, nil] outside a chat. Both come from the
    # chat scope set on the connection when a chat starts (ChatScope), which
    # the work's threads and fibers inherit.
    def current_work
      scope = Monadic::Workspace::ChatScope.current
      return [scope.chat_id, scope.epoch || epoch(scope.chat_id)] if scope&.chat_id

      [Thread.current[:session], Thread.current[:rack_session]].compact.each do |session|
        id = session[:chat_id] || session['chat_id']
        return [id, epoch(id)] if id
      end
      [nil, nil]
    end

    def current_chat
      current_work.first
    end

    # The output of web_navigator.py with args (an Array), run in the Python
    # container. What it saves (screenshots) goes in the chat's
    # capture folder (capture_dir); without a chat, in a folder of the
    # container's own, never the shared folder.
    # capture: false for a call that saves nothing (a status check), so it
    # makes no folder. log: false for one whose output is the user's (a
    # page's text): the command log leaves it out.
    def navigator(args, timeout: 120, capture: true, log: true)
      runner = @lock.synchronize { @runner }
      return runner.call(args, timeout) if runner

      dir = capture ? capture_dir : nil
      env = dir ? { 'MONADIC_OUTPUT_DIR' => File.join(Monadic::Utils::SharedPathGuard::CONTAINER_ROOT, dir) } : {}
      stdout, = Monadic::Shell.exec(container: :python, argv: ['web_navigator.py', *args], env: env, timeout: timeout,
                                    log: log)
      stdout
    end

    CAPTURE_DIR = '.browser'

    # The folder, in the shared folder, where the chat's browser saves its
    # screenshots: work/.browser of the chat's folder, made when missing.
    # nil without a chat or its folder.
    def capture_dir(chat = current_chat)
      return nil unless chat

      session = Thread.current[:session] || Thread.current[:rack_session]
      app_name = session.respond_to?(:dig) ? session.dig(:parameters, 'app_name') : nil
      folder = Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: app_name || 'Chat')
      return nil unless folder[:status] == :ready

      relative = File.join(folder[:relative_dir], 'work', CAPTURE_DIR)
      Monadic::Utils::SharedPathGuard.mkdir_p!(File.join(Monadic::Utils::Environment.data_path, relative), strict: true)
      relative
    rescue ArgumentError, Monadic::Workspace::Folders::Unavailable, Monadic::Workspace::Ledger::Unreadable,
           Monadic::Utils::SharedPathGuard::InvalidPath,
           SystemCallError
      nil
    end

    # The path in the shared folder of a file the navigator saved under name
    # (a plain name it printed), or nil.
    def capture_path(name, chat = current_chat)
      return nil unless name.is_a?(String) && name.match?(/\A[\w.-]+\z/) && !name.start_with?('.')

      dir = capture_dir(chat)
      dir && File.join(dir, name)
    end

    # For tests: runner.call(args, timeout) in place of the Python container.
    def runner=(callable)
      @lock.synchronize { @runner = callable }
    end

    def op_lock(chat)
      @lock.synchronize { @op_locks[chat] ||= Mutex.new }
    end

    # Runs the block as a tool acting on the chat's browser: the user's
    # operation from the work screen ends first (BrowserOperator), then the
    # block runs under op_lock. recovery: a tool that closes or replaces
    # the browser, which runs even when the user's operation could not end.
    # The pictures of the page a turn ended with are taken first
    # (Workbench::PagePictures), so they show that turn's page. The reply
    # the work is done for (its request) is named, so that one that has
    # ended does not take the browser from the user.
    # The browser is held by the user for an address the user opens on the
    # work screen (workbench_opener), by the AI otherwise (BrowserGuard).
    def acting(chat, recovery: false, &block)
      Monadic::Workbench::PagePictures.wait(chat) if defined?(Monadic::Workbench::PagePictures)
      request = Monadic::Workspace::RequestContext.current&.request_id if defined?(Monadic::Workspace::RequestContext)
      actor = Thread.current[:workbench_opener] ? :user : :agent
      BrowserOperator.as_tool(chat, recovery: recovery, request: request) do
        op_lock(chat).synchronize { MonadicSharedTools::BrowserGuard.acting(chat, actor, &block) }
      end
    rescue BrowserOperator::Unreleased => e
      { success: false, error: e.message }
    end

    # The chat's epoch now; work keeps the one it began in.
    def epoch(chat)
      Monadic::Workspace::Chats.epoch(chat)
    end

    # True while the chat is still in the epoch work began in.
    def live?(chat, work_epoch)
      Monadic::Workspace::Chats.epoch(chat) == work_epoch
    end

    # Admits a start of chat's browser for work of epoch: :ok, or
    # :no_chat, :replaced, :chats_full, :full, :unavailable. The chat holds
    # no browser here (a new start closes the old one first).
    def begin_start(chat, epoch)
      return :no_chat unless chat

      admit do |observed, total|
        next :replaced unless live?(chat, epoch)

        holding = (@browsers.keys | @starting.keys) - [chat]
        next :chats_full if holding.size >= [total - 1, 1].max
        next :full if taken(observed) >= total

        @starting[chat] = true
        :ok
      end
    end

    # The start ended, with the session it made or nil. True when the chat
    # keeps it; false when the chat was replaced meanwhile (the caller has it
    # closed).
    def finish_start(chat, session_id, epoch, window: nil)
      kept = @lock.synchronize do
        @starting.delete(chat)
        @revision += 1
        next false if session_id.nil? || !live?(chat, epoch)

        @idle.delete(chat)
        @browsers[chat] = Browser.new(session_id, clock, @instances += 1, epoch, window, nil, false, @shown += 1)
        true
      end
      start_worker if kept
      kept
    end

    # The chat's browser session for an action of epoch, or nil.
    def session_for(chat, epoch)
      @lock.synchronize do
        browser = live?(chat, epoch) && @browsers[chat]
        next nil unless browser

        browser.used_at = clock
        browser.session
      end
    end

    # True when session is still the browser of chat in epoch (after an
    # action).
    def holds?(chat, session_id, epoch)
      @lock.synchronize do
        browser = @browsers[chat]
        next false unless live?(chat, epoch) && browser && browser.session == session_id

        browser.used_at = clock
        true
      end
    end

    # The chat's browser as the work screen may see it, or nil. Reading it
    # does not count as using the browser (the idle close goes on).
    def view(chat)
      @lock.synchronize do
        browser = @browsers[chat]
        next nil unless browser && live?(chat, browser.epoch)

        settle(browser)
        app = browser.app if browser.in_front
        View.new(chat, browser.epoch, browser.instance, browser.session, app ? app.window : browser.window, app,
                 browser.shown)
      end
    end

    # A tool on the chat's browser reported the window it acts on now; nil
    # when it could not tell (the work screen then shows nothing).
    def note_window(chat, session_id, window)
      @lock.synchronize do
        browser = @browsers[chat]
        next unless browser && browser.session == session_id

        browser.shown = (@shown += 1) if browser.window != window && !front_app(browser)
        browser.window = window
      end
    end

    # The application browser shows, or nil (holding @lock).
    def front_app(browser)
      browser.app if browser.in_front && browser.app&.alive?
    end

    # An application that ended is let go before what browser shows is read
    # or switched, also before it says so itself (holding @lock).
    def settle(browser)
      drop_app(browser) if browser&.app && !browser.app.alive?
    end

    # What a request of the user's about the browser holds to until it is
    # carried out: shown, what the work screen showed then (nil for one that
    # names nothing), and wanted, whether it is still asked for.
    Request = Struct.new(:shown, :wanted)

    # Why request is not carried out now: 'replying' or 'changed'; nil when
    # it is.
    def app_refusal(chat, request = nil)
      @lock.synchronize { refusal(chat, @browsers[chat], request) }
    end

    # app_refusal, holding @lock. What a reply is told of the browser is
    # read under it as well (view): a switch is before the reply, or not made.
    def refusal(chat, browser, request)
      return 'replying' if BrowserOperator.replying?(chat)
      return unless request
      return 'changed' if request.wanted && !request.wanted.call

      settle(browser)
      'changed' if request.shown && browser&.shown != request.shown
    end

    # The application chat's browser shows is remembered as it is closed for
    # being unused (holding @lock).
    def keep_idle(chat)
      browser = @browsers[chat]
      app = front_app(browser)
      return unless app && live?(chat, browser.epoch)

      @idle[chat] = Left.new(browser.epoch, browser.instance, app.path)
    end

    # The application the chat's browser showed when it was closed for being
    # unused (Left), or nil.
    def left_idle(chat)
      @lock.synchronize do
        held = @idle[chat]
        held if held && !@browsers[chat] && live?(chat, held.epoch)
      end
    end

    # The number of the user's newest request for the chat's browser (an
    # application, or an address): an application asked for before it is not
    # opened any more.
    def app_asked(chat)
      @lock.synchronize do
        @idle.delete(chat)
        @asked[chat] = (@asks += 1)
      end
    end

    # That number now, or nil when there was none.
    def last_ask(chat)
      @lock.synchronize { @asked[chat] }
    end

    def newest_ask?(chat, number)
      @asked[chat] == number
    end

    # The chat's browser session runs app and shows it, in place of the
    # application it ran before (closed). false, with app left to the
    # caller, when the chat no longer holds that session or app ended
    # meanwhile; why not (app_refusal) when request is given and refused.
    def show_app(chat, session_id, app, request = nil)
      held, before = @lock.synchronize do
        browser = @browsers[chat]
        # One that ended already takes no other's place.
        next [false, nil] unless browser && browser.session == session_id && live?(chat, browser.epoch) && app.alive?

        refused = request && refusal(chat, browser, request)
        next [refused, nil] if refused

        previous = browser.app
        browser.app = app
        front!(browser, true)
        browser.shown = (@shown += 1)
        browser.used_at = clock
        [true, previous]
      end
      return held unless held == true

      app.on_end { app_ended(chat, app) }
      before.close if before && !before.equal?(app)
      tell_shown(chat)
      app_of(chat).equal?(app)
    end

    # The chat's application is about to be loaded again, or was: what is
    # shown is another page from here on, in the same window.
    def app_reloads(chat, app)
      @lock.synchronize do
        browser = @browsers[chat]
        browser.shown = (@shown += 1) if browser&.app.equal?(app) && browser.in_front
      end
      tell_shown(chat)
    end

    # app ended by itself: it is let go, unless the chat's browser runs
    # another by now (it may have been let go already, see settle).
    def app_ended(chat, app)
      running = @lock.synchronize do
        browser = @browsers[chat]
        drop_app(browser) if browser&.app.equal?(app)
        browser && browser.app.nil?
      end
      tell_shown(chat) if running
    end

    # What browser shows is its application, or its page (holding @lock).
    def front!(browser, in_front)
      browser.in_front = in_front
      browser.app&.in_front = in_front
    end

    # browser runs no application any more (holding @lock): the one it ran.
    def drop_app(browser)
      app = browser.app
      browser.shown = (@shown += 1) if app
      browser.app = nil
      browser.in_front = false
      app
    end

    # Brings the application (or, with false, the page) of the chat's
    # browser to the front; whether it is there now, or why not
    # (app_refusal) when request is given and refused.
    def bring_app(chat, in_front, request = nil)
      there, switched = @lock.synchronize do
        browser = @browsers[chat]
        refused = request && refusal(chat, browser, request)
        next [refused, false] if refused

        settle(browser)
        next [false, false] unless browser && live?(chat, browser.epoch) && (browser.app || !in_front)

        before = !!browser.in_front
        browser.shown = (@shown += 1) if browser.app && before != in_front
        front!(browser, in_front)
        browser.used_at = clock
        [true, before != in_front]
      end
      tell_shown(chat) if switched
      there
    end

    # The application the chat's browser runs, in front or not, or nil. One
    # that ended by itself is let go.
    def app_of(chat)
      @lock.synchronize do
        browser = @browsers[chat]
        next nil unless browser && live?(chat, browser.epoch)

        settle(browser)
        browser.app
      end
    end

    # The application of the chat's browser when window is its own, or nil.
    def app_in(chat, window)
      app = app_of(chat)
      app if app && app.window == window
    end

    # The application is closed; the page it ran beside is shown again.
    # false when there is none; why not as in bring_app. only: the one meant,
    # another is left.
    def close_app(chat, request = nil, only: nil)
      app = @lock.synchronize do
        browser = @browsers[chat]
        refused = request && refusal(chat, browser, request)
        next refused if refused
        next 'changed' if only && !browser&.app.equal?(only)

        browser && drop_app(browser)
      end
      return app || false if app.nil? || app.is_a?(String)

      tell_shown(chat)
      app.close
      true
    end

    # The chat's application is being watched on the work screen: the
    # browser is in use, so a timer in it is not cut off by the idle close.
    def app_seen(chat)
      @lock.synchronize do
        browser = @browsers[chat]
        browser.used_at = clock if browser && front_app(browser)
      end
    end

    def replaced?(chat, epoch)
      !live?(chat, epoch)
    end

    # The chat gives its browser up: its session, for the caller to close,
    # or nil (none, or the work is of an earlier epoch).
    def release(chat, epoch)
      session = @lock.synchronize do
        next nil unless live?(chat, epoch)

        released = let_go(chat)&.session
        @revision += 1 if released
        released
      end
      closed(chat) if session
      session
    end

    # The chat holds its browser no more (holding @lock): the browser it
    # held, or nil. The application in it ends with it, however the closing
    # of its session goes.
    def let_go(chat)
      @browsers.delete(chat).tap { |browser| browser&.app&.stop }
    end

    # The user put the chat's browser instance (of epoch) away on the work
    # screen: it is closed as a tool would close it (after the turn's
    # pictures are taken), unless the chat holds another browser by then.
    def close_for(chat, instance:, epoch:)
      acting(chat, recovery: true) do
        held = view(chat)
        next unless held && held.instance == instance && held.epoch == epoch

        session = release(chat, epoch)
        close_quietly(session) if session
      end
    end

    # listener.call(chat) whenever chat stops holding its browser.
    def on_closed(&listener)
      @lock.synchronize { @closed_listeners << listener }
    end

    # listener.call(chat) whenever the application of chat's browser came to
    # the front, went behind the page, was loaded again or ended.
    def on_shown(&listener)
      @lock.synchronize { @shown_listeners << listener }
    end

    def closed(chat)
      tell(@closed_listeners, chat)
    end

    def tell_shown(chat)
      tell(@shown_listeners, chat)
    end

    # Tells listeners (outside the lock); a listener that fails does not
    # keep the others from being told.
    def tell(listeners, chat)
      @lock.synchronize { listeners.dup }.each do |listener|
        listener.call(chat)
      rescue StandardError
        nil
      end
    end

    # The chat's browser (session_id) was found gone (its CDP connection
    # ended). When Selenium reports it no longer has that session, the chat
    # stops holding it; when Selenium cannot be asked, or still has it, or
    # the chat now holds another browser, nothing changes. True when the
    # chat let it go.
    def confirm_gone(chat, session_id)
      observed = observe
      return false unless observed && !observed[:sessions].include?(session_id)

      forgotten = @lock.synchronize do
        next false unless @browsers[chat]&.session == session_id

        let_go(chat)
        @revision += 1
        true
      end
      closed(chat) if forgotten
      forgotten
    end

    # confirm_gone on a thread of its own (asking Selenium takes time).
    def confirm_gone_later(chat, session_id)
      Thread.new { confirm_gone(chat, session_id) }.report_on_exception = false
    end

    # A short job: yields name_session, within a slot of its own, or raises
    # Refused (Full, Unavailable). A job that knows its session
    # names it (name_session.call(id)) so that it is not counted twice. The
    # job closes its session itself; one it fails to close keeps its slot,
    # through Selenium's report, until Selenium ends it.
    def with_job
      code = admit do |observed, total|
        next :full if taken(observed) >= total

        @jobs += 1
        :ok
      end
      raise(code == :unavailable ? Unavailable : Full) unless code == :ok

      named = nil
      name_session = lambda do |id|
        named = id
        @lock.synchronize { @job_sessions << id }
      end
      begin
        yield(name_session)
      ensure
        @lock.synchronize do
          @jobs -= 1
          @job_sessions.delete(named) if named
          @revision += 1
        end
      end
    end

    # The chat was replaced (its epoch has ended): its browser is closed in
    # the background.
    def chat_replaced(chat)
      return unless chat

      browser = @lock.synchronize do
        @revision += 1
        @asked.delete(chat)
        @idle.delete(chat)
        let_go(chat)
      end
      return unless browser

      close_later(browser.session)
      closed(chat)
    end

    # Closes a session now. True when it is closed or was already gone.
    def close(session_id)
      output = navigator(['--action', 'stop', '--managed', '--session-id', session_id.to_s], timeout: CLOSE_TIMEOUT)
      result_of(output)&.dig('success') == true
    end

    # A close that fails is left to Selenium (its slot is still counted).
    def close_quietly(session_id)
      close(session_id)
    rescue StandardError
      false
    end

    def close_later(session_id)
      @queue << session_id
      start_worker
    end

    # Closes the browsers left unused for IDLE_LIMIT seconds (not one an
    # action is using).
    def reap(now: clock)
      idle = @lock.synchronize do
        @last_reap = now
        chats = @browsers.select do |chat, browser|
          now - browser.used_at >= IDLE_LIMIT && !@op_locks[chat]&.locked?
        end.keys
        @revision += 1 unless chats.empty?
        chats.to_h do |chat|
          keep_idle(chat)
          [chat, let_go(chat).session]
        end
      end
      idle.each do |chat, session_id|
        closed(chat)
        close_quietly(session_id)
      end
    end

    def start_worker
      @lock.synchronize do
        next if @worker&.alive?

        @worker = Thread.new { work }
        @worker.report_on_exception = false
      end
    end

    def work
      loop do
        session_id = begin
          @queue.pop(timeout: TICK)
        rescue StandardError
          nil
        end
        close_quietly(session_id) if session_id
        reap if clock - @last_reap >= TICK
      end
    end

    # Reads Selenium's report (outside the lock) and yields it with the
    # number of slots under the lock, to decide. When a slot may have been
    # given up while the report was read, the report may miss a session
    # that did not close: it is read again. :unavailable when Selenium
    # cannot be asked; :full when the slots keep changing.
    def admit
      OBSERVE_TRIES.times do
        revision = @lock.synchronize { @revision }
        observed = observe
        return :unavailable unless observed

        @lock.synchronize do
          return yield(observed, observed[:max]) if @revision == revision
        end
      end
      :full
    end

    # What Selenium reports: { sessions: [ids], max: n }, or nil when it
    # cannot be asked or reports no slots.
    def observe
      result = result_of(navigator(['--action', 'status'], timeout: STATUS_TIMEOUT, capture: false))
      return nil unless result && result['success'] == true && result['max_sessions'].to_i.positive?

      { sessions: Array(result['sessions']), max: result['max_sessions'].to_i }
    rescue StandardError
      nil
    end

    def result_of(output)
      json = output.to_s[/\{.+\}/m]
      json && JSON.parse(json)
    rescue JSON::ParserError
      nil
    end

    # The slots in use: the chats' browsers, the starts and the jobs, and
    # every session Selenium reports that is not a chat's browser or a
    # job's named session.
    def taken(observed)
      known = @browsers.values.map(&:session) + @job_sessions.to_a
      @browsers.size + @starting.size + @jobs + (observed[:sessions] - known).size
    end

    def snapshot
      @lock.synchronize do
        { browsers: @browsers.transform_values(&:session), starting: @starting.keys,
          jobs: @jobs, job_sessions: @job_sessions.to_a }
      end
    end

    # For tests.
    def reset!
      @lock.synchronize do
        @browsers.clear
        @starting.clear
        @jobs = 0
        @job_sessions.clear
        @revision = 0
        @instances = 0
        @asked.clear
        @op_locks.clear
        @runner = nil
      end
      @queue.clear
    end
  end
end

# A chat the user replaced gives its browser up.
Monadic::Workspace::Chats.on_change do |event, session|
  if event == :replaced
    MonadicSharedTools::BrowserOwner.chat_replaced(session[Monadic::Workspace::Chats::SESSION_KEY] ||
                                                   session[Monadic::Workspace::Chats::SESSION_KEY.to_s])
  end
end

# What the user held of a chat's browser goes with the browser, and so does
# its watch.
MonadicSharedTools::BrowserOwner.on_closed { |chat| MonadicSharedTools::BrowserOperator.forget(chat) }
MonadicSharedTools::BrowserOwner.on_closed { |chat| MonadicSharedTools::BrowserGuard.detach(chat) }

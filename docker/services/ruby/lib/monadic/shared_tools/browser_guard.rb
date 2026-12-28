# frozen_string_literal: true

require 'async'
require_relative '../work_screen/cdp'
require_relative '../utils/public_address'
require_relative 'browser_operator'

module MonadicSharedTools
  # Keeps a chat's browser off local and private network addresses for
  # the AI (PublicAddress), and off Monadic Chat's own services for
  # everyone, through a CDP connection of its own held for as long as the
  # chat holds the browser (Watcher). It attaches to every page of the
  # browser and every frame of a page in another process, before they
  # run, and on each:
  #
  # - pauses every request (Fetch, at the request stage, redirects
  #   included): one to Monadic Chat's own hosts fails; one to a host
  #   that is not public fails when the page it is for is public, and a
  #   page's or a frame's document fails while the AI holds the browser;
  # - reads the address each answer came from (Network.responseReceived):
  #   a document of the AI's from an address that is not public, an
  #   answer to a public page from one, and any answer from one of Monadic
  #   Chat's own addresses stop the page at once (it is taken to a blank
  #   page) and count as a block.
  #
  # Who holds the browser: the user while operating it on the work
  # screen or opening an address there (acting with :user), the AI
  # otherwise. A page belongs to whoever took the browser to it; a page
  # that goes elsewhere by itself stays theirs. While a page the user
  # opened shows an address that is not public (local_page?), the AI's
  # tools neither act on the browser nor read it.
  module BrowserGuard
    EVENT_LIMIT = 4096
    # Seconds the connection and its setup may take, and a settle.
    ATTACH_LIMIT = 10
    SETTLE_LIMIT = 5
    # Seconds between checks for a stop or a request from another thread.
    TICK = 0.05
    BLANK = 'about:blank'

    @lock = Mutex.new
    @watchers = {}
    @actors = Hash.new { |hash, chat| hash[chat] = [] }
    CDP = Monadic::WorkScreen::Cdp
    @connector = ->(url) { CDP.open(url, connect_limit: ATTACH_LIMIT, event_limit: EVENT_LIMIT) }

    class << self
      attr_accessor :connector

      # Whether the browser can be watched here (the server runs in its
      # container, where Selenium is reached): the AI's tools act on a
      # browser only while it is watched.
      def required?
        Monadic::WorkScreen.respond_to?(:available?) && Monadic::WorkScreen.available?
      end

      # Watches chat's browser (Selenium session); true once its pages
      # are attached. A watcher of another session is stopped first.
      def attach(chat, session)
        return true if ready?(chat, session)

        detach(chat)
        watcher = Watcher.new(chat, session, connector: connector, actor: ->(c) { actor(c) })
        return false unless watcher.start(ATTACH_LIMIT)

        @lock.synchronize { @watchers[chat] = watcher }
        true
      end

      def ready?(chat, session)
        watcher = watcher(chat)
        !!(watcher && watcher.session == session && watcher.alive?)
      end

      # The chat no longer holds the browser.
      def detach(chat)
        watcher = @lock.synchronize { @watchers.delete(chat) }
        watcher&.stop
      end

      def watcher(chat)
        @lock.synchronize { @watchers[chat] }
      end

      # Runs the block with actor (:agent or :user) holding chat's
      # browser.
      def acting(chat, actor)
        @lock.synchronize { @actors[chat].push(actor) }
        yield
      ensure
        @lock.synchronize do
          @actors[chat].pop
          @actors.delete(chat) if @actors[chat].empty?
        end
      end

      # Who takes chat's browser somewhere now: the one acting, the user
      # while operating it, or nil (the page goes by itself).
      def actor(chat)
        acting = @lock.synchronize { @actors.key?(chat) ? @actors[chat].last : nil }
        acting || (BrowserOperator.operating?(chat) ? :user : nil)
      end

      # The blocks counted on chat's browser so far.
      def mark(chat)
        watcher(chat)&.blocks || 0
      end

      # True once every event the browser sent until now has been taken.
      def settle(chat)
        watcher = watcher(chat)
        watcher ? watcher.settle(SETTLE_LIMIT) : true
      end

      # Whether a page was stopped on chat's browser since mark.
      def blocked_since?(chat, mark)
        mark(chat) > mark
      end

      # Whether a page of chat's browser shows an address that is not
      # public (one the user opened), or url, when given (the address a
      # picture of the page was taken at), names a host that is not
      # (PublicAddress.local_url?). The one rule of what is a local page.
      # window: the one asked about, when it may be the application's
      # (BrowserOwner.app_in), which shows none whatever the page beside it.
      def local_page?(chat, url = nil, window: nil)
        return false if window && BrowserOwner.app_in(chat, window)
        return true if watcher(chat)&.local_page?

        !url.nil? && Monadic::Utils::PublicAddress.local_url?(url)
      end

      # Runs the block (an action on chat's browser, session) while the
      # browser is watched, where it can be (required?): [code, value].
      # code is nil when the action ran and no page was stopped; otherwise
      # :unguarded (the browser could not be watched; the block did not run
      # when value is nil), :local_page (the AI's action, while a page the
      # user opened on an address that is not public is shown; the block
      # did not run), or :blocked_address (a page was stopped while it
      # ran, or the AI's action ended on such a page).
      def guarded(chat, session, user: false)
        if required?
          return [:unguarded, nil] unless attach(chat, session)
          return [:local_page, nil] if !user && local_page?(chat)
        end

        before = mark(chat)
        value = yield
        return [nil, value] unless required?

        settled = settle(chat)
        return [nil, value] if settled && !blocked_since?(chat, before) && (user || !local_page?(chat))

        [settled ? :blocked_address : :unguarded, value]
      end

      # For tests.
      def reset!
        watchers = @lock.synchronize do
          @actors.clear
          @watchers.values.tap { @watchers.clear }
        end
        watchers.each(&:stop)
      end
    end

    # One browser's connection, on a thread of its own (its own reactor).
    # handle takes each event; the state other threads read is under a
    # lock.
    class Watcher
      # A page or a frame in another process, attached as session: its
      # target, the page it belongs to (root, nil for a page), its main
      # frame and address, who it belongs to (owner) and who took it to
      # the address it is loading (nav), whether its document came from
      # an address that is not public (local_answer), and whether the
      # page shows such an address (local), and the browser context it is
      # in (context).
      Target = Struct.new(:session, :target_id, :type, :root, :url, :owner, :nav, :local_answer, :local, :context)

      ATTACHED = %w[page iframe worker shared_worker service_worker].freeze
      # Of these, the ones whose own frames are attached in turn.
      FRAMES = %w[page iframe].freeze

      attr_reader :chat, :session

      def initialize(chat, session, connector:, actor:)
        @chat = chat
        @session = session
        @connector = connector
        @actor = actor
        @targets = {}
        @state = Mutex.new
        @blocks = 0
        @owner = :agent
        @requests = Thread::Queue.new
        @stop = false
        @alive = false
        @cdp = nil
      end

      # Connects and attaches on a thread of its own; true once attached
      # within limit seconds.
      def start(limit)
        ready = Thread::Queue.new
        @thread = Thread.new { run(ready) }
        @thread.report_on_exception = false
        ok = ready.pop(timeout: limit)
        stop unless ok
        !!ok
      end

      def alive?
        @alive && @thread&.alive?
      end

      def stop
        @stop = true
        @thread&.join(ATTACH_LIMIT) unless Thread.current == @thread
      end

      def blocks
        @state.synchronize { @blocks }
      end

      def local_page?
        @state.synchronize { @targets.values.any?(&:local) }
      end

      # Waits until the events the browser sent before now are taken;
      # false when that could not be told within limit seconds.
      def settle(limit)
        return false unless alive?

        reply = Thread::Queue.new
        @requests << reply
        !!reply.pop(timeout: limit)
      end

      # For tests: handle with a connection given here.
      def use(cdp)
        @cdp = cdp
        self
      end

      def run(ready)
        Sync do
          @cdp = @connector.call(Monadic::WorkScreen.cdp_url(@session))
          setup
          @alive = true
          ready << true
          until @stop || @cdp.closed?
            event = @cdp.next_event(TICK)
            handle(event) if event.is_a?(Hash)
            serve_requests
          end
        rescue StandardError
          ready << false
        ensure
          @alive = false
          @cdp&.close
        end
      end

      # Attaches to the pages there are and to every one to come, paused
      # until they are watched.
      def setup
        @cdp.command('Target.setDiscoverTargets', { discover: true }, timeout: ATTACH_LIMIT)
        @cdp.command('Target.setAutoAttach', { autoAttach: true, waitForDebuggerOnStart: true, flatten: true },
                     timeout: ATTACH_LIMIT)
        targets = @cdp.command('Target.getTargets', {}, timeout: ATTACH_LIMIT)['targetInfos']
        @context = ordinary_context(targets)
        drain
        Array(targets).each do |info|
          next unless info.is_a?(Hash) && info['type'] == 'page' && !known?(info['targetId'])

          attached = @cdp.command('Target.attachToTarget', { targetId: info['targetId'], flatten: true },
                                  timeout: ATTACH_LIMIT)
          watch(attached['sessionId'], info, nil)
        end
        # The setup of each page is answered before the guard is ready.
        @cdp.command('Target.getTargets', {}, timeout: ATTACH_LIMIT)
        drain
      end

      # The browser context of the chat's page. The contexts made in the
      # browser are its applications' (WorkScreen::AppPage), which are
      # apart from it.
      def ordinary_context(targets)
        made = Array(@cdp.command('Target.getBrowserContexts', {}, timeout: ATTACH_LIMIT)['browserContextIds'])
        Array(targets).filter_map { |info| info['browserContextId'] if info.is_a?(Hash) && info['type'] == 'page' }
                      .find { |context| !made.include?(context) }
      end

      # Whether target is of an application, not of the chat's page.
      def apart?(target)
        !@context.nil? && target.context != @context
      end

      def drain
        while (event = @cdp.pending_event)
          handle(event) if event.is_a?(Hash)
        end
      end

      def serve_requests
        until @requests.empty?
          reply = @requests.pop
          begin
            @cdp.command('Target.getTargets', {}, timeout: SETTLE_LIMIT)
            drain
            reply << true
          rescue CDP::Error
            reply << false
          end
        end
      end

      # What an event means for the browser.
      def handle(event)
        params = event['params'].is_a?(Hash) ? event['params'] : {}
        session = event['sessionId']
        case event['method']
        when 'Target.attachedToTarget' then attached(params, session)
        when 'Target.targetCreated' then created(params['targetInfo'])
        when 'Target.detachedFromTarget'
          @state.synchronize { @targets.delete(params['sessionId']) }
        when 'Fetch.requestPaused' then paused(params, session)
        when 'Network.responseReceived' then answered(params, session)
        when 'Page.frameNavigated' then navigated(params['frame'], session)
        end
      end

      def attached(params, parent)
        info = params['targetInfo'].is_a?(Hash) ? params['targetInfo'] : {}
        session = params['sessionId']
        return unless session.is_a?(String)

        if ATTACHED.include?(info['type']) && !known?(info['targetId'])
          watch(session, info, parent)
        else
          @cdp.notify('Runtime.runIfWaitingForDebugger', {}, session_id: session)
        end
      end

      # A page made after the setup that was not attached by itself.
      def created(info)
        return unless info.is_a?(Hash) && info['type'] == 'page' && !known?(info['targetId'])

        @cdp.notify('Target.attachToTarget', { targetId: info['targetId'], flatten: true })
      end

      def known?(target_id)
        @state.synchronize { @targets.values.any? { |target| target.target_id == target_id } }
      end

      # Watches the target attached as session (its requests and answers,
      # and its own frames), then lets it run.
      def watch(session, info, parent)
        root = parent && @state.synchronize { @targets[parent] && (@targets[parent].root || parent) }
        owner = @actor.call(@chat) || @state.synchronize { @owner }
        target = Target.new(session, info['targetId'], info['type'], root, info['url'].to_s, owner, nil, false, false,
                            info['browserContextId'])
        @state.synchronize { @targets[session] = target }
        @cdp.notify('Fetch.enable', { patterns: [{ urlPattern: '*', requestStage: 'Request' }] }, session_id: session)
        @cdp.notify('Network.enable', {}, session_id: session)
        if FRAMES.include?(info['type'])
          @cdp.notify('Page.enable', {}, session_id: session)
          @cdp.notify('Target.setAutoAttach', { autoAttach: true, waitForDebuggerOnStart: true, flatten: true },
                      session_id: session)
        end
        @cdp.notify('Runtime.runIfWaitingForDebugger', {}, session_id: session)
      end

      def target(session)
        @state.synchronize { @targets[session] }
      end

      # The page a target belongs to (itself for a page).
      def page_of(target)
        return nil unless target

        target.root ? target(target.root) : target
      end

      # A page is public while neither its address nor the address its
      # document came from is local.
      def public_page?(page)
        page.nil? || !page.local
      end

      def main_document?(params, target)
        params['resourceType'] == 'Document' && target&.type == 'page' && params['frameId'] == target.target_id
      end

      # A paused request goes on or fails.
      def paused(params, session)
        id = params['requestId']
        return unless id.is_a?(String)

        if allowed?(params, target(session))
          @cdp.notify('Fetch.continueRequest', { requestId: id }, session_id: session)
        else
          @cdp.notify('Fetch.failRequest', { requestId: id, errorReason: 'BlockedByClient' }, session_id: session)
        end
      end

      def allowed?(params, target)
        url = params.dig('request', 'url')
        host = Monadic::Utils::PublicAddress.host_of(url)
        page = page_of(target)
        if main_document?(params, target)
          nav = @actor.call(@chat) || page.owner
          @state.synchronize do
            page.nav = nav
            page.local_answer = false
          end
        end
        # Not on the network (about:, data:, blob:).
        return true if host.nil? && !network_scheme?(url)
        return false if host.nil? || Monadic::Utils::PublicAddress.internal?(host)
        return true if Monadic::Utils::PublicAddress.public?(host)

        if main_document?(params, target)
          return true if page.nav == :user

          count_block
          false
        elsif params['resourceType'] == 'Document'
          return true if page && page.owner == :user && !public_page?(page) && @actor.call(@chat) != :agent

          stop_page(page) if page && page.owner != :user
          false
        else
          # A page the user opened on a local address may load from it.
          page && !public_page?(page) && page.owner == :user
        end
      end

      def network_scheme?(url)
        scheme = url.to_s[/\A\s*([a-zA-Z][a-zA-Z0-9+.-]*):/, 1]
        Monadic::Utils::PublicAddress::NETWORK_SCHEMES.include?(scheme.to_s.downcase)
      end

      # An answer: the address it came from is judged by the same rule.
      def answered(params, session)
        target = target(session)
        page = page_of(target)
        address = params.dig('response', 'remoteIPAddress').to_s.delete_prefix('[').delete_suffix(']')
        return if address.empty? || page.nil?
        return stop_page(page) if Monadic::Utils::PublicAddress.internal?(address)
        return if Monadic::Utils::PublicAddress.public?(address)

        if params['type'] == 'Document' && target.type == 'page' && params['frameId'] == target.target_id
          return stop_page(page) unless page.nav == :user || (page.nav.nil? && page.owner == :user)

          @state.synchronize { page.local_answer = true }
        elsif params['type'] == 'Document'
          stop_page(page) unless page.owner == :user && !public_page?(page) && @actor.call(@chat) != :agent
        elsif public_page?(page)
          stop_page(page)
        end
      end

      # The main frame of a page shows another address: it is the page of
      # whoever took it there; one of the AI's on an address that is not
      # public is stopped.
      def navigated(frame, session)
        target = target(session)
        return unless frame.is_a?(Hash) && frame['parentId'].nil? && target&.type == 'page'

        url = frame['url'].to_s
        host = Monadic::Utils::PublicAddress.host_of(url)
        local = !host.nil? && !Monadic::Utils::PublicAddress.public?(host)
        owner = nil
        @state.synchronize do
          target.owner = target.nav || target.owner
          target.nav = nil
          target.url = url
          target.local = local || target.local_answer
          target.local_answer = false
          # What an application loads says nothing of who acts on the page.
          @owner = target.owner unless apart?(target)
          owner = target.owner
        end
        stop_page(target) if (host && Monadic::Utils::PublicAddress.internal?(host)) || (target.local && owner != :user)
      end

      # The page is taken to a blank page at once, and a block counted.
      def stop_page(page)
        count_block
        return unless page

        @state.synchronize { page.local = false }
        @cdp.notify('Page.navigate', { url: BLANK }, session_id: page.session)
      end

      def count_block
        @state.synchronize { @blocks += 1 }
      end
    end
  end
end

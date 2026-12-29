# frozen_string_literal: true

require 'digest'
require_relative '../shared_tools/browser_owner'
require_relative '../shared_tools/browser_guard'
require_relative '../workspace/chats'
require_relative '../workspace/request_context'
require_relative '../workspace/chat_files'
require_relative 'project_page'

module Monadic
  module WorkScreen
    # The application a chat's browser runs (AppPage) kept to the version
    # its project has, once a reply ended or a message that made or changed
    # it was deleted: what is saved is compared with what the page shows.
    #
    # - One the user has not acted on is loaded again.
    # - One the user acted on stays as it is, with what was done in it: the
    #   page is told that there is a newer version (AppPage#newer), which
    #   the user loads. The newer one runs nowhere until then.
    # - One whose file is gone is closed.
    #
    # One whose browser was closed for being unused is opened again when a
    # reply that left its message changed it (BrowserOwner.left_idle): its
    # file is another version as the reply ends than as it began (begins).
    # Not one the user put away.
    #
    # An application the reply made is opened, unless the user has acted on
    # the one that runs. This is work of a reply that ended: it takes
    # nothing from the user who operates the browser or asked for something
    # else meanwhile (BrowserOwner.app_asked).
    #
    # The works of a chat run one after another, with the applications the
    # user opens or loads again (in_turn), and only the newest one changes
    # what is shown: each reads what is saved as it runs, so the last one
    # leaves the browser and the band as the files are.
    module AppVersions
      # How the work runs: on a thread of its own (tests run it in place).
      @spawn = ->(&work) { Thread.new(&work).report_on_exception = false }
      @lock = Mutex.new
      # Per chat with a work that is not done: the number of its newest one,
      # how many there are, and the lock they run under.
      @lanes = {}
      @count = 0
      # Per chat: the reply that began last, the application the chat's browser
      # had then, and its version (begins).
      @starts = {}
      Start = Struct.new(:request_id, :path, :version)
      Lane = Struct.new(:newest, :waiting, :lock)

      class << self
        attr_accessor :spawn

        # The reply request_id begins: what it may change is noted.
        def begins(session, chat, request_id)
          owner = MonadicSharedTools::BrowserOwner
          path = (owner.app_of(chat) || owner.left_idle(chat))&.path
          start = Start.new(request_id, path, version(path, session)) if path
          @lock.synchronize { start ? @starts[chat] = start : @starts.delete(chat) }
        rescue StandardError => e
          Monadic::Utils::ExtraLogger.log { "[WorkScreen] Application not noted: #{e.class}" }
        end

        # tab, generation: the connection the reply or the deletion was asked
        # for on. request_id: the reply that ended, or nil after a deletion;
        # done: whether it left its message (not one the user stopped); made:
        # what it made (Workbench::Made).
        def follow(session, tab:, generation:, request_id: nil, done: false, made: [])
          chat = session && session[Monadic::Workspace::Chats::SESSION_KEY]
          return unless chat

          page = made_page(made)
          changed = changed_by(request_id, chat, session)
          owner = MonadicSharedTools::BrowserOwner
          runs = owner.app_of(chat) || owner.left_idle(chat)
          number, lock = enter(chat, always: page || runs) || return
          work = Work.new(session, chat, tab, generation, request_id, (changed if done),
                          MonadicSharedTools::BrowserOwner.last_ask(chat), number)
          spawn.call do
            lock.synchronize { run(work, page) if newest?(chat, number) }
          rescue StandardError => e
            Monadic::Utils::ExtraLogger.log { "[WorkScreen] Application not followed: #{e.class}" }
          ensure
            leave(chat)
          end
          nil
        end

        # Runs the block, in which the user's own request runs what read
        # gives, in its turn. It is given that and a check: false once a
        # reply or a deletion came after the request, whose files may be
        # others. It takes the place of none of theirs: a request that fails
        # leaves what they are for to them.
        def in_turn(chat, read)
          number, lock = enter(chat, always: true, counted: false)
          begin
            given = read.call
            lock.synchronize { yield(given, -> { newest?(chat, number) }) }
          ensure
            leave(chat)
          end
        end

        def newest?(chat, number)
          @lanes[chat]&.newest == number
        end

        private

        # A new work of chat, before which none is the newest any more: its
        # number and the lock it runs under, or nil when there is nothing to
        # follow (unless always, only a work not done yet). Not counted, it
        # has the number of the newest one there is.
        def enter(chat, always:, counted: true)
          @lock.synchronize do
            next unless always || @lanes[chat]

            lane = @lanes[chat] ||= Lane.new(nil, 0, Mutex.new)
            lane.waiting += 1
            lane.newest = (@count += 1) if counted
            [lane.newest, lane.lock]
          end
        end

        def leave(chat)
          @lock.synchronize do
            lane = @lanes[chat]
            @lanes.delete(chat) if (lane.waiting -= 1).zero?
          end
        end

        # The application request_id changed since it began, as its file is
        # now, or nil (also when either version cannot be read).
        def changed_by(request_id, chat, session)
          start = @lock.synchronize { @starts.delete(chat) if request_id && @starts[chat]&.request_id == request_id }
          return unless start&.version

          now = version(start.path, session)
          start.path if now && now != start.version
        end

        # The version saved at path, or nil when it cannot be read.
        def version(path, session)
          Digest::SHA256.digest(ProjectPage.read(path, session).html)
        rescue ProjectPage::Refused
          nil
        end

        def run(work, page)
          Thread.current[:websocket_session_id] = work.tab
          Thread.current[:rack_session] = work.session
          return work.run(page) unless work.request_id

          context = Monadic::Workspace::RequestContext.new(chat_id: work.chat, tab: work.tab, generation: work.generation,
                                                           request_id: work.request_id)
          Monadic::Workspace::RequestContext.with(context) { work.run(page) }
        end

        # The page of the web application made last among made, or nil.
        def made_page(made)
          files = Monadic::Workspace::ChatFiles
          Array(made).reverse_each do |path|
            next unless path.is_a?(String) && path.split('/')[-2] == files::PROJECTS

            page = File.join(path, files::PROJECT_PAGE)
            return page if File.file?(File.join(Monadic::Utils::Environment.data_path, page))
          end
          nil
        end
      end

      Work = Struct.new(:session, :chat, :tab, :generation, :request_id, :changed, :asked, :number) do
        def run(made)
          running = owner.app_of(chat)
          return if made && open_made(made, running)

          compare(running) if running && owner.app_of(chat).equal?(running)
          # Its browser may have been closed for being unused meanwhile.
          reopen unless owner.app_of(chat)
        end

        private

        def owner = MonadicSharedTools::BrowserOwner

        # Whether the work is the chat's newest, for the connection it was
        # asked for on, with nothing asked for by the user since. (Called
        # under the owner's lock: it takes none of it.)
        def wanted?
          newest? && owner.newest_ask?(chat, asked) && WebSocketHelper.while_live(tab, generation, chat)
        end

        def newest? = AppVersions.newest?(chat, number)

        # What a change of the browser holds to: running, which the user
        # has not acted on.
        def request(running, view)
          owner::Request.new(view&.shown, -> { wanted? && !running&.used? })
        end

        # path: the page of an application the reply made or changed.
        def open_made(path, running)
          view = owner.view(chat)
          return if !wanted? || (view && (local? || put_away?(view)))
          return unless MonadicSharedTools::PageOpener.available?

          shown = show(ProjectPage.read(path, session), request(running, view))
          bring_forward if shown
          shown
        rescue ProjectPage::Refused
          nil
        end

        # The application of a browser closed for being unused, when the reply
        # changed it.
        def reopen
          left = owner.left_idle(chat)
          open_made(left.path, nil) if left && left.path == changed && !put_away?(left)
        end

        def compare(running)
          page = ProjectPage.read(running.path, session)
          changed = !running.shows?(page.html)
          view = owner.view(chat)
          front = view&.app.equal?(running)
          told = running.newer
          show(page, request(running, view), reload: true) if changed && front && !running.used? && wanted? && !local?
          # What it shows by now, however the loading went.
          running.newer = !running.shows?(page.html)
          bring_forward if changed && front && !(told && running.newer)
        rescue ProjectPage::Refused
          close(running) if gone?(running.path)
        end

        # Whether page (a ProjectPage) is shown.
        def show(page, request, **options)
          result = WebSocketHelper.page_browser_host.new.open_application(page, request: request, **options)
          result.is_a?(Hash) && result[:success] == true
        end

        # Whether there is no file at path; one that cannot be read is there.
        def gone?(path)
          File.lstat(File.join(Monadic::Utils::Environment.data_path, path))
          false
        rescue Errno::ENOENT, Errno::ENOTDIR
          true
        rescue SystemCallError
          false
        end

        # The application whose file is gone ends, also while the user
        # operates it: the browser is taken as by the user's own request.
        def close(running)
          Monadic::Workspace::RequestContext.with(nil) do
            owner.acting(chat, recovery: true) do
              { success: owner.close_app(chat, owner::Request.new(nil, -> { newest? }), only: running) == true }
            end
          end
        end

        # A page on a local address stays with the user who opened it.
        def local? = MonadicSharedTools::BrowserGuard.local_page?(chat)

        def put_away?(view) = !!board&.browser_put_away?(view.instance)

        def board
          Monadic::Workspace::Ids.valid?(:chat, chat) ? Monadic::Workbench::Board.existing(chat) : nil
        end

        # The Browser tab comes forward after a reply, as any work of the
        # AI's does.
        def bring_forward
          return unless request_id && wanted?
          return unless board&.focus!(tab: tab, generation: generation, area: Monadic::Workbench::Area::BROWSER,
                                      request_id: request_id, ended: true)

          Monadic::Workbench::Channel.changed(chat)
        end
      end
    end
  end
end

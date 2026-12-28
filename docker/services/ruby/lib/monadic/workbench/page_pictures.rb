# frozen_string_literal: true

require 'digest'
require_relative '../shared_tools/browser_owner'
require_relative '../workspace/chats'
require_relative '../workspace/folders'
require_relative '../utils/shared_path_guard'
require_relative '../utils/public_address'
require_relative '../shared_tools/browser_guard'

module Monadic
  module Workbench
    # The pictures of a chat's open browser taken when a turn it was a topic
    # of ends (acted on or looked at): the browser stays in Now for the next
    # turn, and the page as the turn left it goes down with that turn as an
    # image (Board#shift! makes the pending item). A browser closing leaves
    # no picture. The picture is taken on a thread of its own, against
    # the browser the turn ended with (Binding, not a tab's), and kept in the
    # chat's folder (pages/); the item becomes that image, or, when no
    # picture can be taken, a link to the page.
    #
    # While a chat's pictures are being taken, the tools wait before acting
    # on its browser (wait), so the next turn's actions are not pictured.
    module PagePictures
      DIRNAME = 'pages'
      # Seconds a picture may take.
      SECONDS = 10
      # The most names tried for a picture's file.
      NAMES = 1000

      # The browser a turn ended with: the chat's epoch, the browser's
      # instance and Selenium session, the window it shows and the number of
      # that showing, and the application it is, if any (BrowserOwner.view).
      Binding = Struct.new(:chat, :epoch, :instance, :session, :window, :shown, :app) do
        # Why it no longer holds (:replaced, :browser_closed, :window), or nil.
        def broken(view = MonadicSharedTools::BrowserOwner.view(chat))
          return :replaced unless Monadic::Workspace::Chats.epoch(chat) == epoch
          return :browser_closed unless view && view.epoch == epoch && view.instance == instance && view.session == session
          return :window unless view.window == window && view.shown == shown

          nil
        end
      end

      @lock = Mutex.new
      @done = ConditionVariable.new
      @held = Hash.new(0)
      # How the pictures are taken: on a thread of their own (tests run them
      # in place).
      @spawn = ->(&work) { Thread.new(&work).report_on_exception = false }

      class << self
        attr_accessor :spawn

        # The browser of chat as the turn ends (view), or nil when it has no window
        # to picture, or the browser cannot be reached from here
        # (WorkScreen.available?).
        def binding_for(chat, view = MonadicSharedTools::BrowserOwner.view(chat))
          return nil unless defined?(Monadic::WorkScreen) && Monadic::WorkScreen.respond_to?(:available?) &&
                            Monadic::WorkScreen.available?

          view&.window ? Binding.new(chat, view.epoch, view.instance, view.session, view.window, view.shown, view.app) : nil
        end

        # Pictures for chat are about to be taken (under the board's lock,
        # before it is let go).
        def hold(chat)
          @lock.synchronize { @held[chat] += 1 }
        end

        # Waits, at most limit seconds, until chat's pictures are taken.
        def wait(chat, limit: SECONDS + 2)
          @lock.synchronize do
            by = clock + limit
            while @held[chat].positive?
              left = by - clock
              break unless left.positive?

              @done.wait(@lock, left)
            end
          end
        end

        def taking?(chat)
          @lock.synchronize { @held[chat].positive? }
        end

        # A tool acted on chat's browser and succeeded: the browser is a
        # topic of the turn, and when the result tells the page it shows
        # (page_info), its item keeps the address and title, in the form a
        # look gives them.
        def note(chat, result)
          return unless result.is_a?(Hash) && result[:success] == true && Monadic::Workspace::Ids.valid?(:chat, chat)

          view = MonadicSharedTools::BrowserOwner.view(chat) or return
          info = result[:page_info].is_a?(Hash) ? result[:page_info] : nil
          raw = info && (info[:url] || info['url'])
          url = info && Look::Browser.address(raw)
          title = info && (info[:title] || info['title'])
          # The user opened it from the work screen (WorkbenchHandler), or a tool of the AI acted.
          by = Thread.current[:workbench_opener] ? 'user' : 'agent'
          Board.existing(chat)&.note_page(view.instance, page: !info.nil?, url: url.to_s.empty? ? nil : url,
                                                         title: title.to_s.strip.empty? ? nil : Look::Browser.title(title), by: by,
                                                         href: WorkScreen::PageInfo.href(raw))
        rescue StandardError => e
          log(e)
        end

        # The chat's browser is about to be closed by a tool (holding its
        # actions): its item goes, with no picture.
        def before_close(chat)
          return unless Monadic::Workspace::Ids.valid?(:chat, chat)

          view = MonadicSharedTools::BrowserOwner.view(chat) or return
          board = Board.existing(chat) or return
          board.close_browser!(view.instance)
          Channel.changed(chat) if defined?(Channel) && Channel.respond_to?(:changed)
        rescue Board::Refused => e
          log(e)
        end

        # Takes the pictures of pending ([{ item_id:, binding: }], held
        # with hold) and puts each on the board's item.
        def take_later(chat, pending)
          return if pending.empty?

          spawn.call do
            pending.each { |entry| take(chat, entry[:item_id], entry[:binding]) }
          ensure
            release(chat)
            Channel.changed(chat) if defined?(Channel) && Channel.respond_to?(:changed)
          end
        end

        # A picture showing what the browser's last kept one showed is not
        # kept again. A page on an address that is not public (one the user
        # opened) is neither pictured nor named.
        def take(chat, item_id, binding)
          board = Board.existing(chat) or return
          guard = MonadicSharedTools::BrowserGuard
          shot = binding && !guard.local_page?(chat, window: binding.window) && snapshot(binding)
          if shot && guard.local_page?(chat, shot[:url], window: binding.window)
            board.page_unpictured(item_id)
            return
          end
          unless shot
            board.page_unpictured(item_id)
            return
          end

          digest = Digest::SHA256.hexdigest(shot[:png])
          return if board.page_repeats!(item_id, digest)

          path = keep(chat, shot[:png])
          if path
            board.page_pictured(item_id, path: path, url: shot[:url], title: shot[:title], digest: digest)
          else
            board.page_unpictured(item_id, url: shot[:url], title: shot[:title])
          end
        rescue Board::Refused, SystemCallError, Monadic::Utils::SharedPathGuard::InvalidPath => e
          log(e)
          board&.page_unpictured(item_id)
        end

        # { png:, url:, title: } of the page now, its address and title as a
        # look gives them; nil when no picture could be taken.
        def snapshot(binding)
          shot = Monadic::WorkScreen::Snapshot.take(binding, deadline: clock + SECONDS)
          { png: shot[:png], url: Look::Browser.address(shot[:url]), title: Look::Browser.title(binding.app ? binding.app.name : shot[:title]) }
        rescue StandardError => e
          log(e)
          nil
        end

        # The chat's folder path (relative to the shared folder) of the
        # picture written there, or nil.
        def keep(chat, png)
          folder = Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: 'Chat')
          return nil unless folder[:status] == :ready

          relative = File.join(folder[:relative_dir], DIRNAME)
          dir = File.join(File.realpath(Monadic::Utils::Environment.data_path), relative)
          Monadic::Utils::SharedPathGuard.mkdir_p!(dir, strict: true)
          start = Dir.children(dir).size + 1
          (start...(start + NAMES)).each do |n|
            name = "page-#{n}.png"
            Monadic::Utils::SharedPathGuard.write_file!(File.join(dir, name), png, mode: 'wb', replace: false, strict: true)
            return File.join(relative, name)
          rescue Errno::EEXIST
            next
          end
          nil
        end

        def release(chat)
          @lock.synchronize do
            @held[chat] -= 1
            @held.delete(chat) unless @held[chat].positive?
            @done.broadcast
          end
        end

        # For tests.
        def reset!
          @lock.synchronize do
            @held.clear
            @done.broadcast
          end
        end

        def clock
          Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end

        def log(error)
          return unless defined?(Monadic::Utils::ExtraLogger)

          Monadic::Utils::ExtraLogger.log { "[Workbench] page not pictured: #{error.class}" }
        end
      end
    end
  end
end

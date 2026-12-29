# frozen_string_literal: true

require 'digest'
require 'securerandom'
require 'time'
require 'json'
require_relative 'store'
require_relative 'area'
require_relative 'image_check'
require_relative 'artifact'
require_relative 'file_item'
require_relative 'item_text'
require_relative 'marks'
require_relative 'turn_records'
require_relative 'drawings'
require_relative 'page_pictures'
require_relative 'upload_copy'
require_relative 'drawer_trash'
require_relative '../utils/shared_path_guard'
require_relative '../utils/public_address'
require_relative '../library/file_importer'
require_relative '../library/entry_text'
require_relative '../workspace/chats'

module Monadic
  module Workbench
    # A chat's workbench: what is on it, in the order it arrived (the page
    # shows it as a row to move through). An image a generator made is a
    # file of the chat's folder in the shared folder, recorded in the ledger
    # (Artifact); a file someone opened is a reference to a file of the
    # shared folder and the version it had (FileItem). An item holds what
    # the page shows, never the bytes. Removing an item takes it off the
    # board only: the file stays. Kept in the chat's manifest (Store) so it
    # outlives a restart.
    #
    # The chat's browser is an item too, while it is open and after it
    # closed (until the user takes it off); it is held in memory only (a
    # browser does not outlive the server). An open browser in current stays
    # there when a turn ends: the page as the turn left it goes down with
    # the turn as a page item (kind page), pictured on a thread of its own
    # (PagePictures) and then an image of the chat's folder, or a link to
    # the page when no picture could be taken.
    #
    # Which item each tab has selected is held in memory, for the
    # connection that said so (select), and goes with it.
    #
    # Every change happens under the board's lock and is saved before the
    # lock is let go, so of two operations on one image (two tabs, a resend)
    # one is accepted and the other is told about it.
    #
    # Epochs (Chats.epoch) are kept in memory and start again at a restart,
    # so none is kept here: an operation is accepted only at the chat's
    # current epoch.
    #
    # The items are in three places, layered by turn: current (Now, what the
    # speaker of this turn places), latest (what the last turn that placed
    # anything put out) and stash (put away, everything older). A turn ends
    # when the user's message is accepted (begin_reply) or the reply ends
    # (end_reply); when current holds anything then, current moves to latest
    # and latest to stash. While a reply runs the user does not change the
    # desk (one writer for current).
    #
    # The turns that ended are numbered (ended_turns, the latest TURN_LIMIT;
    # turn_seq), and Latest keeps the number it was placed at (turn), so
    # that a file of a turn that ended before is told from a newer one's
    # (late_layer!).
    #
    # Each item also belongs to an Area (files, whiteboard, browser), kept
    # with it from when it is placed and carried in its views; the app's
    # Desk reads it to say what the AI may use.
    class Board
      PLACES = %w[current latest stash].freeze
      # Where the items of a place go as the turn ends.
      DOWN = { 'current' => 'latest', 'latest' => 'stash' }.freeze
      # The most items in current (Now); latest was a Now.
      NOW_LIMIT = 10
      # The turns whose order is kept.
      TURN_LIMIT = 200
      # The most items on the desk (current, latest).
      ITEM_LIMIT = NOW_LIMIT * 2
      BUSY = 'the assistant is replying: the work screen can be changed when the reply ends'
      FULL = "the work screen has #{NOW_LIMIT} items in Now: take one off or put one away first".freeze
      # One whiteboard or one address is made at a time (the user's, the AI's).
      WHITEBOARD_USED = 'a whiteboard is being made now: draw on it once it is on the work screen'
      URL_USED = 'a page is being opened now: use it once it is on the work screen'
      # The kinds made one at a time, and what a second one is told.
      SLOTS = { 'whiteboard' => WHITEBOARD_USED, 'url' => URL_USED }.freeze
      # One whiteboard is open (in Now) at a time.
      WHITEBOARD_OPEN = 'a whiteboard is open in Now: draw on it, or the user clears it first'
      # An open whiteboard is not put away by the AI: the user clears it.
      WHITEBOARD_STASH = 'the whiteboard open in Now is cleared by the user, not put away'
      # A whiteboard kept as a turn left it (a copy, or one from before) is
      # not drawn on.
      FROZEN = 'this whiteboard is kept as a turn left it: draw on the one open in Now, or place a new one'
      # What the AI is told of a put-away item it named: it reads only what
      # is on the desk.
      PUT_AWAY = 'that item is put away: bring it into Now first (show_on_workbench with its item), then use it'
      # What an origin keeps in the manifest (not the tab or connection).
      ORIGIN_KEYS = %i[actor source request_id].freeze
      # remove: off the board when the user placed it in this turn and it
      # was not sent yet, else put away; stash: put away; bring: into Now.
      ACTIONS = %w[remove stash bring].freeze
      # Removed items remembered, so that a removal sent again is answered.
      REMOVED_LIMIT = 50
      # What happened on the board (events): the most kept. Each has the
      # next number of the chat's board; the model is told those after the
      # last one a finished reply was told of (Observation).
      EVENT_LIMIT = 30
      # Why an item was taken off when nobody chose to: a deleted turn.
      SYSTEM_REMOVALS = %w[turn_deleted browser_closed].freeze
      # The numbers a copy of a whiteboard as a turn left it takes in its
      # name (-t<k>): after the last one the free ones from the first are
      # taken again (a copy that left the drawer frees its number).
      BOARD_COPIES = 9999
      # Whiteboard states and browser pages a drawer keeps at most (each);
      # older ones leave it (retire!), and their files go to the chat's
      # trash once nothing refers to them (sweep_retired!).
      DRAWER_LIMIT = 50
      # The areas with a drawer of their own, besides the files put away.
      DRAWERS = [Area::WHITEBOARD, Area::BROWSER].freeze
      # The ids of the items looked at (a look's line names them).
      LOOKED = 'looked_items'
      # An open browser is not put away: it is closed.
      BROWSER_STASH = 'an open browser is not put away: the user closes it on the work screen'
      # What left a drawer (retire!) stays only for the cards of earlier
      # turns and the lines of earlier looks.
      LEFT_DRAWER = 'that item left its drawer and is kept only for earlier turns: it cannot be brought back'

      class Refused < StandardError; end

      # The image was placed in the chat's folder, and the board did not
      # take it (the reply was stopped meanwhile, or the board could not be
      # saved). path: where the image is.
      class PlacedOnly < StandardError
        attr_reader :path

        def initialize(message, path:)
          super(message)
          @path = path
        end
      end

      @boards = {}
      @boards_lock = Mutex.new
      # The chat of each reply running on a board (begin_reply), so that
      # its end (end_reply, by request only) finds the board.
      @replies = {}
      # The turns of a chat that ended while its board was not loaded
      # (turn_ended), for the board to take.
      @ended = {}
      # Their own lock: a board made under @boards_lock reads them.
      @replies_lock = Mutex.new

      class << self
        # The reply request_id of chat_id begins: the user's turn ends (its
        # Now moves down when it holds anything) and the reply's opens.
        # marks: what the user's message sent of the marks on its items
        # (Board#record_marks!); attention: the tab the user had in front
        # as they sent (an Area name, or nil), kept with their turn's record.
        def begin_reply(chat_id, request_id, marks: nil, attention: nil)
          return unless Monadic::Workspace::Ids.valid?(:chat, chat_id) && request_id
          return unless Monadic::Utils::Privacy::Taint.allows?(chat_id, :work_screen)

          @replies_lock.synchronize do
            @replies.delete_if { |_, chat| chat == chat_id }
            @replies[request_id] = chat_id
          end
          board = existing(chat_id)
          return board.begin_reply(request_id, marks: marks, attention: attention) if board

          # No work screen: the turn held nothing.
          TurnRecords.write(chat_id, request_id, 'user', { 'at' => Time.now.utc.iso8601, 'items' => [], 'put_away' => 0 }
                                                           .merge(attended(attention)))
          nil
        end

        # A turn of chat_id that ends without moving the desk's layers (a
        # spoken turn of a Live Conversation that worked on the work screen):
        # its record is kept for its card. Nothing for a chat with no board.
        def note_turn(chat_id, request_id, by, attention: nil)
          return unless Monadic::Workspace::Ids.valid?(:chat, chat_id) && request_id

          existing(chat_id)&.note_turn(request_id, by, attention: attention)
        end

        # The attention a turn's record keeps: { 'attention' => area } for
        # an Area name, else nothing.
        def attended(area)
          Area::TABS.include?(area) ? { 'attention' => area } : {}
        end

        # The turn of request_id ended: a reply, a voice turn or a work of
        # its own (ReplyHandle#end!). Its place among the chat's turns is
        # kept, once. Never raises: what ends goes on to its end.
        def turn_ended(chat_id, request_id)
          return unless Monadic::Workspace::Ids.valid?(:chat, chat_id) && request_id

          board = @boards_lock.synchronize { @boards[chat_id] }
          return board.turn_ended(request_id) if board

          @replies_lock.synchronize do
            ids = (@ended[chat_id] ||= [])
            ids << request_id unless ids.include?(request_id)
            ids.shift while ids.size > TURN_LIMIT
            @ended.shift while @ended.size > TURN_LIMIT
          end
          nil
        rescue StandardError => e
          Monadic::Utils::ExtraLogger.log { "[Workbench] turn's end not kept: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
          nil
        end

        # The turns turn_ended kept for a board being loaded.
        def take_ended(chat_id)
          @replies_lock.synchronize { @ended.delete(chat_id) } || []
        end

        # The reply running for chat_id, or nil (a board loaded while it
        # runs takes it).
        def running_reply(chat_id)
          @replies_lock.synchronize { @replies.key(chat_id) }
        end

        # The reply request_id ended (any outcome): its turn ends. Returns
        # its chat (its pages are told, also when it has no board), or nil
        # for a reply that did not begin here.
        def end_reply(request_id)
          chat_id = @replies_lock.synchronize { @replies.delete(request_id) }
          return nil unless chat_id

          board = @boards_lock.synchronize { @boards[chat_id] }
          board ? board.end_reply(request_id) : turn_ended(chat_id, request_id)
          chat_id
        end

        # The board of a chat, loaded from its manifest the first time.
        # Refused for a tainted chat (Privacy::Taint): it has no work screen.
        def for(chat_id, store: Store.default)
          raise Refused, 'a chat that hides words has no work screen' unless Monadic::Utils::Privacy::Taint.allows?(chat_id, :work_screen)

          @boards_lock.synchronize do
            @boards[chat_id] ||= new(chat_id, store: store)
          end
        end

        # The board of a chat that has one (loaded, or kept in a manifest),
        # or nil: nothing is made for a chat that never used the workbench,
        # and a tainted chat has none.
        def existing(chat_id, store: Store.default)
          return nil unless Monadic::Utils::Privacy::Taint.allows?(chat_id, :work_screen)

          loaded = @boards_lock.synchronize { @boards[chat_id] }
          return loaded if loaded
          return nil unless store.exists?(chat_id)

          self.for(chat_id, store: store)
        end

        def forget(chat_id)
          @boards_lock.synchronize { @boards.delete(chat_id) }
        end

        # For tests (the socket layer's live check goes too).
        def reset!
          @boards_lock.synchronize { @boards.clear }
          @replies_lock.synchronize { [@replies, @ended].each(&:clear) }
          @live = nil
        end

        # The generation of the connection a tab has now (set by the socket
        # layer). A selection counts only for that connection; without it
        # (tests, no socket) every selection counts.
        attr_accessor :live

        # How what left a drawer is swept (Board#sweep_retired!): on a
        # thread of its own, as it reads the chat's turn records (tests run
        # it in place).
        attr_writer :sweeper

        def sweeper
          @sweeper ||= ->(&work) { Thread.new(&work).report_on_exception = false }
        end
      end

      attr_reader :chat_id

      def initialize(chat_id, store: Store.default)
        @chat_id = chat_id
        @store = store
        @lock = Mutex.new
        @data = store.load(chat_id) || fresh
        # The reply whose turn is open (begin_reply), in memory only: no
        # reply outlives the server.
        @reply = self.class.running_reply(chat_id)
        @selected = {}
        # Each selection a tab's connection makes (select, select_for_origin)
        # takes the next number, kept with it: a capture asked for one
        # selection is not answered for a later one of the same item.
        @selection_serial = 0
        # The tab of the work screen each tab's connection shows
        # (show_area!), and the tab the AI's work brought forward for it
        # (focus!), numbered as selections are.
        @shown_areas = {}
        # The files each tab's connection has in view in its files tab
        # (in_view!), the one most in view first.
        @views = {}
        @focus = {}
        @focus_serial = 0
        # The tab the AI's work brought forward last in the reply running
        # (focus!), kept with the reply's turn record; in memory only.
        @reply_focus = nil
        # Browsers the user took off: the same browser is not put back.
        @browsers_off = []
        # What a use of a file found (FileItem.read): changed or missing for
        # the version given, until the file is opened again.
        @verdicts = {}
        # What a text item shows of its version (note_text): its lines and
        # whether it is cut short.
        @texts = {}
        # The files the running reply's message put away as it was sent.
        @sent_away = []
        self.class.take_ended(chat_id).each { |request_id| ended!(@data, request_id) }
        # A page whose picture a restart stopped is a link to it.
        @data['items'].each_value { |item| item['page']['status'] = 'link' if pending_page?(item) }
        # Nothing is being made after a restart.
        @data.delete('turn_slots')
        # A reply a restart stopped ends its turn (the board set up first:
        # its turn's record reads the items as the page does), also when
        # another reply runs now.
        recover_reply! if @data['reply_request'] && @data['reply_request'] != @reply
        # The one running is kept, so that a restart ends its turn.
        @data['reply_request'] = @reply if @reply
      end

      # A view of the board for the pages of the chat: what the items are,
      # where each image is in the shared folder, and whether its file is
      # still the one recorded (status: ok, changed or missing). Holds no
      # token.
      def snapshot
        data = @lock.synchronize { deep_dup(@data) }
        {
          board_id: data['board_id'], chat_id: @chat_id, epoch: Monadic::Workspace::Chats.epoch(@chat_id),
          revision: data['revision'], layers: public_layers(data), replying: !@reply.nil?, now_limit: NOW_LIMIT,
          items: data['items'].values.map { |item| desk_item(data, item) }
        }
      end

      # The board by Area, each area's items by id in the order they arrived
      # (wherever they are placed): the open whiteboard and the open browser
      # named apart, the whiteboards closed in this chat (closed_boards), and
      # whether the page a closed browser showed is kept (last_page). The
      # places and the views of the items are snapshot's.
      def areas
        data = @lock.synchronize { deep_dup(@data) }
        items = data['items'].values
        ids = ->(area) { items.select { |item| Area.of(item) == area }.map { |item| item['id'] } }
        board = open_whiteboard(data)&.fetch('id')
        browser = items.find { |item| browser_status(item) == 'open' }&.fetch('id')
        {
          Area::FILES => { 'items' => ids.call(Area::FILES) },
          Area::WHITEBOARD => { 'open' => board, 'items' => ids.call(Area::WHITEBOARD) - [board],
                                'closed' => Array(data['closed_boards']) },
          Area::BROWSER => { 'open' => browser, 'items' => ids.call(Area::BROWSER) - [browser],
                             'last_page' => data['last_page'].is_a?(Hash) }
        }
      end

      # The user's message request_id was accepted: the user's turn ends
      # and the reply's opens (its placements go into current).
      # The revision moves on also when nothing moves, so that a page's view
      # of whether a reply runs is never replaced by an older one.
      def begin_reply(request_id, marks: nil, attention: nil)
        pictures = []
        change do |data|
          # The marks the message sent, on the items where they were made
          # (before they move down).
          record_marks!(data, request_id, marks) if marks
          desk = turn_desk(data)
          data['reply_request'] = request_id
          links = {}
          on_desk = desk_files(data)
          shift!(data, 'user', request_id, pictures, links)
          @sent_away = on_desk - desk_files(data)
          turn_record!(request_id, 'user', desk, links, attention: attention)
          data['items'].each_value { |item| item.delete('fresh') }
          @reply = request_id
          @reply_focus = nil
          nil
        end
        PagePictures.take_later(@chat_id, pictures)
        sweep_later
      end

      # The reply request_id ended: its turn ends. Returns whether the desk
      # changed.
      def end_reply(request_id)
        return false unless @lock.synchronize { @reply == request_id }

        changed = false
        pictures = []
        change do |data|
          next unless @reply == request_id

          files_forward!(data, request_id)
          @reply = nil
          desk = turn_desk(data)
          data.delete('reply_request')
          links = {}
          ended!(data, request_id)
          changed = shift!(data, 'agent', request_id, pictures, links)
          turn_record!(request_id, 'agent', desk, links, attention: @reply_focus)
          @reply_focus = nil
        end
        PagePictures.take_later(@chat_id, pictures)
        sweep_later
        changed
      end

      # The turn of request_id ended (Board.turn_ended). Saved with the next
      # change: a board forgotten meanwhile (its chat deleted) is not written.
      def turn_ended(request_id)
        @lock.synchronize { ended!(@data, request_id) }
        nil
      end

      # The turn of request_id ended with the layers where they are: the
      # desk is kept for its card, and the open items the turn was about
      # leave what a turn that moves the layers leaves of them (shift!).
      def note_turn(request_id, by, attention: nil)
        pictures = []
        change do |data|
          desk = turn_desk(data)
          links = {}
          retire!(data) if leave_topics!(data, by, request_id, pictures, links, *topics!(data))
          turn_record!(request_id, by, desk, links, attention: attention)
          nil
        end
        PagePictures.take_later(@chat_id, pictures)
        sweep_later
      end

      # What left a drawer is swept (sweep_retired!) after the turn's record
      # is written, when there is any.
      def sweep_later
        return unless @lock.synchronize { @data['items'].each_value.any? { |item| item['retired'] } }

        self.class.sweeper.call do
          sweep_retired!
        rescue StandardError => e
          Monadic::Utils::ExtraLogger.log { "[Workbench] drawer not swept: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
        end
      end

      # Something of kind (SLOTS: a whiteboard, an address) is about to be
      # placed for origin: its place in Now is checked and the kind taken
      # before anything is made or fetched, so two are not made at once.
      # Refused as placing is (BUSY, FULL), while one of the kind is being
      # made, and for a whiteboard while one is open (WHITEBOARD_OPEN).
      # Returns the reservation's token: release_slot gives it back when
      # the making ends, placed or not (only that reservation).
      def reserve_slot(kind, origin:, epoch:)
        used = SLOTS.fetch(kind)
        change do |data|
          check_epoch!(epoch)
          target_place!(data, origin, open: true)
          raise Refused, WHITEBOARD_OPEN if kind == 'whiteboard' && open_whiteboard(data)

          slots = (data['turn_slots'] ||= {})
          raise Refused, used if slots[kind]

          slots[kind] = SecureRandom.hex(8)
        end
      end

      def release_slot(kind, token)
        change do |data|
          slots = data['turn_slots'] || {}
          slots.delete(kind) if token && slots[kind] == token
          data.delete('turn_slots') if slots.empty?
          nil
        end
      end

      # Writes the whiteboard item_id (the block writes its file, by origin)
      # and takes its new version, in one step with the board held: the
      # board cannot leave Now between the check, the write and the version
      # it is frozen at. Refused (FROZEN) when it cannot be drawn on, and for
      # the user while a reply runs (BUSY). event: what changed, told as an
      # edit. topic: drawn on by the AI (a topic of the turn, told to no one).
      # restore writes the file back as it was: when the new version cannot
      # be taken, the item takes the file put back (the write is refused),
      # so it never keeps one version while its file holds another.
      # restored: the board takes a kept state (restore_whiteboard): what
      # was marked or drawn on that version before is not shown on it again,
      # and the state is the board's last copy while it stays as written.
      # Returns the item.
      def write_whiteboard(item_id, origin:, epoch:, restore:, event: nil, topic: false, restored: nil)
        failed = nil
        item = change do |data|
          check_epoch!(epoch)
          item = data['items'][item_id.to_s] or raise Refused, 'the whiteboard is not on the work screen'
          raise Refused, BUSY if user?(origin) && @reply
          raise Refused, FROZEN unless editable_whiteboard?(item)

          path = item.dig('file', 'path')
          yield
          begin
            item['file'] = FileItem.entry_for(path, wait: 0)
          rescue FileItem::Refused, FileItem::Busy => e
            restore.call
            item['file'] = FileItem.entry_for(path, wait: 0)
            failed = e
          end
          @verdicts.delete(item['id'])
          @texts.delete(item['id'])
          next if failed

          # Changed in this turn (a topic of it: the turn leaves a state).
          item['changed'] = true if event || topic
          record!(data, event.merge('item_id' => item['id']), origin) if event
          after_restore!(data, item, restored) if restored
          deep_dup(item)
        end
        raise failed if failed

        item
      rescue FileItem::Refused => e
        raise Refused, e.message
      end

      # A copy of a whiteboard as a turn left it that waits for its image:
      # the version of its file to be painted, or nil.
      def image_pending(item_id)
        @lock.synchronize do
          item = @data['items'][item_id.to_s]
          item && pending_image?(item) ? item.dig('file', 'sha256') : nil
        end
      end

      # What was drawn on item_id ({ digests, shapes }: every drawing shown
      # on its version, in order), or nil.
      def drawing_on(item_id)
        @lock.synchronize do
          item = @data['items'][item_id.to_s]
          item ? deep_dup(shown_drawing(@data, item)) : nil
        end
      end

      # The image a page painted of the whiteboard item_id at version: the
      # first taken is the board's from then on. The block writes the bytes
      # under each of names in turn until one is free (it returns the path
      # written, or nil for a name taken), the board held so that no two are
      # written; the item becomes that
      # image file (its id, place and who placed it kept; source: the board
      # file and version it was made from). Refused 'done' when the board is
      # an image already, 'stale' when it is not one waiting at version.
      # Returns the item.
      def take_whiteboard_image(item_id, version:, names:, epoch:)
        change do |data|
          check_epoch!(epoch)
          item = data['items'][item_id.to_s] or raise Refused, 'stale'
          raise Refused, 'done' if item.dig('board_source', 'sha256') == version
          raise Refused, 'stale' unless pending_image?(item) && item.dig('file', 'sha256') == version

          board_path = item.dig('file', 'path')
          written = names.lazy.map { |name| yield name }.find(&:itself) or raise Refused, 'no free name'
          item['file'] = FileItem.entry_for(written, wait: 0)
          item['board_source'] = { 'path' => board_path, 'sha256' => version }
          @verdicts.delete(item['id'])
          @texts.delete(item['id'])
          record!(data, { 'kind' => 'whiteboard_image', 'item_id' => item['id'] }, { actor: 'user' })
          deep_dup(item)
        end
      rescue FileItem::Refused => e
        raise Refused, e.message
      end

      # The picture of a page item (PagePictures) was kept at path (in the
      # chat's folder): the item becomes that image, with the page's address
      # and title. A page no longer waiting (taken off) is left.
      # digest: of the picture, kept on its browser for the next turn's
      # picture to be compared with (only a picture that was kept).
      def page_pictured(item_id, path:, url:, title:, digest: nil)
        change do |data|
          item = data['items'][item_id.to_s]
          next nil unless item && pending_page?(item)

          instance = item.dig('page', 'instance')
          browser = data['items'].values.find { |i| i['kind'] == 'browser' && i.dig('browser', 'instance') == instance }
          browser['browser'] = browser['browser'].merge('pictured' => digest, 'pictured_item' => item['id']) if browser && digest

          item['kind'] = 'file'
          item['file'] = FileItem.entry_for(path, wait: 0)
          item['page'] = { 'url' => url, 'title' => title, 'app' => item.dig('page', 'app') }.compact
          record!(data, { 'kind' => 'page_pictured', 'item_id' => item['id'] }, { actor: item['by'] })
          deep_dup(item)
        end
      rescue FileItem::Refused
        page_unpictured(item_id, url: url, title: title)
      end

      # A picture taken as a turn ended (digest: of its image) that shows what
      # the last kept one of the same browser showed when the picture was
      # asked for: its page item goes, so the same page is not kept again,
      # and the turn that asked for it shows the earlier one. On another
      # address (href), or of another application, the page is a bookmark of
      # its own that shares the earlier picture. Returns whether no picture is to be kept for it
      # (false also when the earlier one is no longer on the board).
      def page_repeats!(item_id, digest)
        change do |data|
          item = data['items'][item_id.to_s]
          next false unless item && pending_page?(item)
          next false unless item.dig('page', 'last') == digest

          earlier = data['items'][item.dig('page', 'last_item')]
          next false unless earlier && earlier['kind'] == 'file' && earlier['page'].is_a?(Hash)

          if earlier['href'] == item['href'] && earlier.dig('page', 'app') == item.dig('page', 'app')
            data['items'].delete(item['id'])
            (earlier['repeats'] ||= []) << item['id']
          else
            item['kind'] = 'file'
            item['file'] = deep_dup(earlier['file'])
            item['page'] = item['page'].slice('url', 'title', 'app')
          end
          true
        end
      end

      # No picture of a page item could be taken: it is a link to the page
      # (its address and title when known).
      def page_unpictured(item_id, url: nil, title: nil)
        change do |data|
          item = data['items'][item_id.to_s]
          next nil unless item && pending_page?(item)

          item['page'] = { 'status' => 'link', 'url' => url || item.dig('page', 'url'),
                           'title' => title || item.dig('page', 'title') }.compact
          deep_dup(item)
        end
      end

      # The page the chat's browser instance shows now, as a tool reported it
      # (Look::Browser's public form of its address and its title): kept on
      # its item, in memory as the item is, for the page items made of it.
      # The browser was acted on in this turn (a topic of it). page: the
      # result told the page it shows (its address nil when it has none that
      # can be shown). A page the user moved it to (by) is told to the AI as
      # a change.
      def note_page(instance, url:, title:, page: true, by: 'agent', href: nil)
        change do |data|
          item = data['items'].values.find { |i| i['kind'] == 'browser' && i.dig('browser', 'instance') == instance }
          next unless item

          item['touched'] = true
          next unless page

          moved = url != item.dig('browser', 'url')
          item['browser'] = item['browser'].merge('url' => url, 'title' => title, 'href' => href).compact
          record!(data, { 'kind' => 'page_opened', 'item_id' => item['id'] }, { actor: 'user' }) if moved && url && by == 'user'
        end
        nil
      end

      # The address the chat's browser (instance) shows now, in full but for
      # its user information (WorkScreen::PageInfo.href): kept on its item
      # only, to open the page again once the browser closed (last_page).
      # Never told to the agent, nor shown in a view.
      def note_href(instance, href)
        return unless href

        change do |data|
          item = data['items'].values.find { |i| i['kind'] == 'browser' && i.dig('browser', 'instance') == instance }
          item['browser'] = item['browser'].merge('href' => href) if item && item.dig('browser', 'href') != href
          nil
        end
      end

      # The page the chat's browser showed when it last closed ({ 'url' =>
      # the full address, 'title' => }), or nil.
      def last_page
        @lock.synchronize { deep_dup(@data['last_page']) }
      end

      # The files of the whiteboards closed in this chat (the last closed
      # last), kept to open again; deleted with the chat's workbench
      # (Retention).
      def closed_boards
        @lock.synchronize { Array(@data['closed_boards']).dup }
      end

      # The kept state of a whiteboard state item_id in the drawer, at
      # version ({ 'path', 'sha256', 'dev', 'ino' }). Refused 'not_kept' for
      # an item that keeps none, 'stale' for another version.
      def whiteboard_state(item_id, version:)
        @lock.synchronize do
          item = @data['items'][item_id.to_s]
          state = item && in_drawer?(item, Area::WHITEBOARD) ? item['state'] : nil
          raise Refused, 'not_kept' unless state.is_a?(Hash)
          raise Refused, 'stale' unless state['sha256'] == version.to_s

          deep_dup(state)
        end
      end

      # The open whiteboard board_id, at version, is kept as a state in its
      # drawer before a restore writes over it (none is made when its last
      # state is that version). Returns that state's id. Refused (nothing
      # kept, the board left as it is) when it is not the open board at
      # version, for the user while a reply runs, and 'not_saved' when no
      # copy could be written.
      def keep_whiteboard_state!(board_id, version:, origin:, epoch:)
        change do |data|
          check_epoch!(epoch)
          raise Refused, BUSY if user?(origin) && @reply

          board = data['items'][board_id.to_s]
          raise Refused, FROZEN unless board && editable_whiteboard?(board)
          raise Refused, 'changed' unless board.dig('file', 'sha256') == version.to_s

          kept = data['items'][board['picture_id'].to_s]
          next kept['id'] if board['pictured'] == version.to_s && kept&.dig('state', 'sha256') == version.to_s

          # A last copy that keeps no state (made before states were kept)
          # does not stand for one.
          board.delete('pictured')
          copy = board_copy_of!(data, board) or raise Refused, 'not_saved'
          retire!(data)
          copy
        end
      end

      # The ids of the pictures of the browser the turn of by (request_id)
      # left, as a turn's work screen shows them in its Browser tab.
      def turn_pictures(request_id, by)
        turn = { 'request_id' => request_id, 'by' => by }
        @lock.synchronize do
          @data['items'].values.select { |item| item['turn'] == turn && Area.of(item) == Area::BROWSER }.map { |item| item['id'] }
        end
      end

      # The address to open the browser's page item_id (a page in the
      # browser's drawer) again, in full but for its user information; nil
      # when none was kept. The picture is not needed.
      def bookmark_href(item_id)
        @lock.synchronize do
          item = @data['items'][item_id.to_s]
          item && in_drawer?(item, Area::BROWSER) ? item['href'] : nil
        end
      end

      # Takes off the items that left a drawer (retire!) and that no turn's
      # record (references: the ids TurnRecords.references gives) or item
      # on the board names, and moves the files only they named to the
      # chat's trash (DrawerTrash: when each is still the file written).
      # Returns how many files were moved.
      def sweep_retired!(references: nil)
        return 0 unless @lock.synchronize { @data['items'].each_value.any? { |item| item['retired'] } }

        references ||= TurnRecords.references(@chat_id, store: @store)
        return 0 unless references

        files = change do |data|
          gone = data['items'].values.select do |item|
            item['retired'] && item['place'] == 'stash' && !referenced?(data, item, references)
          end
          gone.each { |item| data['items'].delete(item['id']) }
          data[LOOKED]&.select! { |id| data['items'].key?(id) }
          left = data['items'].values
          gone.flat_map { |item| files_of(item) }.uniq { |file| file['path'] }
              .reject { |file| left.any? { |item| files_of(item).any? { |other| other['path'] == file['path'] } } }
        end
        DrawerTrash.move(@chat_id, files)
      end

      # The AI looked at item_id in this turn: an open item it looked at is
      # a topic of the turn (a picture of it is kept as the turn ends).
      # Looking at the open whiteboard leaves no new state: its turn shows
      # the state the board is in (its last copy).
      def looked_at!(item_id)
        change do |data|
          item = data['items'][item_id.to_s]
          item['touched'] = true if item && item['kind'] == 'browser'
          item['looked'] = true if item && editable_whiteboard?(item)
          # A look's line under the reply names the item: kept as named
          # (referenced?) while it is on the board.
          looks = (data[LOOKED] ||= [])
          looks << item['id'] if item && !looks.include?(item['id'])
          nil
        end
      end

      # The number of a new whiteboard: after taken (the highest of the
      # files) and after every board made on this work screen.
      def board_number(taken)
        change do |data|
          data['board_number'] = [taken.to_i, data['board_number'].to_i].max + 1
        end
      end

      # The picture a turn shows for its picture item_id: the earlier one
      # when that turn's picture repeated it (page_repeats!).
      def repeated(item_id)
        @lock.synchronize do
          @data['items'].values.find { |item| Array(item['repeats']).include?(item_id.to_s) }&.fetch('id') || item_id
        end
      end

      # The copy a turn left of the open whiteboard (item: as the turn's
      # record has it, naming the copy of a turn the board was a topic of),
      # shown on the turn's card. Its id, or nil when it is no longer on the
      # board or shows nothing (blank).
      def turn_board_copy(item)
        @lock.synchronize do
          copy = @data['items'][item['picture'].to_s]
          copy && !copy['turn_copy'].nil? && !copy['blank'] ? copy['id'] : nil
        end
      end

      # A state kept of a whiteboard at version (a turn's copy of it, not
      # blank), the newest: its id, or nil.
      def whiteboard_state_of(version)
        return nil unless version.is_a?(String) && !version.empty?

        @lock.synchronize do
          @data['items'].values.reverse.find { |item| item['turn_copy'] == version && !item['blank'] }&.fetch('id')
        end
      end

      # How an item of an earlier turn's desk (as the turn's record or
      # Channel.turn_view has it; the turn of by, request_id) goes back to
      # the present work screen: { 'action', 'item_id' } with action bring
      # (into Now, as it is now), restore (the open whiteboard is made the
      # state the turn left, 'version' naming it) or page (the address the
      # browser was at opens again); nil for one on the desk already or no
      # longer kept.
      def way_back(item, request_id, by)
        @lock.synchronize do
          if item['render'] == 'whiteboard' && item['place'] == 'current' && !item['frozen']
            next if @data['items'].dig(item['id'], 'file', 'sha256') == item['version'] && open_whiteboard(@data)

            state = @data['items'].values.reverse.find do |kept|
              in_drawer?(kept, Area::WHITEBOARD) && kept['state'].is_a?(Hash) && !kept['blank'] &&
                (kept['id'] == item['picture'] || kept['turn_copy'] == item['version'])
            end
            next state && { 'action' => 'restore', 'item_id' => state['id'], 'version' => state.dig('state', 'sha256') }
          end

          if item['kind'] == 'browser'
            turn = { 'request_id' => request_id, 'by' => by }
            named = [item['id'], item['picture']].compact
            page = @data['items'].values.reverse.find do |kept|
              in_drawer?(kept, Area::BROWSER) && kept['href'] &&
                (named.include?(kept['id']) || Array(kept['repeats']).intersect?(named) || kept['turn'] == turn)
            end
            next page && { 'action' => 'page', 'item_id' => page['id'] }
          end

          kept = @data['items'][item['id']]
          { 'action' => 'bring', 'item_id' => kept['id'] } if kept && kept['place'] == 'stash' && !kept['retired']
        end
      end

      # The whiteboard open in Now ({ id, path }), or nil.
      def open_whiteboard_item
        @lock.synchronize do
          item = open_whiteboard(@data)
          item && { id: item['id'], path: item.dig('file', 'path') }
        end
      end

      # The chat's browser instance closes now (a tool closes or replaces
      # it): its item goes. No picture is taken: what was worth keeping was
      # kept as the turns it was a topic of ended.
      def close_browser!(instance)
        change do |data|
          item = data['items'].values.find { |i| i['kind'] == 'browser' && i.dig('browser', 'instance') == instance }
          close_browser_item!(data, item, 'browser_closed') if item
          nil
        end
      end

      # The chat's browser closed some other way (idle, gone, replaced): the
      # items of browsers no longer open go.
      def closed_browsers!
        change do |data|
          data['items'].values.select { |item| item['kind'] == 'browser' && browser_status(item) != 'open' }
                       .each { |item| close_browser_item!(data, item, 'browser_closed') }
          nil
        end
      end

      # The whiteboard in Now that can be drawn on, the one made last first;
      # nil when there is none.
      def editable_whiteboard
        @lock.synchronize do
          deep_dup(@data['items'].values.reverse.find { |item| editable_whiteboard?(item) })
        end
      end

      # Whether a reply's turn is open (the user does not change the desk).
      def replying?
        @lock.synchronize { !@reply.nil? }
      end

      # Moves the item into current (bring) or puts it away (stash) for the
      # AI, in its reply. Refused for an item not on the board, and for
      # current when it is full. Returns the item.
      def move(item_id:, to:, origin:, epoch:)
        raise Refused, 'unknown place' unless %w[current stash].include?(to)

        change do |data|
          check_epoch!(epoch)
          item = data['items'][item_id.to_s] or raise Refused, 'that item is not on the work screen now'
          raise Refused, BROWSER_STASH if to == 'stash' && browser_status(item) == 'open'
          raise Refused, WHITEBOARD_STASH if to == 'stash' && editable_whiteboard?(item)

          to == 'current' ? into_current!(data, item, origin) : put_away!(data, item, origin)
          deep_dup(data['items'][item['id']])
        end
      end

      # What a message from the tab's connection (generation) tells of the
      # board (Observation): the items as a view shows them, the one the
      # connection selected, and what the server served of it as text, read
      # together under the lock (the statuses are then read from the files).
      # nil for a connection that is no longer the tab's.
      def observe(tab:, generation:)
        data, selected, text, sent_away = @lock.synchronize do
          next nil unless live?(tab, generation)

          held = @selected[tab.to_s]
          id = held && held[:generation] == generation && @data['items'].key?(held[:item_id]) ? held[:item_id] : nil
          shown = id && @texts[id]
          version = id && version_of(@data.dig('items', id))
          [deep_dup(@data), id, shown && shown[:sha256] == version ? shown.slice(:lines, :truncated) : nil, @sent_away.dup]
        end
        return nil unless data

        told = data['told'].to_i
        kept = data['items'].values.reject { |item| item['retired'] }
        { epoch: Monadic::Workspace::Chats.epoch(@chat_id), selected: selected, text: text, sent_away: sent_away,
          items: kept.map { |item| public_item(item) }, layers: public_layers(data),
          drawers: DRAWERS.to_h { |area| [area, kept.count { |item| in_drawer?(item, area) }] },
          events: Array(data['events']).select { |e| e['seq'].to_i > told },
          events_tail: data['event_seq'].to_i, events_lost: data['events_lost'].to_i > told }
      end

      # A finished reply was told of the board's events up to tail (what
      # its message's observation held): those are not told again. Never
      # goes back (replies that finish out of order).
      def told!(tail)
        return if tail.to_i <= @lock.synchronize { @data['told'].to_i }

        change do |data|
          data['told'] = [data['told'].to_i, tail.to_i].max
          nil
        end
      end

      # Places a generator's image in the chat's folder and puts it on the
      # board, under the board's lock: the chat must be at epoch and the
      # reply not stopped (unless_closed) when it starts. Once those checks
      # pass the image is this chat's: a Cancel or a Reset that comes while
      # it is placed does not cut it off (change). Returns the item.
      #
      # A run is placed once. The same run again (same chat, reply and
      # bytes) gives the item it put on the board; when the user took that
      # item off, it is not put back (PlacedOnly). A run of another image is
      # refused.
      #
      # Refused (nothing placed) at another epoch, for a
      # stopped reply, for bytes that are not an image. PlacedOnly when the
      # image was placed and the board did not take it.
      def add_image(bytes:, epoch:, origin:, name:, run:, app_name:, derived_from: nil, unless_closed: nil)
        image = ImageCheck.check!(bytes)
        record = nil
        change do |data|
          check_epoch!(epoch)
          raise Refused, 'the reply was stopped' if unless_closed&.call

          if (placed = placed_item(data, run, origin[:request_id], bytes))
            select_for_origin(origin, placed['id'])
            next placed
          end

          place = target_place!(data, origin)
          record = Artifact.place!(chat_id: @chat_id, app_name: app_name, bytes: bytes, image: image, name: name,
                                   run: run, request_id: origin[:request_id], derived_from: derived_from)
          item_id = "i_#{SecureRandom.hex(10)}"
          placed!(data, {
                    'id' => item_id, 'kind' => 'image', 'origin' => kept_origin(origin), 'mid' => nil,
                    'artifact' => stringify(Artifact.entry(record).merge('width' => record[:width], 'height' => record[:height]))
                  }, place, origin)
          if place == 'stash'
            record!(data, placed_event(item_id, place), origin)
          else
            select_for_origin(origin, item_id)
          end
          deep_dup(data['items'][item_id])
        end
      rescue Artifact::NotPlaced => e
        raise PlacedOnly.new(e.message, path: e.path) if e.path

        raise Refused, e.message
      rescue SystemCallError, IOError => e
        raise unless record

        raise PlacedOnly.new("the work screen could not take the image (#{e.class.name.split('::').last})",
                             path: record[:copy_path])
      end

      # Opens a file of the shared folder on the board (FileItem): a file the
      # board has is selected rather than added again, and taken at the
      # version it has now (the board refers to the file and keeps no copy,
      # so an item of an earlier version would show nothing of it). origin:
      # who opened it (actor :user from the
      # Shared Folder panel, :agent from a tool), and the tab and connection
      # it was opened for (tab:, generation:), which then selects it.
      # Returns [item, added]. Refused at another epoch, for a file the work
      # screen does not show, or when Now is full (FULL);
      # FileItem::Busy when no turn to read it came within wait.
      # wait: seconds to wait for a turn to read the file (FileItem.turn).
      # sha256: the version asked for (a message's record names it): another
      # version, as read now, is refused ('changed') and not added.
      # event: what the change was, for an item already there (a
      # whiteboard's edit: its counts); a new item is told as placed.
      # draft: what a conversation record put by the server says of itself
      # ({ 'source_chat_id' => … }, Library::ConversationDraft); kept on the
      # item, so it stays when the file is edited.
      # open_board: a whiteboard Whiteboard.create made, the one open board
      # (refused while another is open); any other whiteboard file is kept
      # as it is (frozen).
      def add_file(path:, origin:, epoch:, wait: FileItem::READ_WAIT, sha256: nil, event: nil, attachment_id: nil, draft: nil,
                   open_board: false, upload: nil)
        entry = FileItem.entry_for(path, wait: wait)
        raise Refused, 'changed' if sha256 && entry['sha256'] != sha256

        # The upload it came from (the ledger's), for the tools that use it.
        entry['attachment_id'] = attachment_id if attachment_id

        change do |data|
          check_epoch!(epoch)
          raise Refused, 'not_allowed' if origin[:actor].to_s == 'user' && !live?(origin[:tab], origin[:generation])

          # One that left a drawer stays as the cards have it: the file
          # opened again is an item of its own.
          found = data['items'].values.find do |item|
            item['kind'] == 'file' && item.dig('file', 'path') == entry['path'] && !item['retired']
          end
          if found
            # What is seen of the file now is taken (the same bytes saved
            # again, or new ones), and what a use found before is dropped.
            # The upload it came from stays while the version is the same.
            # The board create made, opened from the folder meanwhile.
            if open_board && found['frozen']
              raise Refused, WHITEBOARD_OPEN if open_whiteboard(data)

              found.delete('frozen')
            end
            reopened!(data, entry['path']) if open_board
            kept = found.dig('file', 'attachment_id')
            entry['attachment_id'] ||= kept if kept && found.dig('file', 'sha256') == entry['sha256']
            found['file'] = entry
            found['draft'] = stringify(draft) if draft
            @verdicts.delete(found['id'])
            @texts.delete(found['id'])
            opened!(found) unless event
            # Opened again (not an edit of it): it comes into Now.
            into_current!(data, found, origin) unless event || (late?(origin) && !open_board)
            select_for_origin(origin, found['id'])
            bring_late!(data, found, origin) unless event || open_board
            record!(data, event.merge('item_id' => found['id']), origin) if event
            next [deep_dup(found), false]
          end

          raise Refused, WHITEBOARD_OPEN if open_board && open_whiteboard(data)

          reopened!(data, entry['path']) if open_board

          place = target_place!(data, origin, open: open_board)
          item_id = "i_#{SecureRandom.hex(10)}"
          frozen = true if !open_board && Monadic::Workspace::SharedFolderPreview.render_for(entry['path'].to_s) == 'whiteboard'
          placed!(data, { 'id' => item_id, 'kind' => 'file', 'origin' => kept_origin(origin), 'mid' => nil,
                          'file' => entry, 'draft' => (stringify(draft) if draft), 'frozen' => frozen,
                          'upload' => upload_mark(upload, entry, origin) }.compact, place, origin)
          select_for_origin(origin, item_id) unless place == 'stash'
          record!(data, placed_event(item_id, place), origin)
          [deep_dup(data['items'][item_id]), true]
        end
      rescue FileItem::Refused => e
        raise Refused, e.message
      end

      # Whether the user put browser instance away (it is being closed).
      def browser_put_away?(instance)
        @lock.synchronize { @browsers_off.include?(instance) }
      end

      # The chat's browser (instance: BrowserOwner's number for it) opened:
      # it is put on the board, and the tab of origin selects it. The same
      # browser again is selected, not added; one the user took off is not
      # put back (nil). Returns the item or nil.
      def add_browser(instance:, origin:, epoch:)
        change do |data|
          check_epoch!(epoch)
          next nil if @browsers_off.include?(instance)

          found = data['items'].values.find { |item| item['kind'] == 'browser' && item.dig('browser', 'instance') == instance }
          if found
            select_for_origin(origin, found['id'])
            next deep_dup(found)
          end

          place = target_place!(data, origin, open: true)
          item_id = "i_#{SecureRandom.hex(10)}"
          placed!(data, { 'id' => item_id, 'kind' => 'browser', 'origin' => kept_origin(origin), 'mid' => nil,
                          'browser' => { 'instance' => instance } }, place, origin)
          select_for_origin(origin, item_id)
          deep_dup(data['items'][item_id])
        end
      end

      # An entry of the Library opened on the board (entry: EntryText.of),
      # shown as EntryText.shown says (its kept file, or its text, at that
      # version): the tab of origin selects it. The same entry at the same
      # version again is selected, not added. Returns [item, added].
      def add_library(entry:, origin:, epoch:)
        shown = Monadic::Library::EntryText.shown(entry)
        record = { 'id' => entry[:id].to_s, 'title' => entry[:title].to_s, 'version' => shown[:version].to_s,
                   'preview' => shown[:preview], 'source' => shown[:source], 'original' => shown[:original],
                   'content_type' => shown[:content_type] }.compact
        change do |data|
          check_epoch!(epoch)
          raise Refused, 'not_allowed' if origin[:actor].to_s == 'user' && !live?(origin[:tab], origin[:generation])

          found = data['items'].values.find do |item|
            item['kind'] == 'library' && item.dig('library', 'id') == record['id'] && item.dig('library', 'version') == record['version']
          end
          if found
            late?(origin) ? bring_late!(data, found, origin) : into_current!(data, found, origin)
            select_for_origin(origin, found['id'])
            next [deep_dup(found), false]
          end

          place = target_place!(data, origin)
          item_id = "i_#{SecureRandom.hex(10)}"
          placed!(data, { 'id' => item_id, 'kind' => 'library', 'origin' => kept_origin(origin), 'mid' => nil,
                          'library' => record }, place, origin)
          select_for_origin(origin, item_id) unless place == 'stash'
          record!(data, placed_event(item_id, place), origin)
          [deep_dup(data['items'][item_id]), true]
        end
      end

      # The Library item's record at the version given (no Library read).
      def library_entry(item_id, version:)
        record = @lock.synchronize { deep_dup(@data.dig('items', item_id, 'library')) } or raise Artifact::NotAllowed, 'no such entry'
        raise Artifact::Changed, 'the entry changed after it was opened' unless record['version'] == version

        record
      end

      # An item already on the board, brought before the tab of origin (the
      # reply's): it selects it, and the page shows it as it shows an item
      # made for it. Refused at another epoch, or for an item that is not
      # on the board (no other one is shown in its place). Returns the item.
      def bring(item_id:, origin:, epoch:)
        change do |data|
          check_epoch!(epoch)
          item = data['items'][item_id.to_s] or raise Refused, 'that item is not on the work screen now'
          raise Refused, LEFT_DRAWER if item['retired']

          opened!(item)
          late?(origin) ? bring_late!(data, item, origin) : into_current!(data, item, origin)
          select_for_origin(origin, item['id'])
          deep_dup(data['items'][item['id']])
        end
      end

      # The bytes of a file item, read now and checked against its version
      # (FileItem.read), with its entry. sha256: the version the asker was
      # given (a token); another version is Artifact::Changed.
      # limit: the most bytes this use takes (FileItem.read).
      def file_read(item_id, sha256:, limit: FileItem::LIMIT)
        entry = file_entry(item_id, sha256: sha256)
        { entry: entry, bytes: FileItem.read(entry, limit: limit) }
      end

      # The file item's entry at the version sha256, without reading the file.
      def file_entry(item_id, sha256:)
        entry = @lock.synchronize { deep_dup(@data.dig('items', item_id, 'file')) } or raise Artifact::NotAllowed, 'no such file'
        raise Artifact::Changed, 'the file changed after it was opened' unless entry['sha256'] == sha256

        entry
      end

      # The subtitles made for the video item item_id at the version sha256:
      # a WebVTT file of the chat's folder (path, in the shared folder) its
      # player shows. Returns whether the item took them (a video at that
      # version).
      def attach_subtitles(item_id, sha256:, path:)
        change do |data|
          item = data['items'][item_id.to_s]
          next false unless item && item['kind'] == 'file' && item.dig('file', 'preview') == 'video' &&
                            item.dig('file', 'sha256') == sha256

          item['subtitles'] = { 'sha256' => sha256, 'path' => path.to_s }
          true
        end
      end

      # The path of the subtitles of the video item item_id at the version
      # sha256, or nil.
      def subtitles_of(item_id, sha256:)
        @lock.synchronize do
          item = @data.dig('items', item_id.to_s)
          subtitled?(item) && item.dig('file', 'sha256') == sha256 ? item.dig('subtitles', 'path') : nil
        end
      end

      # A use of the file item found it changed or missing (status) at the
      # version sha256: views say so until it is opened again.
      def mark(item_id, sha256:, status:)
        @lock.synchronize do
          item = @data.dig('items', item_id)
          next unless item && %w[file library].include?(item['kind']) && version_of(item) == sha256

          @verdicts[item_id] = { sha256: sha256, status: status }
        end
      end

      # The text item item_id shows lines lines of the version sha256
      # (truncated: only its beginning), as served.
      def note_text(item_id, sha256:, lines:, truncated:)
        @lock.synchronize do
          item = @data.dig('items', item_id)
          next unless item && %w[file library].include?(item['kind']) && version_of(item) == sha256

          @texts[item_id] = { sha256: sha256, lines: lines, truncated: truncated }
        end
      end

      # What note_text kept for the item's version, or nil (not served yet).
      def text_shown(item_id, sha256:)
        @lock.synchronize do
          shown = @texts[item_id]
          shown && shown[:sha256] == sha256 ? shown.slice(:lines, :truncated) : nil
        end
      end

      # The tab's connection (generation) selects item_id, or nothing (nil).
      # Refused for an item that is not on the board. Returns item_id.
      # Refused too when the connection is no longer the tab's (live?): an
      # older connection does not replace what a newer one selected.
      def select(tab:, generation:, item_id:)
        choose(tab: tab, generation: generation, item_id: item_id).first
      end

      # select, and the number this selection took: [item_id, serial].
      def choose(tab:, generation:, item_id:)
        @lock.synchronize do
          raise Refused, 'not_allowed' unless live?(tab, generation)
          raise Refused, 'no such item' if item_id && !@data['items'].key?(item_id)

          [item_id, selected!(tab, generation, item_id)[:serial]]
        end
      end

      # What the tab's connection has selected and the number of that
      # selection: [item_id or nil, serial or nil].
      def selection(tab:, generation:)
        @lock.synchronize do
          held = @selected[tab.to_s]
          next [nil, nil] unless held && held[:generation] == generation && live?(tab, generation)

          [@data['items'].key?(held[:item_id]) ? held[:item_id] : nil, held[:serial]]
        end
      end

      # Selects item_id for the tab's connection only when it selects
      # nothing (checked and done under one lock). quiet: an item for an
      # empty work screen only (the notes after a reply): the page shows it
      # where nothing is shown and brings nothing forward. Returns whether
      # it was selected.
      def offer(tab:, generation:, item_id:, quiet: false)
        @lock.synchronize do
          next false unless live?(tab, generation) && @data['items'].key?(item_id)

          held = @selected[tab.to_s]
          next false if held && held[:generation] == generation && @data['items'].key?(held[:item_id])

          selected!(tab, generation, item_id)[:quiet] = quiet
          true
        end
      end

      # selection, and whether it was offered quietly (offer), read
      # together: [item_id or nil, serial or nil, quiet].
      def selection_with_quiet(tab:, generation:)
        @lock.synchronize do
          held = @selected[tab.to_s]
          next [nil, nil, false] unless held && held[:generation] == generation && live?(tab, generation)

          item_id = @data['items'].key?(held[:item_id]) ? held[:item_id] : nil
          [item_id, held[:serial], !!(item_id && held[:quiet])]
        end
      end

      # What the tab's connection has selected (an item still on the board),
      # or nil (also for a connection that is no longer the tab's).
      def selected(tab:, generation:)
        @lock.synchronize do
          held = @selected[tab.to_s]
          next nil unless held && held[:generation] == generation && live?(tab, generation)

          @data['items'].key?(held[:item_id]) ? held[:item_id] : nil
        end
      end

      # What a look reads: the item the tab's connection has selected,
      # copied as it is now (its version included), and the number of that
      # selection. nil when nothing is selected, and :connection_gone when
      # the connection is no longer the tab's.
      Target = Struct.new(:item, :serial)

      def look_target(tab:, generation:)
        @lock.synchronize do
          next :connection_gone unless tab && generation && live?(tab, generation)

          held = @selected[tab.to_s]
          next nil unless held && held[:generation] == generation

          item = @data['items'][held[:item_id]]
          item && Target.new(deep_dup(item), held[:serial])
        end
      end

      # Whether item (as it was read) is still on the board at the same
      # version.
      def still_there?(item)
        @lock.synchronize do
          now = @data['items'][item['id']]
          now && version_of(now) == version_of(item)
        end
      end

      # Whether the tab's connection still has item (look_target) selected,
      # at the same version, and (given serial) by the same selection.
      def still_selected?(tab:, generation:, item:, serial: nil)
        @lock.synchronize do
          held = @selected[tab.to_s]
          now = held && held[:generation] == generation && live?(tab, generation) && @data['items'][held[:item_id]]
          now && now['id'] == item['id'] && version_of(now) == version_of(item) && (serial.nil? || held[:serial] == serial)
        end
      end

      # The connection closed: what it selected is no longer kept for it,
      # nor the tab of the work screen it shows, nor a tab to bring forward.
      def drop_selection(tab, generation)
        @lock.synchronize do
          [@selected, @shown_areas, @views, @focus].each do |held|
            held.delete(tab.to_s) if held.dig(tab.to_s, :generation) == generation
          end
        end
      end

      # The tab of the work screen (an Area) the tab's connection shows now,
      # as its page said (WORKBENCH_SELECT). Refused for another word, and
      # for a connection that is no longer the tab's.
      def show_area!(tab:, generation:, area:)
        raise Refused, 'unknown area' unless Area::TABS.include?(area)

        @lock.synchronize do
          raise Refused, 'not_allowed' unless live?(tab, generation)

          @shown_areas[tab.to_s] = { generation: generation, area: area }
          area
        end
      end

      # Items a view names, at most.
      VIEW_MAX = 12

      # The items the tab's connection has in view in the files tab now, the
      # one most in view first, as its page said (WORKBENCH_IN_VIEW): those on
      # the board are kept. Nothing is selected by it.
      def in_view!(tab:, generation:, items:)
        ids = Array(items).grep(String).uniq.first(VIEW_MAX)
        @lock.synchronize do
          raise Refused, 'not_allowed' unless live?(tab, generation)

          @views[tab.to_s] = { generation: generation, items: ids.select { |id| @data['items'].key?(id) } }
        end
      end

      # The items the tab's connection last said it has in view that are
      # still on the board, the one most in view first.
      def in_view(tab:, generation:)
        @lock.synchronize do
          held = @views[tab.to_s]
          next [] unless held && held[:generation] == generation && live?(tab, generation)

          held[:items].select { |id| @data['items'].key?(id) }
        end
      end

      # The tab of the work screen the tab's connection last said it shows,
      # or nil.
      def shown_area(tab:, generation:)
        @lock.synchronize do
          held = @shown_areas[tab.to_s]
          held && held[:generation] == generation && live?(tab, generation) ? held[:area] : nil
        end
      end

      # What the tab's connection has selected, read together: { id:,
      # serial:, version:, area: }, or nil.
      def selected_at(tab:, generation:)
        @lock.synchronize do
          held = @selected[tab.to_s]
          item = held && held[:generation] == generation && live?(tab, generation) && @data['items'][held[:item_id]]
          item && { id: item['id'], serial: held[:serial], version: version_of(item), area: Area.of(item) }
        end
      end

      # The AI's work on area succeeded for the reply request_id (or a live
      # voice turn, voice): the tab's connection is to bring that tab of the
      # work screen forward, once (focus_for). Nothing for a connection that
      # is no longer the tab's, nor for a reply that is not the one running
      # (a job that finished after its reply). A voice turn names the tab
      # the user had in front as they began to speak (since): the page
      # judges by it whether the user moved since. ended: work that belongs
      # after the end of its reply (WorkScreen::AppVersions), taken while no
      # other runs. Returns whether it was taken.
      def focus!(tab:, generation:, area:, request_id:, voice: false, since: nil, ended: false)
        return false unless Area::TABS.include?(area) && tab && generation

        @lock.synchronize do
          next false unless live?(tab, generation) && (voice || (ended ? @reply.nil? : !@reply.nil? && @reply == request_id))

          @focus_serial += 1
          @focus[tab.to_s] = { generation: generation, area: area, serial: @focus_serial, voice: voice,
                               request_id: (request_id unless voice),
                               since: Area::TABS.include?(since) ? since : nil }
          @reply_focus = area unless voice || ended
          true
        end
      end

      # The tab the AI's latest work brought forward for the tab's
      # connection ({ 'area', 'serial' }, and for a voice turn 'voice' and
      # 'since'; the page brings it forward once for each serial), or nil.
      def focus_for(tab:, generation:)
        @lock.synchronize do
          held = @focus[tab.to_s]
          next nil unless held && held[:generation] == generation && live?(tab, generation)

          out = { 'area' => held[:area], 'serial' => held[:serial] }
          if held[:voice]
            out['voice'] = true
            out['since'] = held[:since]
          end
          out
        end
      end

      # The id of the item that stands for area itself: the open whiteboard,
      # or the open browser; nil for files, or when none is open.
      def live_item(area)
        @lock.synchronize do
          case area
          when Area::WHITEBOARD then open_whiteboard(@data)&.fetch('id')
          when Area::BROWSER then @data['items'].values.find { |item| browser_status(item) == 'open' }&.fetch('id')
          end
        end
      end

      # The put-away items whose name holds query (any case), the newest
      # first: { items: [{ 'id', 'kind', 'name' }] (at most limit), total: }.
      # area: only those of that Area (the files put away, the whiteboard's
      # states, the browser's pages). With a block, only the items it takes
      # (given each item's record). Neither what left a drawer nor a page on
      # an address that is not public is among them.
      def find_put_away(query, limit: 20, area: nil)
        needle = query.to_s.strip.downcase
        found = @lock.synchronize do
          @data['items'].values.reverse.filter_map do |item|
            next unless item['place'] == 'stash'
            next if item['retired'] || local_page_item?(item)
            next if area && Area.of(item) != area
            next if block_given? && !yield(item)

            name = name_of(item)
            { 'id' => item['id'], 'kind' => kind_name(item), 'name' => name } if name.downcase.include?(needle)
          end
        end
        { items: found.first(limit), total: found.size }
      end

      # The marks of item_id's original at its version that the message
      # request_id sent (new) and the others shown (earlier), or nil.
      def mark_counts(item_id, request_id)
        @lock.synchronize do
          item = @data['items'][item_id.to_s] or next nil
          origin = Marks.origin_of(item) or next nil
          Marks.counts(@data, origin, version_of(item), request_id)
        end
      end

      # Takes out what the message request_id recorded of the marks (it was
      # deleted). Returns how many marks it erased stayed erased (bringing
      # them back would show more than an item shows at most).
      def undo_marks(request_id)
        return 0 unless @lock.synchronize { Marks.recorded?(@data, request_id) }

        change { |data| Marks.undo!(data, request_id) }
      end

      # Whether the item is on the board and not put away.
      def on_desk?(item_id)
        @lock.synchronize do
          item = @data['items'][item_id.to_s]
          !item.nil? && item['place'] != 'stash'
        end
      end

      # The image of an item, read from the shared folder and checked
      # (Artifact.read): {id:, artifact_id:, sha256:, name:, content_type:,
      # bytes:}. Refused when the item is gone, its file changed or is gone.
      def image_input(item_id)
        entry = @lock.synchronize { deep_dup(@data.dig('items', item_id, 'artifact')) } or raise Refused, 'no such image'
        read = Artifact.read(entry['id'], chat_id: @chat_id)
        { id: item_id, artifact_id: entry['id'], sha256: read[:record][:sha256], name: entry['name'],
          content_type: read[:record][:content_type], bytes: read[:bytes] }
      rescue Artifact::Missing
        raise Refused, "the image #{entry['path']} is no longer in the shared folder"
      rescue Artifact::Changed
        raise Refused, "the image #{entry['path']} changed in the shared folder after it was made"
      rescue Artifact::NotAllowed
        raise Refused, 'no such image'
      end

      # The reply of request_id was recorded as the message mid, which names
      # item_ids: those of them the reply put on the board, and that have no
      # message yet, are that message's. Returns the ids of the items.
      def attach_reply(request_id, mid, item_ids)
        return [] if messageless(request_id, item_ids).empty?

        change do |data|
          messageless(request_id, item_ids, data).each { |item| item['mid'] = mid }.map { |item| item['id'] }
        end
      end

      # Takes the user's removal of an image. One change: the operation is
      # made and the board updated, so a second operation finds it. sha256 is
      # the image's the user's token was given for. Returns [:accepted,
      # operation] for a new operation, [:same, operation] for the same
      # operation sent again (also once the item is gone), or raises Refused.
      def accept(item_id:, action:, operation_id:, epoch:, sha256:)
        raise Refused, 'unknown action' unless ACTIONS.include?(action)
        raise Refused, 'invalid operation id' unless operation_id.is_a?(String) && operation_id.match?(/\A[A-Za-z0-9_-]{8,64}\z/)

        change do |data|
          check_epoch!(epoch)
          if (existing = data['operations'][operation_id])
            same = existing['item_id'] == item_id && existing['action'] == action && existing['sha256'] == sha256
            raise Refused, 'operation id used for another operation' unless same

            next [:same, deep_dup(existing)]
          end
          raise Refused, 'this image was removed' if data['removed'].key?(item_id)

          item = data['items'][item_id] or raise Refused, 'no such image'
          raise Refused, 'this item changed' unless version_of(item) == sha256
          raise Refused, BUSY if @reply

          state = user_operation!(data, item, action, operation_id)
          operation = { 'id' => operation_id, 'action' => action, 'item_id' => item_id, 'sha256' => sha256,
                        'state' => state, 'accepted_at' => Time.now.utc.iso8601 }
          data['operations'][operation_id] = operation
          data['operations'].shift while data['operations'].size > REMOVED_LIMIT
          [:accepted, deep_dup(operation)]
        end
      end

      def item(item_id)
        @lock.synchronize { deep_dup(@data['items'][item_id]) }
      end

      # The item a tool call names: by its id, or by the path or the file
      # name of what it holds (an image a reply made, a file) when one item
      # has it; nil otherwise.
      def item_named(ref)
        @lock.synchronize do
          found = @data['items'][ref]
          unless found
            named = @data['items'].values.select do |item|
              paths = [item.dig('artifact', 'path'), item.dig('file', 'path')].compact
              paths.include?(ref) || paths.any? { |path| File.basename(path) == ref }
            end
            found = named.first if named.size == 1
          end
          deep_dup(found)
        end
      end

      # The file item of path (relative to the shared folder), or nil.
      def item_at(path)
        @lock.synchronize { deep_dup(@data['items'].values.find { |i| i.dig('file', 'path') == path }) }
      end

      # Takes off the file and image items of paths (relative to the shared
      # folder), and of the files inside a folder among them: what a deleted
      # turn made and moved to the trash. Returns the ids taken off.
      def drop_files(paths)
        prefixes = Array(paths).map { |path| "#{path}/" }
        change do |data|
          gone = data['items'].values.select do |item|
            path = { 'file' => 'file', 'image' => 'artifact' }[item['kind']]&.then { |key| item.dig(key, 'path') }
            path && (paths.include?(path) || prefixes.any? { |prefix| path.start_with?(prefix) })
          end
          gone.each { |item| take_off!(data, item, 'turn_deleted') }
          gone.map { |item| item['id'] }
        end
      end

      private

      def fresh
        { 'schema' => Store::SCHEMA, 'chat_id' => @chat_id, 'board_id' => SecureRandom.hex(8),
          'revision' => 0, 'items' => {}, 'operations' => {}, 'removed' => {} }
      end

      # A change is not cut off by a thread being stopped (the reply's thread
      # when the reply is cancelled): the file placed, the ledger's record,
      # the manifest saved and the board held here stay together.
      def change
        Thread.handle_interrupt(Object => :never) do
          @lock.synchronize do
            working = deep_dup(@data)
            result = yield working
            Area.fill!(working['items'])
            settle_layers!(working)
            working['revision'] += 1
            @store.save(@chat_id, kept_data(working))
            @data = working
            result
          end
        end
      end

      # The items of request_id named in item_ids that have no message yet.
      def messageless(request_id, item_ids, data = nil)
        return [] unless request_id

        named = Array(item_ids)
        pick = lambda do |items|
          items.values.select do |item|
            named.include?(item['id']) && item.dig('origin', 'request_id') == request_id && item['mid'].nil?
          end
        end
        data ? pick.call(data['items']) : @lock.synchronize { pick.call(@data['items']) }
      end

      # Adds an event to the board's (inside change): the next number, who
      # made it (the origin's actor), what it was. The oldest go past
      # EVENT_LIMIT; when one not yet told goes, the next observation says
      # some were left out.
      def record!(data, event, origin)
        data['event_seq'] = data['event_seq'].to_i + 1
        actor = origin && (origin[:actor] || origin['actor'])
        events = (data['events'] ||= [])
        events << event.merge('seq' => data['event_seq'], 'by' => actor.to_s.empty? ? 'system' : actor.to_s)
        while events.size > EVENT_LIMIT
          gone = events.shift
          data['events_lost'] = gone['seq'] if gone['seq'].to_i > data['told'].to_i
        end
      end

      def check_epoch!(epoch)
        raise Refused, 'the chat was replaced' unless epoch == Monadic::Workspace::Chats.epoch(@chat_id)
      end

      # The mark of an upload's new item (UploadCopy.mark, from the ledger's
      # record by Channel.open_attachment): only for the user's upload and
      # the file it names, or nil.
      def upload_mark(upload, entry, origin)
        return nil unless upload.is_a?(Hash) && (origin[:source] || origin['source']).to_s == 'attachment'
        return nil unless upload['path'] == entry['path'] && upload['sha256'] == entry['sha256']

        upload
      end

      # The open whiteboard is closed: its item goes, its file is kept to
      # open again.
      def close_board!(data, item, removed_by)
        path = item.dig('file', 'path')
        # Its number is not given again, also once its file is gone.
        number = File.basename(path.to_s).delete_suffix(Whiteboard::EXTENSION)[Whiteboard::NAME, 1]
        data['board_number'] = [data['board_number'].to_i, number.to_i].max
        data['closed_boards'] = (Array(data['closed_boards']) - [path]) + [path]
        take_off!(data, item, removed_by)
      end

      # A board opened (made, or opened again) is no longer a closed one.
      def reopened!(data, path)
        boards = Array(data['closed_boards']) - [path]
        boards.empty? ? data.delete('closed_boards') : data['closed_boards'] = boards
      end

      # The chat's browser is closed, however it closed: its item goes, the
      # page it showed is kept to open again.
      def close_browser_item!(data, item, removed_by)
        href = item.dig('browser', 'href')
        data['last_page'] = { 'url' => href, 'title' => item.dig('browser', 'title') }.compact if href
        take_off!(data, item, removed_by)
      end

      def take_off!(data, item, removed_by)
        # Its kind and name from the record (no file is read under the lock).
        entry = item['file'] || item['artifact'] || {}
        entry = { 'name' => item.dig('library', 'title') } if item['kind'] == 'library'
        kind = item['kind'] == 'file' ? entry['preview'].to_s : item['kind'].to_s
        actor = SYSTEM_REMOVALS.include?(removed_by) ? 'system' : 'user'
        record!(data, { 'kind' => 'removed', 'item_id' => item['id'], 'item_kind' => kind, 'area' => Area.of(item),
                        'name' => (entry['name'] || kind).to_s, 'reason' => (actor == 'system' ? removed_by : nil) }.compact,
                { actor: actor })
        data['items'].delete(item['id'])
        data['removed'][item['id']] = removed_by
        data['removed'].shift while data['removed'].size > REMOVED_LIMIT
      end

      # The item of a run already placed (Artifact.recorded_run), or nil for
      # a run not placed. PlacedOnly when the item was taken off the board.
      def placed_item(data, run, request_id, bytes)
        found = Artifact.recorded_run(run, chat_id: @chat_id, request_id: request_id,
                                           sha256: Digest::SHA256.hexdigest(bytes))
        return nil unless found

        item = data['items'].values.find { |i| i.dig('artifact', 'id') == found[:artifact_id] }
        raise PlacedOnly.new('the image was placed before and is no longer on the work screen', path: found[:copy_path]) unless item

        deep_dup(item)
      end

      # Where a new item of origin goes, checked before anything is placed:
      # current, or for the AI's placement after its reply ended (late?) the
      # layer that reply made. open: the open whiteboard or browser, which is
      # in current whoever opens it and when (a voice turn opens no reply).
      # Refused when the user acts while a reply runs (BUSY) and when the
      # place is full (FULL): nothing is pushed out.
      def target_place!(data, origin, open: false)
        raise Refused, BUSY if user?(origin) && @reply

        place = late?(origin) && !open ? late_layer!(data, origin[:request_id] || origin['request_id']) : 'current'
        raise Refused, FULL if count_in(data, place) >= NOW_LIMIT

        place
      end

      # An item the AI brings out for a reply that is not the one running
      # (late?): a put-away file comes to Latest when late_layer! gives it.
      def bring_late!(data, item, origin)
        return unless late?(origin) && item['place'] == 'stash' && Area.of(item) == Area::FILES
        raise Refused, LEFT_DRAWER if item['retired']

        place = target_place!(data, origin)
        return if place == 'stash'

        moved!(data, item, place, origin)
        item['by'] = actor_of(origin)
      end

      # The event of a new item; to: the drawer, for one put away as it came.
      def placed_event(item_id, place)
        { 'kind' => 'placed', 'item_id' => item_id, 'to' => (place if place == 'stash') }.compact
      end

      # A new item in place, put there by origin's actor; the user's is
      # fresh (taken off, not put away, until the turn ends).
      def placed!(data, item, place, origin)
        item['place'] = place
        item['by'] = actor_of(origin)
        item['fresh'] = true if place == 'current' && item['by'] == 'user'
        data['items'][item['id']] = item
      end

      # The item comes into current (at its end), placed now by origin's
      # actor. Refused while a reply runs for the user, and when current is
      # full.
      def into_current!(data, item, origin)
        return if item['place'] == 'current'
        raise Refused, LEFT_DRAWER if item['retired']
        raise Refused, BUSY if user?(origin) && @reply
        raise Refused, FULL if count_in(data, 'current') >= NOW_LIMIT

        moved!(data, item, 'current', origin)
        item['by'] = actor_of(origin)
      end

      # The item is put away. Refused while a reply runs for the user.
      def put_away!(data, item, origin)
        return if item['place'] == 'stash'
        raise Refused, BUSY if user?(origin) && @reply

        moved!(data, item, 'stash', origin)
        item.delete('fresh')
      end

      def moved!(data, item, place, origin)
        data['items'].delete(item['id'])
        item['place'] = place
        data['items'][item['id']] = item
        freeze_left!(data)
        record!(data, { 'kind' => 'moved', 'item_id' => item['id'], 'to' => place }, origin)
      end

      # The user's operation on item (accept): its state. remove takes off
      # what the user placed in this turn and did not send yet, and puts
      # anything else away.
      def user_operation!(data, item, action, operation_id)
        origin = { actor: 'user' }
        # The open whiteboard and the open browser are the chat's tools, not
        # things on the desk: put away or taken off, they are closed, whoever
        # opened them. The board's file is kept to open again
        # (closed_boards); the browser is closed (Channel.act), its page
        # kept to open again (last_page), and the same browser is not put
        # back.
        if editable_whiteboard?(item) && action != 'bring'
          close_board!(data, item, operation_id)
          return 'removed'
        end
        if item['kind'] == 'browser' && action != 'bring'
          close_browser_item!(data, item, operation_id)
          @browsers_off << item.dig('browser', 'instance')
          return 'removed'
        end

        case action
        when 'bring'
          into_current!(data, item, origin)
          'brought'
        when 'stash'
          put_away!(data, item, origin)
          'stashed'
        else
          unless item['place'] == 'current' && item['fresh']
            put_away!(data, item, origin)
            return 'stashed'
          end

          take_off!(data, item, operation_id)
          put_back_browser!(data)
          # The copy the user uploaded in this turn goes with it.
          UploadCopy.discard(@chat_id, item, data['items'].values) if item['upload']
          'removed'
        end
      end

      # The turn of by (request_id) ends: the layers move down one, the
      # files' and the others' (pages and whiteboards kept as they were)
      # apart, each when its current holds anything, so that a turn that
      # only drew on the whiteboard or used the browser leaves the files
      # where they are. The layers' record (who placed latest) follows the
      # files. Returns whether anything moved or was kept.
      # The chat's open browser and open whiteboard stay in current. A
      # browser that was a topic of the turn (acted on, looked at) leaves a
      # page item for the page it shows, in the browser's drawer (pictures:
      # its picture to take, held in PagePictures before the lock is let
      # go). A whiteboard changed in the turn leaves a copy of itself as the
      # turn left it, a state in the whiteboard's drawer (the page makes an
      # image of it); one only looked at leaves none, its turn showing the
      # state it is in. links: each open item's id => the picture the turn
      # left of it.
      def shift!(data, by, request_id, pictures = [], links = {})
        live = data['items'].values.select { |item| item['place'] == 'current' && open_item?(item) }
        changed, looked, used = topics!(data)
        # The turns' copies left on the desk by a board kept before they went
        # to their drawers go there.
        copies, rest = (data['items'].values - live).partition { |item| hidden_copy?(item) }
        files, others = rest.partition { |item| Area.of(item) == Area::FILES }
        files_move = files.any? { |item| item['place'] == 'current' }
        others_move = others.any? { |item| item['place'] == 'current' }
        return false unless files_move || others_move || changed.any? || looked.any? || used.any?

        files.each { |item| item['place'] = DOWN.fetch(item['place'], item['place']) } if files_move
        others.each { |item| item['place'] = DOWN.fetch(item['place'], item['place']) } if others_move
        copies.each { |item| item['place'] = 'stash' }
        leave_topics!(data, by, request_id, pictures, links, changed, looked, used)
        freeze_left!(data)
        data['layers'] = { 'latest' => { 'by' => by, 'request_id' => request_id, 'turn' => next_turn!(data) } } if files_move
        retire!(data)
        record!(data, { 'kind' => 'turn_ended' }, { actor: by })
        true
      end

      # The open items of current the turn was about, which are then about
      # none: the whiteboards changed in it (touched: drawn on, as a manifest
      # kept before 'changed'), those only looked at, and the browsers used.
      def topics!(data)
        live = data['items'].values.select { |item| item['place'] == 'current' && open_item?(item) }
        changed = live.select { |item| whiteboard?(item) && (item['changed'] || item['touched']) }
        looked = live.select { |item| whiteboard?(item) && item['looked'] } - changed
        used = live.select { |item| item['kind'] == 'browser' && item['touched'] }
        live.each { |item| %w[touched changed looked].each { |key| item.delete(key) } }
        [changed, looked, used]
      end

      # What the turn leaves of its topics (topics!) in their drawers, and
      # in links. Returns whether it left anything new there.
      def leave_topics!(data, by, request_id, pictures, links, changed, looked, used)
        used.each do |item|
          picture = page_of!(data, item)
          # The turn that left it: a turn's work screen shows it in its
          # Browser tab (turn_pictures).
          data['items'][picture[:item_id]]['turn'] = { 'request_id' => request_id, 'by' => by } if request_id
          pictures << picture
          links[item['id']] = picture[:item_id]
        end
        made = changed.count do |item|
          fresh = board_copy_of!(data, item)
          # The turn that left the state (its request, who took it): the
          # drawer names the state by that turn's message.
          data['items'][fresh]['turn'] = { 'request_id' => request_id, 'by' => by } if fresh && request_id
          copy = fresh || same_copy(data, item)
          links[item['id']] = copy if copy
          fresh
        end
        looked.each do |item|
          copy = same_copy(data, item)
          links[item['id']] = copy if copy
        end
        used.any? || made.positive?
      end

      # The chat's open browser or open whiteboard (in current).
      def open_item?(item)
        browser_status(item) == 'open' || editable_whiteboard?(item)
      end

      # Where a file of the AI's request_id goes when it is not the reply
      # running (current stays): with those it placed in Latest; in the
      # drawer when it ended before Latest was placed; else Latest is its,
      # and what was there is put away.
      def late_layer!(data, request_id)
        latest = data.dig('layers', 'latest')
        return 'latest' if latest && latest['by'] == 'agent' && latest['request_id'] == request_id

        turn = data.dig('ended_turns', request_id)
        return 'stash' if latest && turn && turn < latest['turn'].to_i

        # The files' layer only (shift!).
        data['items'].each_value do |item|
          item['place'] = DOWN['latest'] if item['place'] == 'latest' && Area.of(item) == Area::FILES
        end
        freeze_left!(data)
        data['layers'] = { 'latest' => { 'by' => 'agent', 'request_id' => request_id, 'turn' => turn || next_turn!(data) } }
        'latest'
      end

      # The turn of the AI's request_id ended: its number, once. The files
      # it placed in Latest are of the turn's end.
      def ended!(data, request_id)
        turns = (data['ended_turns'] ||= {})
        return if turns.key?(request_id)

        turns[request_id] = next_turn!(data)
        turns.shift while turns.size > TURN_LIMIT
        latest = data.dig('layers', 'latest')
        latest['turn'] = turns[request_id] if latest && latest['by'] == 'agent' && latest['request_id'] == request_id
      end

      def next_turn!(data)
        data['turn_seq'] = data['turn_seq'].to_i + 1
      end

      # Latest is no one's once no file is there.
      def settle_layers!(data)
        data.delete('layers') if data['items'].each_value.none? { |item| item['place'] == 'latest' && Area.of(item) == Area::FILES }
      end

      # A reply that ends with the terminal brought forward and has put files
      # on the desk (what its code made) brings the files tab forward last,
      # for each connection it brought the terminal to.
      def files_forward!(data, request_id)
        return unless @reply_focus == Area::TERMINAL
        return unless data['items'].each_value.any? do |item|
          Area.of(item) == Area::FILES && item['place'] != 'stash' && item.dig('origin', 'request_id') == request_id
        end

        @focus.each_value do |held|
          next unless held[:request_id] == request_id && held[:area] == Area::TERMINAL

          held[:area] = Area::FILES
          held[:serial] = (@focus_serial += 1)
        end
        @reply_focus = Area::FILES
      end

      # The ids of the files on the desk.
      def desk_files(data)
        data['items'].each_value.select { |item| item['place'] != 'stash' && Area.of(item) == Area::FILES }.map { |item| item['id'] }
      end

      # Whether origin is the AI's for a reply that is not the one running: a
      # job that finished after its reply, a voice turn, a live work.
      def late?(origin)
        request_id = origin[:request_id] || origin['request_id']
        !user?(origin) && !request_id.nil? && request_id != @reply
      end

      def user?(origin)
        actor_of(origin) == 'user'
      end

      def actor_of(origin)
        (origin && (origin[:actor] || origin['actor'])).to_s == 'user' ? 'user' : 'agent'
      end

      # The page item for browser as the turn leaves it, in the browser's
      # drawer, with its picture to take ({ item_id:, binding: }). It is
      # placed by whoever placed the browser. It keeps the address the page
      # had in full but for its user information (href), to open it again
      # (bookmark_href); never in a view.
      def page_of!(data, browser)
        item_id = "i_#{SecureRandom.hex(10)}"
        view = browser_view(browser)
        binding = PagePictures.binding_for(@chat_id, view)
        # last: the last picture kept of this browser, to compare the new one
        # with (last_item: its item, which the turn shows when they match).
        app = view&.app
        page = { 'status' => binding ? 'pending' : 'link', 'instance' => browser.dig('browser', 'instance'),
                 'url' => (browser.dig('browser', 'url') unless app), 'title' => app ? app.name : browser.dig('browser', 'title'),
                 'app' => app&.path, 'last' => browser.dig('browser', 'pictured'), 'last_item' => browser.dig('browser', 'pictured_item') }.compact
        placer = browser['by'] || actor_of(browser['origin'])
        # A turn's picture of the open browser, as a board's copy is
        # (hidden_copy?): the browser itself is on the desk.
        data['items'][item_id] = { 'id' => item_id, 'kind' => 'page', 'origin' => { 'actor' => placer, 'source' => 'browser' },
                                   'mid' => nil, 'page' => page, 'place' => 'stash', 'by' => placer, 'turn_copy' => true,
                                   'href' => (browser.dig('browser', 'href') unless app) }.compact
        PagePictures.hold(@chat_id)
        { item_id: item_id, binding: binding }
      end

      # A copy of the open whiteboard board as it is now, a state in the
      # whiteboard's drawer, kept as it was (frozen: the page makes an image
      # of a plain one), placed by whoever placed the board. Its file stays
      # after the image is made, to restore the board to (state: its path,
      # version, device and inode, as written). Its id, or nil when the
      # board is as the last copy kept it or cannot be copied.
      def board_copy_of!(data, board)
        version = board.dig('file', 'sha256')
        return nil if version.nil? || board['pictured'] == version

        path = board.dig('file', 'path').to_s
        root = File.realpath(Monadic::Utils::Environment.data_path)
        dir = File.join(root, File.dirname(path))
        base = File.basename(path).delete_suffix(Whiteboard::EXTENSION)
        bytes = Monadic::Utils::SharedPathGuard.read_bytes!(File.join(root, path), limit: Whiteboard::BYTES_LIMIT, strict: true)
        return nil unless bytes

        number = copy_number!(data, board, dir, base, bytes) or return nil
        relative = File.join(File.dirname(path), "#{base}-t#{number}#{Whiteboard::EXTENSION}")
        state = written_state(root, relative, bytes) or return nil
        entry = FileItem.entry_for(relative, wait: 0)

        item_id = "i_#{SecureRandom.hex(10)}"
        data['items'][item_id] = { 'id' => item_id, 'kind' => 'file', 'mid' => nil,
                                   'origin' => { 'actor' => board['by'] || 'user', 'source' => 'whiteboard' },
                                   'file' => entry,
                                   'place' => 'stash', 'by' => board['by'] || 'user', 'frozen' => true,
                                   'turn_copy' => entry['sha256'], 'state' => state }
        # A copy of a board with nothing on it is not shown on its turn's card.
        data['items'][item_id]['blank'] = true if Whiteboard.blank?(bytes)
        board['pictured'] = version
        board['picture_id'] = item_id
        item_id
      rescue SystemCallError, FileItem::Refused, Monadic::Utils::SharedPathGuard::InvalidPath => e
        Monadic::Utils::ExtraLogger.log { "[Workbench] whiteboard not copied: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
        nil
      end

      # Writes bytes as the next copy of the board (dir, base): the number
      # after its last, or, past BOARD_COPIES, the first free one from the
      # start that no item names and no file of the folder has (its copy and
      # image gone). The marks kept for a name taken again go. Returns the
      # number, or nil.
      def copy_number!(data, board, dir, base, bytes)
        last = board['copies'].to_i.clamp(0, BOARD_COPIES)
        present = nil
        ((last + 1)..BOARD_COPIES).chain(1..last).find do |k|
          stem = /\A#{Regexp.escape("#{base}-t#{k}")}(?:#{Regexp.escape(Whiteboard::EXTENSION)}|(?:-\d+)?\.png)\z/
          again = k <= last
          present ||= Dir.children(dir) if again
          next false if again && (named?(data, stem) || present.any? { |name| name.match?(stem) })

          Monadic::Utils::SharedPathGuard.write_file!(File.join(dir, "#{base}-t#{k}#{Whiteboard::EXTENSION}"), bytes,
                                                      mode: 'w', replace: false, strict: true)
          board['copies'] = k
          data.fetch(Marks::KEY, {}).delete_if { |origin, _| File.basename(origin).match?(stem) } if again
          true
        rescue Errno::EEXIST
          false
        end
      end

      # Whether an item of data names a file whose name matches stem (its
      # file, the board its image was made from, or its kept state).
      def named?(data, stem)
        data['items'].values.any? do |item|
          [item.dig('file', 'path'), item.dig('board_source', 'path'), item.dig('state', 'path')].compact
                                                                                               .any? { |path| File.basename(path).match?(stem) }
        end
      end

      # What a copy written at relative (bytes) is, read back as it is
      # there now (never through a link): { path, sha256, dev, ino }, or nil
      # when it is not those bytes.
      def written_state(root, relative, bytes)
        Monadic::Utils::SharedPathGuard.read_file!(File.join(root, relative), strict: true) do |file|
          stat = file.stat
          read = file.read(Whiteboard::BYTES_LIMIT + 1).to_s
          next nil unless stat.file? && read == bytes

          { 'path' => relative, 'sha256' => Digest::SHA256.hexdigest(read), 'dev' => stat.dev, 'ino' => stat.ino }
        end
      end

      # The last copy of board, while the board is as it kept it.
      def same_copy(data, board)
        id = board['picture_id']
        id if board['pictured'] == board.dig('file', 'sha256') && data['items'].key?(id)
      end

      # Whether item is in the drawer of area: put away, of that area, and
      # not one that left the drawer.
      def in_drawer?(item, area)
        item['place'] == 'stash' && !item['retired'] && Area.of(item) == area
      end

      # The drawers keep DRAWER_LIMIT of what turns left in them (states
      # and pages) each: the oldest put away leave them (retired: still on
      # the board for the turns' cards, swept later). Returns whether any
      # left.
      def retire!(data)
        DRAWERS.sum do |area|
          made = data['items'].values.select { |item| !item['turn_copy'].nil? && !item['retired'] && Area.of(item) == area }
          over = made.size - DRAWER_LIMIT
          next 0 unless over.positive?

          made.select { |item| item['place'] == 'stash' }.first(over).each { |item| item['retired'] = true }.size
        end.positive?
      end

      # Whether a turn's record (references) or the board still names item:
      # by its id, by a picture it repeats, as an open item's last copy or
      # picture.
      def referenced?(data, item, references)
        ids = [item['id'], *Array(item['repeats'])]
        return true if ids.any? { |id| references.include?(id) || Array(data[LOOKED]).include?(id) }

        data['items'].values.any? do |other|
          other['picture_id'] == item['id'] || other.dig('browser', 'pictured_item') == item['id'] ||
            other.dig('page', 'last_item') == item['id']
        end
      end

      # The files a state or page item was the board's own record of, each
      # as written ({ 'path', 'sha256', 'ino' and, for a state, 'dev' }):
      # its kept state, and its image.
      def files_of(item)
        return [] if item['turn_copy'].nil?

        files = []
        files << item['state'].slice('path', 'sha256', 'dev', 'ino') if item['state'].is_a?(Hash)
        entry = item['file']
        files << entry.slice('path', 'sha256', 'ino') if item['kind'] == 'file' && entry.is_a?(Hash) && entry['path']
        files.uniq { |file| file['path'] }
      end

      # After a restore (write_whiteboard's restored: the state's id): what
      # was marked or drawn on the board at the version it takes is not
      # shown again, and the state is its last copy while the board is as
      # it was written.
      def after_restore!(data, item, state_id)
        version = item.dig('file', 'sha256')
        origin = Marks.origin_of(item)
        Marks.hide!(data, origin, version, "restore-#{SecureRandom.hex(6)}") if origin
        state = data['items'][state_id.to_s]
        return unless state && state.dig('state', 'sha256') == version

        item['pictured'] = version
        item['picture_id'] = state['id']
      end

      def pending_page?(item)
        item['kind'] == 'page' && item.dig('page', 'status') == 'pending'
      end

      # A page of the browser (a picture, or a link) on an address that is
      # not public: not named to the AI.
      def local_page_item?(item)
        return false unless Area.of(item) == Area::BROWSER

        address = item['href'] || item.dig('page', 'url') || item.dig('browser', 'url')
        !Monadic::Utils::PublicAddress.host_of(address).nil? && !Monadic::Utils::PublicAddress.public_url?(address)
      end

      # A whiteboard (a board file of the work screen).
      def whiteboard?(item)
        item['kind'] == 'file' && Monadic::Workspace::SharedFolderPreview.render_for(item.dig('file', 'path').to_s) == 'whiteboard'
      end

      # A whiteboard that can be drawn on: in Now, and never out of it since.
      def editable_whiteboard?(item)
        whiteboard?(item) && item['place'] == 'current' && !item['frozen']
      end

      def open_whiteboard(data)
        data['items'].values.find { |item| editable_whiteboard?(item) }
      end

      # A copy of a board a turn left (board_copy_of!, turn_copy: the version
      # it was made at) not yet made an image, at that version.
      def pending_image?(item)
        !item['turn_copy'].nil? && item['turn_copy'] == item.dig('file', 'sha256') && whiteboard?(item)
      end

      # A turn's copy of an open item (a board's, turn_copy: its version;
      # a browser's picture, turn_copy: true) that the desk does not show:
      # the open item itself is on the desk, and the copy on its turn's card.
      def hidden_copy?(item)
        !item['turn_copy'].nil? && !item['opened']
      end

      # A turn's copy opened, or brought before the user by its id, is
      # shown on the desk from then on.
      def opened!(item)
        item['opened'] = true if item['turn_copy']
      end

      # Whiteboards out of Now are kept as they are, also when brought back.
      def freeze_left!(data)
        data['items'].each_value { |item| item['frozen'] = true if item['place'] != 'current' && whiteboard?(item) }
      end

      # The items in place that count toward its limit: the drawer has none.
      def count_in(data, place)
        return 0 if place == 'stash'

        data['items'].count { |_, item| item['place'] == place }
      end

      # After a restart no reply runs: the AI's items left in current end
      # their turn (interrupted).
      def recover_reply!
        request_id = @data.delete('reply_request')
        return unless request_id

        desk = turn_desk(@data)
        links = {}
        ended!(@data, request_id)
        shift!(@data, 'agent', request_id, [], links)
        turn_record!(request_id, 'agent', desk, links)
        Area.fill!(@data['items'])
        settle_layers!(@data)
        @data['revision'] += 1
        @store.save(@chat_id, kept_data(@data))
      end

      # The desk as the turn of by (request_id) leaves it, kept for its card
      # (TurnRecords): Now then Latest, each item with the marks shown on it,
      # and how many are put away.
      # The desk as the turn ends, before its layers move: { items, put_away }.
      def turn_desk(data)
        desk = %w[current latest].flat_map do |place|
          data['items'].values.select { |item| item['place'] == place }
        end
        # A drawing by its digests only (the shapes are kept once, by them).
        items = desk.map do |item|
          view = desk_item(data, item)
          view[:drawing] ? view.merge(drawing: { digests: view[:drawing][:digests] }) : view
        end
        # Put away as the drawer shows them: not the turns' copies of the
        # open board and browser (their drawers), nor what left a drawer.
        put_away = data['items'].values.count { |item| item['place'] == 'stash' && !item['retired'] && !hidden_copy?(item) }
        { 'items' => JSON.parse(JSON.generate(items)), 'put_away' => put_away }
      end

      # The turn's desk (turn_desk) kept for its card, each open item that
      # was a topic of the turn naming the picture the turn left of it
      # (links: open item's id => picture's id), with the turn's attention
      # (an Area name, or nil).
      def turn_record!(request_id, by, desk, links, attention: nil)
        items = desk['items'].map { |item| links[item['id']] ? item.merge('picture' => links[item['id']]) : item }
        TurnRecords.write(@chat_id, request_id, by,
                          { 'at' => Time.now.utc.iso8601, 'items' => items, 'put_away' => desk['put_away'] }
                            .merge(self.class.attended(attention)))
      rescue SystemCallError, ArgumentError => e
        Monadic::Utils::ExtraLogger.log { "[Workbench] turn not recorded: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
      end

      # The marks a message sent ({ pictures: [Picture], erased: [{ 'item_id',
      # 'version', 'targets' }] }), recorded on the items they were made on:
      # only items on the desk where marks are made, at the version the
      # message saw.
      def record_marks!(data, request_id, marks)
        sent = Array(marks[:pictures]).flat_map do |picture|
          item = markable_item(data, picture.item_id, picture.version) or next []
          picture.marks.map do |mark|
            mark.merge('page' => picture.page, origin: Marks.origin_of(item), version: picture.version)
          end
        end
        erased = Array(marks[:erased]).filter_map do |erase|
          item = markable_item(data, erase['item_id'], erase['version']) or next nil
          { origin: Marks.origin_of(item), version: erase['version'], targets: erase['targets'] }
        end
        # What the message drew on images (kept by digest), and the drawings
        # it erased: those shown on the version it saw.
        drawn = Array(marks[:pictures]).filter_map do |picture|
          next nil unless picture.drawing

          item = markable_item(data, picture.item_id, picture.version) or next nil
          { origin: Marks.origin_of(item), version: picture.version, digest: Drawings.keep!(@chat_id, picture.drawing, store: @store) }
        end
        drawing_erased = Array(marks[:erased]).filter_map do |erase|
          given = Array(erase['drawings'])
          next nil if given.empty?

          item = markable_item(data, erase['item_id'], erase['version']) or next nil
          origin = Marks.origin_of(item)
          { origin: origin, version: erase['version'], digests: Marks.drawn(data, origin, erase['version']) & given }
        end
        Marks.record!(data, request_id, sent: sent, erased: erased, drawn: drawn, drawing_erased: drawing_erased)
      end

      def markable_item(data, item_id, version)
        item = data['items'][item_id.to_s]
        return nil unless item && %w[current latest].include?(item['place']) && version_of(item) == version

        Marks.origin_of(item) ? item : nil
      end

      # What was drawn on a desk item's original at its version, as the page
      # draws it under this turn's: { digests, shapes } (shapes of every
      # drawing shown, in order), or nil.
      def shown_drawing(data, item)
        return nil if item['place'] == 'stash'

        origin = Marks.origin_of(item) or return nil
        digests = Marks.drawn(data, origin, version_of(item))
        return nil if digests.empty?

        shapes = digests.flat_map { |digest| Drawings.read(@chat_id, digest, store: @store) || [] }
        { digests: digests, shapes: shapes }
      end

      # The marks shown on a desk item's original at its version (none put
      # away: a put-away item is drawn only when opened).
      def shown_marks(data, item)
        return nil if item['place'] == 'stash'

        origin = Marks.origin_of(item) or return nil
        marks = Marks.shown(data, origin, version_of(item))
        marks.empty? ? nil : marks
      end

      # An item's name and kind from its record (no file is read).
      def name_of(item)
        (item.dig('file', 'name') || item.dig('artifact', 'name') || item.dig('library', 'title') || item['kind']).to_s
      end

      def kind_name(item)
        item['kind'] == 'file' ? item.dig('file', 'preview').to_s : item['kind'].to_s
      end

      def public_layers(data)
        { 'latest' => data.dig('layers', 'latest', 'by') }.compact
      end

      # The chat's open browser, when it is not on the board (it opened
      # while every item was kept) and the user did not take it off, is put
      # on in the room just made.
      def put_back_browser!(data)
        view = defined?(MonadicSharedTools::BrowserOwner) && MonadicSharedTools::BrowserOwner.view(@chat_id)
        return unless view && view.epoch == Monadic::Workspace::Chats.epoch(@chat_id)
        return if @browsers_off.include?(view.instance) || count_in(data, 'current') >= NOW_LIMIT
        return if data['items'].values.any? { |item| item.dig('browser', 'instance') == view.instance }

        item_id = "i_#{SecureRandom.hex(10)}"
        placed!(data, { 'id' => item_id, 'kind' => 'browser', 'origin' => { 'actor' => 'agent', 'source' => 'browser' },
                        'mid' => nil, 'browser' => { 'instance' => view.instance } }, 'current', { actor: 'agent' })
      end

      # The item's content entry: the image's record or the file's version.
      def content_of(item)
        item['artifact'] || item['file']
      end

      # What an operation's token names of the item: the sha256 of an image
      # or a file, the instance of a browser.
      def version_of(item)
        return "browser:#{item.dig('browser', 'instance')}" if item['kind'] == 'browser'
        return "page:#{item.dig('page', 'status')}" if item['kind'] == 'page'
        return item.dig('library', 'version') if item['kind'] == 'library'

        content_of(item)&.dig('sha256')
      end

      # open while the chat's browser is this item's, closed after.
      def browser_status(item)
        return nil unless item['kind'] == 'browser'

        view = defined?(MonadicSharedTools::BrowserOwner) && MonadicSharedTools::BrowserOwner.view(@chat_id)
        view && view.instance == item.dig('browser', 'instance') ? 'open' : 'closed'
      end

      # The application the browser of item shows now, or nil.
      def shown_app(item)
        browser_view(item)&.app
      end

      # The browser of item as the chat holds it now, or nil.
      def browser_view(item)
        view = defined?(MonadicSharedTools::BrowserOwner) ? MonadicSharedTools::BrowserOwner.view(@chat_id) : nil
        view if view && view.instance == item.dig('browser', 'instance')
      end

      # The board as the manifest keeps it: without browsers.
      def kept_data(data)
        kept = data.dup
        kept['items'] = data['items'].reject { |_, item| item['kind'] == 'browser' }
        kept
      end

      # The origin as the manifest keeps it (no tab or connection).
      def kept_origin(origin)
        stringify(origin.to_h.slice(*ORIGIN_KEYS))
      end

      # The tab an item was made for selects it (inside change, under the
      # lock).
      def select_for_origin(origin, item_id)
        tab = origin[:tab]
        return unless tab && live?(tab, origin[:generation])

        selected!(tab, origin[:generation], item_id)
      end

      # The tab's connection selects item_id (under the lock), as a new
      # selection.
      def selected!(tab, generation, item_id)
        @selection_serial += 1
        @selected[tab.to_s] = { generation: generation, item_id: item_id, serial: @selection_serial }
      end

      # Whether generation is the connection tab has now (a work that began
      # on an older connection selects nothing).
      def live?(tab, generation)
        live = self.class.live
        live.nil? || (!tab.nil? && live.call(tab.to_s) == generation)
      end

      # What a view shows of an item: where it is on the desk with it.
      # An item as the page draws it, with the marks shown on it and what was
      # drawn on it.
      def desk_item(data, item)
        view = public_item(item)
        marks = shown_marks(data, item)
        view = view.merge(marks: marks) if marks
        drawing = shown_drawing(data, item)
        drawing ? view.merge(drawing: drawing) : view
      end

      def public_item(item)
        item_view(item).merge(place: item['place'] || 'stash', by: item['by'], fresh: item['fresh'] ? true : nil,
                              area: Area.of(item))
      end

      def item_view(item)
        return public_file(item) if item['kind'] == 'file'
        if item['kind'] == 'library'
          entry = item['library']
          return { id: item['id'], kind: 'library', actor: item.dig('origin', 'actor'), mid: item['mid'],
                   name: entry['title'], library_id: entry['id'], version: entry['version'], sha256: entry['version'],
                   preview: entry['preview'] || 'text', content_type: entry['content_type'],
                   original: entry['original'] ? true : nil, status: library_status(item) }.compact
        end
        if item['kind'] == 'browser'
          # With the page it showed last, as a tool reported it (note_page),
          # or the application it runs in front of that.
          app = shown_app(item)
          return { id: item['id'], kind: 'browser', actor: item.dig('origin', 'actor'), mid: item['mid'],
                   instance: item.dig('browser', 'instance'), version: version_of(item), status: browser_status(item),
                   name: app ? app.name : item.dig('browser', 'title'), url: (item.dig('browser', 'url') unless app),
                   app: app&.path }.compact
        end
        if item['kind'] == 'page'
          page = item['page']
          return { id: item['id'], kind: 'page', actor: item.dig('origin', 'actor'), mid: item['mid'],
                   name: page['title'] || page['url'], url: page['url'], status: page['status'],
                   version: version_of(item), turn_copy: (true if hidden_copy?(item)) }.compact
        end

        entry = item['artifact'] || {}
        {
          id: item['id'], kind: item['kind'], actor: item.dig('origin', 'actor'), mid: item['mid'],
          artifact_id: entry['id'], name: entry['name'], path: entry['path'], content_type: entry['content_type'],
          width: entry['width'], height: entry['height'], sha256: entry['sha256'],
          derived_from: entry['derived_from'], version: entry['sha256'],
          status: entry['id'] ? Artifact.status(entry['id'], chat_id: @chat_id).to_s : 'missing'
        }
      end

      # What a use found (mark) for this version, else ok: the Library is
      # read when the item is shown or looked at, not for every view.
      def library_status(item)
        verdict = @verdicts[item['id']]
        verdict && verdict[:sha256] == item.dig('library', 'version') ? verdict[:status] : 'ok'
      end

      # What a use found (mark) for this version, or what the file's stat says.
      def file_status(item)
        verdict = @verdicts[item['id']]
        return verdict[:status] if verdict && verdict[:sha256] == item.dig('file', 'sha256')

        FileItem.status(item['file'])
      end

      # A video item with subtitles made for its present version.
      def subtitled?(item)
        !item.nil? && item.dig('file', 'preview') == 'video' && item['subtitles'].is_a?(Hash) &&
          item.dig('subtitles', 'sha256') == item.dig('file', 'sha256')
      end

      def public_file(item)
        entry = item['file']
        view = {
          id: item['id'], kind: 'file', actor: item.dig('origin', 'actor'), mid: item['mid'],
          name: entry['name'], path: entry['path'], preview: entry['preview'], content_type: entry['content_type'],
          size: entry['size'], sha256: entry['sha256'], version: entry['sha256'], status: file_status(item),
          render: Monadic::Workspace::SharedFolderPreview.render_for(entry['path']),
          # A document the Library takes (Library::DeskImport).
          library: Monadic::Library::FileImporter.importable?(entry['path']) || nil,
          # A document is named by its title where its file's name is not it.
          title: defined?(Document) ? Document.shown_title(entry['path']) : nil,
          # A record of a conversation, to keep in the Library as one.
          draft: item['draft'] ? true : nil,
          # A whiteboard no longer drawn on (it left Now), and the version of
          # it a page is to paint as its image (a plain board).
          frozen: (true if whiteboard?(item) && !editable_whiteboard?(item)),
          image_pending: (entry['sha256'] if pending_image?(item)),
          # A copy of the open board, or a picture of the open browser, a
          # turn left: kept and looked at, but not shown on the desk (its
          # turn's card shows it), unless it was opened itself.
          turn_copy: (true if hidden_copy?(item)),
          # A video whose player shows the subtitles made for this version.
          subtitles: (true if subtitled?(item))
        }
        # A page of the chat's browser as a turn left it: its address and title.
        item['page'] ? view.merge(page: item['page']) : view
      end

      def stringify(value)
        case value
        when Hash then value.each_with_object({}) { |(k, v), out| out[k.to_s] = stringify(v) }
        when Array then value.map { |v| stringify(v) }
        when Symbol then value.to_s
        else value
        end
      end

      def deep_dup(value)
        value.nil? ? nil : Marshal.load(Marshal.dump(value))
      end
    end
  end
end

# The whiteboard copies a turn leaves (Board#board_copy_of!) use its names.
require_relative 'whiteboard'

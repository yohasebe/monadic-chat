# frozen_string_literal: true

require 'base64'
require 'digest'
require 'json'
require 'securerandom'
require 'time'
require_relative 'whiteboard'
require_relative 'look_tool'
require_relative 'board'
require_relative 'desk'
require_relative 'drawings'
require_relative 'capture'
require_relative 'selection'
require_relative 'image_check'
require_relative 'artifact'
require_relative 'file_item'
require_relative 'item_text'
require_relative '../library/entry_text'
require_relative '../workspace/chats'
require_relative '../workspace/request_context'
require_relative '../workspace/shared_folder_preview'
require_relative '../utils/privacy/backend'

module Monadic
  module Workbench
    # What the model asked to see of the work screen (look_at_workbench):
    # the item the asking tab has selected, at the version it has, read when
    # the tool runs. Each look is an observation of its own, kept for the
    # request it was made in (Ledger): the image goes to the model with the
    # tool's result, from the bytes read here, never from a name the model
    # or the page gives.
    module Look
      TOOL = 'look_at_workbench'

      SCOPES = %w[visible whole].freeze
      # Why a look gave nothing. The model is told the reason and a short
      # sentence; a refusal is never a look.
      REASONS = %w[
        private vision_unsupported tools_unsupported transport_unsupported connection_gone no_selection
        selection_changed changed missing range_unknown not_shown drawing rendered capture_timeout
        browser_unavailable user_operating pdf_text_unavailable unsupported_kind too_large busy cancelled not_on_screen
        put_away no_picture not_in_this_app local_page
      ].freeze

      # The tool that analyses an audio or a video file of the work screen,
      # named in the refusal of a look at one while the chat offers it.
      MEDIA_TOOL = 'analyze_media'

      # Bytes of a text file read for scope whole, and characters returned.
      TEXT_WHOLE_BYTES = 1024 * 1024
      TEXT_CHARS = 64_000
      # Lines given before and after the lines in view (scope visible).
      TEXT_MARGIN = 3
      # Seconds a look may take, waiting for the page included.
      DEADLINE = 45
      # Shapes of a whiteboard a look lists, at most.
      WHITEBOARD_LISTED = 200
      # The places of the desk, whose files a look lists when the user has
      # none opened, and what the list says.
      DESK_PLACES = %w[current latest].freeze
      FILES_NOTE = 'The user has no file opened in the files tab, so none was looked at. To look at one, call ' \
                   'look_at_workbench again with item: its id.'
      # What a live voice session's look says of the desk's other files (it
      # is given no observation of the work screen to name them from).
      OTHERS_NOTE = 'The other files on the desk, newest first (in_view: the user also had it in view as they ' \
                    'began to speak). When the user means one of these (an earlier one, another one, one by its ' \
                    'name), call look_at_workbench again with item: its id.'

      class Refused < StandardError
        attr_reader :reason

        def initialize(reason, message)
          raise ArgumentError, "unknown reason #{reason}" unless REASONS.include?(reason)

          super(message)
          @reason = reason
        end
      end

      # An image the server read and checked, to go to the model. Made only
      # by checked (from bytes the server read itself), never from a Hash,
      # JSON or a record read back: nothing a model, a page or an import
      # gives can become one. Its text forms name it without its bytes.
      class ImageValue
        MAX_BASE64 = ImageCheck::MAX_BASE64

        attr_reader :bytes, :content_type, :sha256, :width, :height, :source

        private_class_method :new

        # source: what the bytes are (workbench_image, workbench_file).
        # Raises Refused (too_large, unsupported_kind) for bytes that are
        # not a PNG, JPEG or WebP image within the limits.
        def self.checked(bytes, source:)
          info = ImageCheck.check!(bytes)
          raise Refused.new('too_large', 'the image is too large to send') if Base64.strict_encode64(bytes).bytesize > MAX_BASE64

          new(bytes.b.dup.freeze, info, source)
        rescue ImageCheck::Refused => e
          reason = e.message == 'image too large' ? 'too_large' : 'unsupported_kind'
          raise Refused.new(reason, e.message)
        end

        def initialize(bytes, info, source)
          @bytes = bytes
          @content_type = info[:content_type]
          @width = info[:width]
          @height = info[:height]
          @sha256 = Digest::SHA256.hexdigest(bytes)
          @source = source
          freeze
        end

        def data_url
          "data:#{content_type};base64,#{base64}"
        end

        def base64
          Base64.strict_encode64(bytes)
        end

        def to_s
          "#<#{self.class.name} #{content_type} #{width}x#{height} sha256=#{sha256[0, 12]}>"
        end
        alias_method :inspect, :to_s

        def to_json(*args)
          to_s.to_json(*args)
        end
      end

      # A file a look gives the model as it is: a PDF, for a provider and a
      # model that take one (Availability.native_file?). Bytes the server
      # read at the item's version and checked, frozen; its text forms carry
      # no bytes.
      class FileValue
        attr_reader :bytes, :content_type, :sha256, :source

        private_class_method :new

        def self.pdf(bytes)
          raise Refused.new('unsupported_kind', 'the file is not a PDF') unless bytes.to_s.b.start_with?('%PDF-')

          new(bytes.b.dup.freeze, 'application/pdf')
        end

        # An Office document (a ZIP of its parts), of its type.
        def self.document(bytes, content_type)
          raise Refused.new('unsupported_kind', 'the file is not an Office document') unless bytes.to_s.b.start_with?("PK\x03\x04")

          new(bytes.b.dup.freeze, content_type)
        end

        # The name the provider is given for it: of its kind, not the
        # user's (the user's name is in the caption, checked against the
        # chat's words).
        def filename
          { 'application/pdf' => 'document.pdf' }.fetch(content_type) do
            "document.#{Monadic::Workspace::SharedFolderPreview::FILES.key(content_type) || 'bin'}"
          end
        end

        def data_url
          "data:#{content_type};base64,#{base64}"
        end

        def initialize(bytes, content_type)
          @bytes = bytes
          @content_type = content_type
          @sha256 = Digest::SHA256.hexdigest(bytes)
          @source = 'workbench_file'
          freeze
        end

        def base64
          Base64.strict_encode64(bytes)
        end

        def to_s
          "#<#{self.class.name} #{content_type} #{bytes.bytesize} bytes sha256=#{sha256[0, 12]}>"
        end
        alias_method :inspect, :to_s

        def to_json(*args)
          to_s.to_json(*args)
        end
      end

      # What a look gives the tool call: the text the model reads, and the
      # observation it made (its image, if any, follows the tool's result
      # in the request). to_s is the text, as for any tool result.
      Result = Struct.new(:observation_id, :text, keyword_init: true) do
        def to_s
          text
        end
      end

      module_function

      # What the model is told in place of an image it cannot be given.
      NO_IMAGE = 'This conversation takes no images: the image was not given.'
      # What a look at the terminal gives when the user marked no lines.
      NO_TERMINAL_MARK = 'The terminal is in front on the work screen, and the user has marked no lines in it. ' \
                         'What each run printed is in the results of the tools that ran it.'
      TERMINAL_NOT_SHOWN = 'The terminal is not in front on the work screen now; nothing was looked at.'
      TERMINAL_IN_MESSAGE = 'The terminal is in front on the work screen. Lines the user marked in it go with their ' \
                            'message, quoted; what each run printed is in the results of the tools that ran it.'

      # Runs a look for the caller (Caller): refused (a "❌" sentence, as
      # other tools of the work screen) or a Result. images: false for a
      # conversation that takes no images (a live voice session of such a
      # provider): no image is kept, and the model is told so.
      # item: an item's id to look at, selected or not (one not selected
      # is read whole).
      # cells: [first, last] (either nil) of a notebook's cells to read in
      # place of those in view or all; not used for any other item.
      def run(caller, scope: 'visible', images: true, item: nil, cells: nil)
        scope = scope.to_s
        raise Refused.new('unsupported_kind', "scope must be one of #{SCOPES.join(', ')}") unless SCOPES.include?(scope)
        raise Refused.new('connection_gone', 'this reply cannot look at the work screen') unless caller
        # The terminal in front: in a live session, the lines the user marked
        # in it now; a typed message took its marked lines with it.
        if item.to_s.empty? && caller.attention.to_s == Area::TERMINAL
          return caller.voice ? terminal_lines(caller) : TERMINAL_IN_MESSAGE
        end

        board = Board.existing(caller.chat_id) or raise Refused.new('no_selection', 'nothing is shown in the work screen')

        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DEADLINE
        item = attended(caller) if item.nil? || item.to_s.empty?
        item ||= viewed(board, caller)
        listed = files_listed(board, caller) if item.nil?
        return listed if listed

        selection, named = target_for(board, caller, item)
        looked_at = selection.item
        # A model may fill in the cells for any item: they are a notebook's only.
        cells = nil if cells.to_a.compact.empty? || !Notebook.notebook?(looked_at.dig('file', 'path').to_s)
        scope = 'whole' if named || cells
        unless Desk.allows?(Desk.for_session(caller.session), looked_at)
          raise Refused.new('not_in_this_app', Desk::NOT_IN_THIS_APP)
        end
        ledger = Ledger.for(caller.chat_id, caller.epoch, caller.request_id, session: caller.session, tab: caller.tab)
        ledger.one_at_a_time do
          seen = read(board, selection, scope, caller: caller, deadline: deadline, named: named, files: images,
                                                  cells: cells)
          seen = seen.merge(image: nil, image_withheld: true) if !images && seen[:image]
          if named
            unless board.still_there?(looked_at) && (seen[:holds].nil? || seen[:holds].call)
              raise Refused.new('changed', 'the item changed or was taken off meanwhile; nothing was looked at')
            end
          elsif !(board.still_selected?(tab: caller.tab, generation: caller.generation, item: looked_at,
                                        serial: selection.serial) && (seen[:holds].nil? || seen[:holds].call))
            raise Refused.new('selection_changed', 'the work screen shows something else now; nothing was looked at')
          end
          raise Refused.new('cancelled', 'the reply was stopped') unless current?(caller)
          unless board.on_desk?(looked_at['id'])
            raise Refused.new('put_away', 'the item was put away meanwhile; nothing was looked at')
          end

          id = "look_#{SecureRandom.hex(8)}"
          result = result_text(id, seen, scope, others: caller.voice ? desk_files(board, caller, except: looked_at['id']) : nil)
          caption = seen[:image] || seen[:file] ? caption_text(id, seen) : nil
          ledger.add(seen.merge(id: id, scope: scope, result: result, caption: caption))
          # What the AI looked at is a topic of this turn.
          board.looked_at!(looked_at['id'])
          Result.new(observation_id: id, text: result)
        end
      rescue Refused => e
        "❌ Nothing was looked at in the work screen (#{e.reason}): #{e.message}."
      end

      # The lines the user marked in the terminal of the caller's tab (the
      # page says which, by their numbers; they are taken from the run as
      # kept, TerminalSelection), quoted; or what the tab shows instead.
      def terminal_lines(caller)
        connection = Monadic::Consent::Connections.of(caller.tab, caller.generation)
        answer = Capture.request(tab: caller.tab, generation: caller.generation, chat_id: caller.chat_id,
                                 request_id: caller.request_id, item_id: Area::TERMINAL, version: '', serial: nil,
                                 wants: ['terminal'], deadline: Process.clock_gettime(Process::CLOCK_MONOTONIC) + DEADLINE,
                                 valid: -> { Monadic::Consent::Connections.live?(connection, caller.chat_id) })
        return TERMINAL_NOT_SHOWN if answer['note'] == 'not_shown'
        return NO_TERMINAL_MARK unless answer['run']

        mark = answer.slice('run', 'part', 'first', 'last').merge('kind' => 'terminal')
        selection = TerminalSelection.accept(mark, chat_id: caller.chat_id, request_id: caller.request_id, tab: caller.tab,
                                                   generation: caller.generation, session: caller.session)
        raise Refused.new('cancelled', 'the reply was stopped') unless current?(caller)

        selection.note
      rescue Capture::Failed => e
        raise Refused.new(e.reason, e.message)
      rescue Pointing::Refused
        raise Refused.new('not_shown', 'the lines marked in the terminal could not be taken')
      end

      # [what to look at, whether it is a named item the tab has not
      # selected]. The named item must be on the board now (no other one is
      # looked at in its place); the selected one when none is named or the
      # named one is the selected one. A tab's name ("whiteboard",
      # "browser") names what is live there: the open whiteboard, the open
      # browser. The tab's connection must still be the one asking.
      def target_for(board, caller, item)
        return [target(board, caller), false] if item.nil? || item.to_s.empty?

        found = board.item(live_of(board, item.to_s)) or raise Refused.new('not_on_screen', 'that item is not on the work screen now')
        raise Refused.new('put_away', Board::PUT_AWAY) if found['place'] == 'stash'

        selected = board.look_target(tab: caller.tab, generation: caller.generation)
        if selected == :connection_gone
          raise Refused.new('connection_gone', 'the tab this message came from is no longer connected')
        end
        return [selected, false] if selected.is_a?(Board::Target) && selected.item['id'] == found['id']

        [Board::Target.new(found, nil), true]
      end

      # The id item names: a tab's live item for its name, else item.
      def live_of(board, item)
        return item unless [Area::WHITEBOARD, Area::BROWSER].include?(item)

        board.live_item(item) or raise Refused.new('not_on_screen', "no #{item} is open on the work screen now")
      end

      # What a look that names nothing reads: the live item of the tab the
      # user had in front (the whiteboard, the browser), or nil (the files:
      # the item they had opened there).
      def attended(caller)
        area = caller.attention.to_s
        [Area::WHITEBOARD, Area::BROWSER].include?(area) ? area : nil
      end

      # The file a look that names nothing reads in place of the one chosen:
      # the one most in view in the files tab as the user began to speak
      # (Caller#view), when the files tab was in front and the one chosen
      # was not in view then. nil otherwise.
      def viewed(board, caller)
        in_view = Array(caller.view)
        return nil if in_view.empty? || ![nil, Area::FILES].include?(caller.attention)
        return nil if in_view.include?(board.selected(tab: caller.tab, generation: caller.generation))

        on_desk = desk_files(board, caller).map { |file| file['id'] }
        in_view.find { |id| on_desk.include?(id) }
      end

      # A look that names nothing while the user has nothing opened: the
      # files on the desk the app lets the AI use, listed (none chosen in
      # their place), as JSON; nil when something is selected or nothing
      # can be listed.
      def files_listed(board, caller)
        found = board.look_target(tab: caller.tab, generation: caller.generation)
        return nil unless found.nil? && Desk.for_session(caller.session)[:files]

        files = desk_files(board, caller)
        return nil if files.empty?

        JSON.generate({ 'nothing_opened' => true, 'files' => files, 'note' => FILES_NOTE })
      end

      # The files on the desk the app lets the AI use, newest first, as a
      # look names them (except: an item's id left out).
      def desk_files(board, caller, except: nil)
        return [] unless Desk.for_session(caller.session)[:files]

        in_view = Array(caller.view)
        board.snapshot[:items].select { |item| DESK_PLACES.include?(item[:place]) && item[:area] == Area::FILES && item[:id] != except }
             .reverse.map do |item|
               { 'id' => item[:id], 'name' => item[:name].to_s, 'place' => item[:place] }
                 .merge(in_view.include?(item[:id]) ? { 'in_view' => true } : {})
             end
      end

      # The item the caller's tab has selected and the number of that
      # selection (Board#look_target).
      def target(board, caller)
        found = board.look_target(tab: caller.tab, generation: caller.generation)
        case found
        when :connection_gone
          raise Refused.new('connection_gone', 'the tab this message came from is no longer connected')
        when nil
          raise Refused.new('no_selection', 'nothing is selected in the work screen of the tab this message came from')
        end
        raise Refused.new('put_away', Board::PUT_AWAY) if found.item['place'] == 'stash'

        found
      end

      # Whether what the caller reads may still go to the model: the
      # caller's session is still in its chat, and the chat is at the epoch
      # the reply began in.
      def current?(caller)
        caller.session.respond_to?(:[]) && caller.session[Monadic::Workspace::Chats::SESSION_KEY] == caller.chat_id &&
          Monadic::Workspace::Chats.epoch(caller.chat_id) == caller.epoch
      end

      # What the item shows, read now at its version:
      # { item_id:, kind:, name:, path:, version:, image: | text: ... }.
      # named: an item the tab has not selected (no page to ask for its
      # picture or its view).
      def read(board, selection, scope, caller:, deadline:, named: false, files: true, cells: nil)
        item = selection.item
        if item['artifact']
          entry = item['artifact']
          read = Artifact.read(entry['id'], chat_id: board.chat_id)
          image = ImageValue.checked(read[:bytes], source: 'workbench_image')
          # What was drawn on it, as for an image file (below).
          drawing = board.drawing_on(item['id'])
          return seen(item, 'image', entry['name'], entry['path'], read[:record][:sha256], image: image) unless drawing && !named

          marked = marked_image(board, selection, caller, deadline, image, drawing: drawing)
          return seen(item, 'image', entry['name'], entry['path'], read[:record][:sha256], image: marked[:image] || image,
                      mark: marked[:mark], mark_drawn: !marked[:image].nil? && !marked[:mark].nil?, drawn: marked[:drawn])
        end
        if item['browser']
          content = Browser.look(item, caller, deadline)
          return seen(item, 'browser', content[:name], content[:path], nil, **content.except(:name, :path))
        end

        return library_seen(board, selection, scope, item, caller, deadline, files: files) if item['library']
        if item['kind'] == 'page'
          raise Refused.new('no_picture', 'no picture of this page was kept: only its address and title are known')
        end

        file = item['file'] or raise Refused.new('unsupported_kind', 'this item cannot be looked at')
        case file['preview']
        when 'image'
          # What was drawn on it goes with it.
          drawing = board.drawing_on(item['id'])
          bytes = board.file_read(item['id'], sha256: file['sha256'])[:bytes]
          image = ImageValue.checked(bytes, source: 'workbench_file')
          asks = scope == 'visible' || (drawing && !named)
          marked = asks ? marked_image(board, selection, caller, deadline, image, drawing: drawing) : {}
          seen(item, 'image', file['name'], file['path'], file['sha256'], image: marked[:image] || image,
                                                                            mark: marked[:mark], mark_drawn: !marked[:image].nil? && !marked[:mark].nil?,
                                                                            drawn: marked[:drawn])
        when 'pdf'
          bytes = -> { board.file_read(item['id'], sha256: file['sha256'])[:bytes] }
          # The whole PDF goes as it is where the provider and the model
          # take it; its text otherwise.
          native = scope == 'whole' && files ? native_pdf(caller, deadline, bytes.call) : nil
          return seen(item, 'pdf', file['name'], file['path'], file['sha256'], **native) if native

          content = if scope == 'visible'
                      Pdf.visible(selection, caller, deadline, still(board, selection, caller), bytes)
                    else
                      Pdf.whole(bytes.call, deadline)
                    end
          seen(item, 'pdf', file['name'], file['path'], file['sha256'], **content)
        when 'text'
          if Monadic::Workspace::SharedFolderPreview.render_for(file['path']) == 'whiteboard'
            bytes = board.file_read(item['id'], sha256: file['sha256'])[:bytes]
            return seen(item, 'whiteboard', file['name'], file['path'], file['sha256'],
                        **whiteboard_seen(board, selection, caller, deadline, bytes, picture: !named))
          end
          lines = scope == 'visible' ? lines_in_view(board, selection, caller, deadline) : nil
          bytes = board.file_read(item['id'], sha256: file['sha256'])[:bytes]
          if Notebook.notebook?(file['path']) && (lines.nil? || lines[:cells] || lines[:empty])
            first, last = cells || lines&.dig(:cells)
            notebook = Notebook.read(bytes, first: first, last: last, limit: TEXT_CHARS)
            return seen(item, 'notebook', file['name'], file['path'], file['sha256'], **notebook) if notebook
          end
          content = lines && !lines[:cells] ? visible_text(bytes, **lines) : whole_text(bytes)
          seen(item, 'text', file['name'], file['path'], file['sha256'], **content)
        when 'file'
          unless ItemText.document?(file['path'])
            raise Refused.new('unsupported_kind', "this file is kept on the work screen but cannot be looked at " \
                                                  "(#{file['content_type']})")
          end

          # The document as it is where the provider and the model take it;
          # its text otherwise.
          native = files ? native_document(caller, board, item, file) : nil
          return seen(item, 'text', file['name'], file['path'], file['sha256'], **native) if native

          seen(item, 'text', file['name'], file['path'], file['sha256'], **document_text(board, item, file))
        when 'video'
          # The frame the user's player shows now, only for the video the
          # tab has open (a named one is not on a player of the tab).
          raise Refused.new('not_shown', "#{NOT_PLAYED} #{media_note(caller, item['id'])}") if named

          seen(item, 'video', file['name'], file['path'], file['sha256'],
               **video_frame(board, selection, caller, deadline))
        when 'audio'
          raise Refused.new('unsupported_kind', media_refusal(file['preview'], caller, item['id']))
        else
          raise Refused.new('unsupported_kind', "a #{file['preview']} file cannot be looked at yet")
        end
      rescue Artifact::Missing
        raise Refused.new('missing', 'the file is no longer in the shared folder; it was not looked at')
      rescue Artifact::Changed, Artifact::NotAllowed
        raise Refused.new('changed', 'the file changed since it was opened; open it again to look at it')
      rescue FileItem::Busy
        raise Refused.new('busy', 'the work screen is reading other files; try again in a moment')
      rescue Monadic::Workspace::SharedFolderPreview::NotText
        raise Refused.new('unsupported_kind', 'the file is not text')
      end

      # A Library entry on the work screen, read from the Library now and
      # only at the version the item was opened at (EntryText.bytes_for: its
      # kept file while the entry names it, or its text). A PDF is read as a
      # PDF file is (the pages in view, its text, or the file as it is where
      # the model takes it); text as a text file is, an Office document given
      # as it is where the model takes it for the whole.
      # Why an audio file is not looked at, and what reads it in this chat:
      # analyze_media while the chat offers it, given the item's id.
      def media_refusal(kind, caller, id = nil)
        if media_offered?(caller)
          "a #{kind} file cannot be looked at: #{MEDIA_TOOL}#{media_item(id)} analyses it, on this chat's provider, " \
            'when the user asks about what it shows or says.'
        else
          "a #{kind} file cannot be looked at, and this chat does not analyse video or audio: tell the user so."
        end
      end

      # Whether the chat offers analyze_media.
      def media_offered?(caller)
        require_relative '../utils/progressive_tool_manager'
        session = caller&.session
        !!session && !Monadic::Utils::ProgressiveToolManager.closed_tool_names(session).include?(MEDIA_TOOL)
      end

      # The item argument of analyze_media for id, as the model gives it.
      def media_item(id)
        id ? %( (item: "#{id}")) : ''
      end

      # What else reads a video in this chat, said after a look at one.
      def media_note(caller, id = nil)
        if media_offered?(caller)
          "To know what happens or is said in the video, #{MEDIA_TOOL}#{media_item(id)} analyses it when the user asks."
        else
          'This chat does not analyse what happens or is said in a video.'
        end
      end

      # Said when a video is not on the player of the tab that asked.
      NOT_PLAYED = 'a video is looked at as the frame its player shows, and the user does not have this one open ' \
                   'in the tab that sent the message.'
      # The most seconds a player's time is taken as (beyond the longest
      # video analysed).
      VIDEO_SECONDS = 24 * 3600

      # The frame the tab's player of the selected video shows now, as the
      # tab draws it, and the player's time: { image:, position:, duration:,
      # media_note: }. Refused when the tab gives no frame.
      def video_frame(board, selection, caller, deadline)
        item = selection.item
        answer = Capture.request(tab: caller.tab, generation: caller.generation, chat_id: caller.chat_id,
                                 request_id: caller.request_id, item_id: item['id'],
                                 version: item.dig('file', 'sha256'), serial: selection.serial, wants: ['frame'],
                                 deadline: deadline, valid: still(board, selection, caller))
        image, note, = Pdf.image_of(answer)
        position = seconds_of(answer['position'])
        unless image && position
          raise Refused.new('not_shown', "#{NOT_PLAYED} #{media_note(caller, item['id'])}") if answer['image_note'] == 'not_in_view'

          raise Refused.new(note == 'too_large' ? 'too_large' : 'no_picture',
                            "the player gave no frame of the video now (#{note || 'no time'}); nothing was looked " \
                            "at. #{media_note(caller, item['id'])}")
        end
        { image: image, position: position, duration: seconds_of(answer['duration']), media_note: media_note(caller, item['id']) }
      rescue Capture::Failed => e
        raise Refused.new(REASONS.include?(e.reason) ? e.reason : 'no_picture', e.message)
      end

      # A time the page gave in seconds, or nil.
      def seconds_of(value)
        value.is_a?(Numeric) && value.finite? && value.between?(0, VIDEO_SECONDS) ? value.to_f : nil
      end

      # Seconds down to a tenth, as the player's time is said.
      def tenths(seconds)
        (seconds * 10).floor / 10.0
      end

      # A player's time as MM:SS.s (H:MM:SS.s from an hour on).
      def player_clock(seconds)
        whole, tenth = (seconds * 10).floor.divmod(10)
        hours, rest = whole.divmod(3600)
        minutes, secs = rest.divmod(60)
        clock = hours.positive? ? format('%d:%02d:%02d', hours, minutes, secs) : format('%02d:%02d', minutes, secs)
        "#{clock}.#{tenth}"
      end

      def library_seen(board, selection, scope, item, caller, deadline, files: true)
        record = board.library_entry(item['id'], version: item.dig('library', 'version'))
        held = nil
        bytes = -> { held ||= Monadic::Library::EntryText.bytes_for(record) }
        title = record['title']
        if record['preview'] == 'pdf'
          native = scope == 'whole' && files ? native_pdf(caller, deadline, bytes.call) : nil
          return seen(item, 'pdf', title, nil, record['version'], **native) if native

          content = if scope == 'visible'
                      Pdf.visible(selection, caller, deadline, still(board, selection, caller), bytes)
                    else
                      Pdf.whole(bytes.call, deadline)
                    end
          return seen(item, 'pdf', title, nil, record['version'], **content)
        end

        native = scope == 'whole' && files && record['content_type'] ? native_library_document(caller, record) : nil
        return seen(item, 'text', title, nil, record['version'], **native) if native

        lines = scope == 'visible' ? lines_in_view(board, selection, caller, deadline) : nil
        content = lines ? visible_text(bytes.call, **lines) : whole_text(bytes.call)
        seen(item, 'text', title, nil, record['version'], **content)
      rescue Monadic::Library::EntryText::Changed
        board.mark(item['id'], sha256: item.dig('library', 'version'), status: 'changed')
        raise Refused.new('changed', 'the entry changed in the Library since it was opened; open it again to look at it')
      rescue Monadic::Library::EntryText::Missing
        board.mark(item['id'], sha256: item.dig('library', 'version'), status: 'missing')
        raise Refused.new('missing', 'the entry is no longer in the Library; it was not looked at')
      rescue Monadic::Library::EntryText::Incomplete
        raise Refused.new('unsupported_kind', 'the Library did not keep the whole text of this entry')
      end

      # The kept file of an Office entry given as it is ({ file: }), or nil
      # when there is none or the request's provider and model do not take it.
      def native_library_document(caller, record)
        provider, model = Availability.request_of(caller.session)
        type = record['content_type'].to_s
        data = Monadic::Library::EntryText.original_for(record) or return nil
        return nil unless Availability.native_file?(provider: provider, model: model,
                                                    type: type, bytes: data.bytesize, pages: nil)

        { file: FileValue.document(data, type), parts: { 'file' => true } }
      end

      # An Office document given as it is ({ file: }), or nil when the
      # request's provider and model do not take it.
      def native_document(caller, board, item, file)
        provider, model = Availability.request_of(caller.session)
        type = file['content_type'].to_s
        return nil unless Availability.native_file?(provider: provider, model: model,
                                                    type: type, bytes: file['size'].to_i, pages: nil)

        data = board.file_read(item['id'], sha256: file['sha256'])[:bytes]
        return nil unless Availability.native_file?(provider: provider, model: model,
                                                    type: type, bytes: data.bytesize, pages: nil)

        { file: FileValue.document(data, type), parts: { 'file' => true } }
      end

      # A PDF given as it is ({ file:, pages:, parts: }), or nil when the
      # request's provider and model do not take it (its size, its pages:
      # Availability.native_file?).
      def native_pdf(caller, deadline, data)
        provider, model = Availability.request_of(caller.session)
        native = lambda do |pages|
          Availability.native_file?(provider: provider, model: model,
                                    type: 'application/pdf', bytes: data.bytesize, pages: pages)
        end
        # Its pages are counted only where all else lets it go.
        return nil unless native.call(1)

        pages = PdfText.extract(data, first: 1, last: 1, deadline: deadline - Monadic::Shell::STOP_TIMEOUT, chars: 1).total_pages
        return nil unless native.call(pages)

        { file: FileValue.pdf(data), pages: { first: 1, last: pages, total: pages }, parts: { 'file' => true },
          cuts: [], truncated: false }
      rescue PdfText::Unavailable
        nil
      end

      # An Office document's text, converted as for a message (ItemText), as
      # a text is given whole. The converter runs in the Python container:
      # when it is not running, it is started and the look is refused for
      # now.
      def document_text(board, item, file)
        ready = Monadic::Utils::ContainerDependencies.python_ready?(reason: 'reading a document on the work screen')
        raise Refused.new('busy', 'the document converter could not be reached') if ready.nil?
        raise Refused.new('busy', 'the document converter is starting; try again in a moment') unless ready

        text = ItemText.text_of(board, item['id'], file['sha256'], converter: DOCUMENT_CONVERTER)
        whole_text(text)
      rescue ItemText::Failed => e
        raise Refused.new('changed', 'the file changed since it was opened; open it again to look at it') if e.message == 'changed'
        raise Refused.new('unsupported_kind', 'no text could be read from the document') if e.message == 'empty'

        raise Refused.new('unsupported_kind', 'the document could not be read')
      end

      # How a document's text is had (the import of a document for a message).
      DOCUMENT_CONVERTER = ->(path) { MonadicApp.doc2markdown(path) }

      def seen(item, kind, name, path, version, **content)
        { item_id: item['id'], kind: kind, name: name.to_s, path: path.to_s, version: version, **content }
      end

      # What the page of the caller's tab shows of the selected text now
      # (Capture): { first:, last: } of the lines in view, { cells: [first,
      # last] } of the cells in view of a notebook drawn, or empty: true
      # for a text with no line. Refused when the page does not say.
      # Whether a capture for the caller may still be taken: the chat and
      # the selection are the ones it was asked for.
      def still(board, selection, caller)
        lambda do
          current?(caller) &&
            board.still_selected?(tab: caller.tab, generation: caller.generation, item: selection.item,
                                  serial: selection.serial)
        end
      end

      def lines_in_view(board, selection, caller, deadline)
        item = selection.item
        valid = still(board, selection, caller)
        answer = Capture.request(tab: caller.tab, generation: caller.generation, chat_id: caller.chat_id,
                                 request_id: caller.request_id, item_id: item['id'],
                                 version: item.dig('file', 'sha256'), serial: selection.serial,
                                 wants: %w[range selection], deadline: deadline, valid: valid)
        range = answer['range']
        if range.is_a?(Hash)
          first = range['first_line']
          last = range['last_line']
          if first.is_a?(Integer) && last.is_a?(Integer) && first.between?(1, last)
            return { first: first, last: last, selected: selected_lines_of(answer['selected_lines']) }
          end
          cells = range.values_at('first_cell', 'last_cell')
          return { cells: cells } if cells.all?(Integer) && cells[0].between?(1, cells[1])
        end
        return { empty: true } if answer['note'] == 'empty' && range.nil?

        raise_unseen(answer['note'])
      rescue Capture::Failed => e
        raise Refused.new(REASONS.include?(e.reason) ? e.reason : 'range_unknown', e.message)
      end

      # The user's mark on the image the tab shows, and the image as the tab
      # has it with the mark drawn on it: { mark:, image: } (image nil when
      # the tab could not give it, or gave one of another shape than the
      # file's), or {} when nothing is marked or the tab does not answer.
      # The image as the tab shows it, with the user's mark and what was
      # drawn on it (drawing: the board's, { digests, shapes }): { mark:,
      # image:, drawn: }. The tab's image is taken only when it painted the
      # drawings the board has (drawn) or a mark; else nothing.
      def marked_image(board, selection, caller, deadline, original, drawing: nil)
        item = selection.item
        answer = Capture.request(tab: caller.tab, generation: caller.generation, chat_id: caller.chat_id,
                                 request_id: caller.request_id, item_id: item['id'],
                                 version: item.dig('file', 'sha256') || item.dig('artifact', 'sha256'),
                                 serial: selection.serial, wants: ['image'],
                                 deadline: deadline, valid: still(board, selection, caller))
        mark = Pointing.mark_of(answer['mark'])
        drawn = !drawing.nil? && answer['drawing'] == drawing[:digests]
        return {} unless mark || drawn

        image, = Pdf.image_of(answer)
        { mark: mark, image: image && same_shape?(image, original) ? image : nil, drawn: drawn || nil }
      rescue Capture::Failed
        {}
      end

      # A whiteboard: the picture of the whole board as the tab draws it, and
      # the texts written on it, read from the file. { image:, texts:,
      # shapes: } (image nil when the tab could not give one).
      # picture: false for a whiteboard the tab has not selected (its page
      # draws only the selected one).
      def whiteboard_seen(board, selection, caller, deadline, bytes, picture: true)
        data = JSON.parse(bytes.to_s)
        background = begin
          Whiteboard.background_of(data)
        rescue Whiteboard::Refused
          nil
        end
        frame = Whiteboard.frame_of(background)
        shapes = data.is_a?(Hash) && data['shapes'].is_a?(Array) ? data['shapes'].select { |s| s.is_a?(Hash) } : []
        texts = shapes.filter_map { |s| s['text'] if s['text'].is_a?(String) }
        image = picture ? begin
          item = selection.item
          answer = Capture.request(tab: caller.tab, generation: caller.generation, chat_id: caller.chat_id,
                                   request_id: caller.request_id, item_id: item['id'],
                                   version: item.dig('file', 'sha256'), serial: selection.serial, wants: ['image'],
                                   deadline: deadline, valid: still(board, selection, caller))
          drawn, = Pdf.image_of(answer)
          # Only a picture of the board's proportions (within 1%).
          drawn if drawn && (drawn.width * frame.height - drawn.height * frame.width).abs <= 0.01 * frame.width * drawn.height
        rescue Capture::Failed
          nil
        end : nil
        { image: image, texts: texts.first(200), shapes: shapes.group_by { |s| s['type'].to_s }.transform_values(&:size),
          list: shapes.first(WHITEBOARD_LISTED).map { |s| listed_shape(s, shapes, frame) }, frame: frame, on_picture: !background.nil? }
      rescue JSON::ParserError
        raise Refused.new('unsupported_kind', 'the whiteboard could not be read')
      end

      # A shape of a whiteboard as the result lists it: its id, type, who
      # drew it, where it is and its text or the shapes it joins (a pen's
      # stroke by its box, not its points; a line with right angles by the
      # points it goes through among shapes).
      def listed_shape(shape, shapes, frame)
        out = shape.slice('id', 'type', 'by', 'color', 'fill_color', 'x', 'y', 'w', 'h', 'x1', 'y1', 'x2', 'y2', 'from', 'to',
                          'text', 'size', 'fill')
        case shape['type']
        when 'text'
          w, h = WhiteboardLayout.text_size(shape['text'], shape['size'] || Whiteboard::SIZES[0])
          out['w'] = w.round(1)
          out['h'] = h.round(1)
        when 'line', 'arrow'
          path = WhiteboardLayout.path_of(shape, shapes, frame: frame)
          out['path'] = path if path.size > 2 || shape['route'] == 'elbow'
        end
        if shape['outline'].is_a?(Array)
          x, y, w, h = WhiteboardLayout.bounds(shape)
          out.merge!('x' => x, 'y' => y, 'w' => w.round(1), 'h' => h.round(1))
        end
        if shape['points'].is_a?(Array) && !shape['points'].empty?
          xs = shape['points'].map { |p| p[0] }
          ys = shape['points'].map { |p| p[1] }
          out.merge!('x' => xs.min, 'y' => ys.min, 'w' => (xs.max - xs.min).round(1), 'h' => (ys.max - ys.min).round(1))
        end
        out
      end

      # Whether two images have the same proportions (within 1%).
      def same_shape?(one, other)
        (one.width * other.height - other.width * one.height).abs <= 0.01 * one.width * other.height
      end

      # The lines the user selected, as the page says them: [first, last], or
      # nil.
      def selected_lines_of(value)
        return nil unless value.is_a?(Hash)

        first = value['first']
        last = value['last']
        first.is_a?(Integer) && last.is_a?(Integer) && first.between?(1, last) ? [first, last] : nil
      end

      # Why the page did not give the lines in view.
      def raise_unseen(note)
        case note
        when 'not_shown' then raise Refused.new('not_shown', 'the work screen is not shown in the tab; look with scope whole')
        when 'drawing' then raise Refused.new('drawing', 'the text is still being drawn; look again in a moment')
        when 'rendered'
          raise Refused.new('rendered', 'the work screen shows this file drawn, so the lines in view are not known; ' \
                                        'look with scope whole to read its source text')
        when 'changing', 'selection_changed'
          raise Refused.new('selection_changed', 'the work screen shows something else now; nothing was looked at')
        else raise Refused.new('range_unknown', 'the lines in view are not known; look with scope whole')
        end
      end

      # The lines first..last of a text as the work screen shows it
      # (text_view, its first TEXT_LIMIT bytes), with TEXT_MARGIN lines
      # before and after, at most TEXT_CHARS (the margins go first). Refused
      # when the page names lines the work screen does not show.
      # empty: the page shows a text with no line.
      def visible_text(bytes, first: nil, last: nil, empty: false, selected: nil)
        preview = Monadic::Workspace::SharedFolderPreview
        view = preview.text_view(bytes)
        lines = preview.text_lines(view[:text])
        total = view[:truncated] ? nil : lines.size
        if empty
          raise Refused.new('range_unknown', 'the page shows no line of a text that has some') unless lines.empty?

          return { text: '', first_line: nil, last_line: nil, total_lines: total, truncated: view[:truncated],
                   partial_line: false, empty: !view[:truncated] }
        end
        raise Refused.new('range_unknown', 'the lines in view are not lines of the text shown') if last > lines.size

        from = [first - TEXT_MARGIN, 1].max
        to = [last + TEXT_MARGIN, lines.size].min
        from += 1 while from < first && joined(lines, from, to).length > TEXT_CHARS
        to -= 1 while to > last && joined(lines, from, to).length > TEXT_CHARS
        text = joined(lines, from, to)
        cut = text.length > TEXT_CHARS
        if cut
          # The lines given are those the text kept; the last of them is
          # only its beginning unless the cut fell at a line's end.
          text = text[0, TEXT_CHARS]
          whole_lines = text.count("\n")
          to = from + whole_lines - (text.end_with?("\n") ? 1 : 0)
        end
        # The last line given is only its beginning when the text was cut
        # inside it, or when it is the last line the work screen shows of a
        # file it shows only the beginning of.
        shown_cut = view[:truncated] && !view[:text].end_with?("\n")
        partial = (cut && !text.end_with?("\n")) || (to == lines.size && shown_cut)
        { text: text, first_line: from, last_line: to, total_lines: total, asked_first: first, asked_last: last,
          truncated: cut, partial_line: partial, empty: false, **selected_text(lines, selected) }
      end

      # The lines the user selected, of the text's lines, taken as Selection
      # takes them with a message: { selected_first:, selected_last:,
      # selected_text:, selected_cut: }, or nothing.
      def selected_text(lines, selected)
        return {} unless selected && selected[1] <= lines.size

        taken = Selection.take_lines(lines, *selected)
        { selected_first: selected[0], selected_last: taken[:last], selected_text: taken[:text], selected_cut: taken[:cut] }
      end

      def joined(lines, from, to)
        lines[(from - 1)..(to - 1)].join("\n") + "\n"
      end

      # The text of a whole file as the work screen shows text (text_view),
      # from its first TEXT_WHOLE_BYTES, cut to TEXT_CHARS at a line's end
      # when one is near: { text:, first_line:, last_line:, total_lines:,
      # truncated:, partial_line:, empty: }. total_lines is nil when the
      # file was not read to its end; partial_line says the last line given
      # is only its beginning; empty says the file holds no line.
      def whole_text(bytes)
        view = Monadic::Workspace::SharedFolderPreview.text_view(bytes, limit: TEXT_WHOLE_BYTES)
        text = view[:text]
        cut = text.length > TEXT_CHARS
        if cut
          text = text[0, TEXT_CHARS]
          line_end = text.rindex("\n")
          text = text[0..line_end] if line_end && line_end >= TEXT_CHARS / 2
        end
        lines = Monadic::Workspace::SharedFolderPreview.text_lines(text).size
        whole = !view[:truncated] && !cut
        { text: text, first_line: lines.zero? ? nil : 1, last_line: lines.zero? ? nil : lines,
          total_lines: whole ? lines : nil, truncated: !whole,
          partial_line: !whole && !text.empty? && !text.end_with?("\n"), empty: lines.zero? && whole }
      end

      # The tool's result for the model: what was looked at, and the text
      # (or that the image follows).
      def result_text(id, seen, scope, others: nil)
        out = { 'status' => 'looked', 'observation_id' => id, 'scope' => scope,
                'item' => { 'kind' => seen[:kind], 'name' => seen[:name], 'path' => seen[:path],
                            'version' => seen[:version]&.[](0, 12) }.compact }
        if seen[:file] && seen[:kind] != 'pdf'
          out['file'] = 'The document itself is attached after this result, for this reply only.'
        elsif seen[:kind] == 'pdf'
          out.merge!(pdf_result(seen))
          out['image'] = NO_IMAGE if seen[:image_withheld]
        elsif seen[:kind] == 'whiteboard'
          out.merge!(whiteboard_result(seen))
        elsif seen[:kind] == 'notebook'
          out.merge!(Notebook.result(seen))
        elsif seen[:kind] == 'video'
          out.merge!(video_result(seen))
        elsif seen[:image_withheld]
          out['image'] = NO_IMAGE
          out['marked'] = image_marked(seen) if seen[:mark]
        elsif seen[:kind] == 'browser'
          # The title and the address are what the browser said near the
          # moment of the picture.
          out['image'] = "A picture of the browser's viewport, taken now, is attached after this result."
        elsif seen[:image]
          out['image'] = 'The image is attached after this result.'
          out['marked'] = image_marked(seen) if seen[:mark]
          out['drawn'] = DRAWN if seen[:drawn]
        else
          out['lines'] = { 'first' => seen[:first_line], 'last' => seen[:last_line], 'total' => seen[:total_lines],
                           'last_line_cut' => seen[:partial_line] }
          # The lines the user had in view (the others are around them).
          out['lines']['in_view'] = { 'first' => seen[:asked_first], 'last' => seen[:asked_last] } if seen[:asked_first]
          if seen[:selected_text]
            out['selected_lines'] = { 'first' => seen[:selected_first], 'last' => seen[:selected_last],
                                      'text' => seen[:selected_text] }
            out['selected_lines']['cut'] = true if seen[:selected_cut]
          end
          out['truncated'] = seen[:truncated]
          out['empty'] = true if seen[:empty]
          if Monadic::Workspace::SharedFolderPreview.render_for(seen[:path])
            out['source_text'] = 'This is the source text of a file the work screen can draw, not what the drawing looks like.'
          end
          out['text'] = seen[:text]
        end
        out['other_files'] = { 'files' => others, 'note' => OTHERS_NOTE } if others && !others.empty?
        JSON.generate(out)
      end

      # What a look at a whiteboard gives: the picture (attached, withheld or
      # not had), the shapes by type, and the texts written on it.
      def whiteboard_result(seen)
        out = { 'image' => if seen[:image_withheld] then NO_IMAGE
                           elsif seen[:image] then 'A picture of the whole whiteboard, as the tab draws it, is attached after this result.'
                           else 'No picture of the whiteboard could be had now; only its texts are given.'
                           end,
                'shapes' => seen[:shapes], 'texts' => seen[:texts],
                'board' => { 'width' => seen[:frame].width, 'height' => seen[:frame].height }, 'list' => seen[:list] }
        if seen[:on_picture]
          out['drawn_on_picture'] = 'The shapes are drawn on a picture laid under the whole board; ' \
                                    'only the attached image shows it.'
        end
        out['empty'] = true if seen[:shapes].empty?
        out
      end

      # What a look at a video gives: the time of the frame on its player,
      # the frame (attached or withheld), and what reads the rest.
      def video_result(seen)
        about = "one frame of the video, at #{player_clock(seen[:position])}"
        about += " of #{player_clock(seen[:duration])}" if seen[:duration]
        about += " on the user's player (the player's time)"
        { 'time_seconds' => tenths(seen[:position]),
          'image' => seen[:image_withheld] ? NO_IMAGE : "A picture of #{about} is attached after this result.",
          'note' => "It is one frame, not the video. #{seen[:media_note]}" }
      end

      # Said of an image the user drew on, attached with the drawing.
      DRAWN = 'The user drew on it (lines, arrows, shapes and text); the image attached is the one the tab shows, ' \
              'with the drawing on it.'

      # Where the user marked an image, and whether the mark is drawn on the
      # image the model gets.
      def image_marked(seen)
        if seen[:mark_drawn] && !seen[:image_withheld]
          "The user marked a part of it with a translucent #{mark_place(seen[:mark], 'the image')} to point at it; " \
            'the image attached is the one the tab shows, with the mark drawn on it.'
        else
          "The user marked a part of the image with a #{mark_place(seen[:mark], 'the image')} to point at it."
        end
      end

      # A mark's color, shape and place, as fractions of what it is on.
      def mark_place(mark, on)
        percent = ->(v) { (v * 100).round }
        "#{mark['color']} #{mark['shape'] == 'ellipse' ? 'ellipse' : 'rectangle'} (left #{percent.call(mark['x'])}%, " \
          "top #{percent.call(mark['y'])}%, width #{percent.call(mark['w'])}%, height #{percent.call(mark['h'])}% of #{on})"
      end

      # What a look at a PDF gives the model: its pages, what each part
      # is, and the text of the page or pages. The image is what the tab
      # drew of the page, not the PDF itself.
      def pdf_result(seen)
        out = { 'pages' => seen[:pages].transform_keys(&:to_s), 'parts' => seen[:parts] }
        if seen[:file]
          out['file'] = 'The PDF itself, all its pages as they look, is attached after this result, for this reply only.'
          return out
        end
        if seen[:image]
          out['image'] = 'The part of the page in view, as the tab drew it, is attached after this result.'
          out['marked'] = "The user marked a part of it with a translucent #{mark_place(seen[:mark], 'the image')} to point at it." if seen[:mark]
        elsif seen[:mark]
          out['marked'] = "The user marked a part of the page in view with a #{mark_place(seen[:mark], 'the part in view')} to point at it."
        elsif seen[:mark_text]
          out['marked'] = 'The user marked a part of the page in view to point at it.'
        end
        if seen[:mark_text]
          out['marked_text'] = seen[:mark_text]
          out['marked_text_cut'] = true if seen[:mark_cut]
        end
        if seen[:parts]['page_text'] == true
          out['page_text'] = seen[:text]
          out['page_text_cut'] = true if seen[:cuts].to_a.include?('page_text')
          # The time ran out after the pages given (pages.last); the rest
          # was not read.
          out['page_text_stopped'] = seen[:stopped] if seen[:stopped]
        end
        out['empty'] = true if seen[:empty]
        out['truncated'] = seen[:truncated]
        if seen[:selection]
          out['selected_text'] = seen[:selection]
          out['selected_text_cut'] = true if seen[:selection_cut]
        end
        out
      end

      # The text before a look's image in a request: which observation it
      # is, as data (the name is the user's file name, not an instruction).
      def caption_text(id, seen)
        about = { 'observation_id' => id, 'name' => seen[:name], 'version' => seen[:version]&.[](0, 12) }.compact
        return "The #{seen[:kind] == 'pdf' ? 'PDF' : 'document'} below is what #{TOOL} looked at: #{JSON.generate(about)}" if seen[:file]

        about['page'] = seen.dig(:pages, :first) if seen[:kind] == 'pdf'
        about['time_seconds'] = tenths(seen[:position]) if seen[:kind] == 'video'
        "The image below is what #{TOOL} looked at: #{JSON.generate(about)}"
      end
    end
  end
end

require_relative 'look/ledger'
require_relative 'look/attempt'
require_relative 'look/pdf'
require_relative 'look/browser'
require_relative 'look/notebook'

# frozen_string_literal: true

require 'base64'
require 'digest'
require 'json'
require 'zlib'
require_relative 'board'
require_relative 'image_check'
require_relative 'channel'
require_relative 'whiteboard_background'
require_relative 'whiteboard_path'
require_relative '../workspace/folders'
require_relative '../workspace/chats'
require_relative '../utils/shared_path_guard'

module Monadic
  module Workbench
    # A whiteboard on the work screen: a file of the chat's folder,
    # whiteboards/whiteboard-<n>.wb.json, holding the shapes drawn on it
    # (on a sheet, its Frame). Version 1 is a plain sheet of WIDTH ×
    # HEIGHT; version 2 is drawn on a picture (WhiteboardBackground's
    # record), the sheet taking its proportions. The user's page draws on it and sends
    # the whole board when it changes (save); it is taken only as clean
    # makes it (known shapes, colors and sizes, numbers in range, within
    # the limits), written in place of the file, and the work screen's item
    # takes the new version.
    module Whiteboard
      DIRNAME = 'whiteboards'
      EXTENSION = '.wb.json'
      # A board, or a copy of one as a turn left it (-t<k>, Board#board_copy_of!).
      NAME = /\Awhiteboard-([1-9]\d{0,3})(?:-t\d{1,4})?\z/
      # A file that takes a board's number: the board, a copy, or an image.
      TAKEN = /\Awhiteboard-([1-9]\d{0,3})(?:-t\d{1,4})?(?:-\d+)?(?:#{Regexp.escape(EXTENSION)}|\.png)\z/
      # The image a page paints of a plain board: its sheet's size, and the
      # base64 text sent for it at most.
      IMAGE_BASE64_LIMIT = 8 * 1024 * 1024
      # Names tried for a board's image (whiteboard-<n>.png, then -2, -3 …).
      IMAGE_NAMES = 20
      WIDTH = 1600
      HEIGHT = 1000
      # The sheet shapes are placed on (its width and height): PLAIN, or one
      # made from the picture under the board, its longer side LONG_SIDE.
      Frame = Data.define(:width, :height)
      PLAIN = Frame.new(width: WIDTH, height: HEIGHT)
      LONG_SIDE = 1600
      # How far outside the board a point may be.
      MARGIN = 400
      TYPES = %w[pen marker line arrow rect ellipse text path].freeze
      COLORS = %w[black red orange yellow lime green sky blue violet pink
                  white silver gray brown peach olive teal navy purple magenta].freeze
      # A width or size is taken as the nearest of these.
      STROKES = [3, 6, 12, 24].freeze
      SIZES = [20, 24, 32, 40, 48, 72, 96].freeze
      # How a pen stroke, a rectangle or an ellipse is filled (true: light).
      FILLS = %w[none light solid].freeze
      ROUTES = %w[straight elbow].freeze
      BY = %w[user ai].freeze
      ID = /\A[A-Za-z0-9_-]{1,32}\z/
      SHAPES_LIMIT = 2000
      PEN_POINTS = 5000
      POINTS_LIMIT = 100_000
      TEXT_CHARS = 1000
      BYTES_LIMIT = 2 * 1024 * 1024

      class Refused < StandardError; end

      # One write of a chat's whiteboards at a time (a save from a page, a
      # change by the AI): each reads, checks and writes it whole. Chats do
      # not wait for each other.
      LOCKS = {}
      LOCKS_GUARD = Mutex.new

      module_function

      # The board as it is kept: { version, width, height, background,
      # shapes }, each shape with the keys of its type only, on the sheet of
      # background (the picture under it, WhiteboardBackground's record, or
      # nil for a plain one). Refused (why) otherwise.
      def clean(data, background: nil)
        raise Refused, 'not a whiteboard' unless data.is_a?(Hash) && data['shapes'].is_a?(Array)

        shapes = data['shapes']
        raise Refused, 'too many shapes' if shapes.size > SHAPES_LIMIT

        frame = frame_of(background)
        points = 0
        ids = {}
        kept = shapes.map do |shape|
          out = shape_of(shape, frame)
          raise Refused, 'a shape is named twice' if ids.key?(out['id'])

          ids[out['id']] = true
          points += out['points'].size if out['points']
          points += out['outline'].size if out['outline']
          raise Refused, 'too many points' if points > POINTS_LIMIT

          out
        end
        board = { 'version' => background ? 2 : 1, 'width' => frame.width, 'height' => frame.height }
        board['background'] = background if background
        board.merge('shapes' => kept)
      end

      # The picture under a kept board (data: its JSON, parsed), or nil for
      # a plain one. Refused for a kind this version does not know.
      def background_of(data)
        raise Refused, 'not a whiteboard' unless data.is_a?(Hash)

        case data['version']
        when 1 then nil
        when 2 then WhiteboardBackground.clean(data['background']) or raise Refused, 'the picture under it is not named'
        else raise Refused, 'a whiteboard of a kind this version does not know'
        end
      end

      # The sheet of a board with background under it (nil: PLAIN). It is
      # made from the picture's record, never read from the file.
      def frame_of(background)
        return PLAIN unless background

        width, height = WhiteboardBackground.size_for(background, LONG_SIDE)
        Frame.new(width: width, height: height)
      end

      def shape_of(shape, frame = PLAIN)
        raise Refused, 'a shape is not one' unless shape.is_a?(Hash)

        type = shape['type']
        raise Refused, 'a shape of an unknown type' unless TYPES.include?(type)
        raise Refused, 'a shape without a name' unless shape['id'].is_a?(String) && shape['id'].match?(ID)

        out = { 'id' => shape['id'], 'type' => type, 'by' => BY.include?(shape['by']) ? shape['by'] : 'user',
                'color' => COLORS.include?(shape['color']) ? shape['color'] : 'black' }
        case type
        when 'path'
          # An outline (WhiteboardPath's segments), its line in color ('none':
          # no line) and its inside in fill_color (left out: not filled).
          out['outline'] = WhiteboardPath.clean(shape['outline']) { |px, py| [x(px, frame), y(py, frame)] }
          out['color'] = 'none' if shape['color'] == 'none'
          out['fill_color'] = shape['fill_color'] if COLORS.include?(shape['fill_color'])
          raise Refused, 'a path needs a color or a fill_color' if out['color'] == 'none' && !out['fill_color']

          out['stroke'] = stroke(shape)
        when 'pen', 'marker'
          list = shape['points']
          raise Refused, 'a pen stroke needs points' unless list.is_a?(Array) && list.size.between?(1, PEN_POINTS)

          out['points'] = list.map { |p| point(p, frame) }
          out['stroke'] = stroke(shape)
          out['fill'] = fill(shape) if type == 'pen'
        when 'line', 'arrow'
          out.merge!('x1' => x(shape['x1'], frame), 'y1' => y(shape['y1'], frame), 'x2' => x(shape['x2'], frame),
                     'y2' => y(shape['y2'], frame))
          out['stroke'] = stroke(shape)
          # The shapes it joins (its ends drawn at their edges), by id.
          %w[from to].each { |end_| out[end_] = shape[end_] if shape[end_].is_a?(String) && shape[end_].match?(ID) }
          # Drawn with right angles ('elbow') or straight (the default).
          out['route'] = shape['route'] if ROUTES.include?(shape['route'])
          # In a diagram laid out in rows: it leaves and arrives up or down.
          out['flow'] = 'down' if shape['flow'] == 'down'
          # A text written by it (near its middle), when there is one.
          unless shape['text'].nil? || shape['text'].to_s.strip.empty?
            out['text'] = text_of(shape['text'])
            out['size'] = nearest(shape['size'], SIZES, SIZES[0])
          end
        when 'rect', 'ellipse'
          out.merge!('x' => x(shape['x'], frame), 'y' => y(shape['y'], frame), 'w' => size(shape['w'], frame.width),
                     'h' => size(shape['h'], frame.height))
          out['stroke'] = stroke(shape)
          out['fill'] = fill(shape)
          # A text written in it (its middle), when there is one.
          unless shape['text'].nil? || shape['text'].to_s.strip.empty?
            out['text'] = text_of(shape['text'])
            out['size'] = nearest(shape['size'], SIZES, SIZES[0])
          end
        when 'text'
          out.merge!('x' => x(shape['x'], frame), 'y' => y(shape['y'], frame), 'text' => text_of(shape['text']),
                     'size' => nearest(shape['size'], SIZES, SIZES[0]))
        end
        out
      rescue WhiteboardPath::Refused => e
        raise Refused, e.message
      end

      def text_of(text)
        raise Refused, 'a text needs some text' unless text.is_a?(String) && text.valid_encoding? && !text.strip.empty?
        raise Refused, 'a text is too long' if text.length > TEXT_CHARS

        text.gsub(/[^\P{Cc}\n]/, '')
      end

      def point(value, frame)
        raise Refused, 'a point is not two numbers' unless value.is_a?(Array) && value.size == 2

        [x(value[0], frame), y(value[1], frame)]
      end

      def x(value, frame) = number(value, -MARGIN, frame.width + MARGIN)
      def y(value, frame) = number(value, -MARGIN, frame.height + MARGIN)

      def size(value, limit) = number(value, 0, limit + MARGIN)

      def number(value, low, high)
        raise Refused, 'a number is out of range' unless value.is_a?(Numeric) && value.to_f.finite? && value.between?(low, high)

        value.to_f.round(1)
      end

      def stroke(shape) = nearest(shape['stroke'], STROKES, STROKES[1])

      def fill(shape)
        value = shape['fill']
        return 'light' if value == true

        FILLS.include?(value) ? value : 'none'
      end

      # The one of choices nearest to value (a finite number), else fallback.
      def nearest(value, choices, fallback)
        return fallback unless value.is_a?(Numeric) && value.to_f.finite?

        choices.min_by { |c| (c - value).abs }
      end

      # The chat's whiteboard, put on the work screen for the tab: the one
      # closed last, opened again as it was (Board#closed_boards), or a new,
      # empty, plain one in the chat's folder (the next free number; one
      # board is numbered at a time). Returns the board's item.
      # Its place in Now is taken first (Board#reserve_slot: refused while a
      # whiteboard is open or being made), and given back once it is made
      # or not.
      def create(chat_id, app_name:, origin:, epoch:)
        folder, dir = folder_of(chat_id, app_name)
        board = Board.for(chat_id)
        slot = board.reserve_slot('whiteboard', origin: origin, epoch: epoch)
        begin
          kept = board.closed_boards.last
          if kept && own?(folder, kept) && Monadic::Workspace::Folders.real_path(kept)
            item, = board.add_file(path: kept, origin: origin, epoch: epoch, wait: 0, open_board: true)
            Channel.changed(chat_id)
            return item
          end

          name = lock_for(chat_id).synchronize do
            # A number is not given again: a board's copies and images keep
            # it taken, and so does the board (Board#board_number) once its
            # file is deleted.
            taken = Dir.children(dir).filter_map { |f| f[TAKEN, 1]&.to_i }
            "whiteboard-#{board.board_number(taken.max || 0)}".tap do |new_name|
              write(dir, new_name, clean({ 'shapes' => [] }), replace: false)
            end
          end
          path = File.join(folder, DIRNAME, "#{name}#{EXTENSION}")
          begin
            item, = board.add_file(path: path, origin: origin, epoch: epoch, wait: 0, open_board: true)
          rescue Board::Refused, FileItem::Busy
            # Not placed: the board made for it goes.
            discard(chat_id, path, app_name: app_name)
            raise
          end
        ensure
          board.release_slot('whiteboard', slot)
        end
        Channel.changed(chat_id)
        item
      rescue Board::Refused => e
        raise Refused, e.message
      end

      # The board item_id (a whiteboard of the chat, at version: what the
      # page drew on) as data now has it. Refused when the item is not a
      # whiteboard of this chat or changed since (another tab saved it).
      # The page saves the kind of board it read (data's version): the sheet
      # and the picture under it stay as kept. Returns the item at its new
      # version.
      def save(chat_id, item_id:, version:, data:, app_name:, origin:, epoch:)
        board = Board.existing(chat_id) or raise Refused, 'no work screen'
        path = board.file_entry(item_id.to_s, sha256: version.to_s)['path'].to_s
        folder, dir = folder_of(chat_id, app_name)
        name = File.basename(path).delete_suffix(EXTENSION)
        unless path == File.join(folder, DIRNAME, "#{name}#{EXTENSION}") && name.match?(NAME)
          raise Refused, 'not a whiteboard of this chat'
        end

        lock_for(chat_id).synchronize do
          board.file_entry(item_id.to_s, sha256: version.to_s)
          kept_bytes = board.file_read(item_id.to_s, sha256: version.to_s)[:bytes]
          kept = parse(kept_bytes)
          background = background_of(kept)
          # A page that names no kind saves a plain board (as before kinds).
          unless data.is_a?(Hash) && (data['version'] || 1) == kept['version']
            raise Refused, 'this page does not save this kind of whiteboard; reload it'
          end

          before = clean(kept, background: background)['shapes']
          board_data = clean(data, background: background)
          item = board.write_whiteboard(item_id, origin: origin, epoch: epoch, restore: -> { put(dir, name, kept_bytes) },
                                                 event: edit_event(before, board_data['shapes'])) do
            write(dir, name, board_data)
          end
          Channel.changed(chat_id)
          item
        end
      rescue Artifact::Changed
        raise Refused, 'changed'
      rescue Artifact::NotAllowed
        raise Refused, 'not a whiteboard of this chat'
      rescue Board::Refused => e
        raise Refused, e.message
      end

      # The open board item_id (at version) restored to the state state_id
      # of its drawer (at state_version), under the chat's whiteboard lock:
      # the state's copy is read from where the board recorded it (never
      # through a link, the same device, inode and bytes) and taken as a
      # save takes a board (clean, with the picture under it there); the
      # board as it is now is kept as a state first (Board#keep_whiteboard_state!);
      # then the copy is written in its place (a new version, told as a
      # change). Refused, the board left as it is, for another version of
      # either, a state that keeps no copy or whose copy changed
      # ('state_changed'), a picture under it that is gone
      # ('background_missing'), and when the board could not be kept first
      # ('not_saved'). Returns the item.
      def restore(chat_id, item_id:, version:, state_id:, state_version:, app_name:, origin:, epoch:)
        board = Board.existing(chat_id) or raise Refused, 'no work screen'
        folder, dir = folder_of(chat_id, app_name)
        lock_for(chat_id).synchronize do
          live = board.item(item_id.to_s) or raise Refused, 'stale'
          path = live.dig('file', 'path').to_s
          raise Refused, 'not a whiteboard of this chat' unless own?(folder, path)
          raise Refused, 'changed' unless live.dig('file', 'sha256') == version.to_s

          state = board.whiteboard_state(state_id.to_s, version: state_version.to_s)
          raise Refused, 'not a whiteboard of this chat' unless own?(folder, state['path'])

          data = parse(state_bytes(state))
          background = background_of(data)
          board_data = clean(data, background: background)
          picture_there!(path, background) if background
          kept_bytes = board.file_read(item_id.to_s, sha256: version.to_s)[:bytes]
          board.keep_whiteboard_state!(item_id.to_s, version: version.to_s, origin: origin, epoch: epoch)
          name = File.basename(path).delete_suffix(EXTENSION)
          item = board.write_whiteboard(item_id.to_s, origin: origin, epoch: epoch, restore: -> { put(dir, name, kept_bytes) },
                                                      event: { 'kind' => 'restored' }, restored: state_id.to_s) do
            write(dir, name, board_data)
          end
          Channel.changed(chat_id)
          item
        end
      rescue Board::Refused => e
        raise Refused, e.message
      rescue Artifact::Changed
        raise Refused, 'changed'
      rescue Artifact::NotAllowed
        raise Refused, 'not a whiteboard of this chat'
      rescue FileItem::Busy
        raise Refused, 'busy'
      end

      # The bytes of a kept state (Board#whiteboard_state), when its file is
      # still the one written: a plain file, reached with no link, of the
      # device, inode and sha256 recorded. Refused 'state_changed' otherwise.
      def state_bytes(state)
        root = File.realpath(Monadic::Utils::Environment.data_path)
        Monadic::Utils::SharedPathGuard.read_file!(File.join(root, state['path'].to_s), strict: true) do |file|
          stat = file.stat
          unless stat.file? && stat.dev == state['dev'] && stat.ino == state['ino'] && stat.size <= BYTES_LIMIT
            raise Refused, 'state_changed'
          end

          bytes = file.read(BYTES_LIMIT + 1).to_s
          raise Refused, 'state_changed' unless Digest::SHA256.hexdigest(bytes) == state['sha256']

          bytes
        end
      rescue SystemCallError, IOError, Monadic::Utils::SharedPathGuard::InvalidPath
        raise Refused, 'state_changed'
      end

      # The picture a restored state is drawn on is there beside the board
      # (WhiteboardBackground.read); Refused 'background_missing' otherwise.
      def picture_there!(board_path, background)
        WhiteboardBackground.read(board_path, background)
      rescue WhiteboardBackground::Missing, WhiteboardBackground::Changed
        raise Refused, 'background_missing'
      end

      # The copies the chat's whiteboard states kept (Board: each item's
      # state record) go with its workbench (Retention.discard): each only
      # while it is the file written. The chat's folder is looked up, never
      # made.
      def discard_states(chat_id, states)
        return if Array(states).empty?

        record = Monadic::Workspace::Ledger.default.workspace_for_chat(chat_id)
        return unless record

        root = File.realpath(Monadic::Utils::Environment.data_path)
        lock_for(chat_id).synchronize do
          Array(states).each do |state|
            next unless state.is_a?(Hash) && own?(record[:relative_dir], state['path'])

            state_bytes(state)
            Monadic::Utils::SharedPathGuard.delete_file!(File.join(root, state['path']))
          rescue Refused, SystemCallError, Monadic::Utils::SharedPathGuard::InvalidPath => e
            Monadic::Utils::ExtraLogger.log { "[Workbench] whiteboard state not deleted: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
          end
        end
      end

      # The image a page painted of the board item_id at version (base64 PNG
      # text), once it waits for one: checked (a whole PNG of the board's
      # sheet size) and kept beside the board as <its name>.png (the first
      # free of -2, -3 … when that name is taken), and the item becomes that
      # image (Board#take_whiteboard_image); a turn's copy of a board is then
      # deleted (the image is what it was kept for). Refused 'done' when
      # it is one already, 'stale' when the board is not one waiting at
      # version, 'bad_image' for bytes that are not its image. Returns the
      # item.
      def take_image(chat_id, item_id:, version:, image:, app_name:, epoch:)
        board = Board.existing(chat_id) or raise Refused, 'stale'
        pending = board.image_pending(item_id.to_s)
        item = board.item(item_id.to_s) or raise Refused, 'stale'
        raise Refused, 'done' if pending.nil? && item.dig('board_source', 'sha256') == version.to_s
        raise Refused, 'stale' unless pending && pending == version.to_s

        path = item.dig('file', 'path').to_s
        folder, dir = folder_of(chat_id, app_name)
        raise Refused, 'stale' unless own?(folder, path)

        sheet = frame_of(background_of(parse(board.file_read(item_id.to_s, sha256: version.to_s)[:bytes])))
        bytes = png_of(image, sheet)
        base = File.basename(path).delete_suffix(EXTENSION)
        names = (1..IMAGE_NAMES).map { |k| File.join(folder, DIRNAME, k == 1 ? "#{base}.png" : "#{base}-#{k}.png") }
        made = board.take_whiteboard_image(item_id.to_s, version: version.to_s, names: names, epoch: epoch) do |name|
          Monadic::Utils::SharedPathGuard.write_file!(File.join(dir, File.basename(name)), bytes, mode: 'wb', replace: false,
                                                                                             strict: true)
          name
        rescue Errno::EEXIST
          nil
        end
        # A copy kept as a state stays, to restore the board to.
        discard(chat_id, path, app_name: app_name) if item['turn_copy'] == version.to_s && !item['state']
        Channel.changed(chat_id)
        made
      rescue Board::Refused => e
        raise Refused, e.message
      rescue Artifact::Changed, Artifact::NotAllowed, FileItem::Busy
        raise Refused, 'stale'
      end

      # The board file at path is no longer kept: one made and not placed,
      # or a turn's copy made an image. A path that is not a board of the
      # chat is left.
      def discard(chat_id, path, app_name:)
        folder, dir = folder_of(chat_id, app_name)
        return unless own?(folder, path)

        lock_for(chat_id).synchronize do
          Monadic::Utils::SharedPathGuard.delete_file!(File.join(dir, File.basename(path)))
        end
      rescue SystemCallError, Monadic::Utils::SharedPathGuard::InvalidPath => e
        Monadic::Utils::ExtraLogger.log { "[Workbench] whiteboard not deleted: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
      end

      # The chat's closed boards (Board#closed_boards) go with its workbench
      # (Retention.discard). The chat's folder is looked up, never made.
      def discard_closed(chat_id, paths)
        return if Array(paths).empty?

        record = Monadic::Workspace::Ledger.default.workspace_for_chat(chat_id)
        return unless record

        root = File.realpath(Monadic::Utils::Environment.data_path)
        lock_for(chat_id).synchronize do
          Array(paths).each do |path|
            next unless own?(record[:relative_dir], path)

            Monadic::Utils::SharedPathGuard.delete_file!(File.join(root, path))
          rescue SystemCallError, Monadic::Utils::SharedPathGuard::InvalidPath => e
            Monadic::Utils::ExtraLogger.log { "[Workbench] whiteboard not deleted: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
          end
        end
      end

      # The bytes of a board's image as the page sent them (base64), when they
      # are a whole PNG of the board's sheet (a Frame); Refused 'bad_image'.
      def png_of(image, sheet = PLAIN)
        raise Refused, 'bad_image' unless image.is_a?(String) && image.bytesize <= IMAGE_BASE64_LIMIT

        bytes = Base64.strict_decode64(image)
        shape = ImageCheck.check!(bytes)
        raise Refused, 'bad_image' unless shape[:content_type] == 'image/png' && shape[:width] == sheet.width && shape[:height] == sheet.height
        # All of it came, and nothing but the picture: its chunks, each
        # whole (by its CRC), are of the kinds that draw it, the last IEND.
        raise Refused, 'bad_image' unless picture_chunks_only?(bytes)

        bytes
      rescue ArgumentError, ImageCheck::Refused
        raise Refused, 'bad_image'
      end

      # The chunks a board's image may have: what draws it (no text or
      # metadata chunk carries anything with it).
      PICTURE_CHUNKS = %w[IHDR PLTE IDAT IEND tRNS sRGB gAMA].freeze

      def picture_chunks_only?(bytes)
        at = 8
        seen = []
        while at + 12 <= bytes.bytesize
          length = bytes.byteslice(at, 4).unpack1('N')
          type = bytes.byteslice(at + 4, 4)
          return false unless PICTURE_CHUNKS.include?(type) && at + 12 + length <= bytes.bytesize

          body = bytes.byteslice(at + 8, length)
          return false unless Zlib.crc32(type + body) == bytes.byteslice(at + 8 + length, 4).unpack1('N')

          seen << type
          at += 12 + length
          break if type == 'IEND'
        end
        seen.first == 'IHDR' && seen.last == 'IEND' && at == bytes.bytesize
      end

      # A kept board (bytes) as JSON, or Refused.
      def parse(bytes)
        JSON.parse(bytes.to_s)
      rescue JSON::ParserError
        raise Refused, 'the whiteboard could not be read'
      end

      # Whether a kept board (bytes) shows nothing: no shape, on a plain
      # sheet. One that cannot be read is not taken as blank.
      def blank?(bytes)
        data = parse(bytes)
        data.is_a?(Hash) && Array(data['shapes']).empty? && data['background'].nil?
      rescue Refused
        false
      end

      # What a save changed of the shapes, by their ids (the board's event:
      # how many were added, changed, removed), or nil when nothing did.
      def edit_event(before, after)
        old = before.to_h { |shape| [shape['id'], shape] }
        now = after.to_h { |shape| [shape['id'], shape] }
        added = (now.keys - old.keys).size
        removed = (old.keys - now.keys).size
        changed = (now.keys & old.keys).count { |id| now[id] != old[id] }
        # Shapes put over or under others and the same otherwise: one change.
        changed = 1 if changed.zero? && (now.keys & old.keys) != (old.keys & now.keys)
        return nil if (added + removed + changed).zero?

        { 'kind' => 'edited', 'added' => added, 'changed' => changed, 'removed' => removed }
      end

      def lock_for(chat_id)
        LOCKS_GUARD.synchronize { LOCKS[chat_id.to_s] ||= Mutex.new }
      end

      # The chat is gone (Retention.discard): its lock is let go.
      def forget(chat_id)
        LOCKS_GUARD.synchronize { LOCKS.delete(chat_id.to_s) }
        nil
      end

      # Whether path (relative to the shared folder) is named as a whiteboard
      # is kept: whiteboards/whiteboard-<n>.wb.json.
      def kept_as?(path)
        name = File.basename(path.to_s).delete_suffix(EXTENSION)
        path.to_s.end_with?(EXTENSION) && name.match?(NAME) && File.basename(File.dirname(path.to_s)) == DIRNAME
      end

      # Whether path (relative to the shared folder) is a whiteboard of the
      # chat's folder folder.
      def own?(folder, path)
        name = File.basename(path.to_s).delete_suffix(EXTENSION)
        name.match?(NAME) && path == File.join(folder, DIRNAME, "#{name}#{EXTENSION}")
      end

      # Changes the whiteboard at path (one of the chat's, on its work
      # screen) as it is now: its shapes and its sheet (Frame) are given to
      # the block, which changes the shapes in place; the board is kept (on
      # the picture it has) as clean makes it and the
      # item takes the new version. Returns the item, or nil when the block
      # changed nothing. Refused when it is not there or not one. topic: the
      # AI drew (the board is a topic of the turn).
      def edit(chat_id, path, app_name:, origin:, epoch:, topic: false)
        lock_for(chat_id).synchronize do
          board = Board.existing(chat_id) or raise Refused, 'no work screen'
          folder, dir = folder_of(chat_id, app_name)
          raise Refused, 'not a whiteboard of this chat' unless own?(folder, path)

          item = board.item_at(path) or raise Refused, 'the whiteboard is not on the work screen'
          kept_bytes = board.file_read(item['id'], sha256: item.dig('file', 'sha256'))[:bytes]
          data = parse(kept_bytes)
          background = background_of(data)
          shapes = clean(data, background: background)['shapes']
          before = JSON.generate(shapes)
          yield shapes, frame_of(background)
          next nil if JSON.generate(shapes) == before

          name = File.basename(path).delete_suffix(EXTENSION)
          item = board.write_whiteboard(item['id'], origin: origin, epoch: epoch, topic: topic,
                                                    restore: -> { put(dir, name, kept_bytes) }) do
            write(dir, name, clean({ 'shapes' => shapes }, background: background))
          end
          Channel.changed(chat_id)
          item
        end
      rescue Board::Refused => e
        raise Refused, e.message
      rescue Artifact::Changed, Artifact::NotAllowed, FileItem::Busy => e
        raise Refused, "the whiteboard could not be read (#{e.class.name.split('::').last})"
      end

      # The chat's folder (relative to the shared folder) and its
      # whiteboards folder (a real path, made when missing).
      def folder_of(chat_id, app_name)
        folder = Monadic::Workspace::Folders.ensure_for_chat!(chat_id, app_name: app_name)[:relative_dir]
        root = File.realpath(Monadic::Utils::Environment.data_path)
        dir = File.join(root, folder, DIRNAME)
        Monadic::Utils::SharedPathGuard.mkdir_p!(dir, strict: true)
        [folder, dir]
      end

      def write(dir, name, board_data, replace: true)
        json = JSON.generate(board_data)
        raise Refused, 'the whiteboard is too large' if json.bytesize > BYTES_LIMIT

        put(dir, name, json, replace: replace)
      end

      # Writes the bytes of the board name as they are.
      def put(dir, name, bytes, replace: true)
        Monadic::Utils::SharedPathGuard.write_file!(File.join(dir, "#{name}#{EXTENSION}"), bytes, mode: 'wb', replace: replace,
                                                                                                   strict: true)
      end
    end
  end
end

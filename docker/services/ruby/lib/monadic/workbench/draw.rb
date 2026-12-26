# frozen_string_literal: true

require 'json'
require 'securerandom'
require_relative 'board'
require_relative 'look'
require_relative 'made'
require_relative 'shown'
require_relative 'whiteboard'
require_relative 'whiteboard_layout'
require_relative '../workspace/shared_folder_preview'
require_relative '../utils/extra_logger'

module Monadic
  module Workbench
    # The AI draws on a whiteboard of the work screen (draw_on_whiteboard):
    # on the one the asking tab shows, or on a new one. Shapes are added, or
    # changed by their id; ids given are removed. A line or an arrow may join
    # two shapes by their ids (from, to): its ends are kept at their middles
    # and drawn at their edges by the page.
    #
    # Where the shapes go is set right after they are drawn
    # (WhiteboardLayout): boxes grow to hold their texts, a new shape that
    # partly covers another moves to a free place, and with layout 'right'
    # or 'down' (only when the AI asks) the new boxes, and the shapes named
    # in arrange, are placed in columns or rows by the lines between them.
    # What was moved, where the laid-out ones stand and what is still wrong
    # is told back.
    #
    # What a reply added is kept for its message (KEY): { "path", "ids" }
    # per whiteboard. Deleting the message, or a reply that ends without
    # one, takes those shapes off the whiteboard again (undo); what the user
    # drew stays, and so do the reply's changes to shapes it did not add.
    module Draw
      KEY = 'workbench_drawn'
      SHAPES_LIMIT = 200
      # Whiteboards a message keeps, and ids per whiteboard.
      LIMIT = 20
      IDS_LIMIT = Whiteboard::SHAPES_LIMIT
      CLOSED_LIMIT = 1000
      # How what the AI draws looks where it says nothing: thin lines in one
      # color, boxes lightly filled with it, and texts of the size the page
      # gives the user's (a smaller one for a diagram that needs the room).
      LOOK = { 'color' => 'navy', 'stroke' => 3 }.freeze
      TEXT_SIZES = [40, 32, 24].freeze
      # How long setting the shapes right after a call may take (it holds the
      # chat's whiteboard lock); what is left is told, not done.
      TIDY_SECONDS = 2.0
      NUMBERS = %w[x y w h x1 y1 x2 y2 size stroke].freeze

      class Refused < StandardError; end

      @open = {}
      @chats = {}
      # request id => { path => ids } its finished tools drew.
      @settled = {}
      @closed = {}
      @lock = Mutex.new

      module_function

      # Draws shapes (a JSON array of shapes, or the array) and removes the
      # shapes of ids in remove, on the whiteboard caller's tab shows (when
      # it shows none, or for new_board, the chat's whiteboard opened: the
      # one closed last as it was left, or a new one). layout: how the new
      # boxes are placed; arrange: ids on the board to lay out with them.
      # Returns { item:,
      # added:, changed:, removed:, made:, reopened: } (reopened: the shapes
      # by whom it held before, { 'user' => n, 'ai' => n }), or Refused (why).
      def run(caller, shapes: nil, remove: nil, new_board: false, layout: nil, arrange: nil)
        raise Refused, 'this reply cannot draw on the work screen' unless caller

        list = parse(shapes)
        removing = Array(remove).map(&:to_s).reject(&:empty?)
        arranging = Array(arrange).map(&:to_s).reject(&:empty?).uniq
        raise Refused, 'give shapes to draw, or ids to arrange or remove' if list.empty? && removing.empty? && arranging.empty?
        raise Refused, "at most #{SHAPES_LIMIT} shapes in one call" if list.size > SHAPES_LIMIT

        layout = layout.to_s.strip
        layout = nil if layout.empty? || layout == 'none'
        unless layout.nil? || layout == WhiteboardLayout::EXACT || WhiteboardLayout::DIRECTIONS.include?(layout)
          raise Refused, "layout is 'right', 'down', 'exact' or 'none'"
        end
        raise Refused, "arrange needs layout 'right' or 'down'" if arranging.any? && !WhiteboardLayout::DIRECTIONS.include?(layout)

        app_name = caller.session&.dig(:parameters, 'app_name').to_s
        raise Refused, open_refusal(caller.chat_id) if new_board && Board.existing(caller.chat_id)&.open_whiteboard_item

        item = (shown_whiteboard(caller, app_name) unless new_board)
        made = item.nil?
        reopened = nil
        if made
          raise Refused, 'no whiteboard is open to remove shapes from' if list.empty?
          raise Refused, 'no whiteboard is open to arrange shapes on' if arranging.any?

          # A new board is made only for shapes that can be drawn: they are
          # tried first on a blank sheet, so a refusal leaves no empty board.
          apply([], JSON.parse(JSON.generate(list)), [], blank_result,
                layout, Whiteboard::PLAIN)
          kept = Board.existing(caller.chat_id)&.closed_boards&.last
          item = Whiteboard.create(caller.chat_id, app_name: app_name, origin: caller.origin, epoch: caller.epoch)
          # The chat's board opened again is not one this reply made.
          if kept && item.dig('file', 'path') == kept
            made = false
            reopened = {}
          end
        end
        path = item.dig('file', 'path')
        done = blank_result
        begin
          edited = Whiteboard.edit(caller.chat_id, path, app_name: app_name, origin: caller.origin,
                                                         epoch: caller.epoch, topic: true) do |board_shapes, frame|
            board_shapes.each { |shape| reopened[shape['by'].to_s] = reopened[shape['by'].to_s].to_i + 1 } if reopened
            apply(board_shapes, list, removing, done, layout, frame, arranging)
          end
        rescue StandardError
          # The board made for this call goes again when nothing was drawn
          # on it.
          unmake(caller.chat_id, path, app_name) if made
          raise
        end
        # A new board, made by the reply (deleting its message moves it to
        # the trash, as what a reply makes).
        Made.add(caller.request_id, path, chat_id: caller.chat_id) if made
        item = edited || item
        add(caller.request_id, path, done[:added], chat_id: caller.chat_id)
        Shown.add(caller.request_id, item)
        done.merge(item: item, made: made, reopened: reopened)
      rescue Whiteboard::Refused => e
        raise Refused, e.message == Board::WHITEBOARD_OPEN ? open_refusal(caller.chat_id) : e.message
      end

      def blank_result
        { added: [], changed: [], removed: [], adjusted: [], placed: [], issues: [] }
      end

      # Why a new whiteboard is not made: the one open, by its id.
      def open_refusal(chat_id)
        open = Board.existing(chat_id)&.open_whiteboard_item
        return Board::WHITEBOARD_OPEN unless open

        "a whiteboard is open in Now (#{open[:id]}): draw on it (new_whiteboard false), or ask the user to clear it"
      end

      # The shapes as given: an Array of Hashes (one Hash is one shape).
      def parse(shapes)
        return [] if shapes.nil? || (shapes.is_a?(String) && shapes.strip.empty?)

        value = shapes.is_a?(String) ? JSON.parse(shapes) : shapes
        value = [value] if value.is_a?(Hash)
        raise Refused, 'shapes must be a JSON array of shapes' unless value.is_a?(Array) && value.all?(Hash)

        value.map { |shape| shape.transform_keys(&:to_s) }
      rescue JSON::ParserError
        raise Refused, 'shapes is not valid JSON'
      end

      # Removes, then adds or changes, in place: shapes joined to others
      # last, so they can join shapes of the same call. On the board's
      # sheet (frame).
      def apply(board_shapes, list, removing, done, layout = nil, frame = Whiteboard::PLAIN, arrange = [])
        removing.each { |id| done[:removed] << id if board_shapes.reject! { |s| s['id'] == id } }
        exact = layout == WhiteboardLayout::EXACT
        laid = layout && !exact ? lay_out(board_shapes, list, layout, done, frame, arrange) : []
        joined, others = list.partition { |s| %w[line arrow].include?(s['type']) && (s['from'] || s['to']) }
        (others + joined).each do |input|
          id = input['id'].is_a?(String) && input['id'].match?(Whiteboard::ID) ? input['id'] : new_id(board_shapes)
          at = board_shapes.index { |s| s['id'] == id }
          if at
            board_shapes[at] = shape(board_shapes[at].merge(input).merge('id' => id), board_shapes, frame)
            done[:changed] << id
          else
            board_shapes << shape(look_of(input, exact).merge(input).merge('id' => id, 'by' => 'ai'), board_shapes, frame)
            done[:added] << id
          end
        end
        tidy(board_shapes, done, laid, frame, exact: exact)
        done[:changed].uniq!
        done[:placed] = board_shapes.select { |s| laid.include?(s['id']) }.map do |s|
          { 'id' => s['id'] }.merge(%w[x y w h].zip(WhiteboardLayout.bounds(s).map(&:round)).to_h)
        end
      rescue Whiteboard::Refused => e
        # What the layout said of the shapes tells what to change.
        raise Refused, ["a shape was not drawn: #{e.message}", *done[:issues]].join("; ")
      end

      # How a new shape looks where input says nothing. In a picture (exact)
      # a box is not filled unasked.
      def look_of(input, exact)
        look = LOOK.merge('size' => TEXT_SIZES[0])
        !exact && %w[box rect ellipse].include?(input['type']) ? look.merge('fill' => 'light') : look
      end

      # The nodes of a diagram placed by the lines between them
      # (WhiteboardLayout.layout!): the new boxes of list, its new texts that
      # a line joins, and the boxes and texts of the board named in arrange
      # (which stay about where they are when there is room). In a free part
      # of the board. Their ids (given now to those without one).
      def lay_out(board_shapes, list, direction, done, frame, arrange = [])
        moved = arrange.map { |id| arranged(board_shapes, id) }
        on_board = board_shapes.to_h { |s| [s['id'], true] }
        added = list.reject { |s| s['id'].is_a?(String) && on_board[s['id']] }
        links = (board_shapes + list).select { |s| WhiteboardLayout::LINES.include?(s['type']) && s['from'] && s['to'] }
        joined = links.flat_map { |s| [s['from'], s['to']] }
        boxes = added.select { |s| %w[box rect ellipse].include?(s['type']) }
        texts = added.select { |s| s['type'] == 'text' && s['text'].is_a?(String) && joined.include?(s['id']) }
        return [] if (boxes + texts + moved).empty?

        (boxes + texts).each do |b|
          b['id'] = new_id(board_shapes + list) unless b['id'].is_a?(String) && b['id'].match?(Whiteboard::ID)
          b['type'] = 'rect' if b['type'] == 'box'
          %w[w h size].each { |k| b[k] = b[k].to_f if b[k].is_a?(String) && b[k].match?(/\A\d+(\.\d+)?\z/) }
          %w[w h size].each { |k| b.delete(k) unless b[k].is_a?(Numeric) }
        end
        nodes = moved + boxes + texts
        ids = nodes.map { |n| n['id'] }
        links = links.select { |s| ids.include?(s['from']) && ids.include?(s['to']) }
        links.each { |s| direction == 'down' ? s['flow'] = 'down' : s.delete('flow') }
        arrows, lines = links.partition { |s| s['type'] == 'arrow' }.map { |g| g.map { |s| [s['from'], s['to']] } }
        occupied = board_shapes.select { |s| WhiteboardLayout::SOLID.include?(s['type']) && !ids.include?(s['id']) }
                               .map { |s| WhiteboardLayout.bounds(s) }
        at = moved.map { |s| WhiteboardLayout.bounds(s).first(2) }.transpose.map(&:min) unless moved.empty?
        lay = lambda do |boxes_, links_|
          label = links_.map { |s| s['text'] ? WhiteboardLayout.text_size(s['text'], s['size'].to_f.positive? ? s['size'] : Whiteboard::SIZES[0])[0] : 0 }.max
          WhiteboardLayout.layout!(boxes_, arrows, direction, occupied, lines: lines, label: label || 0, at: at, frame: frame)
        end
        # Texts given no size: the largest with which the diagram has room.
        unsized = lambda { |list_| list_.select { |s| !s['size'] && !on_board[s['id']] } }
        size = TEXT_SIZES.find do |try|
          copies = [nodes, links].map { |list_| list_.map(&:dup) }
          copies.each { |list_| unsized.call(list_).each { |s| s['size'] = try } }
          lay.call(*copies).nil? && copies[0].none? { |n| occupied.any? { |o| WhiteboardLayout.overlap?(WhiteboardLayout.bounds(n), o) } }
        end
        [nodes, links].each { |list_| unsized.call(list_).each { |s| s['size'] = size || TEXT_SIZES.last } }
        issue = lay.call(nodes, links)
        # Shapes on the board are not moved off it: nothing is changed then.
        raise Refused, "nothing was moved: #{issue}" if issue && moved.any?
        done[:issues] << issue if issue
        done[:changed].concat(moved.map { |s| s['id'] })
        ids
      end

      # The box or the text of the board named to be arranged.
      def arranged(board_shapes, id)
        shape = board_shapes.find { |s| s['id'] == id }
        return shape if shape && WhiteboardLayout::PLACED.include?(shape['type'])

        raise Refused, "arrange names no box, ellipse or text on the whiteboard (#{id})"
      end

      # After drawing: boxes drawn or changed grow to hold their texts; a
      # shape added (not laid out) that partly covers another moves to a free
      # place; joined lines take their shapes' middles again; what is still
      # wrong is told (an overlap, a line through a box).
      def tidy(board_shapes, done, laid, frame, exact: false)
        by_id = board_shapes.to_h { |s| [s['id'], s] }
        links = board_shapes.select { |s| WhiteboardLayout::LINES.include?(s['type']) && (laid.include?(s['from']) || laid.include?(s['to'])) }
        touched = (done[:added] + done[:changed] + links.map { |s| s['id'] }).uniq
        touched.each do |id|
          shape = by_id[id] or next
          done[:adjusted] << { 'id' => id, 'grew' => [shape['w'], shape['h']] } if WhiteboardLayout.fit!(shape, frame: frame)
        end
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIDY_SECONDS
        (exact ? [] : done[:added] - laid).each do |id|
          shape = by_id[id] or next
          next unless WhiteboardLayout::PLACED.include?(shape['type'])

          moved = WhiteboardLayout.nudge!(shape, board_shapes.reject { |s| s['id'] == id }, deadline: deadline, frame: frame)
          if moved == :late
            done[:issues] << "#{id} was not moved off what it covers: no time left"
          elsif moved
            done[:adjusted] << { 'id' => id, 'moved' => moved }
          end
        end
        board_shapes.each do |s|
          next unless WhiteboardLayout::LINES.include?(s['type']) && (s['from'] || s['to'])

          [%w[from x1 y1], %w[to x2 y2]].each do |end_, x, y|
            other = s[end_] && by_id[s[end_]]
            s[x], s[y] = middle(other).map { |v| v.to_f.round(1) } if other
          end
        end
        (exact ? [] : touched).each do |id|
          shape = by_id[id] or next
          others = board_shapes.reject { |s| s['id'] == id }
          if WhiteboardLayout::LINES.include?(shape['type'])
            through = WhiteboardLayout.crossings(shape, others, frame: frame)
            done[:issues] << "#{id} goes through #{through.join(', ')}" unless through.empty?
            ends = [by_id[shape['from']], by_id[shape['to']]]
            room = WhiteboardLayout.space(*ends.map { |s| WhiteboardLayout.bounds(s) }) if ends.all?
            done[:issues] << "#{id} has little room between #{shape['from']} and #{shape['to']}" if room && room < WhiteboardLayout::LINE_ROOM
          elsif WhiteboardLayout::PLACED.include?(shape['type'])
            covers = WhiteboardLayout.overlaps(shape, others)
            done[:issues] << "#{id} overlaps #{covers.join(', ')}" unless covers.empty?
          end
        end
      end

      # A shape as the whiteboard keeps it: 'box' is a rectangle, numbers
      # written as text are numbers, and the ends of a line or an arrow
      # joining shapes are at their middles.
      def shape(input, board_shapes, frame = Whiteboard::PLAIN)
        out = input.dup
        out['type'] = 'rect' if out['type'] == 'box'
        NUMBERS.each { |key| out[key] = out[key].to_f if out[key].is_a?(String) && out[key].match?(/\A-?\d+(\.\d+)?\z/) }
        # A box given no size takes one that holds its text, from its place on.
        if WhiteboardLayout::BOXES.include?(out['type']) && !(out['w'] && out['h'])
          w, h = WhiteboardLayout.needed(out.merge('w' => out['w'] || WhiteboardLayout::BOX_W, 'h' => out['h'] || WhiteboardLayout::BOX_H))
          out['w'] ||= w
          out['h'] ||= h
        end
        path!(out) if out['type'] == 'path'
        if %w[line arrow].include?(out['type'])
          # Joined lines are drawn with right angles unless asked straight.
          out['route'] ||= 'elbow' if out['from'] || out['to']
          [%w[from x1 y1], %w[to x2 y2]].each do |end_, x, y|
            next unless out[end_]

            other = board_shapes.find { |s| s['id'] == out[end_] && s['id'] != out['id'] }
            raise Refused, "#{end_} names no shape on the whiteboard (#{out[end_]})" unless other

            out[x], out[y] = middle(other)
          end
        end
        Whiteboard.shape_of(out, frame)
      end

      # A path as the whiteboard keeps it: its data (d, as in SVG) taken to
      # segments; without d, the outline it has, moved so that its box's top
      # left is at x, y when they are given.
      def path!(out)
        if out['d']
          out['outline'] = WhiteboardPath.parse(out['d'])
        elsif out['outline'] && (out['x'].is_a?(Numeric) || out['y'].is_a?(Numeric))
          left, top, = WhiteboardLayout.bounds(out)
          out['outline'] = WhiteboardPath.moved(out['outline'], (out['x'] || left) - left, (out['y'] || top) - top)
        end
        %w[d x y].each { |key| out.delete(key) }
      rescue WhiteboardPath::Refused => e
        raise Whiteboard::Refused, e.message
      end

      def middle(shape)
        case shape['type']
        when 'line', 'arrow' then [(shape['x1'] + shape['x2']) / 2.0, (shape['y1'] + shape['y2']) / 2.0]
        when 'text' then [shape['x'], shape['y']]
        when 'pen', 'marker', 'path'
          x, y, w, h = WhiteboardLayout.bounds(shape)
          [x + w / 2.0, y + h / 2.0]
        else [shape['x'] + shape['w'] / 2.0, shape['y'] + shape['h'] / 2.0]
        end
      end

      def new_id(board_shapes)
        loop do
          id = "ai-#{SecureRandom.alphanumeric(6)}"
          return id unless board_shapes.any? { |s| s['id'] == id }
        end
      end

      # The whiteboard to draw on: the one the tab shows, else one in Now
      # that can be drawn on; nil when there is none (a new one is made).
      # One the tab shows that left Now is refused (Board::FROZEN): no other
      # board is drawn on in its place.
      def shown_whiteboard(caller, app_name)
        board = Board.existing(caller.chat_id) or return nil
        folder, = Whiteboard.folder_of(caller.chat_id, app_name)
        shown = begin
          Look.target(board, caller).item
        rescue Look::Refused
          nil
        end
        path = shown&.dig('file', 'path').to_s
        if Monadic::Workspace::SharedFolderPreview.render_for(path) == 'whiteboard' && Whiteboard.own?(folder, path)
          raise Refused, Board::FROZEN if shown['frozen'] || shown['place'] != 'current'

          return shown
        end
        found = board.editable_whiteboard
        found && Whiteboard.own?(folder, found.dig('file', 'path').to_s) ? found : nil
      end

      # The whiteboard at path, made for a call that drew nothing, is taken
      # off the work screen and deleted.
      def unmake(chat_id, path, app_name)
        Board.existing(chat_id)&.drop_files([path])
        Whiteboard.discard(chat_id, path, app_name: app_name)
        Channel.changed(chat_id)
      end

      # ---- what a reply drew, for its message ----------------------------

      # Records that the running reply request_id added ids to the
      # whiteboard at path.
      def add(request_id, path, ids, chat_id:)
        return if ids.empty? || !request_id

        @lock.synchronize do
          next if @closed.key?(request_id) || !Shown.running?(request_id)

          @chats[request_id] ||= chat_id
          list = (@open[request_id] ||= [])
          entry = list.find { |e| e['path'] == path }
          unless entry
            next if list.size >= LIMIT

            list << (entry = { 'path' => path, 'ids' => [] })
          end
          entry['ids'] = (entry['ids'] + ids).uniq.first(IDS_LIMIT)
        end
        nil
      end

      # The reply's records, once: its message takes them. Later adds for
      # it are dropped.
      def seal(request_id)
        @lock.synchronize do
          next [] if @closed.key?(request_id)

          @closed[request_id] = true
          @closed.shift while @closed.size > CLOSED_LIMIT
          @chats.delete(request_id)
          @settled.delete(request_id)
          @open.delete(request_id) || []
        end
      end

      # A tool of the reply ran to its end: what it drew is whole.
      def settle(request_id)
        @lock.synchronize do
          list = @open[request_id] or next
          @settled[request_id] = list.to_h { |entry| [entry['path'], entry['ids']] }
        end
        nil
      end

      # The whiteboards the running reply drew on so far.
      def pending(request_id)
        @lock.synchronize { (@open[request_id] || []).map { |entry| entry['path'] } }
      end

      # Takes off what was drawn since the last finished tool.
      def close_unsettled(request_id, app_name: '')
        chat_id, drawn = @lock.synchronize do
          kept = @settled.delete(request_id) || {}
          list = @open[request_id] || []
          late = list.map { |entry| entry.merge('ids' => entry['ids'] - kept[entry['path']].to_a) }
          @open[request_id] = list.filter_map { |entry| entry.merge('ids' => kept[entry['path']]) if kept[entry['path']] }
          [@chats[request_id], late.reject { |entry| entry['ids'].empty? }]
        end
        undo(chat_id, drawn, app_name: app_name) if chat_id && !drawn.empty?
      end

      # The reply ended. What it drew and no message took (a reply stopped
      # before its message) is taken off again.
      def close(request_id, app_name: '')
        chat_id = @lock.synchronize { @chats[request_id] }
        drawn = clean(seal(request_id))
        undo(chat_id, drawn, app_name: app_name) if chat_id && drawn
      end

      # Takes the shapes of drawn (as a message keeps it) off its
      # whiteboards of the chat chat_id, those still on its work screen.
      # Returns the paths changed.
      def undo(chat_id, drawn, app_name:)
        # Not a tab's doing: the board takes it without one.
        origin = { actor: 'system', source: 'undo' }
        epoch = Monadic::Workspace::Chats.epoch(chat_id)
        Array(clean(drawn)).filter_map do |entry|
          ids = entry['ids']
          changed = Whiteboard.edit(chat_id, entry['path'], app_name: app_name, origin: origin, epoch: epoch) do |shapes|
            shapes.reject! { |s| ids.include?(s['id']) }
          end
          entry['path'] if changed
        rescue Whiteboard::Refused => e
          Monadic::Utils::ExtraLogger.log { "[Workbench] drawn shapes not taken off: #{e.message}" }
          nil
        end
      end

      # What a message keeps (from a reply, or from history or an imported
      # file): whiteboards of the chat folders, with the ids added; nil when
      # none is left.
      def clean(drawn)
        return nil unless drawn.is_a?(Array)

        kept = drawn.first(LIMIT).filter_map do |entry|
          next unless entry.is_a?(Hash)

          path = entry['path'] || entry[:path]
          ids = Array(entry['ids'] || entry[:ids]).select { |id| id.is_a?(String) && id.match?(Whiteboard::ID) }.uniq
          next unless Made.clean([path]) && path.end_with?(Whiteboard::EXTENSION) && !ids.empty?

          { 'path' => path, 'ids' => ids.first(IDS_LIMIT) }
        end
        kept = kept.uniq { |entry| entry['path'] }
        kept.empty? ? nil : kept
      end

      # For tests.
      def reset!
        @lock.synchronize do
          @open.clear
          @chats.clear
          @settled.clear
          @closed.clear
        end
      end
    end
  end
end

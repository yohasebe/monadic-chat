# frozen_string_literal: true

require_relative 'whiteboard'
require_relative 'whiteboard_arrange'

module Monadic
  module Workbench
    # Where the shapes the AI draws go on a whiteboard (Workbench::Draw).
    # A box grows to hold its text; a new shape that partly covers another
    # moves to the nearest free place; shapes given to be laid out are placed
    # in columns (or rows) by the lines between them, in a free part of the
    # board; and what could not be set right is told (an overlap left, an
    # arrow through a box, a layout too large). One shape inside another is
    # not an overlap: a box in a frame, a text on a box, are meant.
    #
    # Sizes are on the board's sheet (frame: a Whiteboard::Frame, PLAIN
    # unless given); a text's size is
    # estimated from its characters (wide ones as wide as the text is tall,
    # others about 0.6 of it).
    module WhiteboardLayout
      LINE = 1.25
      NARROW = 0.6
      WIDE = /[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}　-〿＀-￯]/
      # Room around a box's text; an ellipse needs about √2 more.
      PAD_X = 24
      PAD_Y = 16
      ELLIPSE = 1.42
      # A box given no size.
      BOX_W = 160
      BOX_H = 60
      # Space between boxes of a column, between columns, and from the edges.
      GAP = 40
      RANK_GAP = 100
      MARGIN = 40
      # How a free place is looked for: in steps of STEP, up to REACH away.
      STEP = 20
      REACH = 600
      BOXES = %w[rect ellipse].freeze
      SOLID = %w[rect ellipse text pen marker].freeze
      # The shapes moved off what they cover: the parts of a diagram. A
      # stroke or an outline (a part of a picture) stays where it is drawn.
      PLACED = %w[rect ellipse text].freeze
      # layout 'exact': nothing is moved, and no overlap is told.
      EXACT = 'exact'
      LINES = %w[line arrow].freeze
      DIRECTIONS = %w[right down].freeze
      # A right-angled line keeps this far from a box to turn beside it, and
      # goes round others this far from them.
      ROUTE_MIN = 20
      LANE = 30
      # What the sides of two boxes share, at least, for a straight line.
      LEVEL_MIN = 12
      # The space a joined line needs to read as one.
      LINE_ROOM = 40

      module_function

      # [width, height] a text takes at size.
      def text_size(text, size)
        size = size.to_f
        lines = text.to_s.split("\n", -1)
        lines = [''] if lines.empty?
        width = lines.map { |line| line.each_char.sum { |c| c.match?(WIDE) ? size : size * NARROW } }.max
        [width, lines.size * size * LINE]
      end

      # The box a shape takes: [x, y, w, h].
      def bounds(shape)
        case shape['type']
        when 'text'
          w, h = text_size(shape['text'], shape['size'] || Whiteboard::SIZES[0])
          [shape['x'], shape['y'], w, h]
        when 'pen', 'marker' then box_of(shape['points'].map(&:first), shape['points'].map(&:last))
        when 'path'
          points = WhiteboardPath.points(shape['outline'])
          box_of(points.map(&:first), points.map(&:last))
        when 'line', 'arrow' then box_of([shape['x1'], shape['x2']], [shape['y1'], shape['y2']])
        else [shape['x'], shape['y'], shape['w'], shape['h']]
        end
      end

      def box_of(xs, ys)
        [xs.min, ys.min, xs.max - xs.min, ys.max - ys.min]
      end

      # The size a box needs for its text ([w, h]), at least its own.
      def needed(shape)
        return [shape['w'] || BOX_W, shape['h'] || BOX_H] unless shape['text']

        w, h = text_size(shape['text'], shape['size'] || Whiteboard::SIZES[0])
        w += PAD_X * 2
        h += PAD_Y * 2
        if shape['type'] == 'ellipse'
          w *= ELLIPSE
          h *= ELLIPSE
        end
        [[shape['w'] || 0, w.ceil].max, [shape['h'] || 0, h.ceil].max]
      end

      # Grows a box (about its middle, kept on the board) to hold its text.
      # True when it grew.
      def fit!(shape, frame: Whiteboard::PLAIN)
        return false unless BOXES.include?(shape['type']) && shape['text']

        w, h = needed(shape)
        w = [w, frame.width].min
        h = [h, frame.height].min
        return false if w <= shape['w'] && h <= shape['h']

        shape['x'] = within(shape['x'] - ((w - shape['w']) / 2.0), 0, frame.width - w).round(1)
        shape['y'] = within(shape['y'] - ((h - shape['h']) / 2.0), 0, frame.height - h).round(1)
        shape['w'] = w.to_f
        shape['h'] = h.to_f
        true
      end

      # Whether two boxes partly cover each other (one inside the other is
      # not), by more than a hair.
      def overlap?(a, b)
        x = [a[0] + a[2], b[0] + b[2]].min - [a[0], b[0]].max
        y = [a[1] + a[3], b[1] + b[3]].min - [a[1], b[1]].max
        x > 2 && y > 2 && !inside?(a, b) && !inside?(b, a)
      end

      def inside?(outer, inner)
        inner[0] >= outer[0] && inner[1] >= outer[1] &&
          inner[0] + inner[2] <= outer[0] + outer[2] && inner[1] + inner[3] <= outer[1] + outer[3]
      end

      # The shapes of others shape partly covers, by id.
      def overlaps(shape, others)
        box = bounds(shape)
        others.select { |o| SOLID.include?(o['type']) && overlap?(box, bounds(o)) }.map { |o| o['id'] }
      end

      # Moves shape to the nearest place within REACH where it covers none of
      # others in part and stays on the board. [dx, dy] moved, nil when no
      # place is free, :late when deadline (a monotonic clock time) passed.
      # Only the shapes near a place are looked at (Cells).
      def nudge!(shape, others, deadline: nil, frame: Whiteboard::PLAIN)
        box = bounds(shape)
        near = [box[0] - REACH, box[1] - REACH, box[2] + (REACH * 2), box[3] + (REACH * 2)]
        cells = Cells.new(others.select { |o| SOLID.include?(o['type']) }.map { |o| bounds(o) }.select { |b| meets?(b, near) })
        return nil if cells.around(box).none? { |o| overlap?(box, o) }

        (STEP..REACH).step(STEP) do |r|
          return :late if deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

          ring(r).each do |dx, dy|
            at = [box[0] + dx, box[1] + dy, box[2], box[3]]
            next unless at[0] >= 0 && at[1] >= 0 && at[0] + at[2] <= frame.width && at[1] + at[3] <= frame.height
            next if cells.around(at).any? { |o| overlap?(at, o) }

            move!(shape, dx, dy)
            return [dx, dy]
          end
        end
        nil
      end

      # Whether two boxes meet (touch or cover each other at all).
      def meets?(a, b)
        a[0] <= b[0] + b[2] && b[0] <= a[0] + a[2] && a[1] <= b[1] + b[3] && b[1] <= a[1] + a[3]
      end

      # Boxes filed by the cells (SIZE square) they cover, to find the ones
      # near a box without looking at all.
      class Cells
        SIZE = 100

        def initialize(boxes)
          @cells = Hash.new { |h, k| h[k] = [] }
          boxes.each { |b| keys(b).each { |k| @cells[k] << b } }
        end

        def around(box)
          keys(box).flat_map { |k| @cells.fetch(k, []) }.uniq
        end

        private

        def keys(b)
          xs = (b[0] / SIZE).floor..((b[0] + b[2]) / SIZE).floor
          ys = (b[1] / SIZE).floor..((b[1] + b[3]) / SIZE).floor
          xs.to_a.product(ys.to_a)
        end
      end

      # The steps on the square ring r away, nearest first.
      def ring(r)
        steps = (-r..r).step(STEP).to_a
        (steps.product([-r, r]) + [-r, r].product(steps)).uniq.sort_by { |dx, dy| Math.hypot(dx, dy) }
      end

      def move!(shape, dx, dy)
        case shape['type']
        when 'pen', 'marker' then shape['points'] = shape['points'].map { |x, y| [(x + dx).round(1), (y + dy).round(1)] }
        when 'path' then shape['outline'] = WhiteboardPath.moved(shape['outline'], dx, dy)
        when 'line', 'arrow'
          %w[x1 x2].each { |k| shape[k] = (shape[k] + dx).round(1) }
          %w[y1 y2].each { |k| shape[k] = (shape[k] + dy).round(1) }
        else
          shape['x'] = (shape['x'] + dx).round(1)
          shape['y'] = (shape['y'] + dy).round(1)
        end
      end

      # The boxes (and texts) a line or an arrow goes through, but those it
      # joins, by id: along its right-angled route when it has one (route
      # 'elbow' between the shapes it joins), else its straight line.
      def crossings(line, others, frame: Whiteboard::PLAIN)
        ends = [line['from'], line['to'], line['id']]
        boxes = others.select { |o| %w[rect ellipse text].include?(o['type']) && !ends.include?(o['id']) }
        points = path_of(line, others, frame: frame)
        boxes.select do |o|
          x, y, w, h = bounds(o)
          points.each_cons(2).any? { |a, b| through?(a, b, [x + 4, y + 4, w - 8, h - 8]) }
        end.map { |o| o['id'] }
      end

      # The points a line goes through: its right-angled route between the
      # shapes it joins, or between its ends; else its two ends.
      def path_of(line, shapes, frame: Whiteboard::PLAIN)
        a = [line['x1'], line['y1']]
        b = [line['x2'], line['y2']]
        return [a, b] unless line['route'] == 'elbow'

        from = shapes.find { |s| s['id'] == line['from'] }
        to = shapes.find { |s| s['id'] == line['to'] }
        return elbow(a, b) unless from && to

        obstacles = shapes.reject { |s| [from['id'], to['id'], line['id']].include?(s['id']) || LINES.include?(s['type']) }
        label = line['text'] ? text_size(line['text'], line['size'] || Whiteboard::SIZES[0]) : [0, 0]
        route(bounds(from), bounds(to), obstacles.map { |o| bounds(o) },
              frame: frame, flow: line['flow'], round: leads_round?(line, from, to, shapes), label: label)
      end

      # A right-angled way from a to b (points), turning half way along x.
      def elbow(a, b)
        return [a, b] if a[0] == b[0] || a[1] == b[1]

        mx = ((a[0] + b[0]) / 2.0).round(1)
        [a, [mx, a[1]], [mx, b[1]], b]
      end

      # The right-angled route from box a to box b ([x, y, w, h]) that goes
      # through none of obstacles: out of the side facing b and into the side
      # facing a (sideways first, then up or down; straight when they face each
      # other there), else round below them, else round above them, else round
      # beside them; the first when every one goes through one.
      # flow 'down': up or down first, and round beside them before below.
      # round: round them first. label: the size of the line's text ([w, h]),
      # which a way round leaves room for. The page draws joined lines by the
      # same rule.
      def route(a, b, obstacles, frame: Whiteboard::PLAIN, flow: nil, round: false, label: [0, 0])
        ways = [round_along(a, b, obstacles, 0, frame.height, LANE + (label[1] / 2.0)),
                round_along(a, b, obstacles, 1, frame.width, LANE + (label[0] / 2.0))]
        ways.reverse! if flow == 'down'
        direct = side_routes(a, b, flow, label)
        turns = ways.flatten(1)
        candidates = round ? turns + direct : direct + turns
        clear = candidates.find do |points|
          points.each_cons(2).none? do |p, q|
            obstacles.any? { |o| through?(p, q, [o[0] + 4, o[1] + 4, o[2] - 8, o[3] - 8]) }
          end
        end
        (clear || candidates.first).map { |x, y| [x.to_f.round(1), y.to_f.round(1)] }
      end

      # Whether a line goes round the two shapes it joins, as another joins
      # them straight: the one that leads back (to the left, or up where they
      # are one above the other), or, when both lead the same way, the later.
      def leads_round?(line, from, to, shapes)
        lines = shapes.select { |s| LINES.include?(s['type']) && s['route'] == 'elbow' }
        lines += [line] if lines.none? { |s| s['id'] == line['id'] }
        ends = [line['from'], line['to']]
        others = lines.select { |s| s['id'] != line['id'] && [ends, ends.reverse].include?([s['from'], s['to']]) }
        return false if others.empty?

        if others.any? { |s| s['from'] == line['from'] }
          return lines.index { |s| s['id'] == line['id'] } > lines.index { |s| s['id'] == others[0]['id'] }
        end

        a, b = [from, to].map { |s| bounds(s) }
        dx, dy = [0, 1].map { |i| b[i] + (b[i + 2] / 2.0) - a[i] - (a[i + 2] / 2.0) }
        dx.abs >= LEVEL_MIN ? dx.negative? : dy.negative?
      end

      def side_routes(a, b, flow, label)
        ac = [a[0] + (a[2] / 2.0), a[1] + (a[3] / 2.0)]
        bc = [b[0] + (b[2] / 2.0), b[1] + (b[3] / 2.0)]
        out = []
        right = b[0] - (a[0] + a[2])
        left = a[0] - (b[0] + b[2])
        under = b[1] - (a[1] + a[3])
        over = a[1] - (b[1] + b[3])
        # Beside and above each other first with room to turn, then without.
        [ROUTE_MIN, 0].each do |room|
          ways = []
          if right >= room then ways << sideways(*level([a[0] + a[2], ac[1]], [b[0], bc[1]], a, b, 1), label)
          elsif left >= room then ways << sideways(*level([a[0], ac[1]], [b[0] + b[2], bc[1]], a, b, 1), label)
          end
          beside = ways.size
          if under >= room then ways << upright(*level([ac[0], a[1] + a[3]], [bc[0], b[1]], a, b, 0), label)
          elsif over >= room then ways << upright(*level([ac[0], a[1]], [bc[0], b[1] + b[3]], a, b, 0), label)
          end
          out.concat(flow == 'down' ? ways.rotate(beside) : ways)
        end
        out.empty? ? [[ac, bc]] : out
      end

      # The two ends s and e, on one line (along axis: 0 x, 1 y) when the
      # sides of a and b face each other there and little is between them.
      def level(s, e, a, b, axis)
        low = [a[axis], b[axis]].max
        high = [a[axis] + a[axis + 2], b[axis] + b[axis + 2]].min
        near = (s[axis] - e[axis]).abs <= ROUTE_MIN || (s[1 - axis] - e[1 - axis]).abs < ROUTE_MIN
        return [s, e] unless near && high - low >= LEVEL_MIN

        at = within((s[axis] + e[axis]) / 2.0, low + (LEVEL_MIN / 2.0), high - (LEVEL_MIN / 2.0))
        [s, e].map { |p| axis.zero? ? [at, p[1]] : [p[0], at] }
      end

      # Where a line from s to e (numbers) turns: half way, or, with a text to
      # write (label long), near its start, so that the text has its last step.
      def turn_at(s, e, label)
        label.positive? && (e - s).abs >= ROUTE_MIN * 2 ? s + ((e <=> s) * ROUTE_MIN) : (s + e) / 2.0
      end

      def sideways(s, e, label)
        return [s, e] if s[1] == e[1]

        mx = turn_at(s[0], e[0], label[0])
        [s, [mx, s[1]], [mx, e[1]], e]
      end

      def upright(s, e, label)
        return [s, e] if s[0] == e[0]

        my = turn_at(s[1], e[1], label[1])
        [s, [s[0], my], [e[0], my], e]
      end

      # The ways round a, b and what is between them, lane away: below, then
      # above (axis 0), or on the right, then on the left (axis 1), on a sheet
      # limit long. None where the middles of a and b meet, since such a way
      # would go through one of them.
      def round_along(a, b, obstacles, axis, limit, lane)
        across = 1 - axis
        from, to = [a, b].map { |box| box[axis] + (box[axis + 2] / 2.0) }
        return [] if (from - to).abs < LEVEL_MIN

        low, high = [from, to].minmax
        span = [a, b] + obstacles.select { |o| o[axis] <= high && o[axis] + o[axis + 2] >= low }
        far = span.map { |o| o[across] + o[across + 2] }.max + lane
        near = span.map { |o| o[across] }.min - lane
        out = []
        out << [[from, a[across] + a[across + 2]], [from, far], [to, far], [to, b[across] + b[across + 2]]] if far <= limit
        out << [[from, a[across]], [from, near], [to, near], [to, b[across]]] if near >= 0
        axis.zero? ? out : out.map { |points| points.map(&:reverse) }
      end

      # The space between two boxes, along the way they are farther apart.
      def space(a, b)
        [b[0] - a[0] - a[2], a[0] - b[0] - b[2], b[1] - a[1] - a[3], a[1] - b[1] - b[3]].max
      end

      # Whether the segment a–b passes through the box (Liang–Barsky).
      def through?(a, b, box)
        return false if box[2] <= 0 || box[3] <= 0

        dx = b[0] - a[0]
        dy = b[1] - a[1]
        low = 0.0
        high = 1.0
        [[-dx, a[0] - box[0]], [dx, box[0] + box[2] - a[0]], [-dy, a[1] - box[1]], [dy, box[1] + box[3] - a[1]]].each do |p, q|
          if p.zero?
            return false if q.negative?
          else
            t = q / p.to_f
            p.negative? ? low = [low, t].max : high = [high, t].min
            return false if low > high
          end
        end
        true
      end

      # Places nodes (boxes, sized to their texts, and texts; each with an
      # id) in columns (direction 'right') or rows ('down') by the arrows and
      # the plain lines between them ([from, to] ids; WhiteboardArrange), in
      # a free part of the board beside what is on it (occupied: boxes), or
      # at the place at ([x, y]) when it is free. label: the widest text on
      # the lines. Closer together when they would not fit. Sets x and y of
      # each, and a box's w and h; returns an issue when they do not fit.
      def layout!(nodes, arrows, direction, occupied, lines: [], label: 0, at: nil, frame: Whiteboard::PLAIN)
        down = direction == 'down'
        nodes.each { |n| n['w'], n['h'] = needed(n) unless n['type'] == 'text' }
        sizes = nodes.to_h { |n| [n['id'], n['type'] == 'text' ? text_size(n['text'], n['size'] || Whiteboard::SIZES[0]) : [n['w'], n['h']]] }
        ranks = WhiteboardArrange.ranks(sizes.keys, arrows, lines)
        across = sizes.transform_values { |w, h| down ? w : h }
        along = sizes.transform_values { |w, h| down ? h : w }
        room = [frame.width - (MARGIN * 2), frame.height - (MARGIN * 2)]
        middles = starts = size = nil
        [1.0, 0.75, 0.5].each do |scale|
          middles = WhiteboardArrange.middles(ranks, arrows + lines, across, GAP * scale)
          top = sizes.keys.map { |id| middles[id] - (across[id] / 2.0) }.min
          middles = middles.transform_values { |m| m - top }
          gap = [RANK_GAP * scale, down ? 0 : label + (LANE * 2)].max
          starts = []
          edge = 0.0
          ranks.each do |ids|
            wide = ids.map { |id| along[id] }.max
            starts << (edge + (wide / 2.0))
            edge += wide + gap
          end
          size = [edge - gap, sizes.keys.map { |id| middles[id] + (across[id] / 2.0) }.max]
          size.reverse! if down
          break if size[0] <= room[0] && size[1] <= room[1]
        end
        origin = at && free?([*at, *size], occupied, frame) ? at : free_origin(size, occupied, frame: frame)
        by_id = nodes.to_h { |n| [n['id'], n] }
        ranks.each_with_index do |ids, r|
          ids.each do |id|
            middle = down ? [middles[id], starts[r]] : [starts[r], middles[id]]
            by_id[id]['x'] = (origin[0] + middle[0] - (sizes[id][0] / 2.0)).round(1)
            by_id[id]['y'] = (origin[1] + middle[1] - (sizes[id][1] / 2.0)).round(1)
          end
        end
        return nil if size[0] <= room[0] && size[1] <= room[1]

        "the laid-out shapes (#{size[0].round} × #{size[1].round}) are larger than the board; use fewer or smaller ones"
      end

      # Whether box is on the board and meets none of occupied.
      def free?(box, occupied, frame)
        box[0] >= 0 && box[1] >= 0 && box[0] + box[2] <= frame.width && box[1] + box[3] <= frame.height &&
          occupied.none? { |o| meets?(box, o) }
      end

      # Where a block of size [w, h] goes: the top left when the board is
      # empty, else below what is on it, else beside it, else the top left.
      def free_origin(size, occupied, frame: Whiteboard::PLAIN)
        return [MARGIN, MARGIN] if occupied.empty?

        right = occupied.map { |b| b[0] + b[2] }.max
        bottom = occupied.map { |b| b[1] + b[3] }.max
        [[MARGIN, bottom + GAP], [right + GAP, MARGIN]].each do |x, y|
          return [x, y] if x + size[0] <= frame.width - MARGIN && y + size[1] <= frame.height - MARGIN
        end
        [MARGIN, MARGIN]
      end

      def within(value, low, high) = [[value, low].max, [high, low].max].min
    end
  end
end

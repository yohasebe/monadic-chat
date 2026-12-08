# frozen_string_literal: true

module Monadic
  module Workbench
    # The outline of a whiteboard's 'path' shape: a list of segments, each
    # ['M', x, y], ['L', x, y], ['Q', x1, y1, x, y], ['C', x1, y1, x2, y2,
    # x, y] or ['Z'], with every number a place on the board. An SVG path's
    # data (parse) is taken to this form, so the page and the server move,
    # scale and measure one simple kind of outline.
    module WhiteboardPath
      SIZES = { 'M' => 2, 'L' => 2, 'Q' => 4, 'C' => 6, 'Z' => 0 }.freeze
      # How many numbers a command of SVG path data takes.
      TAKES = { 'M' => 2, 'L' => 2, 'H' => 1, 'V' => 1, 'C' => 6, 'S' => 4, 'Q' => 4, 'T' => 2, 'A' => 7, 'Z' => 0 }.freeze
      SEGMENTS = 5000
      CHARS = 100_000
      TOKEN = /([MmLlHhVvCcSsQqTtAaZz])|([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)|[\s,]+|(.)/

      class Refused < StandardError; end

      module_function

      # The segments of SVG path data d (relative commands, H, V, S, T and
      # arcs are taken to M, L, Q, C and Z at their places). Refused (why)
      # for data that is not a path.
      def parse(d)
        raise Refused, 'a path needs its data (d)' unless d.is_a?(String) && d.valid_encoding? && !d.strip.empty?
        raise Refused, 'a path is too long' if d.length > CHARS

        out = []
        state = { x: 0.0, y: 0.0, start: [0.0, 0.0], control: nil, last: nil }
        each_command(d) do |letter, numbers|
          add(out, state, letter, numbers)
          raise Refused, 'a path has too many segments' if out.size > SEGMENTS
        end
        raise Refused, 'a path draws nothing' unless out.any? { |segment| segment[0] != 'M' && segment[0] != 'Z' }

        out
      end

      # Each command of d with its numbers: a command given more numbers
      # than it takes is repeated (a move's further pairs are lines).
      def each_command(d)
        letter = nil
        numbers = []
        flush = lambda do |last|
          next if letter.nil?

          takes = TAKES[letter.upcase]
          if takes.zero?
            raise Refused, 'a path has numbers out of place' unless numbers.empty?

            yield letter, []
          else
            raise Refused, 'a path has a command without its numbers' if numbers.empty? || numbers.size % takes != 0

            numbers.each_slice(takes).with_index do |slice, i|
              yield (i.positive? && letter.casecmp?('m') ? (letter == 'm' ? 'l' : 'L') : letter), slice
            end
          end
          letter = last
          numbers = []
        end
        d.scan(TOKEN) do |command, number, other|
          raise Refused, 'a path has a character that is not path data' if other

          if command
            letter.nil? ? letter = command : flush.call(command)
          elsif number
            raise Refused, 'a path must begin with a move (M)' if letter.nil?

            value = number.to_f
            raise Refused, 'a path has a number out of range' unless value.finite? && value.abs <= 1_000_000

            numbers << value
          end
        end
        flush.call(nil)
      end

      def add(out, state, letter, n)
        command = letter.upcase
        raise Refused, 'a path must begin with a move (M)' if out.empty? && command != 'M'

        relative = letter != command
        ox, oy = relative ? [state[:x], state[:y]] : [0.0, 0.0]
        control = nil
        case command
        when 'M', 'L'
          to = [n[0] + ox, n[1] + oy]
          out << [command, *to]
          state[:start] = to if command == 'M'
        when 'H' then out << ['L', *(to = [n[0] + ox, state[:y]])]
        when 'V' then out << ['L', *(to = [state[:x], n[0] + oy])]
        when 'C', 'S'
          first = command == 'C' ? [n[0] + ox, n[1] + oy] : mirrored(state, 'C')
          rest = (command == 'C' ? n[2..] : n).each_slice(2).map { |x, y| [x + ox, y + oy] }
          control = ['C', rest[0]]
          to = rest[1]
          out << ['C', *first, *rest[0], *to]
        when 'Q', 'T'
          first = command == 'Q' ? [n[0] + ox, n[1] + oy] : mirrored(state, 'Q')
          to = command == 'Q' ? [n[2] + ox, n[3] + oy] : [n[0] + ox, n[1] + oy]
          control = ['Q', first]
          out << ['Q', *first, *to]
        when 'A'
          to = [n[5] + ox, n[6] + oy]
          arc(state[:x], state[:y], n[0], n[1], n[2], n[3] != 0, n[4] != 0, *to).each { |curve| out << curve }
        when 'Z'
          out << ['Z']
          to = state[:start]
        end
        state[:x], state[:y] = to
        state[:control] = control
      end

      # The first control point of a smooth curve: the last one of the curve
      # before it (of the same kind) mirrored in the place the pen is at.
      def mirrored(state, kind)
        last = state[:control]
        return [state[:x], state[:y]] unless last && last[0] == kind

        [2 * state[:x] - last[1][0], 2 * state[:y] - last[1][1]]
      end

      # An elliptical arc from (x1, y1) to (x2, y2) as cubic curves (the
      # SVG rules: radii grown to reach, a line when a radius is nothing, or
      # so small that the arc cannot be worked out).
      def arc(x1, y1, rx, ry, angle, large, sweep, x2, y2)
        return [] if x1 == x2 && y1 == y2

        line = [['L', x2, y2]]
        rx = rx.abs
        ry = ry.abs
        return line if (rx**2).zero? || (ry**2).zero?

        phi = angle * Math::PI / 180
        cos = Math.cos(phi)
        sin = Math.sin(phi)
        dx = (x1 - x2) / 2
        dy = (y1 - y2) / 2
        px = cos * dx + sin * dy
        py = -sin * dx + cos * dy
        grow = (px**2 / rx**2) + (py**2 / ry**2)
        if grow > 1
          rx *= Math.sqrt(grow)
          ry *= Math.sqrt(grow)
        end
        under = (rx**2 * py**2) + (ry**2 * px**2)
        return line unless [rx, ry, under].all?(&:finite?) && under.positive?

        factor = Math.sqrt([((rx**2 * ry**2) - under) / under, 0].max) * (large == sweep ? -1 : 1)
        cxp = factor * rx * py / ry
        cyp = -factor * ry * px / rx
        cx = cos * cxp - sin * cyp + (x1 + x2) / 2
        cy = sin * cxp + cos * cyp + (y1 + y2) / 2
        from = Math.atan2((py - cyp) / ry, (px - cxp) / rx)
        turn = Math.atan2((-py - cyp) / ry, (-px - cxp) / rx) - from
        turn -= 2 * Math::PI if sweep == false && turn.positive?
        turn += 2 * Math::PI if sweep && turn.negative?

        parts = [(turn.abs / (Math::PI / 2)).ceil, 1].max
        step = turn / parts
        handle = 4.0 / 3 * Math.tan(step / 4)
        at = ->(ex, ey) { [cx + cos * rx * ex - sin * ry * ey, cy + sin * rx * ex + cos * ry * ey] }
        curves = Array.new(parts) do |i|
          a = from + step * i
          b = a + step
          one = at.call(Math.cos(a) - handle * Math.sin(a), Math.sin(a) + handle * Math.cos(a))
          two = at.call(Math.cos(b) + handle * Math.sin(b), Math.sin(b) - handle * Math.cos(b))
          to = i == parts - 1 ? [x2, y2] : at.call(Math.cos(b), Math.sin(b))
          ['C', *one, *two, *to]
        end
        curves.all? { |curve| curve[1..].all?(&:finite?) } ? curves : line
      end

      # Segments as the board keeps them: each of a known kind with its
      # numbers, the numbers checked and rounded by place (x, then y).
      # Refused (why) otherwise.
      def clean(list)
        raise Refused, 'a path needs its segments' unless list.is_a?(Array) && list.size.between?(2, SEGMENTS)
        raise Refused, 'a path must begin with a move (M)' unless list[0].is_a?(Array) && list[0][0] == 'M'

        list.map do |segment|
          takes = segment.is_a?(Array) && SIZES[segment[0]]
          raise Refused, 'a path has a segment that is not one' unless takes && segment.size == takes + 1

          [segment[0]] + segment[1..].each_slice(2).flat_map { |x, y| yield(x, y) }
        end
      end

      # The points of the segments (the places and the control points: the
      # outline is within their box).
      def points(list)
        list.flat_map { |segment| segment[1..].each_slice(2).to_a }
      end

      def moved(list, dx, dy)
        list.map { |segment| [segment[0]] + segment[1..].each_slice(2).flat_map { |x, y| [(x + dx).round(1), (y + dy).round(1)] } }
      end
    end
  end
end

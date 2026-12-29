# frozen_string_literal: true

require 'base64'
require 'open3'
require 'securerandom'
require 'zlib'
require_relative 'picture'
require_relative 'pointing'
require_relative 'image_check'
require_relative 'look'
require_relative 'desk'
require_relative '../work_screen/components'
require_relative '../work_screen/freeze'
require_relative '../workspace/chats'

module Monadic
  module Workbench
    # The parts of the chat's browser the user marked on the work screen,
    # sent with a message: the picture that goes with it is the frame the
    # tab froze (WorkScreen::Freeze), the server's own, with the marks drawn
    # on it here. The page sends numbers only: which frame (browser, stream,
    # n, and ask, the page's number for the freeze) and the marks (rectangles or ellipses, as fractions of the frame, in a color of
    # the page's palette, at most Picture::MARKS_LIMIT). Never a picture,
    # and no text.
    module BrowserMarks
      FIELDS = %w[browser stream n ask marks].freeze
      # What the user was shown of the components under the marks, by its
      # name (WorkScreen::Components::Told#digest); only an application has any.
      SHOWN = 'components'
      MARK_FIELDS = %w[shape x y w h color].freeze
      COUNT_LIMIT = 2**31

      Refused = Pointing::Refused

      module_function

      # The picture of the frozen frame with data's marks, for the message
      # request_id the tab (its connection's generation) sent in chat_id.
      # The tab's frozen frame is taken whether or not one is made of it.
      # Raises Refused (with why) when none is made.
      # desk: the app's (Desk.for_app); none is made where it leaves the
      # browser out.
      def accept(data, chat_id:, request_id:, tab:, generation:, desk: Desk::DEFAULTS, position: 1, render: Render)
        held = WorkScreen::Freeze.take(tab)
        marks = marks_of!(data)
        raise Refused, 'not_frozen' unless held
        raise Refused, 'changed' unless same_frame?(held, data, chat_id, generation)

        item = browser_item!(held, chat_id: chat_id, tab: tab, generation: generation)
        raise Refused, 'desk_off' unless Desk.allows?(desk, item)

        attachable!(held)
        picture_of(held, item, marks, chat_id: chat_id, request_id: request_id, position: position, render: render,
                                      components: components_of(held, marks, data[SHOWN]))
      end

      # The marks data names: each { 'shape' (Pointing::SHAPES), 'color', 'x', 'y',
      # 'w', 'h' } (Pointing.mark_of), 1 to Picture::MARKS_LIMIT of them;
      # Refused ('bad_mark') for anything else, or anything more.
      def marks_of!(data)
        raise Refused, 'bad_mark' unless data.is_a?(Hash) && exactly?(data.except(SHOWN), FIELDS)

        marks_list!(data['marks'])
      end

      # The components under marks as the model is given them, when they are
      # what the user was shown (digest); nil otherwise, or without any.
      def components_of(held, marks, digest)
        return nil unless held.components && digest.is_a?(String)

        told = WorkScreen::Components.under(held.components, marks)
        told.json if !told.empty? && told.digest == digest
      end

      def marks_list!(list)
        raise Refused, 'bad_mark' unless list.is_a?(Array) && list.size.between?(1, Picture::MARKS_LIMIT)

        list.map do |entry|
          raise Refused, 'bad_mark' unless exactly?(entry, MARK_FIELDS)
          raise Refused, 'bad_mark' unless %w[x y w h].all? { |k| fraction?(entry[k]) }

          Pointing.mark_of(entry) or raise Refused, 'bad_mark'
        end
      end

      # Whether value is a Hash of exactly fields (no other key).
      def exactly?(value, fields)
        value.is_a?(Hash) && value.size == fields.size && (value.keys - fields).empty?
      end

      # A finite number from 0 to 1.
      def fraction?(value)
        value.is_a?(Numeric) && value.to_f.finite? && value.between?(0, 1)
      end

      # Whether held is the frame data names, of chat_id as it is now, frozen
      # on the tab's connection that sent the message, and still what the
      # browser shows.
      def same_frame?(held, data, chat_id, generation)
        held.chat == chat_id && held.generation == generation && held.epoch == Workspace::Chats.epoch(chat_id) &&
          held.instance == data['browser'] && held.stream == data['stream'] && held.n == data['n'] && held.ask == data['ask'] &&
          held.shown == MonadicSharedTools::BrowserOwner.view(chat_id)&.shown &&
          data.values_at('stream', 'n', 'ask').all? { |v| v.is_a?(Integer) && v.between?(0, COUNT_LIMIT) }
      end

      # The board's browser item of held's browser, as the tab sees the
      # board: open, on the desk where marks are made. A chat with no work
      # screen (a tainted one) has no board.
      def browser_item!(held, chat_id:, tab:, generation:)
        board = Board.existing(chat_id) or raise Refused, 'no_board'
        seen = board.observe(tab: tab.to_s, generation: generation) or raise Refused, 'not_this_tab'
        item = seen[:items].find { |i| i[:kind] == 'browser' && i[:instance] == held.instance }
        raise Refused, 'not_on_screen' unless item && item[:status] == 'open'
        raise Refused, 'not_markable' unless Picture::MARKABLE_PLACES.include?(item[:place].to_s)

        item
      end

      # Whether the frame held may become a message's picture: the one place
      # the page it shows is checked before it does. A page on an address
      # that is not public (one the user opened) is not sent, as a look
      # does not look at it (Look::Browser.local_page!): the browser shows
      # one now, or the frame's own address is one.
      def attachable!(held)
        raise Refused, 'bad_image' unless held.jpeg.is_a?(String)

        Look::Browser.local_page!(held.chat, held.url, held.window)
      rescue Look::Refused => e
        raise Refused, e.reason
      end

      # The frame with the marks drawn on it, as a picture of the message,
      # with the page's address and title as a look tells them.
      def picture_of(held, item, marks, chat_id:, request_id:, position:, render:, components: nil)
        jpeg = Base64.strict_decode64(held.jpeg)
        image = ImageCheck.check!(jpeg)
        raise Refused, 'bad_image' unless image[:content_type] == 'image/jpeg'

        png = Picture.png_bytes!(render.call(jpeg, marks, width: image[:width], height: image[:height]))
        list = marks.map { |mark| { 'id' => "m_#{SecureRandom.hex(6)}", 'rev' => 1, 'mark' => mark, 'rect' => nil } }
        Picture.new(id: "p_#{SecureRandom.hex(10)}", chat_id: chat_id, request_id: request_id, item_id: item[:id],
                    version: item[:version], kind: 'browser', page: nil, pages: nil, mark: marks.first, bytes: png,
                    name: Look::Browser.title(held.app ? held.app.name : held.title),
                    address: held.app&.path || Look::Browser.address(held.url),
                    mark_id: list.first['id'], mark_rev: 1, position: position, marks: list, components: components)
      rescue ArgumentError, ImageCheck::Refused, Render::Failed
        raise Refused, 'bad_image'
      end

      # Draws the marks on a JPEG frame and gives a PNG, with ffmpeg reading
      # the frame from a pipe and writing the picture to one (nothing is
      # written to a file): each mark a translucent rectangle or ellipse in
      # its color with its outline, numbered when there are several (a dark
      # box at its corner with the number drawn as segments, so no font is
      # needed). Rectangles and numbers are ffmpeg's boxes; ellipses, which
      # ffmpeg does not draw, are a transparent picture of the frame's size
      # made here (Overlay) and laid over it, read from a second pipe.
      module Render
        class Failed < StandardError; end

        SECONDS = 10
        OUTPUT_LIMIT = Picture::BASE64_LIMIT
        # The palette's colors (workbench-pointer.js COLORS): fill, opacity, line.
        COLORS = {
          'orange' => ['0xF0A050', 0.28, '0xD98A3D'],
          'magenta' => ['0xD670B0', 0.25, '0xC25A9A'],
          'cyan' => ['0x5AB4D7', 0.28, '0x3D9FBF'],
          'green' => ['0x6EB978', 0.28, '0x4F9E5C'],
          'yellow' => ['0xEBD25A', 0.33, '0xC9A93A']
        }.freeze
        # The segments of each number (a top, b top right, c bottom right,
        # d bottom, e bottom left, f top left, g middle).
        DIGITS = { 1 => 'bc', 2 => 'abged', 3 => 'abgcd', 4 => 'fgbc', 5 => 'afgcd', 6 => 'afgedc', 7 => 'abc',
                   8 => 'abcdefg' }.freeze
        # The file descriptor the ellipses' picture is read from.
        OVERLAY_FD = 3

        module_function

        def call(jpeg, marks, width:, height:)
          ellipses = marks.select { |mark| mark['shape'] == 'ellipse' }
          overlay = ellipses.empty? ? nil : Overlay.png(ellipses, width, height, line_of(width, height))
          inputs = ['-f', 'jpeg_pipe', '-i', 'pipe:0']
          inputs += ['-f', 'png_pipe', '-i', "pipe:#{OVERLAY_FD}"] if overlay
          argv = ['ffmpeg', '-hide_banner', '-loglevel', 'error', *inputs,
                  '-filter_complex', filter(marks, width, height, overlay: !overlay.nil?), '-frames:v', '1',
                  '-f', 'image2pipe', '-c:v', 'png', '-pix_fmt', 'rgb24', 'pipe:1']
          run(argv, jpeg, overlay)
        end

        # The ffmpeg filter that draws marks on a frame of width × height:
        # numbers only, from the checked marks and the fixed palette. The
        # rectangles are drawn, then the ellipses' picture laid over
        # (overlay), then the numbers.
        def filter(marks, width, height, overlay: false)
          line = line_of(width, height)
          rects = marks.flat_map do |mark|
            next [] if mark['shape'] == 'ellipse'

            fill, alpha, edge = COLORS.fetch(mark['color'], COLORS['orange'])
            x, y, w, h = place(mark, width, height)
            [box(x, y, w, h, "#{fill}@#{alpha}", 'fill'), box(x, y, w, h, "#{edge}@1.0", line)]
          end
          numbers = if marks.size > 1
                      marks.each_with_index.flat_map { |mark, i| number(i + 1, *place(mark, width, height).first(2), width, height) }
                    else
                      []
                    end
          base = (['format=yuv444p'] + rects).join(',')
          return ([base] + numbers).join(',') unless overlay

          (["#{base}[marked];[marked][1:v]overlay=0:0:format=yuv444"] + numbers).join(',')
        end

        # A mark's place in pixels: [x, y, w, h].
        def place(mark, width, height)
          [(mark['x'] * width).floor, (mark['y'] * height).floor,
           [(mark['w'] * width).ceil, 1].max, [(mark['h'] * height).ceil, 1].max]
        end

        # The outline's thickness on a frame of width × height.
        def line_of(width, height)
          [2, ([width, height].min / 300.0).round].max
        end

        def box(x, y, w, h, color, thickness)
          "drawbox=x=#{x}:y=#{y}:w=#{w}:h=#{h}:color=#{color}:t=#{thickness}"
        end

        # The number's dark box at the mark's corner (kept inside the
        # frame), and its segments.
        def number(value, x, y, width, height)
          size = ([width, height].min / 24.0).round.clamp(14, 40)
          left = x.clamp(0, [width - size, 0].max)
          top = y.clamp(0, [height - size, 0].max)
          stroke = [(size / 8.0).round, 2].max
          dw = (size * 0.5).round
          dh = (size * 0.7).round
          dx = left + ((size - dw) / 2)
          dy = top + ((size - dh) / 2)
          half = dh / 2
          parts = {
            'a' => [0, 0, dw, stroke], 'b' => [dw - stroke, 0, stroke, half], 'c' => [dw - stroke, half, stroke, dh - half],
            'd' => [0, dh - stroke, dw, stroke], 'e' => [0, half, stroke, dh - half], 'f' => [0, 0, stroke, half],
            'g' => [0, half - (stroke / 2), dw, stroke]
          }
          [box(left, top, size, size, '0x202020@0.85', 'fill')] +
            DIGITS.fetch(value).chars.map { |s| px, py, pw, ph = parts[s]; box(dx + px, dy + py, pw, ph, '0xFFFFFF@1.0', 'fill') }
        end

        # argv's output for input (on its standard input) and overlay (on
        # OVERLAY_FD, when given), within SECONDS (its process group is
        # stopped past them), or Failed.
        def run(argv, input, overlay = nil)
          reading, feeding = overlay ? IO.pipe : [nil, nil]
          options = { pgroup: true }
          options[OVERLAY_FD] = reading if reading
          Open3.popen3(*argv, **options) do |stdin, out, err, wait|
            reading&.close
            out.binmode
            writers = [[stdin, input], [feeding, overlay]].select(&:first).map do |io, bytes|
              io.binmode
              Thread.new do
                io.write(bytes)
              rescue IOError, Errno::EPIPE
                nil
              ensure
                io.close unless io.closed?
              end
            end
            reader = Thread.new { out.read(OUTPUT_LIMIT + 1).to_s }
            drain = Thread.new { err.read.to_s }
            unless wait.join(SECONDS) && reader.join(1)
              stop(wait.pid)
              raise Failed, 'the picture was not drawn in time'
            end
            writers.each { |w| w.join(1) }
            drain.join(1)
            bytes = reader.value
            raise Failed, 'the picture was not drawn' unless wait.value.success? && bytes.bytesize.between?(1, OUTPUT_LIMIT)

            bytes
          end
        rescue SystemCallError => e
          raise Failed, "the picture was not drawn (#{e.class})"
        ensure
          [reading, feeding].each { |io| io.close if io && !io.closed? }
        end

        def stop(pid)
          Process.kill('KILL', -pid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end

        # The ellipses as a transparent PNG of the frame's size (RGBA, made
        # here with zlib): each filled translucently in its color inside an
        # opaque outline of the rectangles' thickness, a later one over an
        # earlier.
        module Overlay
          SIGNATURE = "\x89PNG\r\n\x1A\n".b

          module_function

          def png(marks, width, height, line)
            rows = Array.new(height) { ("\0" * (width * 4)).b }
            marks.each { |mark| draw(rows, mark, width, height, line) }
            encode(rows, width, height)
          end

          def draw(rows, mark, width, height, line)
            fill, alpha, edge = COLORS.fetch(mark['color'], COLORS['orange'])
            inside = pixel(fill, (alpha * 255).round)
            outline = pixel(edge, 255)
            x, y, w, h = Render.place(mark, width, height)
            a = w / 2.0
            b = h / 2.0
            cx = x + a
            cy = y + b
            (y...[y + h, height].min).each do |row|
              dy = row + 0.5 - cy
              outer = half_width(a, b, dy) or next
              inner = half_width(a - line, b - line, dy)
              from = (cx - outer).round.clamp(0, width)
              to = (cx + outer).round.clamp(from, width)
              unless inner
                paint(rows[row], from, to, outline)
                next
              end
              left = (cx - inner).round.clamp(from, to)
              right = (cx + inner).round.clamp(left, to)
              paint(rows[row], from, left, outline)
              paint(rows[row], left, right, inside)
              paint(rows[row], right, to, outline)
            end
          end

          # Half the width of an ellipse with semi-axes a and b at dy from
          # its middle, or nil outside it.
          def half_width(a, b, dy)
            return nil unless a.positive? && b.positive?

            rest = 1 - ((dy / b)**2)
            rest.positive? ? a * Math.sqrt(rest) : nil
          end

          def paint(row, from, to, pixel)
            row[from * 4, (to - from) * 4] = pixel * (to - from) if to > from
          end

          def pixel(hex, alpha)
            [hex.delete_prefix('0x')].pack('H*').bytes.push(alpha).pack('C4')
          end

          def encode(rows, width, height)
            raw = rows.map { |row| "\0".b + row }.join
            header = [width, height, 8, 6, 0, 0, 0].pack('NNCCCCC')
            SIGNATURE + chunk('IHDR', header) + chunk('IDAT', Zlib::Deflate.deflate(raw)) + chunk('IEND', ''.b)
          end

          def chunk(type, data)
            [data.bytesize].pack('N') + type.b + data + [Zlib.crc32(type + data)].pack('N')
          end
        end
      end
    end
  end
end

# frozen_string_literal: true

module Monadic
  module WorkScreen
    # What the user's operation from the work screen may send to the
    # browser, and how the page's inputs become CDP commands.
    #
    # The page never names a CDP method or its parameters: it sends a mouse
    # press, move (with the button held, or none: a hover) or release, a
    # wheel turn, one of the KEYS, or committed
    # text, and each becomes commands of METHODS only, with only the
    # parameters PARAMS lists (checked! before anything is sent; Cdp#command
    # takes any method, so the limit is kept here). Text committed through
    # an input method (IME) is inserted as any other text, so IME_METHODS
    # adds none.
    #
    # Positions are fractions (0 to 1) of the frame the page drew; the
    # Transform kept for that frame turns them into the viewport's CSS
    # pixels.
    module Input
      class Refused < StandardError
        def initialize(msg = 'not an input the work screen sends')
          super
        end
      end

      MOUSE = 'Input.dispatchMouseEvent'
      KEY = 'Input.dispatchKeyEvent'
      TEXT = 'Input.insertText'
      # Committed text is inserted (TEXT): composing stays in the page.
      IME_METHODS = [].freeze
      METHODS = ([MOUSE, KEY, TEXT] + IME_METHODS).freeze
      PARAMS = {
        MOUSE => %i[type x y modifiers button buttons clickCount deltaX deltaY],
        KEY => %i[type modifiers key code windowsVirtualKeyCode text unmodifiedText commands],
        TEXT => %i[text]
      }.freeze
      TYPES = {
        MOUSE => %w[mousePressed mouseReleased mouseMoved mouseWheel],
        KEY => %w[rawKeyDown keyDown keyUp]
      }.freeze
      COMMANDS = %w[selectAll undo redo].freeze

      # Alt, Ctrl and Shift (CDP's bits); Meta is not sent (the page sends
      # Command as Ctrl).
      ALT = 1
      CTRL = 2
      SHIFT = 8
      MODIFIERS = ALT | CTRL | SHIFT
      # Characters of one text input.
      TEXT_CHARS = 2000
      # Pixels of one wheel turn, either way.
      WHEEL_LIMIT = 5000
      CLICKS = (1..3)

      # The keys the page may send, by the name it sends: the editing and
      # moving keys, and the edit shortcuts (with Ctrl only), which also
      # name the editing command they do.
      KEYS = {
        'Enter' => { code: 'Enter', vk: 13, text: "\r" },
        'Tab' => { code: 'Tab', vk: 9 },
        'Backspace' => { code: 'Backspace', vk: 8 },
        'Delete' => { code: 'Delete', vk: 46 },
        'ArrowLeft' => { code: 'ArrowLeft', vk: 37 },
        'ArrowUp' => { code: 'ArrowUp', vk: 38 },
        'ArrowRight' => { code: 'ArrowRight', vk: 39 },
        'ArrowDown' => { code: 'ArrowDown', vk: 40 },
        'Home' => { code: 'Home', vk: 36 },
        'End' => { code: 'End', vk: 35 },
        'PageUp' => { code: 'PageUp', vk: 33 },
        'PageDown' => { code: 'PageDown', vk: 34 },
        'a' => { code: 'KeyA', vk: 65, command: 'selectAll' },
        'z' => { code: 'KeyZ', vk: 90, command: 'undo' },
        'y' => { code: 'KeyY', vk: 89, command: 'redo' }
      }.freeze

      # What a drawn frame shows: the viewport's size in CSS pixels, how far
      # its top is from the frame's, the page's zoom, and the navigation it
      # belongs to (nav). at: when it was sent.
      Transform = Struct.new(:width, :height, :offset_top, :scale, :nav, :at) do
        # The viewport point at fractions rx, ry of the frame.
        def point(rx, ry)
          [rx * width, (ry * height) + offset_top]
        end

        def same_view?(other)
          other && other.width == width && other.height == height && other.nav == nav
        end
      end

      module_function

      # The transform of a screencast frame (its metadata), or nil when the
      # browser did not say it.
      def from_metadata(metadata, nav, at)
        return nil unless metadata.is_a?(Hash)

        width, height = metadata.values_at('deviceWidth', 'deviceHeight')
        return nil unless positive?(width) && positive?(height)

        offset = finite?(metadata['offsetTop']) ? metadata['offsetTop'] : 0
        scale = positive?(metadata['pageScaleFactor']) ? metadata['pageScaleFactor'] : 1
        Transform.new(width, height, offset, scale, nav, at)
      end

      # The transform of a still of the viewport (Viewport.read).
      def from_viewport(view, nav, at)
        Transform.new(view[:width], view[:height], 0, 1, nav, at)
      end

      # The page's input (a message checked by the stream) as CDP commands
      # ([method, params] each) for a frame shown with transform. kind tells
      # the queue how it may be merged (:move, :wheel) and what it holds
      # (:press, :release, :key_down, :key_up, :text; :hover, a move with no
      # button held).
      def commands(message, transform)
        case message['type']
        when 'mouse' then mouse(message, transform)
        when 'wheel' then wheel(message, transform)
        when 'key' then key(message)
        when 'text' then [:text, [[TEXT, { text: message['text'] }]]]
        else raise Refused
        end
      end

      def mouse(message, transform)
        x, y = transform.point(message['x'], message['y'])
        base = { x: x, y: y, modifiers: message['modifiers'], button: 'left' }
        case message['action']
        when 'down' then [:press, [[MOUSE, base.merge(type: 'mousePressed', buttons: 1, clickCount: message['clicks'])]]]
        when 'up' then [:release, [[MOUSE, base.merge(type: 'mouseReleased', buttons: 0, clickCount: message['clicks'])]]]
        when 'move'
          raise Refused unless [0, 1].include?(message['buttons'])

          [message['buttons'] == 1 ? :move : :hover, [[MOUSE, base.merge(type: 'mouseMoved', buttons: message['buttons'])]]]
        else raise Refused
        end
      end

      def wheel(message, transform)
        x, y = transform.point(message['x'], message['y'])
        [:wheel, [[MOUSE, { type: 'mouseWheel', x: x, y: y, modifiers: message['modifiers'],
                            deltaX: message['dx'].clamp(-WHEEL_LIMIT, WHEEL_LIMIT),
                            deltaY: message['dy'].clamp(-WHEEL_LIMIT, WHEEL_LIMIT) }]]]
      end

      def key(message)
        spec = KEYS[message['key']] or raise Refused
        modifiers = message['modifiers']
        # A letter is a shortcut, with Ctrl; letters typed go as text.
        raise Refused if spec[:command] && modifiers & CTRL != CTRL

        params = { key: message['key'], code: spec[:code], windowsVirtualKeyCode: spec[:vk], modifiers: modifiers }
        if message['action'] == 'up'
          [:key_up, [[KEY, params.merge(type: 'keyUp')]]]
        elsif spec[:text] && modifiers.zero?
          [:key_down, [[KEY, params.merge(type: 'keyDown', text: spec[:text], unmodifiedText: spec[:text])]]]
        elsif spec[:command]
          [:key_down, [[KEY, params.merge(type: 'rawKeyDown', commands: [spec[:command]])]]]
        else
          [:key_down, [[KEY, params.merge(type: 'rawKeyDown')]]]
        end
      end

      # What lets go of a pressed button at x, y, and of a pressed key.
      def button_release(x, y)
        [MOUSE, { type: 'mouseReleased', x: x, y: y, modifiers: 0, button: 'left', buttons: 0, clickCount: 1 }]
      end

      def key_release(name)
        spec = KEYS.fetch(name)
        [KEY, { type: 'keyUp', key: name, code: spec[:code], windowsVirtualKeyCode: spec[:vk], modifiers: 0 }]
      end

      # Raises Refused unless method is one of METHODS with only its own
      # parameters, of the values they may have.
      def checked!(method, params)
        raise Refused unless METHODS.include?(method) && params.is_a?(Hash)
        raise Refused unless (params.keys - PARAMS.fetch(method)).empty?
        raise Refused if TYPES[method] && !TYPES[method].include?(params[:type])
        raise Refused if params.key?(:commands) && !(params[:commands] - COMMANDS).empty?
        raise Refused if method == TEXT && !(params[:text].is_a?(String) && params[:text].length <= TEXT_CHARS)

        true
      end

      # Whether text may be inserted: a String of at most TEXT_CHARS, with
      # no controls but tab and line breaks. nil when it may, else why not
      # ('too_long', 'invalid').
      def text_problem(text)
        return 'invalid' unless text.is_a?(String) && text.valid_encoding? && !text.empty?
        return 'too_long' if text.length > TEXT_CHARS
        return 'invalid' if text.match?(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/)

        nil
      end

      def finite?(value)
        value.is_a?(Numeric) && value.finite?
      end

      def positive?(value)
        finite?(value) && value.positive?
      end
    end
  end
end

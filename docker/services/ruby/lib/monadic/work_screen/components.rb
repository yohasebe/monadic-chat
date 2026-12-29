# frozen_string_literal: true

require 'digest'
require 'json'
require_relative 'cdp'

module Monadic
  module WorkScreen
    # The components (buttons, fields, headings, ...) in view of an
    # application the AI made (AppPage), read as the user froze it to mark
    # parts of it, and which of them lie under the marks: what goes with the
    # marked picture, as data, for the request of its message only.
    #
    # They are read by the server alone, in a world of its own beside the
    # page's (Page.createIsolatedWorld), with the one EXPRESSION, before and
    # after the still they are told with is taken: only those that are the
    # same in both are kept (still). A page that moves gives fewer, or none.
    #
    # The text is what can be seen: no attribute but a placeholder, nothing
    # typed or chosen (a field's value, an editable text, a list's options,
    # whether a box is ticked), and nothing hidden. It is the page's, not the
    # user's.
    module Components
      class Refused < StandardError
        def initialize(msg = 'not a read of the components the work screen makes')
          super
        end
      end

      WORLD = 'Page.createIsolatedWorld'
      EVALUATE = 'Runtime.evaluate'
      METHODS = [WORLD, EVALUATE].freeze
      PARAMS = {
        WORLD => %i[frameId worldName grantUniveralAccess],
        EVALUATE => %i[expression contextId returnByValue awaitPromise silent timeout]
      }.freeze
      WORLD_NAME = 'monadic-work-screen-components'
      KINDS = %w[button link input checkbox select heading text image canvas].freeze
      # Components read at most.
      READ_LIMIT = 300
      # Characters of a component's text, components told with a message,
      # and characters of all that is told.
      TEXT_CHARS = 80
      TOLD_LIMIT = 8
      JSON_LIMIT = 1200
      # Milliseconds the script may take, and seconds a command.
      EVALUATE_LIMIT = 400
      COMMAND_LIMIT = 1
      # Pixels a component may differ by between the two reads.
      DRIFT = 1
      # How much of a component a mark covers to mean it.
      COVERED = 0.6
      # What the user operates, and how many times larger than a mark such
      # a one may be that the mark's middle is on, to be meant beside those
      # the mark covers.
      CONTROLS = %w[button link input checkbox select].freeze
      LARGER = 4

      # The script that reads them (components.js), given its limits.
      SCRIPT = File.read(File.join(__dir__, 'components.js')).freeze
      LIMITS = { read: READ_LIMIT, elements: 5000, characters: 4000, text: TEXT_CHARS }.freeze
      EXPRESSION = "#{SCRIPT.strip}(#{JSON.generate(LIMITS)})".freeze

      # A component: its kind, its text (cleaned, TEXT_CHARS at most),
      # whether it is disabled, and its visible box as fractions of the
      # still. px: that box in the page's pixels.
      Component = Struct.new(:kind, :text, :disabled, :x, :y, :w, :h, :px, keyword_init: true) do
        def like?(other)
          kind == other.kind && text == other.text && disabled == other.disabled &&
            px.zip(other.px).all? { |a, b| (a - b).abs <= DRIFT }
        end

        def area = w * h

        def center = [x + (w / 2.0), y + (h / 2.0)]

        def holds?(point)
          point[0].between?(x, x + w) && point[1].between?(y, y + h)
        end
      end

      # What is told with a message: marks, the components of each mark (in
      # its order), and more, how many of each are left out.
      Told = Struct.new(:marks, :more) do
        def empty? = marks.all?(&:empty?)

        # As the model is given it: one line of JSON.
        def json
          JSON.generate(marks.each_with_index.map do |list, i|
            said = { mark: i + 1, components: list.map { |c| Components.said(c) } }
            said[:more] = more[i] if more[i].positive?
            said
          end)
        end

        # Names exactly what is told, so that the page's message can say what
        # the user was shown.
        def digest = Digest::SHA256.hexdigest(json)[0, 32]

        # As the page shows it: every word that is sent.
        def for_page
          marks.each_with_index.map do |list, i|
            { items: list.map { |c| { kind: c.kind, text: c.text, disabled: c.disabled } }, more: more[i] }
          end
        end
      end

      module_function

      # Raises Refused unless it is one of METHODS with its own parameters,
      # and an expression EXPRESSION in the world made for it.
      def checked!(method, params, world: nil)
        raise Refused unless METHODS.include?(method) && params.is_a?(Hash) && params.keys.sort == PARAMS[method].sort

        if method == WORLD
          raise Refused unless params[:worldName] == WORLD_NAME && params[:grantUniveralAccess] == false &&
                               params[:frameId].is_a?(String)
        else
          raise Refused unless params[:expression] == EXPRESSION && world.is_a?(Integer) && params[:contextId] == world &&
                               params[:returnByValue] == true && params[:awaitPromise] == false
        end
        true
      end

      # Yields while the page of frame is read before and after: what the
      # block gives ([still, width, height], the size in CSS pixels that the
      # still shows), and the components that are the same in both reads.
      # Without any when they cannot be read; the block runs once in any case.
      def around(cdp, target, frame)
        world = world_of(cdp, target, frame)
        before = world && read(cdp, target, world)
        still, width, height = yield
        after = before && still && read(cdp, target, world)
        [still, after ? same(before, after, width, height) : []]
      end

      def world_of(cdp, target, frame)
        params = { frameId: frame.to_s, worldName: WORLD_NAME, grantUniveralAccess: false }
        checked!(WORLD, params)
        id = cdp.command(WORLD, params, session_id: target, timeout: COMMAND_LIMIT)['executionContextId']
        id if id.is_a?(Integer)
      rescue Cdp::Error
        nil
      end

      # One read: { view:, components: }, or nil when the page did not
      # answer in time, went away, or answered something else.
      def read(cdp, target, world)
        params = { expression: EXPRESSION, contextId: world, returnByValue: true, awaitPromise: false, silent: true,
                   timeout: EVALUATE_LIMIT }
        checked!(EVALUATE, params, world: world)
        answer = cdp.command(EVALUATE, params, session_id: target, timeout: COMMAND_LIMIT)
        parse(answer.dig('result', 'value')) unless answer['exceptionDetails']
      rescue Cdp::Error
        nil
      end

      def parse(value)
        return nil unless value.is_a?(Hash) && value['view'].is_a?(Hash) && value['components'].is_a?(Array)

        view = value['view']
        return nil unless view.values_at('w', 'h', 'x', 'y', 'scale').all? { |v| number?(v) }
        return nil unless view['w'].positive? && view['h'].positive? && view['scale'] == 1 && view['x'].zero? && view['y'].zero?

        list = value['components'].first(READ_LIMIT).filter_map { |entry| component(entry, view) }
        { view: [view['w'], view['h']], components: list }
      end

      def component(entry, view)
        return nil unless entry.is_a?(Hash) && KINDS.include?(entry['kind']) && entry['text'].is_a?(String)

        px = entry.values_at('x', 'y', 'w', 'h')
        return nil unless px.all? { |v| number?(v) } && px[2].positive? && px[3].positive?

        wide, high = view.values_at('w', 'h')
        Component.new(kind: entry['kind'], text: clean(entry['text']), disabled: entry['disabled'] == true,
                      x: (px[0] / wide.to_f).clamp(0, 1), y: (px[1] / high.to_f).clamp(0, 1),
                      w: (px[2] / wide.to_f).clamp(0, 1), h: (px[3] / high.to_f).clamp(0, 1), px: px)
      end

      def number?(value) = value.is_a?(Numeric) && value.to_f.finite?

      # One line, without characters that cannot be seen.
      def clean(text)
        text.scrub('').gsub(/[[:space:]]+/, ' ').gsub(/[\p{C}\u115F\u1160\u3164\uFFA0\u034F\p{Variation_Selector}]/, '').strip[0, TEXT_CHARS].strip
      end

      # The components of after that before has too, when the page was as
      # large in both as the still shows.
      def same(before, after, width, height)
        return [] unless [before, after].all? { |r| (r[:view][0] - width).abs <= DRIFT && (r[:view][1] - height).abs <= DRIFT }

        left = before[:components].dup
        after[:components].select do |component|
          index = left.index { |other| component.like?(other) }
          left.delete_at(index) if index
        end
      end

      # What lies under marks (each { 'shape', 'x', 'y', 'w', 'h' }): Told.
      # Each mark keeps one when it has any; the rest go to the marks in
      # order, the nearest to a mark's middle first.
      def under(components, marks)
        found = marks.map { |mark| of(components, mark) }
        kept = found.map { |list| list.first(1) }
        found.each_with_index do |list, i|
          room = TOLD_LIMIT - kept.sum(&:size)
          kept[i] = list.first(1 + room) if room.positive?
        end
        told = told_of(components, found, kept)
        while told.json.length > JSON_LIMIT && kept.any? { |list| list.size > 1 }
          kept[kept.index(kept.max_by(&:size))].pop
          told = told_of(components, found, kept)
        end
        told.json.length > JSON_LIMIT ? Told.new(marks.map { [] }, marks.map { 0 }) : told
      end

      def told_of(components, found, kept)
        Told.new(kept.map { |list| list.sort_by { |c| components.index { |other| other.equal?(c) } } },
                 found.zip(kept).map { |all, some| all.size - some.size })
      end

      # The components mark means, the first to keep first: those it covers,
      # the nearest to its middle first, after the control its middle is on;
      # when it covers none, the smallest one its middle is on.
      def of(components, mark)
        middle = [mark['x'] + (mark['w'] / 2.0), mark['y'] + (mark['h'] / 2.0)]
        covered = components.select { |c| covers?(mark, middle, c) }
        held = components.select { |c| c.holds?(middle) }.sort_by(&:area)
        return held.first(1) if covered.empty?

        control = held.find { |c| CONTROLS.include?(c.kind) && c.area <= LARGER * mark['w'] * mark['h'] }
        others = covered.reject { |c| c.equal?(control) }
        [control, *others.sort_by { |c| ((c.center[0] - middle[0])**2) + ((c.center[1] - middle[1])**2) }].compact
      end

      def covers?(mark, middle, component)
        return false if mark['shape'] == 'ellipse' && !in_ellipse?(mark, middle, component.center)

        wide = [mark['x'] + mark['w'], component.x + component.w].min - [mark['x'], component.x].max
        high = [mark['y'] + mark['h'], component.y + component.h].min - [mark['y'], component.y].max
        wide.positive? && high.positive? && wide * high >= COVERED * component.w * component.h
      end

      def in_ellipse?(mark, middle, point)
        return false unless mark['w'].positive? && mark['h'].positive?

        (((point[0] - middle[0]) / (mark['w'] / 2.0))**2) + (((point[1] - middle[1]) / (mark['h'] / 2.0))**2) <= 1
      end

      # A component as the model is given it: its place in percent of the
      # picture.
      def said(component)
        out = { kind: component.kind }
        out[:text] = component.text unless component.text.empty?
        out[:disabled] = true if component.disabled
        out.merge(left: percent(component.x), top: percent(component.y), width: percent(component.w), height: percent(component.h))
      end

      def percent(value) = (value * 100).round
    end
  end
end

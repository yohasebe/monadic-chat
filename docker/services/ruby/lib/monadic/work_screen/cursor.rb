# frozen_string_literal: true

require_relative 'cdp'

module Monadic
  module WorkScreen
    # The pointer's shape where the user's pointer is over the browser,
    # while the user operates it: read by the server alone, in a world of
    # its own beside the page's (Page.createIsolatedWorld), with the one
    # FUNCTION and two numbers (the place in the viewport's CSS pixels,
    # finite and within it).
    #
    # Only METHODS are sent, with only the parameters PARAMS lists, and an
    # expression only of FUNCTION called with two numbers (checked!: the
    # page names none of it, and Input and History do not take these
    # methods). The answer is taken only as a String of RESULT_CHARS at
    # most that is one of KEYWORDS; anything else, and any failure, is
    # 'default'. Nothing the page answers is kept or logged.
    module Cursor
      class Refused < StandardError
        def initialize(msg = 'not a cursor read the work screen makes')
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
      WORLD_NAME = 'monadic-work-screen-cursor'
      KEYWORDS = %w[default pointer text move grab grabbing not-allowed crosshair col-resize row-resize ew-resize
                    ns-resize wait progress help].freeze
      DEFAULT = 'default'
      RESULT_CHARS = 64
      # Milliseconds the page's script may take, and seconds a command.
      EVALUATE_LIMIT = 200
      COMMAND_LIMIT = 1
      # What is read at (x, y): the element's cursor, an auto one taken as
      # the browser shows it over a link and over a field for text.
      FUNCTION = <<~JS.gsub(/\s*\n\s*/, ' ').strip.freeze
        (function (x, y) {
          var el = document.elementFromPoint(x, y);
          if (!el) return 'default';
          var cursor = getComputedStyle(el).cursor;
          if (cursor !== 'auto') return cursor;
          if (el.closest('a[href], area[href]')) return 'pointer';
          if (el.closest('textarea, [contenteditable=""], [contenteditable="true"]')) return 'text';
          var field = el.closest('input');
          if (field && /^(text|search|email|url|tel|password|number)$/.test(field.type)) return 'text';
          return 'default';
        })
      JS
      NUMBER = '\d+(?:\.\d+)?'
      CALL = /\A#{Regexp.escape(FUNCTION)}\(#{NUMBER}, #{NUMBER}\)\z/

      module_function

      # A coordinate as written in the expression: a finite number within
      # 0..limit. Raises Refused for anything else.
      def coordinate(value, limit)
        raise Refused unless value.is_a?(Numeric) && limit.is_a?(Numeric)

        value = value.to_f
        limit = limit.to_f
        raise Refused unless value.finite? && limit.finite? && limit.positive?

        value.clamp(0.0, limit).round(1).to_s
      end

      # The expression read at (x, y) of a viewport width × height.
      def expression(x, y, width, height)
        "#{FUNCTION}(#{coordinate(x, width)}, #{coordinate(y, height)})"
      end

      # Raises Refused unless method is one of METHODS with exactly its own
      # parameters, and an expression is FUNCTION called with two numbers.
      def checked!(method, params)
        raise Refused unless METHODS.include?(method) && params.is_a?(Hash)
        raise Refused unless params.keys.sort == PARAMS.fetch(method).sort
        if method == EVALUATE
          raise Refused unless params[:expression].is_a?(String) && CALL.match?(params[:expression])
          raise Refused unless params[:contextId].is_a?(Integer)
        end
        true
      end

      # The only place a command of the cursor read is sent.
      def command(cdp, target, method, params)
        checked!(method, params)
        cdp.command(method, params, session_id: target, timeout: COMMAND_LIMIT)
      end

      # A world of the cursor read in frame: its context id, or nil.
      def world(cdp, target, frame)
        result = command(cdp, target, WORLD, { frameId: frame.to_s, worldName: WORLD_NAME, grantUniveralAccess: false })
        id = result.is_a?(Hash) ? result['executionContextId'] : nil
        id.is_a?(Integer) ? id : nil
      rescue StandardError
        nil
      end

      # The cursor at (x, y) in context: one of KEYWORDS; DEFAULT for any
      # other answer. Raises Cdp::Error when the browser did not answer (the
      # world may be gone).
      def read(cdp, target, context, x, y, width, height)
        result = command(cdp, target, EVALUATE,
                         { expression: expression(x, y, width, height), contextId: context, returnByValue: true,
                           awaitPromise: false, silent: true, timeout: EVALUATE_LIMIT })
        keyword(result)
      rescue Refused
        DEFAULT
      end

      def keyword(result)
        return DEFAULT unless result.is_a?(Hash) && !result.key?('exceptionDetails')

        value = result['result'].is_a?(Hash) ? result['result']['value'] : nil
        return DEFAULT unless value.is_a?(String) && value.length <= RESULT_CHARS

        KEYWORDS.include?(value) ? value : DEFAULT
      end
    end
  end
end

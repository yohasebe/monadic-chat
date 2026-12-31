# frozen_string_literal: true

require 'json'
require_relative 'input'

module Monadic
  module WorkScreen
    # The steps the model asked for on a web application it made, checked as
    # a whole before the first is done: a mistake in a later one leaves
    # nothing half done.
    module AppSteps
      class Invalid < StandardError; end

      LIMIT = 20
      TARGET_CHARS = 200
      VALUE_CHARS = 2000
      ANSWER_CHARS = 200
      NTH = (1..500)
      # Seconds of one wait, and of all together.
      SECONDS = (0.1..5)
      WAIT_LIMIT = 10
      DIALOGS = %w[accept dismiss].freeze

      # What each action takes: [needed, others].
      ACTIONS = {
        'press' => [%w[target], %w[nth dialog answer_text]],
        'fill' => [%w[target value], %w[nth]],
        'choose' => [%w[target value], %w[nth]],
        'set' => [%w[target value], %w[nth]],
        'key' => [%w[value], %w[target nth dialog answer_text]],
        'wait' => [%w[seconds], []]
      }.freeze

      # The keys of the work screen that are no shortcut, those an
      # application also listens to, and one letter or digit.
      KEYS = Input::KEYS.reject { |_, key| key[:command] }
                        .merge('Escape' => { code: 'Escape', vk: 27 }, 'Space' => { code: 'Space', vk: 32, text: ' ', key: ' ' }).freeze
      CHARACTER = /\A[A-Za-z0-9]\z/

      Step = Struct.new(:action, :target, :value, :nth, :seconds, :dialog, :answer_text, keyword_init: true)

      module_function

      # The steps given (an Array of Hashes, or that as JSON), or nil for
      # none; raises Invalid, which says what is wrong with which.
      def read(given)
        given = parsed(given) if given.is_a?(String)
        return if given.nil? || given == []
        raise Invalid, 'steps is a list.' unless given.is_a?(Array)
        raise Invalid, "Give #{LIMIT} steps at most." if given.size > LIMIT

        steps = given.each_with_index.map { |step, index| step(step, "Step #{index + 1}") }
        waited = steps.sum { |step| step.seconds.to_f }
        raise Invalid, "The waits come to #{waited.round(1)} seconds: #{WAIT_LIMIT} at most in all." if waited > WAIT_LIMIT

        steps
      end

      def parsed(text)
        text.strip.empty? ? nil : JSON.parse(text)
      rescue JSON::ParserError
        raise Invalid, 'steps is a list.'
      end

      def step(given, name)
        raise Invalid, "#{name} is not an object." unless given.is_a?(Hash)

        given = given.transform_keys(&:to_s).compact
        action = given.delete('action')
        needed, others = ACTIONS[action]
        raise Invalid, "#{name}: action is one of #{ACTIONS.keys.join(', ')}." unless needed

        missing = needed - given.keys
        raise Invalid, "#{name} (#{action}) needs #{missing.join(' and ')}." if missing.any?

        extra = given.keys - needed - others
        raise Invalid, "#{name} (#{action}) does not take #{extra.join(', ')}." if extra.any?

        raise Invalid, "#{name}: nth is for a target." if given['nth'] && !given['target']
        raise Invalid, "#{name}: answer_text is for dialog accept." if given['answer_text'] && given['dialog'] != 'accept'

        Step.new(action: action, **given.to_h { |field, value| [field.to_sym, send(field, value, action, name)] })
      end

      def target(value, _, name)
        text(value, name, 'target', TARGET_CHARS).tap { |said| raise Invalid, "#{name}: target is empty." if said.strip.empty? }
      end

      # A field may be emptied: its value alone may be "".
      def value(value, action, name)
        value = value.to_s if value.is_a?(Numeric)
        value = text(value, name, 'value', VALUE_CHARS)
        raise Invalid, "#{name}: value is empty." if value.empty? && action != 'fill'
        return value unless action == 'key' && !KEYS.key?(value) && !value.match?(CHARACTER)

        raise Invalid, "#{name}: the keys are #{KEYS.keys.join(', ')}, and one letter or digit."
      end

      def answer_text(value, _, name) = text(value, name, 'answer_text', ANSWER_CHARS)

      def nth(value, _, name)
        number = Integer(value.to_s.delete_suffix('.0'), 10, exception: false)
        raise Invalid, "#{name}: nth is a number from 1." unless number && NTH.cover?(number)

        number
      end

      def seconds(value, _, name)
        number = Float(value, exception: false)
        raise Invalid, "#{name}: seconds is from #{SECONDS.min} to #{SECONDS.max}." unless number&.finite? && SECONDS.cover?(number)

        number
      end

      def dialog(value, _, name)
        raise Invalid, "#{name}: dialog is one of #{DIALOGS.join(', ')}." unless DIALOGS.include?(value)

        value
      end

      def text(value, name, field, limit)
        raise Invalid, "#{name}: #{field} is text." unless value.is_a?(String) && value.valid_encoding?
        raise Invalid, "#{name}: #{field} is #{limit} characters at most." if value.length > limit
        raise Invalid, "#{name}: #{field} holds a control character." if value.match?(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/)

        value
      end
    end
  end
end

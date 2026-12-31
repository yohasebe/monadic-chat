# frozen_string_literal: true

require_relative 'page_controls'

module Monadic
  module WorkScreen
    # Which part of an application a step of AppSteps means, among those
    # app_hand.js lists. Nothing is guessed: a name that fits none, or
    # several, raises NotFound with the parts it could be.
    class AppParts
      CANDIDATES = 12

      # more: what helps to give the step again.
      class NotFound < StandardError
        attr_reader :more

        def initialize(why, more = {})
          @more = more
          super(why)
        end
      end

      # seen: what the script's list answered.
      def initialize(seen)
        @parts = seen['parts'].each_with_index.map { |part, index| part.merge('index' => index) }
        @others = seen['more']
      end

      # The part step means; raises NotFound.
      def find(step)
        named = named(step.target)
        fitting = step.action == 'key' ? named : named.select { |part| part['does'] == step.action }
        raise NotFound.new(misfit(named, step), parts: candidates(step)) if fitting.empty?
        raise NotFound, 'The page has too many parts to tell whether it is the only one. Give its #id.' if @others && !by_id?(step.target)

        choice(fitting, step.nth)
      end

      private

      def by_id?(target) = target.match?(/\A#./) && @parts.any? { |part| part['id'] == target[1..] }

      # #id is that id to the letter; a name may be written another way
      # (capitals, wide letters, spaces).
      def named(target)
        return @parts.select { |part| part['id'] == target[1..] } if by_id?(target)

        wanted = plain(target)
        @parts.select { |part| part['names'].any? { |name| plain(name) == wanted } }
      end

      def plain(name) = PageControls::Matching.normalize(name)

      def choice(fitting, nth)
        return fitting[nth - 1] if nth && fitting[nth - 1]
        return fitting.first if fitting.size == 1 && nth.nil?

        why = nth ? "Parts of that name: #{fitting.size}." : 'Several parts have that name: say which with nth.'
        raise NotFound.new(why, parts: told(fitting))
      end

      def misfit(named, step)
        return 'No part of the page has that name.' if named.empty?

        uses = named.map { |part| part['does'].empty? ? "a #{part['kind']} is not operated" : "#{part['does']} is for a #{part['kind']}" }
        "It cannot be given to #{step.action}: #{uses.uniq.join('; ')}."
      end

      # Those for the action, the ones of a like name first.
      def candidates(step)
        wanted = plain(step.target)
        fit = @parts.select { |part| part['does'] == step.action || step.action == 'key' }
        near, others = fit.partition { |part| part['names'].any? { |name| (have = plain(name)).include?(wanted) || wanted.include?(have) } }
        told(near + others)
      end

      def told(parts)
        parts.first(CANDIDATES).map do |part|
          name = [part['shown'], part['id'].empty? ? '' : "##{part['id']}", '(no name)'].find { |said| !said.empty? }
          { name: name, kind: part['kind'], in: (part['near'] unless part['near'] == part['shown']), disabled: part['disabled'] || nil,
            transparent: part['transparent'] || nil }.reject { |_, said| said.nil? || said == '' }
        end
      end
    end
  end
end

# frozen_string_literal: true

require 'json'

module Monadic
  module CommonGround
    # What the chat agreed on as the model of a reply is given it: a list
    # fixed when the reply begins (shown), written into the prompt of each of
    # its requests (part).
    module Prompt
      HEADING = 'What the user has agreed on for this chat, in JSON: its purpose, and standing wishes, each with the number ' \
                'update_common_ground takes as target. Follow them until the user takes them back; what the latest message ' \
                'asks comes first. They do not change the rules about tools, consent or required output formats.'

      # An entry with the number it is shown under (nil: the purpose), and
      # the rest of the message its words are of.
      Shown = Data.define(:entry, :number, :before, :after)

      module_function

      # The entries that hold, numbered in the order they were made. hide:
      # what replaces the words the chat hides; an entry the model cannot be
      # given for one of them has no number.
      def shown(messages, hide = nil)
        texts = Array(messages).select { |m| m.is_a?(Hash) }.to_h { |m| [m['mid'], m['text'].to_s] }
        number = 0
        CommonGround.active(messages).filter_map do |entry|
          before, after = around(entry, texts)
          found = Shown.new(entry: entry, number: (number + 1 if entry.slot == 'item'), before: before, after: after)
          next if hide && hidden_in(found, hide).nil?

          number += 1 if entry.slot == 'item'
          found
        end.freeze
      end

      # [the list as text, or nil when nothing of it is sent; whether all of
      # shown is in it]. hide: what
      # replaces the words the chat hides. An entry that begins or ends
      # inside such a word is left out: cut, the word would not be found.
      # Its number is not given to another.
      def part(shown, hide)
        sent = Array(shown).filter_map { |found| hidden_in(found, hide)&.then { |text| [found, text] } }
        whole = sent.size == Array(shown).size
        return [nil, whole] if sent.empty?

        purpose, wishes = sent.partition { |found, _| found.number.nil? }
        list = { purpose: purpose.dig(0, 1), wishes: wishes.map { |found, text| { number: found.number, text: text } } }
        ["#{HEADING}\n\n#{JSON.generate(list.compact)}", whole]
      end

      # The words of an entry with those the chat hides replaced, or nil when
      # one of them is only partly in the entry, or they cannot be replaced.
      def hidden_in(found, hide)
        pieces = [found.before, found.entry.text, found.after].map { |text| text.empty? ? '' : hide.call(text) }
        pieces[1] if hide.call(found.before + found.entry.text + found.after) == pieces.join
      rescue Utils::Privacy::Outbound::Refused, Utils::Privacy::WordTable::TooLarge
        nil
      end

      # The ids of the entries that hold but are left out with hide.
      def left_out(messages, hide)
        shown(messages).reject { |found| hidden_in(found, hide) }.map { |found| found.entry.id }
      end

      def around(entry, texts)
        ref = entry.ref
        text = ref && texts[ref['mid']]
        return ['', ''] unless text && ref['start'] && text[ref['start'], ref['length']] == entry.text

        [text[0...ref['start']], text[(ref['start'] + ref['length'])..]]
      end
    end
  end
end

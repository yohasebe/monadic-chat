# frozen_string_literal: true

require 'digest'
require 'json'
require_relative 'prompt'

module Monadic
  module CommonGround
    # What the page shows of what a chat agreed on: the list of the
    # information pane, and the lines under the replies with their buttons.
    module View
      OPS = %w[undo accept decline confirm drop].freeze

      module_function

      # { 'version', 'entries', 'proposals', 'made' }. An entry that waits
      # says why (status) and whether it can be used as it reads now
      # (usable). version names all of what is shown, and the texts it was read
      # in: a button is taken only for the list it was pressed on. hide: what
      # replaces the words the chat hides (nil: it hides none); an entry the
      # AI is not given for one of them says so (left_out).
      def of(messages, hide = nil)
        now = Fold.new(messages)
        shown = {
          'entries' => now.entries.map { |entry| row(entry, messages) },
          'proposals' => now.proposals.map { |found| found.merge(acceptable: now.acceptable?(found[:cid])).transform_keys(&:to_s) },
          'made' => now.made.map { |found| found.transform_keys(&:to_s) }
        }
        cut = hide ? Prompt.left_out(messages, hide) : []
        shown['entries'].each { |entry| entry['left_out'] = true if cut.include?(entry['id']) }
        texts = Array(messages).grep(Hash).filter_map { |message| [message['mid'], message[REV]] if message[REV] }
        shown.merge('version' => Digest::SHA256.hexdigest(JSON.generate([shown, texts]))[0, 32])
      end

      def row(entry, messages)
        usable = entry.status == 'active' || !CommonGround.answer(messages, 'confirm', entry.id).nil?
        { 'id' => entry.id, 'slot' => entry.slot, 'text' => entry.text, 'status' => entry.status,
          'mid' => entry.ref ? entry.ref['mid'] : entry.mid, 'usable' => usable }.compact
      end

      # Does what a button of the list version asks, on the last message.
      # Returns :ok, or why not: :form, :changed (the list is another one
      # now), :refused, :full.
      def press(messages, operation, target, version, hide = nil)
        return :form unless OPS.include?(operation) && target.is_a?(String)
        return :changed unless of(messages, hide)['version'] == version

        change = CommonGround.answer(messages, operation, target)
        return :refused unless change

        CommonGround.add!(messages.last, change) ? :ok : :full
      end
    end
  end
end

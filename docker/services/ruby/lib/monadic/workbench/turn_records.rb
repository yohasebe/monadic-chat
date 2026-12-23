# frozen_string_literal: true

require 'json'
require 'securerandom'
require 'set'
require_relative 'store'
require_relative 'area'
require_relative '../workspace/ledger'
require_relative '../workspace/ids'

module Monadic
  module Workbench
    # What the work screen held when a turn ended, kept so that the turn's
    # card can show it later: the user's turn ends when their message is
    # accepted, the reply's when it ends. One record per turn (its request
    # and who took it), a file of its own in the chat's workbench folder
    # (turns/<request>.<user|agent>.json), taken under the board's lock just
    # before its layers move, and deleted with the turn's message.
    #
    # A record: { 'request_id', 'by', 'at', 'items' (the desk: Now then
    # Latest, each as the page draws it, with the marks shown on it then,
    # and its Area; a record may also name a place under Latest, previous), 'put_away' (how many were put away),
    # and 'attention' (an Area name: for the user's turn the tab they had in
    # front as they sent, for the reply's the tab the AI's work brought
    # forward last), when there was one }.
    # A record kept before items had an area is read with each item's area
    # taken from how it was drawn; one without an attention has none.
    module TurnRecords
      DIRNAME = 'turns'
      BY = %w[user agent].freeze

      module_function

      def write(chat_id, request_id, by, record, store: Store.default)
        path = path_of(chat_id, request_id, by, store: store, make: true) or return nil
        # Written as the board's manifest is: whole, then put in place.
        disk = Monadic::Workspace::Ledger::Disk
        temp = File.join(File.dirname(path), ".#{File.basename(path)}.#{SecureRandom.hex(6)}")
        disk.create_exclusive(temp, JSON.generate(record.merge('request_id' => request_id, 'by' => by)))
        disk.replace(temp, path)
        path
      end

      # The record of the turn, or nil when none was kept.
      def read(chat_id, request_id, by, store: Store.default)
        path = path_of(chat_id, request_id, by, store: store) or return nil
        return nil unless File.file?(path) && !File.symlink?(path)

        data = JSON.parse(File.read(path))
        return nil unless data.is_a?(Hash)

        Area.fill!(data['items']) if data['items'].is_a?(Array)
        data.delete('attention') unless Area::TABS.include?(data['attention'])
        data
      rescue JSON::ParserError, SystemCallError
        nil
      end

      # The ids of the items the chat's turn records name (each item's id,
      # and the picture an open item's names), as a Set: what a turn's card
      # may still show. nil when a record cannot be read (nothing is then
      # taken as named by none).
      def references(chat_id, store: Store.default)
        dir = store.chat_subdir(chat_id, DIRNAME, make: false)
        return Set.new unless File.directory?(dir)

        Dir.children(dir).each_with_object(Set.new) do |name, ids|
          next if name.start_with?('.')

          request_id, by, ext = name.split('.', 3)
          record = ext == 'json' ? read(chat_id, request_id, by, store: store) : nil
          return nil unless record

          Array(record['items']).each do |item|
            next unless item.is_a?(Hash)

            ids << item['id'] if item['id'].is_a?(String)
            ids << item['picture'] if item['picture'].is_a?(String)
          end
        end
      rescue ArgumentError, SystemCallError
        nil
      end

      def delete(chat_id, request_id, by, store: Store.default)
        path = path_of(chat_id, request_id, by, store: store) or return
        File.delete(path) if File.file?(path)
      rescue SystemCallError
        nil
      end

      # The file of a turn's record, or nil for a request or a side that is
      # not one.
      def path_of(chat_id, request_id, by, store:, make: false)
        return nil unless BY.include?(by) && Monadic::Workspace::Ids.valid?(:request, request_id.to_s)

        File.join(store.chat_subdir(chat_id, DIRNAME, make: make), "#{request_id}.#{by}.json")
      rescue ArgumentError
        nil
      end
    end
  end
end

# frozen_string_literal: true

require_relative '../workspace/ids'

module Monadic
  module History
    # Which past chats a reply read, kept with its message: a reference to
    # each chat and the messages given of it, never its title or text (a
    # chat deleted later leaves nothing of itself here). Kept in memory
    # while the reply runs and given to its message once (take). A reading
    # is recorded before its text goes to the model: one that cannot be is
    # not given.
    module Readings
      KEY = 'history_readings'
      LIMIT = 10
      CLOSED_LIMIT = 1000

      @open = {}
      @closed = {}
      @lock = Mutex.new

      module_function

      # False when the reply has ended or holds LIMIT readings.
      def add(request_id, chat_id, reading, session: nil)
        record = clean([reading])&.first or return false
        @lock.synchronize do
          next false if request_id.nil? || @closed.key?(request_id)

          entry = (@open[request_id] ||= { chat_id: chat_id, session: session, records: [] })
          next false if entry[:records].size >= LIMIT

          entry[:records] << record
          true
        end
      end

      # The reply's records with its chat and session ({ chat_id:, session:,
      # records: }), once, or nil.
      def take(request_id)
        @lock.synchronize do
          next nil if @closed.key?(request_id)

          @closed[request_id] = true
          @closed.shift while @closed.size > CLOSED_LIMIT
          @open.delete(request_id)
        end
      end

      # Records as a message keeps them: a chat's id and the first and last
      # message given, at most LIMIT; nil when none is left.
      def clean(records)
        return nil unless records.is_a?(Array)

        kept = records.first(LIMIT).filter_map do |record|
          next unless record.is_a?(Hash)

          out = record.transform_keys(&:to_s).slice('chat_id', 'first', 'last')
          out if Monadic::Workspace::Ids.valid?(:chat, out['chat_id']) &&
                 %w[first last].all? { |k| out[k].is_a?(Integer) && out[k].positive? }
        end
        kept.empty? ? nil : kept
      end
    end
  end
end

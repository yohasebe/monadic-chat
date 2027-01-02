# frozen_string_literal: true

require_relative 'store'
require_relative '../utils/secret_redactor'
require_relative '../second_opinion/targets'
require_relative '../dsl/built_in_apps'
require_relative '../chat_origin'

module Monadic
  module History
    # What the AI is given of the user's past chats: a search (search) that
    # returns a few chats, each with a short piece of its text, and a
    # reading (read) of one a search returned in the same chat. There is no
    # list of the chats, and a chat that no search returned cannot be read.
    #
    # Given: the text of the user's and the AI's messages, with known keys
    # removed again. Never given: the chat asking, a chat with a word table,
    # and, to a model that is not local, a chat a local model answered in
    # (or one where that cannot be told).
    #
    # The numbers a search gives belong to the chat it was made in and are
    # kept in this process: a restart, a new chat or deleting the chat
    # forgets them. The words searched for, titles and texts are not logged.
    module Recall
      RESULTS = 5
      AROUND = 60
      MIN_LETTERS = 2
      QUERY_CHARS = 200
      WORDS = 8
      READ_CHARS = 8_000
      TITLE_CHARS = 80
      # Rows looked through for one search, and rows asked for at a time.
      SCAN = 200
      PAGE = 20
      CHATS = 1000
      # Searches, and readings, of one reply.
      PER_REPLY = 3
      REPLIES = 1000

      # The provider whose models run on the user's computer.
      LOCAL = 'ollama'

      Refused = Class.new(StandardError)

      @numbers = {}
      @used = {}
      @lock = Mutex.new

      module_function

      # The chats whose text has every word of query, the latest first, at
      # most RESULTS: [{ number:, title:, app:, date:, text: }]. local:
      # whether the model asking is local.
      def search(chat_id:, request_id:, query:, local:, store: Store.default)
        words = words_of(query)
        count!(request_id, :search)
        rows = matching(chat_id, words, local, store)
        rows.map do |row, payload|
          { number: number_of(chat_id, row['chat_id']), title: title_of(row), app: row['app_name'].to_s,
            date: row['last_activity_at'].to_s[0, 10], text: around(payload, words) }
        end
      end

      # The messages of the chat a search of chat_id gave number, from
      # message from (1 is the first), at most READ_CHARS characters:
      # { chat_id:, title:, date:, first:, last:, total:, messages: [{ role:, text:, stopped: }] }.
      def read(chat_id:, request_id:, number:, local:, from: 1, store: Store.default)
        past = @lock.synchronize { @numbers.dig(chat_id, :by_number, number.to_i) }
        raise Refused, 'no search in this chat gave that number; search first' unless past

        count!(request_id, :read)
        row = store.get(past)
        payload = row && row['payload']
        raise Refused, 'that chat is no longer in the history' unless payload
        raise Refused, 'that chat cannot be read here' unless given?(payload, local)

        texts = texts_of(payload)
        first = [from.to_i, 1].max
        raise Refused, "that chat has #{texts.size} messages" if first > texts.size

        given = take(texts.drop(first - 1))
        { chat_id: past, title: title_of(row), date: row['last_activity_at'].to_s[0, 10], first: first,
          last: first + given.size - 1, total: texts.size, messages: given }
      end

      # Forgets the numbers given in chat_id.
      def forget(chat_id)
        @lock.synchronize { @numbers.delete(chat_id) }
      end

      def clear!
        @lock.synchronize do
          @numbers.clear
          @used.clear
        end
      end

      # The words of a query, each with letters or digits; Refused when they
      # have fewer than MIN_LETTERS together, which would match anything.
      def words_of(query)
        words = query.to_s[0, QUERY_CHARS].split(/[[:space:]]+/).grep(/[[:alnum:]]/).uniq.first(WORDS)
        letters = words.join.scan(/[[:alnum:]]/).size
        raise Refused, 'give words to search for' if letters < MIN_LETTERS

        words
      end

      def matching(chat_id, words, local, store)
        found = []
        (0...SCAN).step(PAGE) do |offset|
          rows = store.list(limit: PAGE, offset: offset, query: words.max_by(&:length))
          rows.each do |row|
            next if row['chat_id'] == chat_id

            payload = store.get(row['chat_id'])&.fetch('payload', nil)
            next unless payload && given?(payload, local) && all_words?(row, payload, words)

            found << [row, payload]
            return found if found.size >= RESULTS
          end
          break if rows.size < PAGE
        end
        found
      end

      # Whether the chat was with a local model, or that cannot be told: its
      # app, or that of a message, answered or not, has Ollama as its
      # provider, or one that is not known. An app of the user's may have
      # been of another provider when the chat was kept.
      def local_chat?(payload)
        chat_app = payload.dig('parameters', 'app_name').to_s
        said = Array(payload['messages']).select { |m| m.is_a?(Hash) && %w[user assistant].include?(m['role']) }
        return false if said.empty?

        origin = Monadic::ChatOrigin.clean(payload['origin'])
        return true if origin && Monadic::ChatOrigin.recorded(origin) == LOCAL

        names = said.map { |m| m['app_name'].to_s.empty? ? chat_app : m['app_name'] }
        names.concat([chat_app, origin&.fetch('app'), *origin&.fetch('continued', nil)].compact.reject(&:empty?))
        names.uniq.any? { |name| [nil, LOCAL].include?(provider_of(name)) }
      end

      # The provider of an app that comes with Monadic Chat, or nil.
      def provider_of(app_name)
        MonadicDSL::BuiltInApps.include?(app_name) ? Monadic::SecondOpinion::Targets.own(app_name) : nil
      end

      # Whether a chat may be given to the model asking.
      def given?(payload, local)
        !payload.key?('word_table') && (local || !local_chat?(payload))
      end

      def all_words?(row, payload, words)
        text = [title_of(row), *texts_of(payload).reject { |m| m[:erased] }.map { |m| m[:text] }].join("\n").downcase
        words.all? { |word| text.include?(word.downcase) }
      end

      # The user's and the AI's messages with words: the text only.
      def texts_of(payload)
        Array(payload['messages']).filter_map do |m|
          next unless m.is_a?(Hash) && %w[user assistant].include?(m['role'])

          text = clean(m['text'])
          next if text.strip.empty?

          { role: m['role'], text: text, stopped: m['interrupted'] == true, erased: Monadic::Workspace::ErasedText.erased?(m) || nil }.compact
        end
      end

      def clean(text)
        Monadic::Utils::SecretRedactor.redact_values(text.to_s)
      end

      def title_of(row)
        title = [row['title_user'], row['heading_first']].map(&:to_s).find { |t| !t.strip.empty? }
        clean(title || '(untitled)').gsub(/\s+/, ' ')[0, TITLE_CHARS]
      end

      # The text around the first word found, on one line.
      def around(payload, words)
        texts_of(payload).each do |message|
          next if message[:erased]

          line = message[:text].gsub(/\s+/, ' ')
          at = words.filter_map { |word| line.downcase.index(word.downcase) }.min or next

          from = [at - AROUND, 0].max
          piece = line[from, AROUND * 2]
          return "#{'…' if from.positive?}#{piece}#{'…' if from + piece.length < line.length}"
        end
        ''
      end

      # Messages while they fit in READ_CHARS; one longer than that is cut.
      def take(texts)
        left = READ_CHARS
        texts.each_with_object([]) do |message, given|
          break given if given.any? && message[:text].length > left

          cut = message[:text].length > left
          given << message.merge(text: cut ? "#{message[:text][0, left]}… (cut)" : message[:text])
          left -= message[:text].length
          break given if left <= 0
        end
      end

      def number_of(chat_id, past)
        @lock.synchronize do
          held = @numbers.delete(chat_id) || { by_number: {}, by_chat: {} }
          @numbers[chat_id] = held
          @numbers.shift while @numbers.size > CHATS
          held[:by_chat][past] ||= (held[:by_chat].size + 1).tap { |n| held[:by_number][n] = past }
        end
      end

      # Counts a search or a reading of the reply request_id; Refused past
      # PER_REPLY of its kind.
      def count!(request_id, kind)
        raise Refused, 'the history can be used only while a message is answered' unless request_id

        @lock.synchronize do
          used = (@used[request_id] ||= Hash.new(0))
          @used.shift while @used.size > REPLIES
          raise Refused, "the history was used #{PER_REPLY} times for this already; answer with what you have" if used[kind] >= PER_REPLY

          used[kind] += 1
        end
      end
    end
  end
end

# frozen_string_literal: true

require_relative '../help'
require_relative '../workspace/request_context'

# Monadic Chat's manual for the AI, in every app whose desk allows it
# (`help`, Workbench::Desk): search_manual and read_manual_page read the
# installed Help index (the public documentation; nothing leaves the
# machine). Internal documents are never read, whatever DEBUG_MODE says.
#
# The limits are here, so every provider has them: passages and pages are
# cut to a number of characters, and a message gets at most
# SEARCHES_PER_TURN searches, a repeated query answered with a notice.
module MonadicSharedTools
  module Manual
    module_function

    DEFAULT_LIMIT = 5
    MAX_LIMIT = 8
    CHUNKS_PER_PAGE = 2
    RESULT_CHARS = 8_000
    PAGE_CHARS = 12_000
    SEARCHES_PER_TURN = 3
    # How far the end of a passage is looked for at the start of the next
    # (the index's passages overlap by about 500 characters).
    OVERLAP_CHARS = 800

    SITE = 'https://yohasebe.github.io/monadic-chat/#/'
    PAGE_PATH = %r{\A[A-Za-z0-9][A-Za-z0-9_\-/.]*\.md\z}

    TURN_KEY = :manual_searches
    # Where the user installs the help data: the desktop app's settings.
    ACTION = { label: 'Help Data', where: 'Settings > Actions' }.freeze

    # Runs the block with the installed index (HelpEmbeddings) and its state,
    # or returns how to install it when it cannot be searched. No exception
    # text reaches the model.
    def with_database
      Monadic::Help.installation.with_search { |db, state| yield db, state }
    rescue Monadic::Help::Installation::Unavailable => e
      state = e.status[:state]
      message = case state
                when 'installing'
                  'Help data is being installed. Help Data under Settings > Actions shows the progress.'
                when 'unavailable'
                  'The Help data service is unavailable. Check Help Data under Settings > Actions and try again.'
                else
                  'Help data is not ready. Install or reinstall it from Help Data under Settings > Actions.'
                end
      { error: message, code: 'help_database_unavailable', state: state, action: ACTION }
    rescue StandardError
      { error: 'Help search is unavailable. Help Data under Settings > Actions shows its status.',
        code: 'help_search_failed', action: ACTION }
    end

    # A notice in place of a search of query in the message being answered:
    # past SEARCHES_PER_TURN, or a query already searched (any case). nil
    # lets the search run, and counts it. The count belongs to the message
    # (its request id), so it starts again with the next one.
    def turn_refusal(session, query)
      return nil unless session.respond_to?(:[]) && session.respond_to?(:[]=)

      turn = Monadic::Workspace::RequestContext.current&.request_id
      record = session[TURN_KEY]
      record = session[TURN_KEY] = { turn: turn, count: 0, queries: [] } unless record.is_a?(Hash) && record[:turn] == turn
      record[:count] += 1
      key = query.to_s.strip.downcase
      repeated = !key.empty? && record[:queries].include?(key)
      record[:queries] << key unless key.empty? || repeated

      if record[:count] > SEARCHES_PER_TURN
        { results: [], notice: 'search_limit_reached',
          message: "The manual is searched at most #{SEARCHES_PER_TURN} times per message. Answer with what you found." }
      elsif repeated
        { results: [], notice: 'duplicate_query_skipped',
          message: 'This query was already searched for this message. Use those results.' }
      end
    end

    # The address of a page of the manual on the documentation site, or nil.
    def url_for(path)
      path = path.to_s
      return nil unless path.match?(PAGE_PATH) && !path.include?('..')
      return SITE if path.casecmp?('README.md')

      SITE + path.delete_suffix('.md')
    end

    # The passages of rows (HelpEmbeddings rows, nearest first): at most
    # CHUNKS_PER_PAGE of a page, at most limit pages, RESULT_CHARS in all.
    def passages(rows, limit)
      pages = {}
      rows.each do |row|
        path = row[:file_path].to_s
        next if path.empty?

        page = pages[path] ||= []
        page << row if page.length < CHUNKS_PER_PAGE
      end
      left = RESULT_CHARS
      results = []
      pages.first(limit).each do |path, chunks|
        chunks.each do |row|
          return results if left <= 0

          text = row[:text].to_s[0, left]
          left -= text.length
          results << { title: row[:title], path: path, url: url_for(path), heading: row[:heading], text: text }
        end
      end
      results
    end

    # The text of a page from its passages in order, without the part each
    # passage repeats of the one before.
    def joined(texts)
      texts.each_with_object(+'') do |text, page|
        text = text.to_s
        if page.empty?
          page << text
          next
        end
        overlap = [OVERLAP_CHARS, page.length, text.length].min.downto(1).find { |n| page.end_with?(text[0, n]) } || 0
        page << (overlap.positive? ? text[overlap..] : "\n\n#{text}")
      end
    end

    module Tools
      # Passages of the manual about query, with each page's path and link.
      def search_manual(query:, limit: DEFAULT_LIMIT, session: nil)
        query = query.to_s.strip
        return { error: 'Give a query to search the manual for.' } if query.empty?

        refusal = Manual.turn_refusal(session || @session, query)
        return refusal if refusal

        limit = limit.to_i
        limit = DEFAULT_LIMIT if limit <= 0
        limit = [limit, MAX_LIMIT].min
        Manual.with_database do |db, state|
          rows = db.find_closest_text_multi(query, chunks_per_result: CHUNKS_PER_PAGE, top_n: limit,
                                                   include_internal: false)
          { results: Manual.passages(rows, limit), index: state || 'installed' }
        end
      end

      # A page of the manual, PAGE_CHARS characters from offset. path must be
      # a page's path exactly as the index holds it.
      def read_manual_page(path:, offset: 0, session: nil)
        path = path.to_s
        offset = [offset.to_i, 0].max
        Manual.with_database do |db, _state|
          doc = db.list_titles(include_internal: false).find { |entry| entry[:file_path] == path }
          next { error: 'This page is not in the manual. Use a path that search_manual returned.' } unless doc

          text = Manual.joined(db.get_text_snippets(doc[:doc_id], include_internal: false).map { |s| s[:text] })
          part = text[offset, PAGE_CHARS].to_s
          next_offset = offset + part.length
          { title: doc[:title], path: path, url: Manual.url_for(path), text: part,
            next_offset: next_offset < text.length ? next_offset : nil }
        end
      end
    end
  end
end

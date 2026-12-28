# frozen_string_literal: true

require 'json'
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

    # A notice in place of a search of query in the message being answered: a
    # query it has the results of (any case), or past SEARCHES_PER_TURN. nil
    # lets the search run, and counts it. The count belongs to the message
    # (its request id), so it starts again with the next one.
    def turn_refusal(session, query)
      return nil unless session.respond_to?(:[]) && session.respond_to?(:[]=)

      turn = Monadic::Workspace::RequestContext.current&.request_id
      record = session[TURN_KEY]
      record = session[TURN_KEY] = { turn: turn, searches: 0, queries: [] } unless record.is_a?(Hash) && record[:turn] == turn

      if record[:queries].include?(query_key(query))
        { results: [], notice: 'duplicate_query_skipped',
          message: 'This query was already searched for this message. Use those results.' }
      elsif record[:searches] >= SEARCHES_PER_TURN
        { results: [], notice: 'search_limit_reached',
          message: "The manual is searched at most #{SEARCHES_PER_TURN} times per message. Answer with what you found." }
      else
        record[:searches] += 1
        nil
      end
    end

    # query has its results in this message.
    def searched(session, query)
      record = session[TURN_KEY] if session.respond_to?(:[])
      record[:queries] << query_key(query) if record.is_a?(Hash)
    end

    def query_key(query)
      query.to_s.strip.downcase
    end

    # The address of a page of the manual on the documentation site, at the
    # heading named by anchor when it has one, or nil.
    def url_for(path, anchor = nil)
      path = path.to_s
      return nil unless path.match?(PAGE_PATH) && !path.include?('..')

      page = case path
             when 'README.md' then ''
             when 'CHANGELOG.md' then 'changelog'
             else path.delete_suffix('.md')
             end
      anchor.to_s.match?(/\A[\w-]+\z/) ? "#{SITE}#{page}?id=#{anchor}" : SITE + page
    end

    # The passages of rows (HelpEmbeddings rows, nearest first): at most
    # limit pages and RESULT_CHARS characters. Each page's nearest passage
    # comes before the second ones (CHUNKS_PER_PAGE), so that one long page
    # does not take the room of the others. offset is where the passage
    # begins in the page, for read_manual_page.
    def passages(rows, limit)
      pages = rows.reject { |row| row[:file_path].to_s.empty? }.group_by { |row| row[:file_path].to_s }.first(limit)
      ranked = (0...CHUNKS_PER_PAGE).flat_map { |rank| pages.filter_map { |_, chunks| chunks[rank] } }
      left = RESULT_CHARS
      ranked.each_with_object([]) do |row, results|
        break results if left <= 0

        path = row[:file_path].to_s
        text = row[:text].to_s[0, left]
        left -= text.length
        results << { title: row[:title], path: path, url: url_for(path, anchor_of(row)), heading: row[:heading],
                     offset: offset_of(row), text: text }.compact
      end
    end

    def offset_of(row)
      metadata = row[:metadata]
      metadata['offset'] if metadata.is_a?(Hash)
    end

    def anchor_of(row)
      metadata = row[:metadata]
      metadata['anchor'] if metadata.is_a?(Hash)
    end

    # The text of a page from its passages in order, without the part each
    # passage repeats of the one before. The index says how long that part
    # is; in an index made before it did, it is looked for.
    def page_text(snippets)
      return joined(snippets.map { |s| s[:text] }) unless snippets.all? { |s| s[:metadata].is_a?(Hash) && s[:metadata]['offset'] }

      snippets.each_with_object(+'') do |snippet, page|
        overlap = snippet[:metadata]['overlap']
        page << "\n\n" if overlap.nil? && !page.empty?
        page << snippet[:text].to_s[overlap.to_i..]
      end
    end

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

    # The names of the interface in its other languages (made by
    # scripts/build_interface_names.mjs from the app's own translations):
    # { language => { English name => name } }.
    def interface_names
      @interface_names ||= JSON.parse(File.read(File.expand_path('../help/interface_names.json', __dir__), encoding: 'UTF-8'))
    end

    # The names in texts as the user's interface shows them, for a result:
    # the manual is in English, and so are the names in it.
    def names_for(texts, session)
      parameters = session[:parameters] if session.respond_to?(:[])
      names = interface_names[(parameters['ui_language'] || parameters[:ui_language]).to_s] if parameters.respond_to?(:[])
      return {} unless names

      written = texts.flat_map { |text| text.to_s.scan(/`([^`\n]+)`|\*\*([^*\n]+)\*\*/).flatten.compact }
                     .flat_map { |name| name.split(/\s*[>→]\s*/).map(&:strip) }.uniq
      shown = names.slice(*written)
      shown.empty? ? {} : { interface_names: shown }
    end

    module Tools
      # Passages of the manual about query, with each page's path and link.
      def search_manual(query:, limit: DEFAULT_LIMIT, session: nil)
        query = query.to_s.strip
        return { error: 'Give a query to search the manual for.' } if query.empty?

        session ||= @session
        refusal = Manual.turn_refusal(session, query)
        return refusal if refusal

        limit = limit.to_i
        limit = DEFAULT_LIMIT if limit <= 0
        limit = [limit, MAX_LIMIT].min
        Manual.with_database do |db, state|
          rows = db.find_closest_text_multi(query, chunks_per_result: CHUNKS_PER_PAGE, top_n: limit,
                                                   include_internal: false)
          Manual.searched(session, query)
          results = Manual.passages(rows, limit)
          { results: results, index: state || 'installed' }.merge(Manual.names_for(results.map { |r| r[:text] }, session))
        end
      end

      # A page of the manual, PAGE_CHARS characters from offset. path must be
      # a page's path exactly as the index holds it.
      def read_manual_page(path:, offset: 0, session: nil)
        session ||= @session
        path = path.to_s
        offset = [offset.to_i, 0].max
        Manual.with_database do |db, _state|
          doc = db.list_titles(include_internal: false).find { |entry| entry[:file_path] == path }
          next { error: 'This page is not in the manual. Use a path that search_manual returned.' } unless doc

          text = Manual.page_text(db.get_text_snippets(doc[:doc_id], include_internal: false))
          part = text[offset, PAGE_CHARS].to_s
          next_offset = offset + part.length
          { title: doc[:title], path: path, url: Manual.url_for(path), text: part,
            next_offset: next_offset < text.length ? next_offset : nil }.merge(Manual.names_for([part], session))
        end
      end
    end
  end
end

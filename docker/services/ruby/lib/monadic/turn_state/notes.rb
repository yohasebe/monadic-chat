# frozen_string_literal: true

require_relative '../turn_state'
require_relative '../workbench/document'
require_relative '../workbench/board'
require_relative '../workbench/channel'
require_relative '../workbench/outputs'
require_relative '../workspace/folders'
require_relative '../utils/shared_path_guard'

module Monadic
  module TurnState
    # An app's state as a page on the work screen (a story's notes: its
    # plot, its characters): made by the server from the state the
    # conversation leaves, never written by the model, and made again when
    # a reply changes the state or a turn is deleted. Each part says the
    # turn that changed it last.
    #
    # An app shows its state so by declaring it (the app's private
    # state_notes):
    #   { title:, key:, values: { field => label }, desk: true or nothing,
    #     lists: { collection => { label:, name: field, fields: { field => label } } } }
    # (key and values: the fields of one value, for an app that has them;
    # lists: its collections of items, in the order they were added)
    # and may add lines made from other things (its private
    # state_notes_extra(session): { label => text }), and a line the page
    # begins with (its private state_notes_lead(session): Markdown).
    # The page ends with the files the chat's replies made, whatever the
    # app.
    #
    # An app made of several parts that declare a page (its own tools, and
    # the groups it imports) has a page for each; the files the replies made
    # are listed on the first.
    module Notes
      DIRNAME = 'notes'

      module_function

      # Makes the page of the session's app again, in the chat's folder (the
      # model reads it there). An app whose declaration says desk: true has
      # it put on the work screen when it is not there yet (show: after a
      # reply, or when the chat is resumed or read from a file), selected
      # for tab; for any other app, a page the user put there is only drawn
      # again. The chat's folder is made for a page to write. Returns its
      # path, or nil. Nothing for a tainted chat (Privacy::Taint): it keeps
      # no files.
      def refresh(session, show: false, tab: nil)
        app = declaring_app(session)
        return nil unless app
        return nil unless Monadic::Utils::Privacy::Taint.allows?(session, :files)

        pages(app).each_with_index.filter_map do |(part, declaration), index|
          refresh_page(session, app, part, declaration, show: show, tab: tab, files: index.zero?)
        end.first
      end

      # The parts of the app that declare a page, each with its declaration.
      def pages(app)
        TurnState.declarations(app, :state_notes).select { |_, declaration| declaration.is_a?(Hash) }
      end

      def refresh_page(session, app, part, declaration, show:, tab:, files:)
        text = render(session, declaration, app, part: part, files: files)
        folder = text ? Monadic::Workspace::Folders.ensure!(session, app_name: TurnState.app_of(session)) : Monadic::Workspace::Folders.lookup(session)
        return nil unless folder && folder[:status] == :ready

        path = page_path(folder, declaration)
        chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
        unless text
          Monadic::Workbench::Document.remove(path)
          Monadic::Workbench::Document.drop(chat_id, [path])
          return nil
        end

        write(path, text)
        if declaration[:desk]
          put_on_screen(chat_id, path, show, { actor: :assistant, tab: tab, generation: session[:_ws_generation] })
        else
          redraw(chat_id, path)
        end
        path
      rescue ArgumentError, Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError => e
        Monadic::Utils::ExtraLogger.log { "[TurnState::Notes] not made: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
        nil
      end

      # The first page of the session's app that is there now: its path, or nil.
      def current(session)
        existing(session).first&.last
      end

      # The pages of the session's app that are there now: [[part, path], ...].
      def existing(session)
        app = declaring_app(session)
        folder = app && Monadic::Workspace::Folders.lookup(session)
        return [] unless folder && folder[:status] == :ready

        pages(app).filter_map do |part, declaration|
          path = page_path(folder, declaration)
          [part, path] if Monadic::Workspace::Folders.real_path(path)
        end
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
        []
      end

      def page_path(folder, declaration)
        File.join(folder[:relative_dir], DIRNAME, "#{Monadic::Workbench::Document.slug(declaration[:title], 60)}.md")
      end

      # The app the session is in, when it declares its notes.
      def declaring_app(session)
        return nil unless session.respond_to?(:[])

        name = TurnState.app_of(session)
        app = defined?(APPS) ? APPS[name] : nil
        app.respond_to?(:state_notes, true) && !pages(app).empty? ? app : nil
      end

      # The page in Markdown, or nil when the state holds nothing to show.
      def render(session, declaration, app = nil, part: nil, files: true)
        turns = turn_numbers(session)
        parts = []
        value = declaration[:key] ? TurnState.value(session, declaration[:key].to_s) : { found: false }
        data = value[:found] && value[:data].is_a?(Hash) ? value[:data] : {}
        lines = (declaration[:values] || {}).filter_map do |field, label|
          text = data[field.to_s]
          "- **#{label}**: #{inline(text)}" unless blank?(text)
        end
        lists = (declaration[:lists] || {}).filter_map do |collection, list|
          items = TurnState.items(session, collection.to_s)
          next if items.empty?

          body = items.map { |item| entry(item, list, turns) }.join("\n\n")
          section(list[:label] || collection.to_s, nil, body)
        end
        # Lines made from other things are shown with the state, never alone.
        return nil if lines.empty? && lists.empty?

        extra = TurnState.declaration(app, part, :state_notes_extra, session)
        (extra || {}).each { |label, text| lines << "- **#{label}**: #{inline(text)}" unless blank?(text) }
        parts << section('Settings', turns[value[:by]], lines.join("\n")) unless lines.empty?
        parts.concat(lists)

        made = files ? files_made(session) : []
        parts << section('Files made in this chat', nil, made.join("\n")) unless made.empty?

        lead = TurnState.declaration(app, part, :state_notes_lead, session)
        parts.unshift(lead) unless blank?(lead)

        "# #{declaration[:title]}\n\n#{parts.join("\n\n")}\n"
      end

      # The files the chat's replies made that are there now (a plot, a
      # document, a diagram), each by its name and the turn that made it:
      # they are on the work screen beside this page.
      def files_made(session)
        Monadic::Workbench::Outputs.in_chat(session).map do |file|
          "- `#{File.basename(file[:path])}` (turn #{file[:turn]})"
        end
      end

      def section(label, turn, body)
        changed = turn ? " (turn #{turn})" : ''
        "## #{label}#{changed}\n\n#{body}"
      end

      # An entry of a list: a line, or, for a list that declares the
      # entry's name or fields, a heading with its fields under it.
      def entry(item, list, turns)
        data = item[:data]
        turn = turns[item[:by]]
        unless data.is_a?(Hash) && (list[:name] || list[:fields])
          return "- #{inline(line(data))}#{turn ? " (turn #{turn})" : ''}"
        end

        name = data[list[:name].to_s] || data.values.first
        heading = "### #{inline(name)}#{turn ? " (turn #{turn})" : ''}"
        fields = (list[:fields] || {}).filter_map do |field, label|
          text = data[field.to_s]
          "- **#{label}**: #{inline(text)}" unless blank?(text)
        end
        ([heading] + fields).join("\n")
      end

      # An entry as one line: its text, or its values in the order given.
      def line(data)
        return data unless data.is_a?(Hash)

        data.values.reject { |value| blank?(value) }.map { |value| value.is_a?(String) ? value.strip : value.to_json }.join(' — ')
      end

      # The number of each reply among the chat's replies, by its mid.
      def turn_numbers(session)
        turn = 0
        Array(session[:messages]).each_with_object({}) do |message, out|
          next unless message.is_a?(Hash) && message['role'] == 'assistant'

          out[message['mid']] = (turn += 1)
        end
      end

      # A value as text on one line: what a model wrote is shown as written,
      # never as a link, an image, emphasis or markup.
      def inline(value)
        text = value.is_a?(String) ? value : JSON.generate(value)
        text.gsub(/\s*\n\s*/, ' ').strip.gsub(/[\\`*_\[\]<>!|~]/) { |c| "\\#{c}" }
      end

      def blank?(value)
        value.nil? || (value.respond_to?(:empty?) && value.empty?)
      end

      def write(path, text)
        root = File.realpath(Monadic::Utils::Environment.data_path)
        full = File.join(root, path)
        return if Monadic::Workspace::Folders.real_path(path) && File.read(full, encoding: 'UTF-8') == text

        Monadic::Utils::SharedPathGuard.mkdir_p!(File.dirname(full), strict: true)
        Monadic::Utils::SharedPathGuard.write_file!(full, text, mode: 'w', replace: true, strict: true)
      end

      # Read again where the work screen shows it; put there when asked,
      # for origin's tab to select. A page already there is selected only
      # for a tab that shows nothing (a page loaded again): what the user
      # is looking at stays. show: :quiet does the same for a new page (the
      # notes kept after a reply), and the page shows it only where nothing
      # is shown (Board#offer).
      def put_on_screen(chat_id, path, show, origin)
        board = chat_id && (show ? Monadic::Workbench::Board.for(chat_id) : Monadic::Workbench::Board.existing(chat_id))
        return unless board

        tab = origin[:tab]
        generation = origin[:generation]
        if (item = board.snapshot[:items].find { |found| found[:path] == path })
          Monadic::Workbench::Document.refresh(chat_id, [path])
        elsif show
          added = origin.merge(show == :quiet ? { tab: nil, generation: nil } : {})
          item, = board.add_file(path: path, origin: added, epoch: Monadic::Workspace::Chats.epoch(chat_id), wait: 0)
          Monadic::Workbench::Channel.changed(chat_id)
          return unless show == :quiet
        end
        return unless show && item && tab

        offered = board.offer(tab: tab, generation: generation, item_id: item[:id] || item['id'], quiet: show == :quiet)
        Monadic::Workbench::Channel.changed(chat_id) if offered
      rescue Monadic::Workbench::Board::Refused, Monadic::Workbench::FileItem::Busy
        nil
      end

      # Drawn again where the work screen shows it (the user put it there).
      def redraw(chat_id, path)
        board = chat_id && Monadic::Workbench::Board.existing(chat_id)
        return unless board && board.snapshot[:items].any? { |found| found[:path] == path }

        Monadic::Workbench::Document.refresh(chat_id, [path])
      end
    end
  end
end

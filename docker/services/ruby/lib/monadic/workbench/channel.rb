# frozen_string_literal: true

require 'base64'
require 'json'
require_relative 'area'
require_relative 'board'
require_relative 'turn_records'
require_relative 'drawings'
require_relative 'approvals'
require_relative 'view_tokens'
require_relative 'artifact'
require_relative 'asset_server'
require_relative 'offer'
require_relative 'picture'
require_relative 'sent'
require_relative 'terminal'
require_relative '../workspace/chats'
require_relative '../workspace/ids'
require_relative '../workspace/attachments'
require_relative '../workspace/ledger'
require_relative '../workspace/shared_folder_preview'
require_relative '../library/entry_text'
require_relative '../turn_state/keeper'

module Monadic
  module Workbench
    # What the main socket does for the workbench: the view a tab's page is
    # sent (the board with this connection's tokens and what the tab has
    # selected), the user's removal of an item from the board
    # (WORKBENCH_ACTION), a file of the shared folder the user opens on it
    # (WORKBENCH_OPEN), the item the tab selects (WORKBENCH_SELECT), and an
    # address to save a copy of an image elsewhere (WORKBENCH_DOWNLOAD). A tab's connection
    # calls these with its own session, tab id and generation; nothing here
    # trusts what the page says about the chat, the epoch or the image: the
    # server's token and the ledger hold them.
    module Channel
      # The reasons the page tells apart, for the board's refusals.
      REFUSALS = { Board::BUSY => 'replying', Board::FULL => 'now_full', Board::WHITEBOARD_USED => 'whiteboard_used', Board::URL_USED => 'url_used',
                   Board::WHITEBOARD_OPEN => 'whiteboard_open', Board::FROZEN => 'whiteboard_frozen',
                   Board::LEFT_DRAWER => 'left_drawer' }.freeze

      module_function

      # The message for the tab's page: the board's snapshot, a token for
      # each image (to remove it, on this connection), and an address for
      # each image whose file is the one recorded. A chat without a board
      # gets an empty one; initial (a connection's first view) marks the view
      # so: what it shows is not new to the user. live
      # gives the generation of the connection a tab has now: a connection a
      # newer one replaced is sent nothing.
      def view(session, tab:, generation:, live:, initial: false)
        return nil unless live.call(tab) == generation

        chat_id = chat_id_of(session) or return nil
        board = Board.existing(chat_id)
        # A chat without a board gets an empty one (no board is made for
        # it). A connection's first view says so too: a page that still
        # shows another chat's board (the app restarted and this tab's chat
        # is new) lets it go.
        unless board
          return { 'type' => 'workbench', 'board' => empty_board(chat_id), 'approvals' => {}, 'assets' => {},
                   'renders' => {}, 'backgrounds' => {}, 'subtitles' => {}, 'selected' => nil,
                   'terminal' => Terminal.view(session, chat_id, tab: tab, generation: generation), 'initial' => initial }.compact
        end

        # The selection is read before the items: an item it names was on
        # the board then, so the items read after hold it unless it was
        # removed meanwhile.
        selected, serial, quiet = board.selection_with_quiet(tab: tab, generation: generation)
        snapshot = board.snapshot
        approvals = {}
        assets = {}
        renders = {}
        backgrounds = {}
        subtitles = {}
        snapshot[:items].each do |item|
          next unless item[:version]

          binding = { tab: tab, generation: generation, chat_id: chat_id, epoch: snapshot[:epoch] }
          approvals[item[:id]] = Approvals.issue(**binding, item_id: item[:id], sha256: item[:version])
          addresses!(item, binding, assets: assets, renders: renders, backgrounds: backgrounds, subtitles: subtitles)
        end
        # The tab the AI's work brought forward, never in a connection's
        # first view (a reload or a reconnect brings nothing forward).
        focus = initial ? nil : board.focus_for(tab: tab, generation: generation)
        { 'type' => 'workbench', 'board' => snapshot, 'approvals' => approvals, 'assets' => assets,
          'renders' => renders, 'backgrounds' => backgrounds, 'subtitles' => subtitles, 'selected' => selected, 'selection_serial' => serial, 'selection_quiet' => quiet || nil,
          'focus' => focus, 'terminal' => Terminal.view(session, chat_id, tab: tab, generation: generation), 'initial' => initial }.compact
      end

      # The addresses the page shows item (a board's, as the snapshot gives
      # it) from, for binding: its asset, its whole text to render, and the
      # picture under a whiteboard, and the subtitles of a video (subtitles:
      # nil leaves them out). None for a file the work screen only holds, or
      # one that cannot be shown.
      def addresses!(item, binding, assets:, renders:, backgrounds:, subtitles: nil)
        return if item[:status] != 'ok' || !item[:sha256] || item[:preview] == 'file'

        source = %w[file library].include?(item[:kind]) ? { item_id: item[:id] } : { artifact_id: item[:artifact_id] }
        assets[item[:id]] = AssetServer::PREFIX + ViewTokens.issue(**binding, **source, sha256: item[:sha256])
        # The picture under a whiteboard (served only for one drawn on one).
        if item[:render] == 'whiteboard'
          backgrounds[item[:id]] = AssetServer::PREFIX + ViewTokens.issue(**binding, **source, sha256: item[:sha256],
                                                                                            purpose: :background)
        end
        if subtitles && item[:subtitles]
          subtitles[item[:id]] = AssetServer::PREFIX + ViewTokens.issue(**binding, **source, sha256: item[:sha256],
                                                                                          purpose: :subtitles)
        end
        return unless item[:render] && item[:size].to_i <= Monadic::Workspace::SharedFolderPreview::RENDER_LIMIT

        renders[item[:id]] = AssetServer::PREFIX + ViewTokens.issue(**binding, **source, sha256: item[:sha256],
                                                                                       purpose: :render)
      end

      # The work screen as the turn of the message mid left it (TurnRecords),
      # for this tab, naming its chat (chat_id): 'status' ok, none (no
      # record was kept for the turn) or not_found (no such message); 'by'
      # (user or agent); 'items' as the
      # turn had them, each with 'now': same (on the board at that version),
      # changed or gone; and addresses for the items still the same (served
      # as they are now, which is how they were), or for an open item, of
      # the picture the turn left of it; with them, the pictures of the
      # browser the turn left that no item of its record names, and those
      # the user's message of the turn was sent with (turn_pictures,
      # sent_pictures: the Browser tab shows them); 'front', the tab shown
      # first (the turn's 'attention' when its record has one, else its
      # question's, else the Browser tab when pictures were sent, else
      # front_area). A view only: nothing is selected or approved.
      def turn_view(session, mid:, tab:, generation:, live:)
        return nil unless live.call(tab) == generation

        chat_id = chat_id_of(session) or return nil
        out = { 'type' => 'workbench_turn_view', 'mid' => mid, 'chat_id' => chat_id }
        message = Array(session[:messages]).find { |m| m.is_a?(Hash) && m['mid'] == mid }
        return out.merge('status' => 'not_found') unless message

        request_id, by = message['role'] == 'user' ? [message['request_id'], 'user'] : [message['reply_to'], 'agent']
        terminal = Terminal.past(session, mid)
        out['terminal'] = terminal if terminal
        record = request_id && TurnRecords.read(chat_id, request_id, by)
        if !record && terminal && (terminal['runs'].any? || terminal['omitted'].positive?)
          return out.merge('status' => 'ok', 'by' => by, 'front' => 'terminal', 'items' => [])
        end
        return out.merge('status' => 'none', 'by' => by) unless record

        board = Board.existing(chat_id)
        now = board ? board.snapshot[:items].to_h { |item| [item[:id], item] } : {}
        binding = { tab: tab, generation: generation, chat_id: chat_id, epoch: Monadic::Workspace::Chats.epoch(chat_id) }
        assets = {}
        renders = {}
        backgrounds = {}
        items = Array(record['items']).filter_map do |item|
          next unless item.is_a?(Hash)
          # A turn's copy of the open whiteboard, or picture of the open
          # browser, is shown only as its own turn's board or browser.
          next if item['turn_copy'] || now.dig(item['id'], :turn_copy)

          # The open whiteboard is shown by the picture of the board as the
          # turn had it: the copy the turn left of it, or else a state kept
          # of the same version, while that is an image on the board. With
          # none, the board is drawn from its file while it is still at that
          # version (below).
          if item['render'] == 'whiteboard' && item['place'] == 'current' && !item['frozen'] && board
            copy = now[board.turn_board_copy(item) || board.whiteboard_state_of(item['version'])]
            if copy && copy[:status] == 'ok' && copy[:preview] == 'image'
              addresses!(copy, binding, assets: assets, renders: renders, backgrounds: backgrounds)
              if (url = assets.delete(copy[:id]))
                assets[item['id']] = url
                next item.merge('now' => 'same', 'preview' => 'image')
              end
            end
          end

          # An open browser the turn was about is shown by the picture the
          # turn left of it, while that is an image on the board.
          picture = item['picture'] && now[board ? board.repeated(item['picture']) : item['picture']]
          if picture && picture[:status] == 'ok' && picture[:preview] == 'image'
            addresses!(picture, binding, assets: assets, renders: renders, backgrounds: backgrounds)
            if (url = assets.delete(picture[:id]))
              assets[item['id']] = url
              next item.merge('now' => 'same', 'preview' => 'image')
            end
          end

          current = now[item['id']]
          state = if current.nil? then 'gone'
                  elsif current[:version] == item['version'] then 'same'
                  else 'changed'
                  end
          addresses!(current, binding, assets: assets, renders: renders, backgrounds: backgrounds) if state == 'same'
          drawn = drawing_then(chat_id, item)
          item.merge('now' => state).merge(drawn ? { 'drawing' => drawn } : {})
        end
        named = Array(record['items']).filter_map { |item| item['picture'] if item.is_a?(Hash) }
        named += named.map { |id| board.repeated(id) } if board
        items += turn_pictures(board, now, request_id, by, named, binding, assets) if board
        # A reply shows too the pictures its question was sent with (what it
        # answered), and comes first in the tab its question had in front
        # when its own work brought none forward.
        question, asked = by == 'user' ? [message, record] : question_of(session, chat_id, request_id)
        sent = question ? sent_pictures(chat_id, question, asked || record, now, assets) : []
        items += sent
        attention = record['attention']
        front = attention || asked&.dig('attention') || (sent.empty? ? front_area(items) : Area::BROWSER)
        out.merge('status' => 'ok', 'by' => by, 'at' => record['at'], 'items' => items, 'put_away' => record['put_away'],
                  'assets' => assets, 'renders' => renders, 'backgrounds' => backgrounds,
                  'front' => front).merge(attention ? { 'attention' => attention } : {})
      end

      # The user's message of request_id and its turn's record (nil when
      # none was kept).
      def question_of(session, chat_id, request_id)
        question = Array(session[:messages]).find { |m| m.is_a?(Hash) && m['role'] == 'user' && m['request_id'] == request_id }
        return [nil, nil] unless question

        [question, TurnRecords.read(chat_id, request_id, 'user')]
      end

      # The pictures of the browser the turn of by (request_id) left that its
      # record does not name (named), while each is an image on the board:
      # each as the browser then, with its address.
      def turn_pictures(board, now, request_id, by, named, binding, assets)
        (board.turn_pictures(request_id, by) - named).filter_map do |id|
          picture = now[id]
          next unless picture && picture[:status] == 'ok' && picture[:preview] == 'image'

          addresses!(picture, binding, assets: assets, renders: {}, backgrounds: {})
          next unless assets[id]

          { 'id' => id, 'kind' => 'browser', 'area' => Area::BROWSER, 'place' => 'current', 'by' => picture[:by],
            'preview' => 'image', 'now' => 'same', 'name' => picture[:name] }.compact
        end
      end

      # The pictures of the browser the user's message was sent with
      # (Picture.references_of: a picture taken of an item whose Area, as
      # the board or the turn's record has it, is the browser's, or that
      # says it shows the browser), each as an image of its own (sent:
      # true; now: gone when it can no longer be read). A file's is shown
      # on its item, with the marks it had.
      def sent_pictures(chat_id, message, record, now, assets)
        recorded = Array(record['items']).select { |item| item.is_a?(Hash) }.to_h { |item| [item['id'], item] }
        Picture.references_of(message).filter_map do |ref|
          next unless sent_area(ref, now[ref['item_id']] || recorded[ref['item_id']]) == Area::BROWSER

          id = "sent_#{ref['id']}"
          sent = { 'id' => id, 'kind' => 'image', 'area' => Area::BROWSER, 'place' => 'current', 'by' => 'user', 'sent' => true }
          # One that can no longer be read is listed as sent, without it.
          bytes = Sent.picture_bytes(chat_id, ref) or next sent.merge('now' => 'gone')
          assets[id] = "data:image/png;base64,#{Base64.strict_encode64(bytes)}"
          sent.merge('preview' => 'image', 'now' => 'same')
        end
      end

      def sent_area(ref, item)
        area = item && (item[:area] || item['area'])
        return area if Area::NAMES.include?(area)

        ref['kind'] == 'browser' || ref['version'].to_s.start_with?('browser:', 'page:') ? Area::BROWSER : Area::FILES
      end

      # The tab a turn's desk is shown in first when its record names no
      # attention: the first Area (in their order) that holds one of its
      # items, else Files.
      def front_area(items)
        Area::NAMES.find { |area| items.any? { |item| item['area'] == area } } || Area::FILES
      end

      # The drawer of an area of the chat's board (obj['area']: whiteboard or
      # browser) as Board#drawer lists it, for this tab while it is the
      # tab's connection; the page shows each entry by the item of the
      # board view it names, a whiteboard state by the message of the turn
      # that left it (mid, while that message is in the conversation). No
      # full address is in it.
      def drawer(obj, session, tab:, generation:, live:)
        area = Board::DRAWERS.find { |name| name == obj['area'] }
        out = { 'type' => 'workbench_drawer', 'area' => area }
        return out.merge('status' => 'refused', 'reason' => 'not_allowed') unless area && live.call(tab) == generation

        chat_id = chat_id_of(session)
        board = Monadic::Workspace::Ids.valid?(:chat, chat_id) && Board.existing(chat_id)
        entries = board ? board.drawer(area) : []
        entries.each { |entry| turn_message!(entry, session) }
        out.merge('status' => 'ok', 'entries' => entries)
      end

      # The entry's turn (its request, and who took it) as the mid of the
      # message whose card shows that turn: the user's message of the
      # request, or the reply to it.
      def turn_message!(entry, session)
        turn = entry.delete('turn')
        return unless turn.is_a?(Hash) && turn['request_id']

        role, key = turn['by'] == 'user' ? %w[user request_id] : %w[assistant reply_to]
        message = Array(session[:messages]).find { |m| m.is_a?(Hash) && m['role'] == role && m[key] == turn['request_id'] }
        entry['mid'] = message['mid'] if message && message['mid'].is_a?(String)
      end

      # What was drawn on an item at a turn (its record's digests), with the
      # shapes kept for them: { 'digests', 'shapes' }, or nil.
      def drawing_then(chat_id, item)
        digests = Array(item.dig('drawing', 'digests')).grep(String)
        return nil if digests.empty?

        { 'digests' => digests, 'shapes' => digests.flat_map { |digest| Drawings.read(chat_id, digest) || [] } }
      end

      # The user's removal of an image from the board, sent with the token
      # this connection was given for it, while it is still the tab's
      # connection (live, as for view). The file stays in the shared folder.
      # Returns the result for the page.
      def act(obj, session, tab:, generation:, live:)
        operation_id = obj['operation_id']
        return refusal(operation_id, 'not_allowed') unless live.call(tab) == generation

        grant = Approvals.grant(obj['token'], tab: tab, generation: generation)
        chat_id = chat_id_of(session)
        # The epoch is checked by the board, with the operation.
        return refusal(operation_id, 'not_allowed') unless grant && grant.chat_id == chat_id && grant.item_id == obj['item_id']

        board = Board.for(chat_id)
        before = board.item(grant.item_id)
        instance = before&.dig('browser', 'instance')
        status, operation = board.accept(item_id: grant.item_id, action: obj['action'], operation_id: operation_id,
                                         epoch: grant.epoch, sha256: grant.sha256)
        # An open browser put away is closed (off the socket's thread: it
        # waits for the browser's tools), that browser only.
        if instance && status == :accepted && operation['state'] == 'removed'
          epoch = grant.epoch
          Thread.new { MonadicSharedTools::BrowserOwner.close_for(chat_id, instance: instance, epoch: epoch) }
        end
        { 'type' => 'workbench_result', 'operation_id' => operation['id'], 'item_id' => operation['item_id'],
          'status' => status.to_s, 'action' => operation['action'], 'state' => operation['state'] }
      rescue Board::Refused => e
        refusal(operation_id, REFUSALS.fetch(e.message, e.message))
      end

      # The user opens a file of the shared folder (path, as the Shared
      # Folder panel names it; sha256, the version a message's record names,
      # when opened from it) on the workbench, from this tab: it is
      # added (or, at the same version, found) and this tab selects it.
      # The connection does not wait for a turn to read the file: when
      # other files are being read, the page is told (busy) at once.
      def open_file(obj, session, tab:, generation:, live:)
        path = obj['path']
        return open_refusal(path, 'not_allowed') unless live.call(tab) == generation

        chat_id = chat_id_of(session) or return open_refusal(path, 'not_allowed')
        # A message's record names the version it showed: only that one opens.
        sha256 = obj['sha256']
        return open_refusal(path, 'not_allowed') unless sha256.nil? || (sha256.is_a?(String) && sha256.match?(/\A\h{64}\z/))

        board = Board.for(chat_id)
        item, added = board.add_file(path: path, origin: { actor: :user, source: :panel, tab: tab, generation: generation },
                                     epoch: Monadic::Workspace::Chats.epoch(chat_id), wait: 0, sha256: sha256)
        # Added, or found again (what it says of the file may have changed).
        changed(chat_id)
        { 'type' => 'workbench_opened', 'path' => item.dig('file', 'path'), 'item_id' => item['id'], 'added' => added }
      rescue Board::Refused => e
        open_refusal(path, e.message)
      rescue FileItem::Busy
        open_refusal(path, 'busy')
      end

      # An entry of the Library (its id) opened by the user on the board, as
      # its text is now (Library::EntryText). The answer names the entry.
      def open_library(obj, session, tab:, generation:, live:)
        id = obj['library_id'].to_s
        refuse = ->(reason) { { 'type' => 'workbench_opened', 'library_id' => id, 'status' => 'refused', 'reason' => reason } }
        return refuse.call('not_allowed') unless live.call(tab) == generation && !id.empty?

        chat_id = chat_id_of(session) or return refuse.call('not_allowed')
        entry = Monadic::Library::EntryText.of(id)
        item, added = Board.for(chat_id).add_library(entry: entry, origin: { actor: :user, source: :panel, tab: tab, generation: generation },
                                                     epoch: Monadic::Workspace::Chats.epoch(chat_id))
        changed(chat_id)
        { 'type' => 'workbench_opened', 'library_id' => id, 'item_id' => item['id'], 'added' => added }
      rescue Monadic::Library::EntryText::Missing
        refuse.call('missing')
      rescue Monadic::Library::EntryText::Incomplete
        refuse.call('incomplete')
      rescue Board::Refused => e
        refuse.call(e.message)
      end

      # An attachment of this connection's chat (audio or video, or a file the
      # user put on the work screen), opened by the user on the board. The chat, its epoch and the connection are
      # those of the moment it is asked; the file and its version are the
      # ledger's, never the page's. A kind the work screen does not play, or
      # a file too large to read whole, is refused before the file is read.
      # The answer names the attachment and the page's request.
      def open_attachment(obj, session, tab:, generation:, live:, ledger: Monadic::Workspace::Ledger.default)
        attachment_id = obj['attachment_id'].to_s
        request = obj['request'].is_a?(Integer) ? obj['request'] : nil
        refuse = ->(reason) { attachment_result(attachment_id, request, reason: reason) }
        return refuse.call('not_allowed') unless live.call(tab) == generation

        chat_id = chat_id_of(session) or return refuse.call('not_allowed')
        epoch = Monadic::Workspace::Chats.epoch(chat_id)
        record = Monadic::Workspace::Ids.valid?(:attachment, attachment_id) && ledger.attachment(attachment_id)
        return refuse.call('unknown') unless record && record[:chat_id] == chat_id
        PLAYABLE.call(record[:relative_path]) or return refuse.call('not_playable')
        most = FileItem.most_for(record[:relative_path])
        return refuse.call('too_large') unless record[:size].is_a?(Integer) && record[:size] <= most

        found = Monadic::Workspace::Attachments.resolve!(chat_id: chat_id, attachment_id: attachment_id, ledger: ledger)
        origin = { actor: :user, source: :attachment, tab: tab, generation: generation }
        item, added = Board.for(chat_id).add_file(path: found[:relative_path], origin: origin, epoch: epoch, wait: 0,
                                                  sha256: found[:sha256], attachment_id: attachment_id,
                                                  upload: UploadCopy.mark(record))
        changed(chat_id)
        attachment_result(attachment_id, request, item_id: item['id'], added: added)
      rescue Monadic::Workspace::Attachments::Unusable => e
        attachment_result(attachment_id, request, reason: e.reason.to_s)
      rescue Board::Refused => e
        attachment_result(attachment_id, request, reason: e.message)
      rescue FileItem::Busy
        attachment_result(attachment_id, request, reason: 'busy')
      end

      # The kind the work screen holds a file as (by its name): one it shows,
      # or 'file'.
      PLAYABLE = ->(name) { Monadic::Workspace::SharedFolderPreview.held_kind_for(name.to_s) }

      # The item this tab's page shows now (or nil for none), and the tab of
      # the work screen it shows (area: one of Area::NAMES; another word is
      # not taken). The page is
      # told what was taken: an item no longer on the board is refused. The
      # answer carries the page's number for the selection (seq), so that
      # the page can tell the answer to its latest one.
      def select(obj, session, tab:, generation:, live:)
        item_id = obj['item_id']
        seq = obj['seq'].is_a?(Integer) ? obj['seq'] : nil
        return select_result(nil, nil, 'not_allowed', seq) unless live.call(tab) == generation

        chat_id = chat_id_of(session) or return select_result(nil, nil, 'not_allowed', seq)
        Terminal.shown!(chat_id, tab: tab, generation: generation, area: obj['area']) if Area::TABS.include?(obj['area'])
        board = Board.existing(chat_id)
        return select_result(nil, nil, item_id ? 'no such item' : nil, seq) unless board

        board.show_area!(tab: tab, generation: generation, area: obj['area']) if Area::TABS.include?(obj['area'])
        select_result(*board.choose(tab: tab, generation: generation, item_id: item_id), nil, seq)
      rescue Board::Refused => e
        select_result(*(board ? board.selection(tab: tab, generation: generation) : [nil, nil]), e.message, seq)
      end

      # The files this tab's page has in view in its files tab now (items:
      # their ids, the one most in view first). Kept for a live conversation,
      # which reads it as the user begins to speak; the page is told nothing.
      def in_view(obj, session, tab:, generation:, live:)
        return nil unless live.call(tab) == generation

        chat_id = chat_id_of(session) or return nil
        Board.existing(chat_id)&.in_view!(tab: tab, generation: generation, items: obj['items'])
        nil
      rescue Board::Refused
        nil
      end

      # An address from which this connection's page saves, once and for a
      # short time, a copy of an image of the chat (artifact_id: on the
      # board or not, a message's record names it too) or of a file item of
      # the chat's board at the version the page shows (item_id and
      # sha256). Refused for another chat's image or item, a version the
      # board no longer has, or a connection a newer one replaced. The name
      # given is the file's own; whether the file is still that version is
      # checked when the page asks for it.
      def download(obj, session, tab:, generation:, live:)
        artifact_id = obj['artifact_id']
        item_id = obj['item_id']
        refusal = { 'artifact_id' => artifact_id, 'item_id' => item_id }
        return download_refusal(refusal, 'not_allowed') unless [artifact_id, item_id].compact.size == 1
        return download_refusal(refusal, 'not_allowed') unless live.call(tab) == generation

        chat_id = chat_id_of(session)
        return download_refusal(refusal, 'not_allowed') unless chat_id
        return file_download(obj, chat_id, tab: tab, generation: generation) if item_id

        record = Artifact.record_of(artifact_id, chat_id: chat_id)
        token = ViewTokens.issue(tab: tab, generation: generation, chat_id: chat_id,
                                 epoch: Monadic::Workspace::Chats.epoch(chat_id), artifact_id: artifact_id,
                                 sha256: record[:sha256], purpose: :download)
        { 'type' => 'workbench_download', 'artifact_id' => artifact_id, 'url' => AssetServer::PREFIX + token,
          'name' => File.basename(record[:copy_path]) }
      rescue Artifact::NotAllowed
        download_refusal(refusal, 'not_allowed')
      end

      def file_download(obj, chat_id, tab:, generation:)
        item_id = obj['item_id']
        sha256 = obj['sha256']
        refusal = { 'item_id' => item_id }
        return download_refusal(refusal, 'not_allowed') unless item_id.is_a?(String) && sha256.is_a?(String) &&
                                                               sha256.match?(/\A\h{64}\z/)

        board = Board.existing(chat_id) or return download_refusal(refusal, 'not_allowed')
        entry = board.file_entry(item_id, sha256: sha256)
        token = ViewTokens.issue(tab: tab, generation: generation, chat_id: chat_id,
                                 epoch: Monadic::Workspace::Chats.epoch(chat_id), item_id: item_id,
                                 sha256: sha256, purpose: :download)
        { 'type' => 'workbench_download', 'item_id' => item_id, 'url' => AssetServer::PREFIX + token,
          'name' => File.basename(entry['path']) }
      rescue Artifact::Changed
        download_refusal(refusal, 'changed')
      rescue Artifact::NotAllowed
        download_refusal(refusal, 'not_allowed')
      end

      # The reply of request_id was recorded as the message mid in the
      # session's chat, naming item_ids: what it put on the board is now
      # that message's. True when there was something.
      def reply_recorded(session, mid, request_id, item_ids)
        return false unless request_id && item_ids

        chat_id = chat_id_of(session)
        board = Monadic::Workspace::Ids.valid?(:chat, chat_id) && Board.existing(chat_id)
        attached = board ? !board.attach_reply(request_id, mid, item_ids).empty? : false
        Offer.done(request_id)
        attached
      end

      # Something on the chat's board changed outside a page's request (a
      # tool showed a file): the chat's tabs are told, and each asks for
      # its view (WORKBENCH_VIEW) on its own connection.
      def changed(chat_id)
        return unless defined?(WebSocketHelper) && WebSocketHelper.respond_to?(:live_tabs_for_chat)

        message = JSON.generate(type: 'workbench_changed')
        WebSocketHelper.live_tabs_for_chat(chat_id).each do |tab|
          WebSocketHelper.send_to_live_connection(tab, message, chat_id: chat_id)
        end
      end

      # The connection closed: its tokens stop working (the tab gets new
      # ones when it comes back).
      def connection_closed(tab, generation, session = nil)
        Approvals.drop_connection(tab, generation)
        ViewTokens.drop_connection(tab, generation)
        chat_id = session && chat_id_of(session)
        Board.existing(chat_id)&.drop_selection(tab, generation) if Monadic::Workspace::Ids.valid?(:chat, chat_id)
      end

      # The user left the chat: its tokens stop working.
      def chat_replaced(chat_id)
        return unless Monadic::Workspace::Ids.valid?(:chat, chat_id)

        Approvals.drop_chat(chat_id)
        ViewTokens.drop_chat(chat_id)
      end

      # The tab's connection left chat_id: what it selected there goes.
      def selection_left(chat_id, tab, generation)
        return unless tab && Monadic::Workspace::Ids.valid?(:chat, chat_id)

        Board.existing(chat_id)&.drop_selection(tab, generation)
      end

      def chat_id_of(session)
        session[Monadic::Workspace::Chats::SESSION_KEY] || session[Monadic::Workspace::Chats::SESSION_KEY.to_s]
      end

      # A chat with no board yet: nothing on it, and whether a reply runs.
      def empty_board(chat_id)
        { board_id: nil, chat_id: chat_id, epoch: Monadic::Workspace::Chats.epoch(chat_id), revision: 0, items: [],
          layers: {}, replying: !Board.running_reply(chat_id).nil?, now_limit: Board::NOW_LIMIT }
      end

      def refusal(operation_id, reason)
        { 'type' => 'workbench_result', 'operation_id' => operation_id, 'status' => 'refused', 'reason' => reason }
      end

      def attachment_result(attachment_id, request, reason: nil, item_id: nil, added: nil)
        { 'type' => 'workbench_attachment_opened', 'attachment_id' => attachment_id, 'request' => request,
          'status' => reason ? 'refused' : 'accepted', 'reason' => reason, 'item_id' => item_id,
          'added' => added }.compact
      end

      def open_refusal(path, reason)
        { 'type' => 'workbench_opened', 'path' => path, 'status' => 'refused', 'reason' => reason }
      end

      # serial: the number of the tab's selection now (Board#selection).
      def select_result(item_id, serial, reason, seq = nil)
        { 'type' => 'workbench_selected', 'item_id' => item_id, 'serial' => serial,
          'status' => reason ? 'refused' : 'accepted', 'reason' => reason, 'seq' => seq }.compact
      end

      def download_refusal(ids, reason)
        { 'type' => 'workbench_download', 'status' => 'refused', 'reason' => reason }.merge(ids.compact)
      end
    end
  end
end

# A chat the user replaced: the tokens given for its workbench stop working,
# and what the connection that left it selected there no longer counts.
Monadic::Workspace::Chats.on_change do |event, session|
  if event == :replaced
    chat_id = Monadic::Workbench::Channel.chat_id_of(session)
    Monadic::Workbench::Channel.chat_replaced(chat_id)
    Monadic::Workbench::Channel.selection_left(chat_id, Thread.current[:websocket_session_id], session[:_ws_generation])
  end
end

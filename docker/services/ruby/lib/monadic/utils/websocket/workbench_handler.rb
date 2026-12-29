# frozen_string_literal: true

require_relative '../../workbench/channel'
require_relative '../../workbench/look'
require_relative '../../workbench/look/record'
require_relative '../../workbench/document'
require_relative '../../workbench/picture'
require_relative '../../workbench/edit_inputs'
require_relative '../../library/readings'
require_relative '../../workbench/sent'
require_relative '../tool_image_utils'
require_relative '../../workbench/point'
require_relative '../../workbench/whiteboard'
require_relative '../../workbench/url_file'
require_relative '../../work_screen/page_text'

# The workbench over the main socket (Monadic::Workbench::Channel): the
# view a page is sent, the user's removal of an item from the board, a file
# the user opens on it, an address the user opens on it (a PDF as a file,
# any other in the chat's browser), the item a tab selects, and the address to save a copy of an image, always for this connection's tab,
# generation and chat, and sent back to this connection only. All of it
# runs in the connection's own loop, one message after another.
module WebSocketHelper
  # The generation of the connection a tab has now: an operation or a view
  # goes only to that connection, not to one a newer connection replaced.
  WORKBENCH_LIVE = ->(tab) { WebSocketHelper.live_generation(tab) }
  Monadic::Workbench::Board.live = WORKBENCH_LIVE
  # A look asks the page of the tab's connection what its work screen shows.
  Monadic::Workbench::Capture.transport = lambda do |tab, generation, chat_id, json|
    WebSocketHelper.send_to_connection(tab, generation, json, chat_id: chat_id)
  end
  Monadic::Workbench::Point.transport = Monadic::Workbench::Capture.transport
  # An offer that waits for the user's agreement belongs to the connection
  # it was made on, and is used while the reply of its turn is running.
  Monadic::Consent::Connections.live = lambda do |tab, generation, chat_id, &while_live|
    WebSocketHelper.while_live(tab, generation, chat_id, &while_live)
  end
  Monadic::Consent::Connections.reply = ->(request_id) { WebSocketHelper::Replies.find(request_id) }

  WORKBENCH_URL_MAX = 2000

  # What starts the chat's browser for an address the user opens: the
  # browser tools' own start. Built when first used, since this file loads
  # before MonadicApp is defined.
  def self.page_browser_host
    @page_browser_host ||= Class.new(MonadicApp) { include MonadicSharedTools::PageOpener }
  end

  # The user opens an address (http or https) on the work screen, in a
  # thread of its own: an address that serves a PDF puts it on the work
  # screen as a file of the chat (Workbench::UrlFile); any other opens in
  # the chat's browser, started as it is for the browser tools, for this
  # tab's chat. The page is told how it went (as_file: put as a file, with
  # its item).
  private def handle_ws_workbench_open_url(connection, obj, session)
    workbench_open_url(connection, session, obj['url'].to_s.strip)
  end

  # The work screen's Browser tab, shown: the chat's browser opened again on
  # the page it showed when it last closed (Board#last_page), through the
  # same checks as an address the user types; the page is told when none
  # is kept (it shows an empty address bar). The address stays here.
  # While the browser's services do not run, they are started (once: not
  # again while they start) and the page is told so (starting).
  private def handle_ws_workbench_browser(connection, session)
    unless MonadicSharedTools::PageOpener.available?
      %i[python selenium].each do |service|
        next if Monadic::Utils::ContainerDependencies.starting?(service)

        Monadic::Utils::ContainerDependencies.start_service_async(service, reason: 'showing the browser on the work screen')
      end
      return send_to_client(connection, { 'type' => 'workbench_browser', 'kept' => false, 'starting' => true })
    end

    chat_id = Monadic::Workbench::Channel.chat_id_of(session)
    board = Monadic::Workspace::Ids.valid?(:chat, chat_id) && Monadic::Workbench::Board.existing(chat_id)
    kept = board && board.last_page
    return send_to_client(connection, { 'type' => 'workbench_browser', 'kept' => false }) unless kept

    workbench_open_url(connection, session, kept['url'].to_s, restore: true)
  end

  # A page a turn left the browser on opened again (obj['item_id']): the
  # address kept with it (Board#bookmark_href), through the same checks as
  # an address the user types, checked again now. The address stays here;
  # the page is told when none is kept.
  private def handle_ws_workbench_bookmark_open(connection, obj, session)
    chat_id = Monadic::Workbench::Channel.chat_id_of(session)
    board = Monadic::Workspace::Ids.valid?(:chat, chat_id) && Monadic::Workbench::Board.existing(chat_id)
    href = board && obj['item_id'].is_a?(String) ? board.bookmark_href(obj['item_id']) : nil
    unless href
      return send_to_client(connection, { 'type' => 'workbench_open_url', 'bookmark' => true, 'success' => false,
                                          'error' => 'no_address' })
    end

    workbench_open_url(connection, session, href, bookmark: true)
  end

  # Opens url as handle_ws_workbench_open_url says. restore: the page the
  # browser showed when it closed; bookmark: a page of the browser's
  # drawer (the answer says so).
  private def workbench_open_url(connection, session, url, restore: false, bookmark: false)
    reply = { 'type' => 'workbench_open_url' }
    reply['restored'] = true if restore
    reply['bookmark'] = true if bookmark
    unless url.length <= WORKBENCH_URL_MAX && url.match?(/\A#{URI::DEFAULT_PARSER.make_regexp(%w[http https])}\z/)
      return send_to_client(connection, reply.merge('success' => false, 'error' => 'invalid_url'))
    end

    tab, generation = workbench_connection(session).values_at(:tab, :generation)
    # The turn's one address is taken before anything is fetched (a PDF or a
    # page alike), and given back when neither was placed.
    board, slot = workbench_url_slot(session, tab, generation)
    unless slot
      return send_to_client(connection, reply.merge('success' => false, 'error' => board || 'not_allowed'))
    end

    # An application still to be opened gives way to it.
    MonadicSharedTools::BrowserOwner.app_asked(Monadic::Workbench::Channel.chat_id_of(session))
    Thread.new do
      Thread.current[:websocket_session_id] = tab
      Thread.current[:rack_session] = session
      Thread.current[:workbench_opener] = { tab: tab, generation: generation }
      answer = nil
      begin
        put = begin
          Monadic::Workbench::UrlFile.put(url, session, tab: tab, generation: generation, live: WORKBENCH_LIVE)
        rescue Monadic::Workbench::UrlFile::Failed => e
          { 'as_file' => true, 'error' => e.reason }
        end
        answer = put ? put.merge('success' => !put['error']) : workbench_open_in_browser(url, session)
      rescue StandardError => e
        Monadic::Utils::ExtraLogger.log { "[Workbench] Page not opened: #{e.class}" }
        answer = { 'success' => false, 'error' => 'open_failed' }
      ensure
        board.release_slot('url', slot)
      end
      send_or_broadcast(reply.merge(answer).to_json, tab)
    end
    nil
  end

  # A web application of the chat's own project run in the chat's browser
  # (obj['action']: open or reload, with its file as path), or what the
  # browser shows switched: front (the application), page (the page beside
  # it) or close (the application ends). All but open are about what the
  # page shows (shown, as the stream told it), and do nothing when that is
  # not shown any more. On a thread of its own, for this tab's chat while no
  # reply runs; the page is told how its request (request) went.
  APP_ACTIONS = %w[open reload front page close].freeze

  private def handle_ws_workbench_app(connection, obj, session)
    reply = { 'type' => 'workbench_app', 'action' => obj['action'], 'request' => (obj['request'] if obj['request'].is_a?(Integer)) }
    tab, generation = workbench_connection(session).values_at(:tab, :generation)
    chat_id = Monadic::Workbench::Channel.chat_id_of(session)
    named = obj['action'] == 'open' || obj['shown'].is_a?(Integer)
    unless APP_ACTIONS.include?(obj['action']) && named && chat_id && WORKBENCH_LIVE.call(tab) == generation
      return send_to_client(connection, reply.merge('success' => false, 'error' => 'not_allowed'))
    end

    # Numbered as it comes: the threads may reach the browser in another
    # order, and only the newest request is still wanted.
    owner = MonadicSharedTools::BrowserOwner
    number = owner.app_asked(chat_id)
    wanted = -> { owner.newest_ask?(chat_id, number) && WORKBENCH_LIVE.call(tab) == generation }
    request = owner::Request.new((obj['shown'] unless obj['action'] == 'open'), wanted)
    Thread.new do
      Thread.current[:websocket_session_id] = tab
      Thread.current[:rack_session] = session
      Thread.current[:workbench_opener] = { tab: tab, generation: generation }
      answer = begin
        workbench_app(obj, chat_id, session, request)
      rescue StandardError => e
        Monadic::Utils::ExtraLogger.log { "[Workbench] Application not run: #{e.class}" }
        { 'success' => false, 'error' => 'app_failed' }
      end
      # To the connection that asked: the tab's next one counts anew.
      WebSocketHelper.send_to_connection(tab, generation, reply.merge(answer).to_json, chat_id: chat_id)
    end
    nil
  end

  # What the page is told of open_application's error codes.
  APP_ERRORS = { 'replying' => 'replying', 'changed' => 'changed', 'application_not_reloaded' => 'not_reloaded' }.freeze

  private def workbench_app(obj, chat_id, session, request)
    return { 'success' => false, 'error' => 'replying' } if MonadicSharedTools::BrowserOperator.replying?(chat_id)

    return workbench_app_switch(obj, chat_id, request) if %w[front page close].include?(obj['action'])

    read = -> { Monadic::WorkScreen::ProjectPage.read(obj['path'], session) }
    result = Monadic::WorkScreen::AppVersions.in_turn(chat_id, read) do |page, newest|
      return workbench_browser_starting('running an application on the work screen') unless MonadicSharedTools::PageOpener.available?

      still = MonadicSharedTools::BrowserOwner::Request.new(request.shown, -> { newest.call && request.wanted.call })
      WebSocketHelper.page_browser_host.new.open_application(page, reload: obj['action'] == 'reload', request: still)
    end
    unless result.is_a?(Hash) && result[:success] == true
      return { 'success' => false, 'error' => APP_ERRORS.fetch(result.is_a?(Hash) ? result[:error_code] : nil, 'app_failed') }
    end

    { 'success' => true, 'item_id' => workbench_browser_item(chat_id) }.compact
  rescue Monadic::WorkScreen::ProjectPage::Refused => e
    { 'success' => false, 'error' => e.reason }
  end

  private def workbench_app_switch(obj, chat_id, request)
    owner = MonadicSharedTools::BrowserOwner
    done = owner.acting(chat_id, recovery: obj['action'] == 'close') do
      switched = if obj['action'] == 'close' then owner.close_app(chat_id, request)
                 else owner.bring_app(chat_id, obj['action'] == 'front', request)
                 end
      { success: switched == true, error_code: (switched if switched.is_a?(String)) }
    end
    Monadic::Workbench::PagePictures.note(chat_id, done)
    return { 'success' => true } if done[:success]

    { 'success' => false, 'error' => APP_ERRORS.fetch(done[:error_code], 'app_failed') }
  end

  # The browser's services are started: the answer until they run.
  private def workbench_browser_starting(reason)
    %i[python selenium].each do |service|
      Monadic::Utils::ContainerDependencies.start_service_async(service, reason: reason)
    end
    { 'success' => false, 'error' => 'browser_starting' }
  end

  # The id of the browser's item on the chat's board, or nil.
  private def workbench_browser_item(chat_id)
    board = Monadic::Workspace::Ids.valid?(:chat, chat_id) && Monadic::Workbench::Board.existing(chat_id)
    browser = board && board.snapshot[:items].reverse.find { |item| item[:kind] == 'browser' }
    browser && browser[:id]
  end

  # The browser item's "Take in the page's text": the main text of the page
  # the chat's browser shows (WorkScreen::PageText), on a thread of its own,
  # for this tab's chat while it is the tab's connection. The answer goes to
  # this tab only: the title, the address and the text, or a fixed reason
  # (WorkScreen::PageText::FAILURES, or invalid_request); the page puts the
  # text in the message box, nothing is sent.
  private def handle_ws_workbench_page_text(connection, obj, session)
    reply = { 'type' => 'workbench_page_text' }
    # The message names nothing: no page, field or option of the reading.
    return send_to_client(connection, reply.merge('success' => false, 'error' => 'invalid_request')) unless obj.keys == ['message']

    tab, generation = workbench_connection(session).values_at(:tab, :generation)
    chat_id = Monadic::Workbench::Channel.chat_id_of(session)
    unless chat_id && WORKBENCH_LIVE.call(tab) == generation
      return send_to_client(connection, reply.merge('success' => false, 'error' => 'unavailable'))
    end

    Thread.new do
      read = Monadic::WorkScreen::PageText.read(chat_id)
      answer = if read[:error]
                 { 'success' => false, 'error' => read[:error] }
               else
                 { 'success' => true, 'title' => read[:title], 'url' => read[:url], 'text' => read[:text] }
               end
      send_or_broadcast(reply.merge(answer).to_json, tab)
    rescue StandardError => e
      Monadic::Utils::ExtraLogger.log { "[Workbench] Page text not sent: #{e.class}" }
    end
    nil
  end

  # [board, token] of the turn's address taken for this tab, or [reason, nil]
  # when it cannot be (one opened already, a reply running, Now full).
  private def workbench_url_slot(session, tab, generation)
    chat_id = Monadic::Workbench::Channel.chat_id_of(session)
    return [nil, nil] unless chat_id && WORKBENCH_LIVE.call(tab) == generation

    board = Monadic::Workbench::Board.for(chat_id)
    origin = { actor: :user, source: :panel, tab: tab, generation: generation }
    [board, board.reserve_slot('url', origin: origin, epoch: Monadic::Workspace::Chats.epoch(chat_id))]
  rescue Monadic::Workbench::Board::Refused => e
    [Monadic::Workbench::Channel::REFUSALS.fetch(e.message, e.message), nil]
  end

  # The address in the chat's browser (started when it is not running): the
  # answer for the page, with the browser's item on the board.
  private def workbench_open_in_browser(url, session)
    return workbench_browser_starting('opening a page on the work screen') unless MonadicSharedTools::PageOpener.available?

    chat_id = Monadic::Workbench::Channel.chat_id_of(session)
    # The browser open in Now goes to the address (it stays the same one);
    # otherwise a browser is started there.
    host = WebSocketHelper.page_browser_host.new
    result = MonadicSharedTools::PageOpener.live_browser?(chat_id) ? host.go_to_page(url: url) : host.start_on_page(url: url)
    opened = result.is_a?(Hash) && result[:success] == true
    # Monadic Chat's own services are not opened for anyone.
    return { 'success' => false, 'error' => 'internal_address' } if !opened && result.is_a?(Hash) && result[:error_code] == 'blocked_address'
    return { 'success' => false, 'error' => 'open_failed' } unless opened

    { 'success' => true, 'item_id' => workbench_browser_item(chat_id) }.compact
  end

  # The page asks for the picture of the work screen a message was sent with
  # (WORKBENCH_PICTURE, its id): sent to this connection only, and only for a
  # message of the session's chat that names it.
  private def handle_ws_workbench_picture(connection, obj, session)
    id = obj['picture_id'].to_s
    reply = { 'type' => 'workbench_picture', 'picture_id' => id }
    chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
    named = Array(session[:messages]).lazy.filter_map do |m|
      next unless m.is_a?(Hash) && m['role'] == 'user'

      Monadic::Workbench::Picture.references_of(m).find { |ref| ref['id'] == id }
    end.first
    bytes = named && Monadic::Workbench::Sent.picture_bytes(chat_id, named)
    return send_to_client(connection, reply.merge('found' => false)) unless bytes

    send_to_client(connection, reply.merge('found' => true, 'data' => "data:image/png;base64,#{Base64.strict_encode64(bytes)}"))
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Picture not sent: #{e.class}" }
    send_to_client(connection, reply.merge('found' => false))
  end

  # An image of the work screen a message of this tab's chat sent (its mid
  # and the image's sha256, which the message must name: Sent.named_by),
  # as kept in the chat's folder: to this connection only.
  private def handle_ws_workbench_sent_image(connection, obj, session)
    mid = obj['mid'].to_s
    sha256 = obj['sha256'].to_s
    reply = { 'type' => 'workbench_sent_image', 'mid' => mid, 'sha256' => sha256 }
    chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
    message = Array(session[:messages]).find { |m| m.is_a?(Hash) && m['mid'].to_s == mid && !mid.empty? }
    sent = Monadic::Workbench::Sent
    bytes = message && chat_id && sent.named_by([message]).include?(sha256) ? sent.read(chat_id, sha256) : nil
    return send_to_client(connection, reply.merge('found' => false)) unless bytes

    type = Monadic::Utils::ToolImageUtils.image_media_type(bytes)
    send_to_client(connection, reply.merge('found' => true, 'data' => "data:#{type};base64,#{Base64.strict_encode64(bytes)}"))
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Sent image not given: #{e.class}" }
    send_to_client(connection, reply.merge('found' => false))
  end

  # initial: the connection's first view (marked so: what it shows is not
  # new to the user). It is sent also for a chat without a board, so that a
  # page still showing another chat's board lets it go.
  def send_workbench_view(connection, session, initial: false)
    tab, generation = workbench_connection(session).values_at(:tab, :generation)
    return unless WORKBENCH_LIVE.call(tab) == generation

    view = workbench_timed('view') do
      Monadic::Workbench::Channel.view(session, **workbench_connection(session), live: WORKBENCH_LIVE,
                                                initial: initial)
    end
    workbench_deliver(connection).call(view) if view
  rescue Monadic::Workbench::Store::Unreadable => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Board not shown: #{e.message}" }
  end

  # The reply's message was recorded: what the reply offered (the items
  # its final message names) becomes that message's, and the page is sent
  # the board.
  def workbench_reply_recorded(connection, session, mid, request_id, item_ids)
    return unless Monadic::Workbench::Channel.reply_recorded(session, mid, request_id, item_ids)

    send_workbench_view(connection, session)
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Board not sent after the reply: #{e.class}: #{e.message}" }
  end

  # The looks of the reply to request_id (Look::Ledger#records), let go
  # as the reply is recorded; nil when it looked at nothing.
  def workbench_looks_of_reply(session, request_id)
    ledger = request_id && Monadic::Workbench::Look::Ledger.take(request_id)
    return nil unless ledger && ledger.chat_id == session[Monadic::Workspace::Chats::SESSION_KEY]

    Monadic::Workbench::Look::Record.clean(ledger.records)
  end

  # A reply ended without its message: the images of the work screen its
  # image edits sent are kept on the user's message of the request, in the
  # session they were sent from, while it is still in that chat.
  def workbench_edits_without_reply(request_id)
    entry = Monadic::Workbench::EditInputs.take(request_id)
    session = entry && entry[:session]
    return unless session.respond_to?(:[]) && session[Monadic::Workspace::Chats::SESSION_KEY] == entry[:chat_id]

    records = Monadic::Workbench::EditInputs.clean(entry[:records])
    turn = Array(session[:messages]).find { |m| m.is_a?(Hash) && m["role"] == "user" && m["request_id"] == request_id }
    turn[Monadic::Workbench::EditInputs::KEY] = records if turn && records
  end

  # A reply ended without its message: what it read from the Library is
  # kept on the user's message of the request, in the session it was read
  # for, while it is still in that chat.
  def library_readings_without_reply(request_id)
    entry = Monadic::Library::Readings.take(request_id)
    session = entry && entry[:session]
    return unless session.respond_to?(:[]) && session[Monadic::Workspace::Chats::SESSION_KEY] == entry[:chat_id]

    records = Monadic::Library::Readings.clean(entry[:records])
    turn = Array(session[:messages]).find { |m| m.is_a?(Hash) && m["role"] == "user" && m["request_id"] == request_id }
    turn[Monadic::Library::Readings::KEY] = records if turn && records
  end

  # The same for the past chats it read.
  def history_readings_without_reply(request_id)
    entry = Monadic::History::Readings.take(request_id)
    session = entry && entry[:session]
    return unless session.respond_to?(:[]) && session[Monadic::Workspace::Chats::SESSION_KEY] == entry[:chat_id]

    turn = Array(session[:messages]).find { |m| m.is_a?(Hash) && m["role"] == "user" && m["request_id"] == request_id }
    turn[Monadic::History::Readings::KEY] = entry[:records] if turn
  end

  # A reply ended without its message: what it looked at in the work
  # screen (and how far that went) is kept on the user's message of the
  # request, in the session the looks were made for (the thread that ends
  # the reply may have none), and the page draws it there. Nothing when
  # that session is in another chat now.
  def workbench_looks_without_reply(request_id, ws_session_id)
    ledger = Monadic::Workbench::Look::Ledger.take(request_id)
    session = ledger&.session
    return unless session && session[Monadic::Workspace::Chats::SESSION_KEY] == ledger.chat_id

    records = Monadic::Workbench::Look::Record.clean(ledger.records)
    turn = Array(session[:messages]).find { |m| m.is_a?(Hash) && m["role"] == "user" && m["request_id"] == request_id }
    return unless turn && records

    turn["workbench_looks"] = records
    send_or_broadcast({ "type" => "workbench_looks", "mid" => turn["mid"], "looks" => records }.to_json, ws_session_id)
    # Saved now, as any change of the chat is (the tab's connection and the
    # history's rules decide), not left for the next one: the reply may
    # have ended with the connection.
    saved_as(session, ledger.tab || ws_session_id) { sync_session_state! }
  rescue StandardError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] Looks not kept after the reply: #{e.class}: #{e.message}" }
  end

  # Runs the block as the work of session's tab (what sync_session_state!
  # reads), from a thread that may be another's.
  def saved_as(session, tab)
    was = [Thread.current[:rack_session], Thread.current[:websocket_session_id]]
    Thread.current[:rack_session] = session
    Thread.current[:websocket_session_id] = tab
    yield
  ensure
    Thread.current[:rack_session], Thread.current[:websocket_session_id] = was
  end

  def handle_ws_workbench_action(connection, obj, session)
    result = workbench_timed('operation') do
      Monadic::Workbench::Channel.act(obj, session, **workbench_connection(session), live: WORKBENCH_LIVE)
    end
    workbench_deliver(connection).call(result)
    send_workbench_view(connection, session)
  end

  # A file the user opens on the workbench: the result, then the board.
  def handle_ws_workbench_open(connection, obj, session)
    result = workbench_timed('open') do
      Monadic::Workbench::Channel.open_file(obj, session, **workbench_connection(session), live: WORKBENCH_LIVE)
    end
    workbench_deliver(connection).call(result)
    send_workbench_view(connection, session) unless result['status'] == 'refused'
  end

  # An entry of the Library opened on the work screen by the user.
  def handle_ws_workbench_open_library(connection, obj, session)
    result = workbench_timed('open_library') do
      Monadic::Workbench::Channel.open_library(obj, session, **workbench_connection(session), live: WORKBENCH_LIVE)
    end
    workbench_deliver(connection).call(result)
    send_workbench_view(connection, session) unless result['status'] == 'refused'
  end

  # The earlier versions of a document's sections (Workbench::Document),
  # for the work screen to list.
  def handle_ws_workbench_versions(connection, obj, session)
    path = obj['path'].to_s
    versions = Monadic::Workbench::Document.versions(session, path)
    workbench_deliver(connection).call({ 'type' => 'workbench_versions', 'path' => path, 'versions' => versions })
  end

  def handle_ws_workbench_open_attachment(connection, obj, session)
    result = workbench_timed('open_attachment') do
      Monadic::Workbench::Channel.open_attachment(obj, session, **workbench_connection(session), live: WORKBENCH_LIVE)
    end
    workbench_deliver(connection).call(result)
    send_workbench_view(connection, session) unless result['status'] == 'refused'
  end

  # A new, plain whiteboard for this tab's chat, or the board of one saved as
  # the page drew it (Workbench::Whiteboard). The page is told how it went,
  # with the item and its version; the board's other tabs are told it changed.
  def handle_ws_workbench_whiteboard(connection, obj, session)
    reply = { 'type' => 'workbench_whiteboard', 'request' => obj['request'].is_a?(Integer) ? obj['request'] : nil }
    tab, generation = workbench_connection(session).values_at(:tab, :generation)
    chat_id = Monadic::Workbench::Channel.chat_id_of(session)
    unless chat_id && WORKBENCH_LIVE.call(tab) == generation
      return send_to_client(connection, reply.merge('status' => 'refused', 'reason' => 'not_allowed'))
    end

    whiteboard = Monadic::Workbench::Whiteboard
    origin = { actor: :user, source: :panel, tab: tab, generation: generation }
    epoch = Monadic::Workspace::Chats.epoch(chat_id)
    app_name = session.dig(:parameters, 'app_name').to_s
    item = if obj['message'] == 'WORKBENCH_WHITEBOARD_NEW'
             whiteboard.create(chat_id, app_name: app_name, origin: origin, epoch: epoch)
           else
             whiteboard.save(chat_id, item_id: obj['item_id'], version: obj['version'], data: obj['data'],
                                      app_name: app_name, origin: origin, epoch: epoch)
           end
    send_to_client(connection, reply.merge('status' => 'saved', 'item_id' => item['id'],
                                           'version' => item.dig('file', 'sha256')))
    send_workbench_view(connection, session)
  rescue Monadic::Workbench::Whiteboard::Refused, Monadic::Workbench::Board::Refused => e
    reason = Monadic::Workbench::Channel::REFUSALS.fetch(e.message, e.message)
    send_to_client(connection, reply.merge('status' => 'refused', 'reason' => reason))
  rescue Monadic::Workbench::FileItem::Busy
    send_to_client(connection, reply.merge('status' => 'refused', 'reason' => 'busy'))
  rescue Monadic::Workspace::Folders::Unavailable, Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] whiteboard not saved: #{e.class}" }
    send_to_client(connection, reply.merge('status' => 'refused', 'reason' => 'unwritable'))
  end

  # The image this tab painted of a whiteboard that left Now (png: base64
  # PNG, at the version the view named; not image, which BooleanParser takes
  # as an app's setting): the first one taken makes the board an
  # image (Workbench::Whiteboard.take_image). The page is told how it went;
  # every tab of the chat is told the board changed.
  def handle_ws_workbench_whiteboard_image(connection, obj, session)
    reply = { 'type' => 'workbench_whiteboard_image', 'item_id' => obj['item_id'].is_a?(String) ? obj['item_id'][0, 64] : nil,
              'version' => obj['version'].is_a?(String) ? obj['version'][0, 128] : nil }
    tab, generation = workbench_connection(session).values_at(:tab, :generation)
    chat_id = Monadic::Workbench::Channel.chat_id_of(session)
    unless chat_id && WORKBENCH_LIVE.call(tab) == generation && reply['item_id'] && reply['version']
      return send_to_client(connection, reply.merge('status' => 'refused', 'reason' => 'not_allowed'))
    end

    Monadic::Workbench::Whiteboard.take_image(chat_id, item_id: reply['item_id'], version: reply['version'], image: obj['png'],
                                                       app_name: session.dig(:parameters, 'app_name').to_s,
                                                       epoch: Monadic::Workspace::Chats.epoch(chat_id))
    send_to_client(connection, reply.merge('status' => 'made'))
    send_workbench_view(connection, session)
  rescue Monadic::Workbench::Whiteboard::Refused, Monadic::Workbench::Board::Refused => e
    send_to_client(connection, reply.merge('status' => e.message == 'done' ? 'done' : 'refused', 'reason' => e.message))
  rescue Monadic::Workbench::FileItem::Busy
    send_to_client(connection, reply.merge('status' => 'refused', 'reason' => 'busy'))
  rescue Monadic::Workspace::Folders::Unavailable, Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] whiteboard image not kept: #{e.class}" }
    send_to_client(connection, reply.merge('status' => 'refused', 'reason' => 'unwritable'))
  end

  # The open whiteboard (item_id at version) restored to a state of its
  # drawer (state_id at state_version) by the user of this tab
  # (Workbench::Whiteboard.restore). The page is told how it went; every
  # tab of the chat is told the board changed.
  def handle_ws_workbench_whiteboard_restore(connection, obj, session)
    ids = %w[item_id version state_id state_version].to_h { |key| [key, obj[key].is_a?(String) ? obj[key][0, 128] : nil] }
    reply = { 'type' => 'workbench_whiteboard_restore', 'item_id' => ids['item_id'], 'state_id' => ids['state_id'] }
    tab, generation = workbench_connection(session).values_at(:tab, :generation)
    chat_id = Monadic::Workbench::Channel.chat_id_of(session)
    unless chat_id && WORKBENCH_LIVE.call(tab) == generation && ids.values.all?
      return send_to_client(connection, reply.merge('status' => 'refused', 'reason' => 'not_allowed'))
    end

    item = Monadic::Workbench::Whiteboard.restore(
      chat_id, item_id: ids['item_id'], version: ids['version'], state_id: ids['state_id'], state_version: ids['state_version'],
               app_name: session.dig(:parameters, 'app_name').to_s, origin: { actor: :user, source: :panel, tab: tab, generation: generation },
               epoch: Monadic::Workspace::Chats.epoch(chat_id)
    )
    send_to_client(connection, reply.merge('status' => 'restored', 'version' => item.dig('file', 'sha256')))
    send_workbench_view(connection, session)
  rescue Monadic::Workbench::Whiteboard::Refused, Monadic::Workbench::Board::Refused => e
    reason = Monadic::Workbench::Channel::REFUSALS.fetch(e.message, e.message)
    send_to_client(connection, reply.merge('status' => 'refused', 'reason' => reason))
  rescue Monadic::Workspace::Folders::Unavailable, Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError => e
    Monadic::Utils::ExtraLogger.log { "[Workbench] whiteboard not restored: #{e.class}" }
    send_to_client(connection, reply.merge('status' => 'refused', 'reason' => 'unwritable'))
  end

  # The work screen as the turn of a message (mid) left it, for this tab
  # (Workbench::Channel.turn_view); the page's request number comes back.
  def handle_ws_workbench_turn_view(connection, obj, session)
    mid = obj['mid'].is_a?(String) ? obj['mid'][0, 64] : nil
    return unless mid

    result = Monadic::Workbench::Channel.turn_view(session, mid: mid, **workbench_connection(session), live: WORKBENCH_LIVE)
    send_to_client(connection, result.merge('request' => obj['request'].is_a?(Integer) ? obj['request'] : nil)) if result
  end

  def handle_ws_workbench_select(connection, obj, session)
    result = Monadic::Workbench::Channel.select(obj, session, **workbench_connection(session), live: WORKBENCH_LIVE)
    workbench_deliver(connection).call(result)
  end

  def handle_ws_workbench_in_view(obj, session)
    Monadic::Workbench::Channel.in_view(obj, session, **workbench_connection(session), live: WORKBENCH_LIVE)
  end

  def handle_ws_workbench_download(connection, obj, session)
    result = Monadic::Workbench::Channel.download(obj, session, **workbench_connection(session), live: WORKBENCH_LIVE)
    workbench_deliver(connection).call(result)
  end

  private

  def workbench_timed(what)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
  ensure
    ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
    Monadic::Utils::ExtraLogger.log { "[Workbench] #{what} took #{ms} ms" } if ms >= 50
  end

  def workbench_connection(session)
    { tab: Thread.current[:websocket_session_id], generation: session[:_ws_generation] }
  end

  # To this connection; without one (a reply recorded outside a connection's
  # loop), to the tab.
  def workbench_deliver(connection)
    tab = Thread.current[:websocket_session_id]
    connection ? ->(message) { send_to_client(connection, message) } : ->(message) { send_or_broadcast(message.to_json, tab) }
  end
end

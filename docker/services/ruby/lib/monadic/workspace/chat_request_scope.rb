# frozen_string_literal: true

require 'json'
require 'rack/utils'
require_relative '../utils/privacy/taint'

module Monadic
  module Workspace
    # The chat a request from a page is for, told before anything reads its
    # body.
    #
    # The chat is the one of the tab the page names in the query string
    # (tab_id; the page's requests always carry it). A request that names no
    # tab is not a chat's (a program on this computer) and is let through. A
    # request to make files that names a tab this server does not know (its
    # state was dropped, or the server started again) is refused: its chat
    # cannot be told, and the page connects again before it tries once more.
    # One for a tainted chat (Privacy::Taint), which keeps no files, is
    # refused too.
    class ChatRequestScope
      def initialize(app, paths:, session_lookup:, state_lookup:)
        @app = app
        @paths = paths
        @session_lookup = session_lookup
        @state_lookup = state_lookup
      end

      def call(env)
        tab_id = Rack::Utils.parse_query(env['QUERY_STRING'].to_s)['tab_id']
        return @app.call(env) unless tab_id.is_a?(String) && !tab_id.empty?
        return @app.call(env) unless env['REQUEST_METHOD'] == 'POST' && @paths.include?(env['PATH_INFO'])

        chat = tab_chat(tab_id)
        return refuse if chat.nil?
        return refuse(TAINTED, 'chat_tainted') unless Monadic::Utils::Privacy::Taint.allows?(chat, :files)

        @app.call(env)
      end

      private

      # The tab's chat: its live session, or, while the tab is away, the chat
      # as its saved state keeps it. nil when the tab is not known.
      def tab_chat(tab_id)
        session = @session_lookup.call(tab_id)
        return session if session

        state = @state_lookup.call(tab_id)
        return nil unless state

        kept = state[:chat_state].is_a?(Hash) ? state[:chat_state] : {}
        kept.merge(Monadic::Workspace::Chats::SESSION_KEY => state[:chat_id])
      end

      MESSAGE = 'This tab is not connected to the server. Reload the page and try again.'
      TAINTED = 'A chat that hides words takes no files.'

      def refuse(message = MESSAGE, reason = 'tab_unknown')
        body = { error: message, reason: reason }.to_json
        [409, { 'content-type' => 'application/json', 'connection' => 'close' }, [body]]
      end
    end
  end
end

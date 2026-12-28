# frozen_string_literal: true

require_relative '../shared_tools/browser_owner'
require_relative '../workspace/chats'

module Monadic
  module WorkScreen
    # What showing or capturing a chat's browser is bound to: the tab's live
    # connection, the chat it is in, the chat's epoch, the browser instance
    # and its Selenium session, the window it shows and the number of that
    # showing (BrowserOwner: shown), and the application it is, if any.
    BrowserBinding = Struct.new(:tab, :generation, :chat, :epoch, :instance, :session, :window, :shown, :app) do
      # To view (BrowserOwner.view), for tab's connection generation.
      def self.of(view, tab, generation)
        new(tab, generation, view.chat, view.epoch, view.instance, view.session, view.window, view.shown, view.app)
      end

      # Why the binding no longer holds now (:connection, :chat, :replaced,
      # :browser_closed, or :window when only what it shows changed), or nil.
      # view: the chat's browser as BrowserOwner sees it now.
      def broken(view = MonadicSharedTools::BrowserOwner.view(chat))
        return :connection unless WebSocketHelper.live_generation(tab) == generation

        session_now = WebSocketHelper.live_session(tab)
        return :chat unless session_now && session_now[Monadic::Workspace::Chats::SESSION_KEY] == chat
        return :replaced unless Monadic::Workspace::Chats.epoch(chat) == epoch
        return :browser_closed unless view && view.epoch == epoch && view.instance == instance && view.session == session
        return :window unless view.window == window && view.shown == shown

        nil
      end
    end
  end
end

# frozen_string_literal: true

module Monadic
  module Workspace
    # The chat the current work is done for: set on a connection when it
    # opens and whenever its session starts a chat, and inherited by every
    # thread and fiber started from there (Fiber storage). Work of a chat
    # the user left is told apart by the epoch it began in (Chats.epoch).
    module ChatScope
      KEY = :monadic_chat_session

      # The session, and the chat and its epoch when the work began
      # (Chats, loaded by the time a scope is made).
      Scope = Struct.new(:session, :chat_id, :epoch) do
        def self.of(session)
          chat_id = session[Chats::SESSION_KEY]
          new(session, chat_id, Chats.epoch(chat_id))
        end
      end

      module_function

      # Marks the work that follows as done for the chat the session is in
      # now (nil: no chat).
      def for_chat(session)
        Fiber[KEY] = session ? Scope.of(session) : nil
      end

      # The scope the current work runs under, or nil.
      def current
        Fiber[KEY]
      end

      # Follows the chats a session starts (Reset, another app, an import),
      # so that the work that follows is done for the new chat.
      def install!
        return if @installed

        Chats.on_change { |event, session| for_chat(session) if event == :started }
        @installed = true
      end
    end
  end
end

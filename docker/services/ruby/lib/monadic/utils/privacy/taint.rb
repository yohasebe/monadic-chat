# frozen_string_literal: true

require 'set'
require_relative 'words'
require_relative '../../workspace/chats'
require_relative '../../workspace/ids'

module Monadic
  module Utils
    module Privacy
      # A chat that has hidden a word (the user confirmed one in its word
      # table) is tainted for good: removing every word later, or exporting
      # it, does not clear it, and a file exported from it brings it back on
      # import. A new chat starts clean. A chat whose table ever hid a word, or
      # whose table cannot be read, is taken as tainted whether or not it
      # was labelled (a chat taken back from an older history row).
      #
      # Each way out of a chat (a sink) asks allows? here, against SINKS:
      #   :clean     the chat is not tainted
      #   :no_words  nor does it have a word table (a chat whose table only
      #              leaves words as they are is not tainted, but has one)
      #
      # The label is kept in the session (SESSION_KEY, a key a new chat
      # drops) and by chat id (for code that has only the id: the chat's
      # folders and its workbench), in memory: a server restart drops both,
      # as it drops the chat's word table.
      module Taint
        SESSION_KEY = :_tainted

        SINKS = {
          speech: :clean,
          voice_input: :clean,
          work_screen: :clean,
          files: :clean,
          code_run: :clean,
          history: :clean,
          library: :no_words,
          past_chats: :no_words,
          live_conversation: :no_words,
          second_opinion: :no_words
        }.freeze

        # What the page is told when it asks a sink that is closed for the
        # chat (speech, voice input).
        PAGE_ERROR = 'closed_for_hidden_words'

        CHATS = Set.new
        LOCK = Mutex.new

        module_function

        # Labels the session's chat as tainted. Returns true when it was not
        # labelled before (the first word it hides: what the label brings is
        # done once).
        def taint!(session)
          chat_id = Monadic::Workspace::Chats.current(session)
          was = labelled?(session, chat_id)
          session[SESSION_KEY] = chat_id
          LOCK.synchronize { CHATS << chat_id }
          !was
        end

        # Whether the chat (a session, or a chat id) is tainted: labelled, or
        # having hidden a word.
        def tainted?(chat)
          chat_id = chat_id_of(chat)
          return false unless chat_id
          return true if LOCK.synchronize { CHATS.include?(chat_id) }

          hid = Words.hid_word?(chat_id)
          return hid unless hid.nil?
          return false if chat.is_a?(String)

          # A chat marked as hiding words whose table is not held here is
          # closed too: its words cannot be told.
          labelled?(chat, chat_id) || Words.marked?(chat)
        end

        def labelled?(session, chat_id)
          return true if LOCK.synchronize { CHATS.include?(chat_id) }

          label = session_value(session, SESSION_KEY)
          !label.nil? && label == chat_id
        end

        # Whether the sink takes what the chat (a session, or a chat id)
        # gives it. An unknown sink is an error (KeyError).
        def allows?(chat, sink)
          need = SINKS.fetch(sink)
          return false if tainted?(chat)

          need == :no_words ? !words?(chat) : true
        end

        # Whether the chat has a word table.
        def words?(chat)
          return Words.marked?(chat) unless chat.is_a?(String)

          !Words.saved(chat).nil?
        end

        def chat_id_of(chat)
          id = chat.is_a?(String) ? chat : session_value(chat, Monadic::Workspace::Chats::SESSION_KEY)
          Monadic::Workspace::Ids.valid?(:chat, id) ? id : nil
        end

        def session_value(session, key)
          return nil unless session.respond_to?(:[]) && session.respond_to?(:key?)

          session.key?(key) ? session[key] : session[key.to_s]
        end
      end
    end
  end
end

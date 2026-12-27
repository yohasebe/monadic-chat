# frozen_string_literal: true

require_relative 'consent/chat_grant'
require_relative 'history/in_chats'

module Monadic
  # Searching and reading the user's past chats in a chat (History::Recall):
  # open while the setting is on (History::InChats), and otherwise in a chat
  # the user allowed it in by pressing the chip on a reply
  # (Consent::ChatGrant). history_search called in another chat makes the
  # offer in place of searching.
  #
  # The chats allowed are kept in this process, at most CHATS: a restart, a
  # new chat or deleting the chat asks again. A chat with a word table is
  # never allowed, whatever the setting.
  module HistoryConsent
    GRANT = Consent::ChatGrant.new(prefix: 'hc', type: 'history_offer', sink: :past_chats)
    # What the message the chip sends carries.
    FIELD = 'history_accept'
    CHATS = 1000

    @allowed = {}
    @lock = Mutex.new

    module_function

    def offer(caller)
      GRANT.offer(caller)
    end

    def reply_kept(**of_reply)
      GRANT.reply_kept(**of_reply)
    end

    def deliver(chat_id, sent, _messages = nil, &block)
      GRANT.deliver(chat_id, sent, &block)
    end

    def receive(session, **message)
      GRANT.receive(session, **message) do |chat_id|
        @lock.synchronize do
          @allowed.delete(chat_id)
          @allowed[chat_id] = true
          @allowed.shift while @allowed.size > CHATS
        end
      end
    end

    def decline(chat_id, **which)
      GRANT.decline(chat_id, **which)
    end

    # Whether the past chats may be searched in chat_id now.
    def allowed?(chat_id)
      return false unless allowable?(chat_id)

      History::InChats.on? || @lock.synchronize { @allowed.key?(chat_id) }
    end

    def allowable?(chat_id)
      GRANT.allowable?(chat_id)
    end

    # Forgets that chat_id was allowed, and its offer.
    def forget(chat_id)
      @lock.synchronize { @allowed.delete(chat_id) }
      GRANT.store.decline(chat_id)
    end

    def clear!
      @lock.synchronize { @allowed.clear }
      GRANT.store.clear!
    end
  end
end

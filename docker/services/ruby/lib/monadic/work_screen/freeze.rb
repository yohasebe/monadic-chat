# frozen_string_literal: true

module Monadic
  module WorkScreen
    # The frame of the chat's browser a tab froze to mark parts of it
    # (Stream: freeze), held until it goes with the tab's next message
    # (take), the user goes back to live (release), the stream stops
    # (release), or a reply of the chat begins (clear_chat). One per tab,
    # in memory only: never written anywhere, except as the picture of the
    # message it goes with.
    #
    # Held: the tab and its connection's generation, the chat and its epoch,
    # the browser's instance, the stream and the frame's number, the frame
    # as the screencast sent it (JPEG, base64), and the page's address and
    # title as the browser said them when it was frozen (the agent is told
    # them only as Look::Browser shapes them). window, shown: the one frozen
    # (BrowserOwner.view); app: the application it is (AppPage), or nil.
    # components: those of an application the frame shows (Components), or
    # nil. ask: the page's number for the freeze, which every message about
    # it carries: one frame may be frozen again, and its still is another.
    module Freeze
      Held = Struct.new(:tab, :generation, :chat, :epoch, :instance, :stream, :n, :jpeg, :url, :title,
                        :window, :shown, :app, :components, :ask, keyword_init: true)

      @held = {}
      @lock = Mutex.new

      class << self
        # Holds held for its tab, in place of any it held before.
        def hold(held)
          @lock.synchronize { @held[held.tab] = held }
          held
        end

        # Whether held is still the one its tab holds.
        def held?(held)
          !held.nil? && @lock.synchronize { @held[held.tab].equal?(held) }
        end

        # The frame tab holds, taken away (nil when it holds none).
        def take(tab)
          @lock.synchronize { @held.delete(tab) }
        end

        # Lets go of tab's frame; only of held when given (a stream lets go
        # of its own, not of a newer one).
        def release(tab, held = nil)
          @lock.synchronize do
            @held.delete(tab) if held.nil? || @held[tab].equal?(held)
          end
          nil
        end

        # Lets go of every frame of chat (a reply of it begins).
        def clear_chat(chat)
          @lock.synchronize { @held.delete_if { |_tab, held| held.chat == chat } }
          nil
        end

        # For tests.
        def reset!
          @lock.synchronize { @held.clear }
        end
      end
    end
  end
end

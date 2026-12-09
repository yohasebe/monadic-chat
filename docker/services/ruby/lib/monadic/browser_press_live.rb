# frozen_string_literal: true

require 'securerandom'
require_relative 'consent/store'
require_relative 'consent/connections'
require_relative 'work_screen/page_controls'

module Monadic
  module BrowserPress
    # A button on the chat's browser that the AI of a live voice
    # conversation may have pressed once the user allowed it on the screen:
    # press_in_browser offers it (offer), the page of the conversation shows
    # the question above the browser, and its answer (the offer's id) lets
    # the server press that button once (claim) or sets it aside (close).
    # Nothing said aloud and no call of the model's answers it.
    #
    # One per chat, in memory only. An offer belongs to the connection it
    # was made on and to the live session (bridge) that made it. It waits
    # SECONDS at most, and until the user's next utterance.
    module Live
      SECONDS = 60
      # How many buttons one live session may ask about.
      OFFERS = 8
      ID = /\Abpl_[0-9a-f]{32}\z/

      # target: what is pressed (BrowserPress::Target). browser, window,
      # document: the browser, its window and the document loaded in it
      # when the offer was made. turn: the number of the session's latest
      # turn then.
      Offer = Struct.new(:id, :chat_id, :target, :tab, :generation, :browser, :window, :document, :bridge, :turn,
                         :made, :state, keyword_init: true) do
        def expired?(now = Live.clock)
          now - made > SECONDS
        end
      end

      @offers = {}
      @lock = Mutex.new

      module_function

      def clock
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      # Keeps an offer as the chat's (the one before is replaced): the
      # offer, or nil when tab, generation is not the tab's connection now.
      def offer(chat_id:, target:, tab:, generation:, browser:, window:, document:, bridge:, turn:)
        made = Offer.new(id: "bpl_#{SecureRandom.hex(16)}", chat_id: chat_id, target: target, tab: tab,
                         generation: generation, browser: browser, window: window, document: document,
                         bridge: bridge, turn: turn, made: clock, state: :waiting)
        @lock.synchronize do
          next nil unless Consent::Connections.live?(Consent::Connections.of(tab, generation), chat_id)

          @offers[chat_id] = made
        end
      end

      # The chat's offer when it waits, id is its id, it came through its
      # own connection (still the tab's) in time, and the block (given the
      # offer) says yes: marked as taken, given once. nil otherwise; an
      # offer that ran out is taken away.
      def claim(chat_id, id, tab:, generation:)
        @lock.synchronize do
          offer = @offers[chat_id]
          next nil unless offer && offer.state == :waiting && id?(offer, id)
          next nil unless offer.tab == tab && offer.generation == generation &&
                          Consent::Connections.live?(Consent::Connections.of(tab, generation), chat_id)

          if offer.expired? || (block_given? && !yield(offer))
            @offers.delete(chat_id)
            next nil
          end
          offer.state = :taken
          offer
        end
      end

      # Takes the chat's waiting offer away and returns it; nil when there
      # is none, or the block (given the offer) says no. id: only the offer
      # of that id.
      def close(chat_id, id: :any)
        @lock.synchronize do
          offer = @offers[chat_id]
          next nil unless offer && offer.state == :waiting && (id == :any || id?(offer, id))
          next nil if block_given? && !yield(offer)

          @offers.delete(chat_id)
        end
      end

      # The offer taken has been dealt with.
      def finish(offer)
        @lock.synchronize { @offers.delete(offer.chat_id) if @offers[offer.chat_id].equal?(offer) }
      end

      def find(chat_id)
        @lock.synchronize { @offers[chat_id] }
      end

      def clear!
        @lock.synchronize { @offers.clear }
      end

      # What names a button for asked? and set_aside!: its text and page.
      def key(target)
        [WorkScreen::PageControls::Matching.normalize(target.text), target.address]
      end

      # Why bridge (a live session's state) may not ask about target now
      # (:set_aside, :limit), or nil. A button the user set aside is asked
      # about again only after an utterance of theirs with words in a later
      # turn (bridge[:spoken_n]: the latest turn that had one); a turn
      # opened by a sound or by the app does not count.
      def refusal(bridge, target)
        aside = (bridge[:press_set_aside] || {})[key(target)]
        return :set_aside if aside && bridge[:spoken_n].to_i <= aside
        return :limit if bridge[:press_offers].to_i >= OFFERS

        nil
      end

      def asked!(bridge)
        bridge[:press_offers] = bridge[:press_offers].to_i + 1
      end

      def set_aside!(bridge, target)
        (bridge[:press_set_aside] ||= {})[key(target)] = bridge.dig(:turn, :n).to_i
      end

      def id?(offer, id)
        id.is_a?(String) && id.match?(ID) && Consent::Store.same?(offer.id, id)
      end
    end
  end
end

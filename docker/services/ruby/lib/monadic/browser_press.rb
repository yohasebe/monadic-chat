# frozen_string_literal: true

require 'securerandom'
require_relative 'consent/store'
require_relative 'workspace/ids'
require_relative 'workspace/chats'
require_relative 'work_screen/page_controls'

module Monadic
  # A button on the chat's browser that the AI may press only once the user
  # agreed: press_in_browser offers it (offer), the reply that was written
  # with it shows a chip (reply_kept), pressing the chip sends the user's
  # next message with the offer's id (browser_press_accept, read in
  # receive), and in that message's turn press_in_browser presses it once
  # (take), on the same page and after finding the same control again.
  # Links are pressed without an offer.
  #
  # The offers go through Consent::Store; the chip's words and the press
  # are made from one Target. The reply keeps the offer as STATE_KEY
  # ({ text, state }, no id): offered, then accepted or declined; a reply
  # shown again (a reload, the history, a file) shows it as text, without
  # the chip.
  module BrowserPress
    ID = /\Abp_\h{32}\z/
    STORE = Consent::Store.new(ID)
    # What the message the chip sends carries.
    FIELD = 'browser_press_accept'
    PRESS = 'press_in_browser'
    STATE_KEY = 'browser_press'
    STATES = %w[offered accepted declined].freeze

    # What is pressed: the control's text (as the page shows it), its kind
    # and occurrence among the controls of the same text and kind, on the
    # page at address (the full address, kept on the server).
    Target = Struct.new(:text, :kind, :occurrence, :address, keyword_init: true) do
      def same?(other)
        other && WorkScreen::PageControls::Matching.normalize(text) ==
          WorkScreen::PageControls::Matching.normalize(other.text) &&
          kind == other.kind && occurrence == other.occurrence && address == other.address
      end

      # What the page shows on the chip and sends when it is pressed.
      def chip
        { 'text' => text, 'kind' => kind, 'occurrence' => occurrence }
      end
    end

    Offer = Struct.new(:id, :chat_id, :request_id, :mid, :state, :accepted_request_id, :accepted_mid, :accepted_at,
                       :target, keyword_init: true)

    module_function

    # The offer to press target, made while the reply of request_id in
    # chat_id is written.
    def offer(chat_id:, request_id:, target:)
      STORE.put(Offer.new(id: "bp_#{SecureRandom.hex(16)}", chat_id: chat_id, request_id: request_id, target: target))
    end

    # The reply of request_id, about to be sent and kept: the offer made
    # while it was written is tied to it, and the reply keeps it as
    # offered. What the page is sent for the chip, or nil.
    def reply_kept(chat_id:, request_id:, reply:)
      return nil unless chat_id && request_id && reply.is_a?(Hash)

      offer = STORE.bind(chat_id: chat_id, request_id: request_id, mid: reply['mid'])
      return nil unless offer

      reply[STATE_KEY] = { 'text' => offer.target.text, 'state' => 'offered' }
      { 'type' => 'browser_press_offer', 'mid' => offer.mid, 'offer_id' => offer.id }.merge(offer.target.chip)
    end

    # A user message of the chat of session, about to be kept (message, a
    # Hash with its mid) and answered under request_id; offer_id: what it
    # came with in FIELD, or nil. The chat's offer is accepted when it is
    # pending, offer_id is its id, the message is the first after its
    # reply, and the chat may still press it (offered: whether
    # press_in_browser is offered to the chat); taken away otherwise.
    # Returns the offer accepted, or nil.
    # The reply the offer was tied to keeps which.
    def receive(session, chat_id:, offer_id:, request_id:, message:, offered:)
      offer_id = nil unless offer_id.is_a?(String)
      messages = Array(session[:messages])
      decision = STORE.receive(chat_id: chat_id, offer_id: offer_id, request_id: request_id, user_mid: message['mid'],
                               messages: messages) do |offer|
        session[Monadic::Workspace::Chats::SESSION_KEY] == offer.chat_id && offered
      end
      mark(messages, decision.closed, decision.accepted ? 'accepted' : 'declined') if decision.closed
      decision.accepted
    end

    # The offer accepted for request_id in chat_id whose control is target
    # (the same text, kind and occurrence, on the same page), marked as
    # used: given once. nil otherwise.
    def take(chat_id, request_id, target)
      STORE.use!(chat_id, request_id) { |offer| offer.target.same?(target) }
    end

    # The offer of chat_id accepted for request_id and not yet used, or nil.
    def accepted(chat_id, request_id)
      STORE.accepted(chat_id, request_id)
    end

    # Takes the chat's offer away; its reply among messages (when given)
    # keeps "declined".
    def decline(chat_id, messages = nil)
      offer = chat_id && STORE.decline(chat_id)
      mark(Array(messages), offer, 'declined') if offer && messages
      offer
    end

    def mark(messages, offer, state)
      return unless offer&.mid

      reply = messages.find { |m| m.is_a?(Hash) && m['mid'] == offer.mid && m[STATE_KEY].is_a?(Hash) }
      reply[STATE_KEY] = reply[STATE_KEY].merge('state' => state) if reply
    end

    # A message's STATE_KEY as a file or the history may hold it: the text
    # (at most PageControls::TEXT_CHARS) and one of STATES, or nil.
    def clean_state(value)
      return nil unless value.is_a?(Hash)

      text = value['text']
      state = value['state'].to_s
      return nil unless STATES.include?(state) && text.is_a?(String) && !text.empty?
      return nil if text.length > WorkScreen::PageControls::TEXT_CHARS

      { 'text' => text, 'state' => state }
    end

    def clear!
      STORE.clear!
    end
  end
end

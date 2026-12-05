# frozen_string_literal: true

# The connection and the replies a tool's offer is checked against
# (Consent::Connections.live and .reply), played for a spec: one tab whose
# connection has a generation, and a reply for every request, running
# unless the spec stopped it.
module ToolOfferConnection
  TAB = "tab-1"

  Reply = Struct.new(:request_id, :chat_id, :tab, :generation, :running) do
    def admit_write = running
  end

  def self.included(base)
    base.before do
      offers = Monadic::Consent::Connections
      @offer_hooks = [offers.live, offers.reply]
      @offer_generation = 1
      @offer_replies = {}
      offers.live = lambda do |tab, generation, _chat_id, &while_live|
        next false unless tab == TAB && generation == @offer_generation

        while_live ? while_live.call : true
      end
      offers.reply = ->(request_id) { offer_reply(request_id) }
    end
    base.after { Monadic::Consent::Connections.live, Monadic::Consent::Connections.reply = @offer_hooks }
  end

  # The reply being written for request_id, made on the tab's connection
  # as it is when first asked for.
  def offer_reply(request_id)
    @offer_replies[request_id] ||= Reply.new(request_id, chat, TAB, @offer_generation, true)
  end

  # A newer connection takes the tab's place.
  def reconnect!
    @offer_generation += 1
  end

  def cancel_reply!(request_id)
    offer_reply(request_id).running = false
  end
end

# frozen_string_literal: true

require 'json'
require 'openssl'
require 'securerandom'

module Monadic
  module Utils
    # Lets a browser outside the app use the server.
    #
    # The app, which holds the secret of this run, asks for a ticket and
    # opens the browser at an address that carries it. The page there hands
    # the ticket in, once, for a credential of its own, which it then sends
    # with every request the way the app sends its secret (see
    # LocalRequestGate). A ticket lasts a minute and one exchange; a
    # credential lasts until the server stops. Both are kept in memory only,
    # as digests.
    #
    # A credential stands for a browser the app let in. It does what the
    # app's window does, except letting in another browser: only the app's
    # secret gets a ticket.
    class BrowserAccess
      FORM = /\A\h{64}\z/
      TICKET_SECONDS = 60
      # More than are ever in use at once; the oldest goes first.
      MAX_TICKETS = 8
      MAX_BROWSERS = 16

      def initialize(clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        @clock = clock
        @lock = Mutex.new
        @tickets = {}
        @browsers = {}
      end

      # A new ticket, for the app to open a browser with.
      def issue_ticket
        value = SecureRandom.hex(32)
        @lock.synchronize do
          drop_expired
          keep(@tickets, digest(value), @clock.call + TICKET_SECONDS, MAX_TICKETS)
        end
        value
      end

      # The credential a ticket is good for, or nil. A ticket is gone once
      # it is handed in, whoever of two that hand it in at once comes first.
      def exchange(ticket)
        return nil unless ticket.is_a?(String) && ticket.match?(FORM)

        expires = @lock.synchronize { @tickets.delete(digest(ticket)) }
        return nil unless expires && @clock.call < expires

        value = SecureRandom.hex(32)
        @lock.synchronize { keep(@browsers, digest(value), true, MAX_BROWSERS) }
        value
      end

      # Whether value is the credential of a browser that was let in.
      def match?(value)
        return false unless value.is_a?(String) && value.match?(FORM)

        @lock.synchronize { @browsers.key?(digest(value)) }
      end

      def inspect
        '#<BrowserAccess>'
      end

      private

      def keep(held, key, value, limit)
        held[key] = value
        held.delete(held.first[0]) while held.size > limit
      end

      def drop_expired
        now = @clock.call
        @tickets.delete_if { |_key, expires| expires <= now }
      end

      def digest(value)
        OpenSSL::Digest::SHA256.digest(value)
      end

      NO_STORE = { 'cache-control' => 'no-store' }.freeze

      # Answers the one request a browser makes before it has a credential:
      # the exchange of its ticket. It stands in front of LocalRequestGate
      # and reaches nothing behind it; every other request goes on to the
      # gate.
      class Door
        EXCHANGE = '/enter/exchange'
        REFUSAL = 'This ticket is not good. Open the browser from the app again.'
        FORM_BYTES = 64

        def initialize(app, access:)
          @app = app
          @access = access
        end

        def call(env)
          return @app.call(env) unless env['PATH_INFO'] == EXCHANGE
          return [405, NO_STORE.merge('allow' => 'POST'), []] unless env['REQUEST_METHOD'] == 'POST'

          # A ticket and nothing more: what is longer is not read.
          ticket = env['rack.input'].read(FORM_BYTES + 1).to_s.strip
          credential = @access.exchange(ticket)
          return [403, NO_STORE.merge('content-type' => 'text/plain; charset=utf-8'), [REFUSAL]] unless credential

          [200, NO_STORE.merge('content-type' => 'application/json'), [JSON.generate('credential' => credential)]]
        end

      end

      # Gives the app a ticket. It stands behind LocalRequestGate, which
      # says who sent the request: a browser's credential gets none.
      class Tickets
        ISSUE = '/enter/ticket'

        def initialize(app, access:)
          @app = app
          @access = access
        end

        def call(env)
          return @app.call(env) unless env['PATH_INFO'] == ISSUE
          return [405, NO_STORE.merge('allow' => 'POST'), []] unless env['REQUEST_METHOD'] == 'POST'
          return [403, NO_STORE, []] unless env[LocalRequestGate::REQUESTER] == :app

          [200, NO_STORE.merge('content-type' => 'text/plain; charset=utf-8'), [@access.issue_ticket]]
        end
      end
    end
  end
end

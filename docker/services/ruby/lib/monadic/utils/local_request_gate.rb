# frozen_string_literal: true

require 'openssl'
require 'securerandom'

module Monadic
  module Utils
    # Lets a request through only when it carries a value this server knows.
    #
    # LocalOriginGuard keeps web pages out by what a browser reports about
    # them. A program reports whatever it likes, and one running in another
    # container, or anywhere on this computer, reaches this port too. So
    # every request, whatever it asks for, must carry
    #
    #   Authorization: Bearer <value>
    #
    # and the value must be one that keys holds. Nothing else counts: not
    # the address the request came from, not a cookie, not the query, not
    # the body. Only the header is read, so a refused request costs nothing
    # and reaches nothing behind this.
    #
    # keys answers who(value): :app for the app's secret, :browser (and
    # which) for the credential of a browser the app let in (BrowserAccess),
    # nil for anything else. What comes after reads the answer from the
    # request, under REQUESTER and HOLDER.
    class LocalRequestGate
      SCHEME = /\ABearer +([\x21-\x7e]+)\z/
      # Also what a browser shows when it was not let in (the address typed
      # by hand, a reload that goes around the page's worker).
      REFUSAL = 'This server takes requests from its own app only. ' \
                'To use it in a browser, open the browser from the Monadic Chat app (Open in External Browser).'
      REQUESTER = 'monadic.requester'
      HOLDER = 'monadic.holder'

      # refusal is what a refused request is told.
      def initialize(app, keys:, sockets: [], refusal: REFUSAL)
        @app = app
        @keys = keys
        @sockets = sockets
        @refusal = refusal
      end

      # Whether the request asks for a WebSocket: what the gate and the
      # routes of the sockets both go by. LocalOriginGuard reads Upgrade the
      # same way and checks the origin of every request that names one.
      def self.upgrade?(env)
        env['HTTP_UPGRADE'].to_s.strip.casecmp?('websocket') &&
          env['HTTP_CONNECTION'].to_s.split(',').any? { |token| token.strip.casecmp?('upgrade') }
      end

      def call(env)
        requester, holder = identify(env)
        return refuse unless requester

        # A socket's connection takes nothing from the cookie's session and
        # puts nothing there, proved or not: the cookie goes no further.
        env.delete('HTTP_COOKIE') if socket?(env)

        # The value has done its work: what comes after has no use for it,
        # and cannot log or keep what it is not given.
        env.delete('HTTP_AUTHORIZATION')
        env[REQUESTER] = requester
        env[HOLDER] = holder
        @app.call(env)
      end

      private

      def identify(env)
        return @keys.who(env['HTTP_AUTHORIZATION'].to_s[SCHEME, 1]) if env.key?('HTTP_AUTHORIZATION')

        :unproven if socket?(env)
      end

      # A page cannot send the header when it opens a WebSocket. The
      # connections of sockets are let through as :unproven, without a
      # value: each takes nothing and gives nothing until its first message
      # proves who opened it (SocketProof, and the work screen's own pass).
      def socket?(env)
        env['REQUEST_METHOD'] == 'GET' && @sockets.include?(env['PATH_INFO']) && self.class.upgrade?(env)
      end

      def refuse
        headers = { 'content-type' => 'text/plain; charset=utf-8', 'www-authenticate' => 'Bearer',
                    'cache-control' => 'no-store', 'connection' => 'close' }
        [401, headers, [@refusal]]
      end

      # The values the gate takes, and whose each is.
      class Keys
        def initialize(app:, browser: nil)
          @app = app
          @browser = browser
        end

        # :app, or :browser and which, or nil.
        def who(value)
          return nil unless value
          return :app if @app.match?(value)

          holder = @browser&.holder_of(value)
          [:browser, holder] if holder
        end

        def inspect
          '#<Keys>'
        end
      end

      # The value the app made for this run of the server. It is read once,
      # from a file only this server can read, and compared in memory.
      class AppSecret
        FORM = /\A\h{64}\z/

        # A missing or empty file, or one that holds anything but a value
        # of the form the app makes, is an error: the server must not run
        # open because its secret did not arrive.
        def self.read(path)
          value = File.read(path).strip
          raise ArgumentError, 'the app secret is not of the expected form' unless value.match?(FORM)

          new(value)
        end

        # Makes a new one at path, readable by this user only, for a server
        # started without the app (development). Returns path.
        def self.make(path)
          draft = "#{path}.#{Process.pid}"
          File.write(draft, SecureRandom.hex(32), perm: 0o600)
          File.rename(draft, path)
          path
        end

        def initialize(value)
          @digest = digest(value)
        end

        def match?(value)
          OpenSSL.fixed_length_secure_compare(@digest, digest(value))
        end

        def inspect
          '#<AppSecret>'
        end

        private

        # Comparing digests keeps the comparison the same length whatever is sent.
        def digest(value)
          OpenSSL::Digest::SHA256.digest(value.to_s)
        end
      end
    end
  end
end

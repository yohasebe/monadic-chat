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
    # keys answers match?(value). open lists the few requests that pass
    # without a value, as [method, path] pairs compared whole.
    class LocalRequestGate
      SCHEME = /\ABearer +([\x21-\x7e]+)\z/
      REFUSAL = 'This server takes requests from its own app only.'

      def initialize(app, keys:, open: [])
        @app = app
        @keys = keys
        @open = open.map { |method, path| [method.to_s.upcase, path.to_s].freeze }.freeze
      end

      def call(env)
        return @app.call(env) if @open.include?([env['REQUEST_METHOD'], env['PATH_INFO']])

        value = env['HTTP_AUTHORIZATION'].to_s[SCHEME, 1]
        return refuse unless value && @keys.match?(value)

        # The value has done its work: what comes after has no use for it,
        # and cannot log or keep what it is not given.
        env.delete('HTTP_AUTHORIZATION')
        @app.call(env)
      end

      private

      def refuse
        headers = { 'content-type' => 'text/plain; charset=utf-8', 'www-authenticate' => 'Bearer',
                    'cache-control' => 'no-store', 'connection' => 'close' }
        [401, headers, [REFUSAL]]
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

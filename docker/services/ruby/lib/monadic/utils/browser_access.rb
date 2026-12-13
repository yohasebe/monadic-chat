# frozen_string_literal: true

require 'json'
require 'openssl'
require 'rack'
require 'securerandom'
require 'uri'
require_relative 'shared_file_path'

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
    # app's window does, except what is the app's alone: only the app's
    # secret gets a ticket.
    #
    # A WebSocket cannot carry the secret or a credential when it is opened
    # from a page, so it is opened unproven and proves itself with its first
    # message: a pass, asked for over HTTP by the page that opens it, good
    # for one connection within half a minute (see SocketProof). The pass
    # stands for whoever asked for it, the app or one browser. When a
    # browser's credential goes (too many were let in), the connections it
    # proved are closed.
    #
    # A page or picture of the shared folder that can run scripts is shown
    # in an origin of its own, where nothing adds the credential to what it
    # asks for. So a browser that opens one is sent to an address that holds
    # a reader, /data/~<reader>/<name>: a value made for that opening, good
    # for reading a file at the top of the shared folder and for nothing
    # else (see Reader and Opener). It is not the credential and tells
    # nothing of it; it lasts twelve hours at most, the time the computer
    # sleeps included, and goes when the credential goes.
    class BrowserAccess
      FORM = /\A\h{64}\z/
      TICKET_SECONDS = 60
      PASS_SECONDS = 30
      # More than are ever in use at once; the oldest goes first.
      MAX_TICKETS = 8
      MAX_BROWSERS = 16
      MAX_PASSES = 64
      # Readers one browser holds at once; its oldest goes first.
      MAX_READERS = 64
      READER_SECONDS = 12 * 60 * 60

      # Who a connection was proved for: :app, or :browser and which.
      Proof = Struct.new(:role, :holder)

      # The one the server uses.
      def self.shared
        @shared ||= new
      end

      # clock does not go back, but may stand still while the computer
      # sleeps; wall is the time of day, which goes on then. A reader ends
      # by whichever says so first.
      def initialize(clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, wall: -> { Time.now.to_f })
        @clock = clock
        @wall = wall
        @lock = Mutex.new
        @tickets = {}
        @browsers = {}
        @passes = {}
        @watchers = {}
        @readers = {}
        @count = 0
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
        closing = @lock.synchronize do
          gone = keep(@browsers, digest(value), @count += 1, MAX_BROWSERS)
          @readers.delete_if { |_key, (_until, _wall_until, holder)| gone.include?(holder) }
          gone.flat_map { |holder| (@watchers.delete(holder) || {}).values }
        end
        closing.each { |close| attempt(close) }
        value
      end

      # Which browser value is the credential of (a number that says
      # nothing of the credential), or nil.
      def holder_of(value)
        return nil unless value.is_a?(String) && value.match?(FORM)

        @lock.synchronize { @browsers[digest(value)] }
      end

      # A new reader for the browser holder, or nil for a browser that is
      # not let in (any more).
      def issue_reader(holder)
        value = SecureRandom.hex(32)
        @lock.synchronize do
          next nil unless @browsers.value?(holder)

          @readers.delete_if { |_key, held| reader_over?(held) }
          @readers[digest(value)] = [@clock.call + READER_SECONDS, @wall.call + READER_SECONDS, holder]
          mine = @readers.select { |_key, (_until, _wall_until, whose)| whose == holder }.keys
          @readers.delete(mine.shift) while mine.size > MAX_READERS
          value
        end
      end

      # Whether value is a reader of a browser that is let in, made less
      # than twelve hours ago. Reading by it does not make it last longer,
      # and one found to be over is over for good.
      def reader?(value)
        return false unless value.is_a?(String) && value.match?(FORM)

        @lock.synchronize do
          key = digest(value)
          held = @readers[key]
          next false if held.nil?

          @readers.delete(key) if reader_over?(held)
          @readers.key?(key)
        end
      end

      # A pass for one WebSocket connection of the app (role :app) or of
      # the browser holder (role :browser).
      def issue_pass(role, holder = nil)
        raise ArgumentError, "no pass for #{role.inspect}" unless role == :app || (role == :browser && holder)

        value = SecureRandom.hex(32)
        @lock.synchronize do
          now = @clock.call
          @passes.delete_if { |_key, (expires, _role, _holder)| expires <= now }
          keep(@passes, digest(value), [now + PASS_SECONDS, role, holder], MAX_PASSES)
        end
        value
      end

      # Whom the pass stands for, or nil. A pass is gone once it is shown.
      # While the connection lasts, closer is called if the browser's
      # credential goes; a pass of a browser whose credential is gone
      # already is good for nothing. The connection says when it ended with
      # ended(proof).
      def redeem_pass(value, &closer)
        return nil unless value.is_a?(String) && value.match?(FORM)

        @lock.synchronize do
          expires, role, holder = @passes.delete(digest(value))
          next nil unless expires && @clock.call < expires
          next nil if role == :browser && !@browsers.value?(holder)

          proof = Proof.new(role, holder)
          (@watchers[holder] ||= {}.compare_by_identity)[proof] = closer if role == :browser && closer
          proof
        end
      end

      def ended(proof)
        @lock.synchronize do
          watchers = @watchers[proof.holder]
          next unless watchers

          watchers.delete(proof)
          @watchers.delete(proof.holder) if watchers.empty?
        end
        nil
      end

      def inspect
        '#<BrowserAccess>'
      end

      private

      # Keeps value under key and returns what had to go for it.
      def keep(held, key, value, limit)
        held[key] = value
        gone = []
        gone << held.delete(held.first[0]) while held.size > limit
        gone
      end

      def attempt(close)
        close.call
      rescue StandardError
        nil
      end

      def drop_expired
        now = @clock.call
        @tickets.delete_if { |_key, expires| expires <= now }
      end

      def digest(value)
        OpenSSL::Digest::SHA256.digest(value)
      end

      def reader_over?(held)
        @clock.call >= held[0] || @wall.call >= held[1]
      end

      NO_STORE = { 'cache-control' => 'no-store' }.freeze

      # Answers what a browser asks before it has a credential: the entry
      # page, the worker that will carry the credential, and the exchange of
      # its ticket. It stands in front of LocalRequestGate and reaches
      # nothing behind it; every other request goes on to the gate.
      #
      # The two files are read once, from dir. The page's one script is
      # allowed by its digest, worked out from the page as it is served.
      class Door
        ENTER = '/enter'
        WORKER = '/sw.js'
        EXCHANGE = '/enter/exchange'
        REFUSAL = 'This ticket is not good. Open the browser from the app again.'
        FORM_BYTES = 64
        COMMON = NO_STORE.merge('x-content-type-options' => 'nosniff', 'referrer-policy' => 'no-referrer').freeze

        def initialize(app, access:, dir:)
          @app = app
          @access = access
          # Line ends as a browser reads them, so the digest is of what it runs.
          page = File.read(File.join(dir, 'enter.html')).gsub("\r\n", "\n")
          script = page[%r{<script>(.*?)</script>}m, 1] or raise ArgumentError, 'the entry page has no script'
          policy = "default-src 'none'; script-src 'sha256-#{OpenSSL::Digest::SHA256.base64digest(script)}'; " \
                   "connect-src 'self'; worker-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
          @files = {
            ENTER => [page, COMMON.merge('content-type' => 'text/html; charset=utf-8', 'content-security-policy' => policy)],
            WORKER => [File.read(File.join(dir, 'sw.js')), COMMON.merge('content-type' => 'text/javascript; charset=utf-8')]
          }.freeze
        end

        def call(env)
          path = env['PATH_INFO']
          return exchange(env) if path == EXCHANGE
          return @app.call(env) unless @files.key?(path)
          return [405, NO_STORE.merge('allow' => 'GET'), []] unless env['REQUEST_METHOD'] == 'GET'

          body, headers = @files[path]
          [200, headers.dup, [body]]
        end

        private

        def exchange(env)
          return [405, NO_STORE.merge('allow' => 'POST'), []] unless env['REQUEST_METHOD'] == 'POST'

          # The body is a ticket and nothing more: no body, a longer one
          # (what is beyond is not read) or anything around the ticket is
          # refused as it is, and uses no ticket up.
          ticket = env['rack.input']&.read(FORM_BYTES + 1).to_s
          credential = @access.exchange(ticket) if ticket.bytesize == FORM_BYTES
          return [403, NO_STORE.merge('content-type' => 'text/plain; charset=utf-8'), [REFUSAL]] unless credential

          [200, NO_STORE.merge('content-type' => 'application/json'), [JSON.generate('credential' => credential)]]
        end
      end

      # Answers what is read by a reader: GET or HEAD of
      # /data/~<reader>/<name>, a file at the top of the shared folder
      # (SharedFilePath, which also says what a name may be). It stands in
      # front of LocalRequestGate, like Door, and whatever comes to an
      # address that begins /data/~<reader>/ ends here, however many steps
      # follow: nothing behind the gate is reached by a reader or sees one
      # (the log of requests is behind it), and a reader that is not good,
      # another method, an upgrade, a name under a folder or a
      # publication's name is answered as a file that is not there. Every
      # other address goes on to the gate.
      #
      # dir says where the shared folder is, headers what a served file
      # gets for its type, published which names are publications.
      class Reader
        ADDRESS = %r{\A/data/~([0-9a-f]{64})/(.*)\z}m
        QUIET = NO_STORE.merge('referrer-policy' => 'no-referrer').freeze
        GONE = [404, QUIET.merge('content-type' => 'text/plain'), ['Sorry, the file you are looking for is unavailable.']].freeze

        # The address a file is read at by reader: the name is one step of
        # it, whatever the name holds.
        def self.address(reader, name)
          "/data/~#{reader}/#{URI.encode_uri_component(name)}"
        end

        def initialize(app, access:, dir:, headers:, published: ->(_name) { false })
          @app = app
          @access = access
          @dir = dir
          @headers = headers
          @published = published
        end

        def call(env)
          reader, raw = env['PATH_INFO'].to_s.match(ADDRESS)&.captures
          return @app.call(env) unless reader

          head = env['REQUEST_METHOD'] == 'HEAD'
          name = readable(env, raw)
          return [GONE[0], GONE[1].dup, head ? [] : GONE[2].dup] unless name && @access.reader?(reader)

          status, headers, body = SharedFilePath.response(name, @dir.call, env, extra_headers: @headers)
          # The address holds the reader: no cache keeps what it gave, and
          # it is told to no other site.
          [status, headers.merge(QUIET), head ? [] : body]
        end

        private

        # The name asked for, read from the address once, or nil.
        def readable(env, raw)
          return nil unless %w[GET HEAD].include?(env['REQUEST_METHOD']) && !env.key?('HTTP_UPGRADE')

          name = Rack::Utils.unescape_path(raw)
          name if SharedFilePath.valid_name?(name) && !@published.call(name)
        rescue ArgumentError, EncodingError
          nil
        end
      end

      # Sends a browser that opens a page of the shared folder to the
      # address with a reader made for that opening, so that what the page
      # asks for beside itself is read by it. It stands behind
      # LocalRequestGate, which says who sent the request: only a browser
      # gets a reader, only for a file shown in an origin of its own (headers
      # says which), and never for a publication. The page's worker says
      # which request opens a page; that chooses how the file is shown and
      # lets nothing in.
      class Opener
        PLAIN = %r{\A(?:/monadic)?/data/([^/]+)\z}
        OPENING = 'HTTP_MONADIC_OPENING'

        def initialize(app, access:, dir:, headers:, published: ->(_name) { false })
          @app = app
          @access = access
          @dir = dir
          @headers = headers
          @published = published
        end

        def call(env)
          name = opened(env)
          reader = name && @access.issue_reader(env[LocalRequestGate::HOLDER])
          return @app.call(env) unless reader

          query = env['QUERY_STRING'].to_s
          [303, Reader::QUIET.merge('location' => Reader.address(reader, name) + (query.empty? ? '' : "?#{query}")), []]
        end

        private

        # The name of the file a browser opens as a page, or nil: a file
        # that is there (one that is not gets no reader, and the answer of
        # the route).
        def opened(env)
          return nil unless env['REQUEST_METHOD'] == 'GET' && env[OPENING] == 'document' &&
                            env[LocalRequestGate::REQUESTER] == :browser

          raw = env['PATH_INFO'].to_s[PLAIN, 1]
          name = raw && Rack::Utils.unescape_path(raw)
          return nil unless name && !@published.call(name)

          type = Rack::Mime.mime_type(File.extname(name), 'application/octet-stream')
          name if @headers.call(type).key?('content-security-policy') && there?(name)
        rescue ArgumentError, EncodingError
          nil
        end

        # Whether the file would be served: opened the way it is served.
        def there?(name)
          file = SharedFilePath.open(name, @dir.call)
          file&.close
          !file.nil?
        end
      end

      # Gives the app a ticket, and the app or a browser a pass for a
      # WebSocket connection. It stands behind LocalRequestGate, which says
      # who sent the request: a browser's credential gets no ticket, and a
      # connection that has not proved itself gets neither.
      class Tickets
        ISSUE = '/enter/ticket'
        PASS = '/socket/pass'
        TEXT = NO_STORE.merge('content-type' => 'text/plain; charset=utf-8').freeze

        def initialize(app, access:)
          @app = app
          @access = access
        end

        def call(env)
          path = env['PATH_INFO']
          return @app.call(env) unless [ISSUE, PASS].include?(path)
          return [405, NO_STORE.merge('allow' => 'POST'), []] unless env['REQUEST_METHOD'] == 'POST'

          role = env[LocalRequestGate::REQUESTER]
          return [200, TEXT.dup, [@access.issue_ticket]] if path == ISSUE && role == :app
          return [200, TEXT.dup, [@access.issue_pass(role, env[LocalRequestGate::HOLDER])]] if path == PASS && %i[app browser].include?(role)

          [403, NO_STORE.dup, []]
        end
      end
    end
  end
end

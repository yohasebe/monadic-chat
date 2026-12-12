# frozen_string_literal: true

# Loaded first (ruby -r) by a child process that boots the whole server from
# config.ru and drives it. The server takes requests that carry the app's
# secret only, so the child makes one for its run and its requests carry it,
# as the app's own do. Inside AsTheApp.without_secret { ... } they carry
# none, as requests from anywhere else.
require "json"
require "securerandom"
require "tempfile"
require "rack/mock_request"
require "async/http/client"
require "async/websocket/client"

module AsTheApp
  SECRET = SecureRandom.hex(32)
  FILE = Tempfile.create("app-secret").tap { |file| file.write(SECRET); file.close }
  HEADER = "Bearer #{SECRET}"

  at_exit { File.delete(FILE.path) if File.exist?(FILE.path) }
  ENV["MONADIC_APP_SECRET_FILE"] = FILE.path

  @bare = false

  class << self
    def bare?
      @bare
    end

    def without_secret
      was = @bare
      @bare = true
      yield
    ensure
      @bare = was
    end

    # Inside without_secret: as the app again, for the block.
    def with_secret
      was = @bare
      @bare = false
      yield
    ensure
      @bare = was
    end
  end

  # Requests handed straight to the app.
  Rack::MockRequest.singleton_class.prepend(Module.new do
    define_method(:env_for) do |uri = "", opts = {}|
      super(uri, opts).tap { |env| env["HTTP_AUTHORIZATION"] ||= HEADER unless AsTheApp.bare? }
    end
  end)

  # WebSocket connections. The app's page shows a pass as the connection's
  # first message and waits for the server's word that it is proved; so
  # does a connection made here.
  def self.prove(connection)
    connection.write(JSON.generate("message" => "AUTH", "pass" => Monadic::Utils::BrowserAccess.shared.issue_pass(:app)))
    connection.flush
    said = JSON.parse(connection.read.to_str)["type"]
    raise "the connection was not proved (#{said})" unless said == "proven"

    connection
  end

  Async::WebSocket::Client.singleton_class.prepend(Module.new do
    define_method(:connect) do |endpoint, *arguments, headers: [], **options, &block|
      bare = AsTheApp.bare?
      given = headers.to_a.any? { |name, _| name.to_s.casecmp?("authorization") }
      headers = headers.to_a + [["authorization", HEADER]] unless bare || given
      return super(endpoint, *arguments, headers: headers, **options) { |connection| block.call(bare ? connection : AsTheApp.prove(connection)) } if block

      connection = super(endpoint, *arguments, headers: headers, **options)
      bare ? connection : AsTheApp.prove(connection)
    end
  end)

  # Other requests over a socket.
  Async::HTTP::Client.prepend(Module.new do
    define_method(:call) do |request|
      request.headers.add("authorization", HEADER) unless AsTheApp.bare? || request.headers.include?("authorization")
      super(request)
    end
  end)
end

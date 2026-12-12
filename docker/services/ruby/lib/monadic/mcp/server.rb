# frozen_string_literal: true

require_relative "../utils/local_origin_guard"
require_relative "../utils/local_request_gate"
require_relative "token"
require 'sinatra/base'
require 'json'
require 'securerandom'
require 'time'
require 'async'
require 'async/http/endpoint'
require 'async/http/server'
require 'protocol/rack'
require_relative '../utils/debug_helper'
require_relative '../utils/error_formatter'
require_relative '../utils/extra_logger'
require_relative '../utils/environment'
require_relative 'conduit'

module Monadic
  module MCP
    class Server < Sinatra::Base
      include DebugHelper

      # Configuration
      set :bind, '127.0.0.1'
      set :public_folder, false
      set :logging, false  # Disable Sinatra logging to avoid Rack env issues with Falcon
      set :dump_errors, true
      set :show_exceptions, false
      set :raise_errors, false

      # Explicitly disable logger middleware to avoid Async::HTTP compatibility issues
      disable :logging
      set :logger, nil

      # Protocol constants
      JSONRPC_VERSION = "2.0"
      MCP_PROTOCOL_VERSION = "2025-06-18"

      # Standard JSON-RPC error codes
      PARSE_ERROR = -32700
      INVALID_REQUEST = -32600
      METHOD_NOT_FOUND = -32601
      INVALID_PARAMS = -32602
      INTERNAL_ERROR = -32603

      # Server status
      @server_running = false
      @server_thread = nil

      # No CORS headers: MCP clients are programs, not web pages, and a page
      # allowed to read the answers could call every tool with the user's
      # keys. LocalOriginGuard (mode :api) refuses any request that carries
      # an Origin, which is every request a browser page makes here.

      # Health check endpoint
      get '/health' do
        content_type :json
        {
          status: 'ok',
          version: MCP_PROTOCOL_VERSION,
          timestamp: Time.now.iso8601
        }.to_json
      end

      # There is no server-to-client stream, so GET is not allowed.
      get '/mcp' do
        halt 405, { 'Allow' => 'POST' }, ''
      end

      # Main MCP endpoint
      post '/mcp' do
        begin
          content_type :json

          # Parse JSON-RPC request
          begin
            request_data = JSON.parse(request.body.read)
          rescue JSON::ParserError => e
            return json_rpc_error(nil, "Parse error", PARSE_ERROR, e.message)
          end

          # A batch is answered with an array of the replies; notifications
          # (requests without an id) get none, and a request of only
          # notifications is answered with 202 and no body.
          if request_data.is_a?(Array)
            return json_rpc_error(nil, "Invalid Request", INVALID_REQUEST) if request_data.empty?

            replies = request_data.filter_map { |req| handle_single_request(req) }
            return accepted_without_reply if replies.empty?

            "[#{replies.join(',')}]"
          else
            handle_single_request(request_data) || accepted_without_reply
          end
        rescue => e
          puts "[MCP] Server error: #{Monadic::Utils::ErrorFormatter.scrub_identifiers(e.message)}"
          Monadic::Utils::ExtraLogger.log { e.backtrace.join("\n") }
          json_rpc_error(nil, "Internal error", INTERNAL_ERROR, e.message)
        end
      end

      private

      def accepted_without_reply
        status 202
        ""
      end

      # The JSON text of the reply, or nil for a notification.
      def handle_single_request(request)
        # A JSON-RPC response from the client (this server sends it no
        # requests) is taken without a reply.
        if request.is_a?(Hash) && request['jsonrpc'] == JSONRPC_VERSION && !request.key?('method') &&
           (request.key?('result') || request.key?('error'))
          return nil
        end

        # Validate request according to JSON-RPC 2.0
        unless request.is_a?(Hash) && request['jsonrpc'] == JSONRPC_VERSION && request['method'].is_a?(String)
          id = request.is_a?(Hash) ? request['id'] : nil
          return json_rpc_error(id.is_a?(String) || id.is_a?(Integer) ? id : nil, "Invalid Request", INVALID_REQUEST)
        end

        # A notification has no id and gets no reply (notifications/initialized
        # and the like need no action here).
        return nil unless request.key?('id')

        # ID must be string or integer, not null
        id = request['id']
        unless id.is_a?(String) || id.is_a?(Integer)
          return json_rpc_error(nil, "Invalid Request", INVALID_REQUEST)
        end

        method = request['method']
        params = request.key?('params') ? request['params'] : {}
        return json_rpc_error(id, "Invalid params", INVALID_PARAMS, "params must be an object") unless params.is_a?(Hash)

        # Route to appropriate handler
        case method
        when 'initialize'
          handle_initialize(id, params)
        when 'ping'
          json_rpc_response(id, {})
        when 'tools/list'
          handle_tools_list(id, params)
        when 'tools/call'
          handle_tool_call(id, params)
        else
          json_rpc_error(id, "Method not found", METHOD_NOT_FOUND)
        end
      end

      def handle_initialize(id, params)
        client_info = params['clientInfo'] || {}

        result = {
          protocolVersion: MCP_PROTOCOL_VERSION,
          serverInfo: {
            name: "monadic-chat",
            version: Monadic::VERSION
          },
          capabilities: {
            tools: {}
          }
        }

        json_rpc_response(id, result)
      end

      def handle_tools_list(id, _params)
        # Conduit surface: a small, stable set of capability tools (monadic_*).
        # This deliberately replaces the former per-app `app__tool` surface —
        # see lib/monadic/mcp/conduit.rb for the design rationale.
        tools = Monadic::MCP::Conduit.tools

        Monadic::Utils::ExtraLogger.log { "[MCP] Listing #{tools.length} Conduit tools" }

        json_rpc_response(id, { tools: tools })
      end

      def handle_tool_call(id, params)
        tool_name = params['name']
        arguments = params.key?('arguments') ? params['arguments'] : {}

        unless tool_name
          return json_rpc_error(id, "Missing tool name", INVALID_PARAMS)
        end
        return json_rpc_error(id, "Invalid params", INVALID_PARAMS, "arguments must be an object") unless arguments.is_a?(Hash)

        unless Monadic::MCP::Conduit.tool?(tool_name)
          return json_rpc_error(id, "Unknown tool: #{tool_name}", INVALID_PARAMS)
        end

        begin
          # Redacted once, before the text form is made from it: a secret in
          # escaped form inside the JSON text would not match its value.
          result = Monadic::Utils::SecretRedactor.redact_deep(Monadic::MCP::Conduit.call(tool_name, arguments))
          # MCP 2025-06-18 lets a tool return both human-readable text and a
          # machine-readable structuredContent object. Conduit handlers return
          # a Hash, so we surface both for calling agents.
          json_rpc_response(id, {
            content: [{ type: "text", text: JSON.pretty_generate(result) }],
            structuredContent: result
          })
        rescue ArgumentError => e
          # Bad/missing arguments are the caller's to fix — report them as
          # INVALID_PARAMS (-32602), not as a server-side INTERNAL_ERROR, so a
          # client can tell "fix your request" from "the server broke".
          json_rpc_error(id, "Invalid params", INVALID_PARAMS, e.message)
        rescue => e
          Monadic::Utils::ExtraLogger.log { "[MCP] Error executing tool #{tool_name}: #{e.message}" }
          json_rpc_error(id, "Tool execution failed", INTERNAL_ERROR, e.message)
        end
      end

      def json_rpc_response(id, result)
        {
          jsonrpc: JSONRPC_VERSION,
          id: id,
          # Results reach another vendor's agent: no secret leaves in them.
          result: Monadic::Utils::SecretRedactor.redact_deep(result)
        }.to_json
      end

      def json_rpc_error(id, message, code, data = nil)
        error = {
          jsonrpc: JSONRPC_VERSION,
          id: id,
          error: {
            code: code,
            message: Monadic::Utils::ErrorFormatter.scrub_identifiers(message)
          }
        }
        error[:error][:data] = Monadic::Utils::ErrorFormatter.scrub_identifiers(data.to_s) if data
        error.to_json
      end

      REFUSAL = 'This server takes requests that show its token only (Authorization: Bearer).'

      # What the HTTP server runs: the JSON-RPC app behind the guard that
      # turns away browser pages (any request with an Origin) and requests
      # naming another host, and behind the gate that takes a request only
      # with the token the user set (Token), whatever it asks for.
      def self.rack_app
        Rack::Builder.new do
          use Monadic::Utils::LocalOriginGuard, mode: :api
          use Monadic::Utils::LocalRequestGate, keys: Monadic::MCP::Token, refusal: REFUSAL
          use RequireJson
          run Monadic::MCP::Server
        end.to_app
      end

      # JSON-RPC over HTTP is application/json. A form, multipart or
      # text/plain body is what a page can send without asking first, so a
      # POST of any other type is refused before anything reads it (Sinatra
      # would parse a form or multipart body before the route runs).
      class RequireJson
        def initialize(app)
          @app = app
        end

        def call(env)
          if env['REQUEST_METHOD'] == 'POST' && Rack::Request.new(env).media_type != 'application/json'
            body = { jsonrpc: JSONRPC_VERSION, id: nil,
                     error: { code: INVALID_REQUEST, message: 'Content-Type must be application/json' } }.to_json
            return [415, { 'content-type' => 'application/json' }, [body]]
          end

          @app.call(env)
        end
      end

      # Interface to bind the MCP HTTP server to. In the container we bind all
      # interfaces so Docker port publishing works; on the host we stay on
      # loopback. Host-side exposure is constrained to loopback by the compose
      # publish mapping regardless of this value.
      def self.mcp_bind_host
        if defined?(Monadic::Utils::Environment) &&
           Monadic::Utils::Environment.respond_to?(:in_container?) &&
           Monadic::Utils::Environment.in_container?
          "0.0.0.0"
        else
          "127.0.0.1"
        end
      end

      # Get server status
      def self.status
        {
          enabled: CONFIG["MCP_SERVER_ENABLED"] == true || CONFIG["MCP_SERVER_ENABLED"] == "true",
          port: (CONFIG["MCP_SERVER_PORT"] || 3100).to_i,
          token: Monadic::MCP::Token.set?,
          running: defined?(@server_running) && @server_running
        }
      end

      # Stop the MCP server
      def self.stop!
        if defined?(@server_thread) && @server_thread
          @server_thread.kill
          @server_thread = nil
          @server_running = false
          puts "[MCP] Server stopped"
        end
      end

      # Start the MCP server using Async (runs in current Falcon worker)
      def self.start!
        return unless CONFIG["MCP_SERVER_ENABLED"] == true || CONFIG["MCP_SERVER_ENABLED"] == "true"

        # Without a token every request would be refused: the server is not
        # started, and says what to set.
        unless Monadic::MCP::Token.set?
          puts "[MCP] MCP_SERVER_TOKEN is not set (32 to 256 characters without spaces). The MCP server is not started."
          return
        end

        port = (CONFIG["MCP_SERVER_PORT"] || 3100).to_i

        # Inside the Ruby container we must bind all interfaces so Docker's
        # port publish (host 127.0.0.1 -> container) can reach us; the publish
        # mapping in compose keeps host exposure on loopback only. On the host
        # (dev mode) we bind loopback directly. See compose.yml MCP port note.
        bind_host = mcp_bind_host

        # Check if port is already in use
        begin
          require 'socket'
          server = TCPServer.new(bind_host, port)
          server.close
        rescue Errno::EADDRINUSE
          puts "[MCP] MCP Server port #{port} is already in use. Skipping MCP server startup."
          return
        rescue => e
          puts "[MCP] Error checking port availability: #{e.message}"
          return
        end

        # Start HTTP server as background task in current Async context
        # This runs within the Falcon worker process, sharing memory and APPS constant
        Async do |task|
          begin
            puts "[MCP] Starting MCP Server on port #{port} in worker process #{Process.pid}..."

            endpoint = Async::HTTP::Endpoint.parse("http://#{bind_host}:#{port}")

            # Create Rack app
            app = rack_app

            # Wrap Rack app for Async::HTTP::Server
            middleware = Protocol::Rack::Adapter.new(app)

            # Create and bind the server
            server = Async::HTTP::Server.new(middleware, endpoint)

            @server_running = true
            puts "[MCP] MCP Server started on port #{port}"

            # Notify via WebSocket if available
            if defined?(WebSocketHelper)
              WebSocketHelper.broadcast_mcp_status({
                enabled: true,
                port: port,
                status: "running"
              })
            end

            # Start serving. Async::HTTP::Server#run registers an accept loop on
            # the reactor and RETURNS (it does not block this task), so the
            # server keeps serving after this block ends. Therefore we must NOT
            # clear @server_running in an ensure here — doing so reported the
            # server as "not running" while it was actively serving requests.
            # The flag is cleared only on a genuine error (below) or stop!.
            server.run
          rescue => e
            puts "[MCP] Server error: #{Monadic::Utils::ErrorFormatter.scrub_identifiers(e.message)}"
            Monadic::Utils::ExtraLogger.log { e.backtrace.join("\n") }
            @server_running = false
          end
        end
      end
    end
  end
end

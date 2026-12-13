# frozen_string_literal: false

require "sinatra"
require "rack/session/pool"
require "rack/tempfile_reaper"
require "async/websocket/adapters/rack"

require_relative "lib/monadic"
require_relative "lib/monadic/utils/unlimited_session_store"
require_relative "lib/monadic/utils/local_origin_guard"
require_relative "lib/monadic/utils/local_request_gate"
require_relative "lib/monadic/utils/browser_access"
require_relative "lib/monadic/utils/socket_proof"

# What only the server does (a program that loads lib/monadic, such as a rake
# task, leaves the state folder alone). One server writes the state folder:
# this one takes its mark before anything there is read or changed, and does
# not start without it (another server, in the container or run from the
# host, may be using the folder).
begin
  Monadic::Workspace::ServerOwner.acquire!
rescue Monadic::Workspace::ServerOwner::Refused => e
  warn "[Workspace] Not starting: #{e.message}"
  Monadic::Workspace::ServerOwner.stop_server!
  raise
end

# Attachments a stopped server left half-saved are marked failed, so no chat
# treats them as usable. Reads only; writes when there is something to mark.
begin
  Monadic::Workspace::Ledger.default.reconcile_interrupted! if File.exist?(Monadic::Workspace::Ledger.default_path)
rescue StandardError => e
  puts "[Workspace] Ledger check skipped: #{e.class}"
end

# Publications a stopped server left pending are removed, and those whose
# chat's folder is gone are revoked with their copies (before any request).
begin
  revoked = Monadic::Workspace::Publications.reconcile!
  puts "[Workspace] Publications revoked: #{revoked.size}" unless revoked.empty?
rescue StandardError => e
  puts "[Workspace] Publications check skipped: #{e.class}"
end

# The workbench folders of chats the history does not keep, idle for a
# while, are removed. See lib/monadic/workbench/retention.rb.
begin
  require_relative "lib/monadic/workbench/retention"
  removed = Monadic::Workbench::Retention.sweep!
  puts "[Workbench] Folders removed: #{removed}" if removed.positive?
rescue StandardError => e
  puts "[Workbench] Folder check skipped: #{e.class}"
end

set :logging, true
set :bind, "0.0.0.0"

# First of all: only this computer's own pages and programs may use the
# server. See lib/monadic/utils/local_origin_guard.rb.
use Monadic::Utils::LocalOriginGuard

# Then: only a request that carries the secret the app made for this run
# (the entrypoint, or the development start, says where it is). Without one
# the server does not start. See lib/monadic/utils/local_request_gate.rb.
# A browser outside the app is let in with a ticket the app asks for, which
# it hands in for a credential of its own; the gate takes that too. See
# lib/monadic/utils/browser_access.rb.
# A WebSocket opened by a page carries neither: the two sockets are let
# through unproven and prove themselves with their first message. See
# lib/monadic/utils/socket_proof.rb.
browser_access = Monadic::Utils::BrowserAccess.shared
use Monadic::Utils::BrowserAccess::Door, access: browser_access, dir: File.join(__dir__, "public")
# What a page of the shared folder reads beside itself, by the reader in
# its address, is answered here and reaches nothing behind the gate.
shared_file_headers = ->(type) { SHARED_FILE_HEADERS.call(type) }
published_name = ->(name) { Monadic::Workspace::Publications.public_name?(name) }
use Monadic::Utils::BrowserAccess::Reader,
    access: browser_access,
    dir: -> { Monadic::Utils::Environment.data_path },
    headers: shared_file_headers,
    published: published_name
use Monadic::Utils::LocalRequestGate,
    keys: Monadic::Utils::LocalRequestGate::Keys.new(
      app: Monadic::Utils::LocalRequestGate::AppSecret.read(ENV.fetch("MONADIC_APP_SECRET_FILE")),
      browser: browser_access
    ),
    sockets: %w[/ /work-screen]
use Monadic::Utils::BrowserAccess::Tickets, access: browser_access
use Monadic::Utils::BrowserAccess::Opener,
    access: browser_access,
    dir: -> { Monadic::Utils::Environment.data_path },
    headers: shared_file_headers,
    published: published_name

# A candidate's image on the workbench, served here so its address (which
# holds the permission) is not written to the access log. See
# lib/monadic/workbench/asset_server.rb.
require_relative "lib/monadic/workbench/asset_server"
use Monadic::Workbench::AssetServer,
    live: ->(tab_id) { WebSocketHelper.live_generation(tab_id) }

# The work screen's worker scripts load nothing and run no text as code.
# See lib/monadic/workbench/worker_policy.rb.
require_relative "lib/monadic/workbench/worker_policy"
use Monadic::Workbench::WorkerPolicy

# A page's answer to what the server asked its work screen (a look),
# taken here so that its address (which holds the permission) is not
# written to the access log. See lib/monadic/workbench/capture_server.rb.
require_relative "lib/monadic/workbench/capture_server"
use Monadic::Workbench::CaptureServer

# A page stopping its answer while the tab's connection waits for it, taken
# here so that its address (which holds the permission) is not written to
# the access log. See lib/monadic/utils/reply_cancel_server.rb.
require_relative "lib/monadic/utils/reply_cancel_server"
use Monadic::Utils::ReplyCancelServer

# The chat a page's request is for, fixed from its tab before anything reads
# its body (Rack writes file parts to disk while parsing). See
# lib/monadic/workspace/chat_request_scope.rb.
require_relative "lib/monadic/workspace/chat_request_scope"
use Monadic::Workspace::ChatRequestScope,
    paths: [Monadic::Routes::AttachmentRoutes::PATH],
    session_lookup: ->(tab_id) { WebSocketHelper.live_session(tab_id) },
    state_lookup: ->(tab_id) { WebSocketHelper.fetch_http_session_state(tab_id) }

# Remove the temporary files Rack writes for multipart uploads once the
# response is sent; left alone they stay until garbage collection.
use Rack::TempfileReaper

# A conversation to import is read in memory: no temporary file is made of
# it.
use Monadic::Workspace::UploadInMemory, paths: ["/load"]

# Attachments: the chat fixed from the tab, then the size cap, both before
# anything reads the request body.
use Monadic::Workspace::UploadContext,
    paths: [Monadic::Routes::AttachmentRoutes::PATH],
    state_lookup: ->(tab_id) { WebSocketHelper.fetch_http_session_state(tab_id) }
# Every upload, likewise capped before anything reads the body: Rack writes
# file parts to disk while parsing, with no total limit of its own.
use Monadic::Workspace::UploadLimit, limits: {
  Monadic::Routes::AttachmentRoutes::PATH => Monadic::Workspace::UploadLimit::DEFAULT_MAX_BYTES,
  "/load" => SESSION_LOAD_MAX_BYTES,
  # The route checks the file itself; this stops the body first, with room
  # for the multipart framing around the file.
  "/library/import" => LIBRARY_IMPORT_MAX_BYTES + 1_000_000
}

# The only session middleware (the routes and the WebSocket use this one).
# In memory, with no size limit on a session; sessions left idle are removed
# so the pool does not grow without bound (see unlimited_session_store.rb).
use Rack::Session::CappedPool, key: 'monadic.session',
                               expire_after: 86400,  # 24 hours
                               max_sessions: (ENV['SESSION_MAX_COUNT'] || 50).to_i,
                               max_session_bytes: (ENV['SESSION_MAX_BYTES'] || 16 * 1024 * 1024).to_i

# Middleware to start MCP server once Async reactor is running
class MCPServerStarter
  def initialize(app)
    @app = app
    @started = false
    @mutex = Mutex.new
  end

  def call(env)
    # Start MCP server on first request (Async reactor is now running).
    # A connection that has not proved itself starts nothing.
    unproven = env[Monadic::Utils::LocalRequestGate::REQUESTER] == :unproven
    @mutex.synchronize do
      unless @started || unproven
        if defined?(Monadic::MCP::Server)
          Monadic::MCP::Server.start!
        end
        @started = true
      end
    end

    @app.call(env)
  end
end

use MCPServerStarter
run Sinatra::Application

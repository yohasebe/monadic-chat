# frozen_string_literal: false

require_relative "../utils/shared_file_path"

# Static file serving, documentation, and root page routes

# Prevent aggressive browser/WebView caching of JS/CSS assets in dev mode.
# In production (Electron), the timestamp query parameter handles cache busting.
before do
  if ENV['DEBUG_MODE'] == 'true'
    response.headers['Cache-Control'] = 'no-cache, no-store, must-revalidate'
    response.headers['Pragma'] = 'no-cache'
    response.headers['Expires'] = '0'
  end
end

# Accept requests from the client
get "/" do
  # The chat's socket. It is answered before anything else here: the
  # connection has not proved who opened it yet (SocketProof), and nothing,
  # the session included, is made or read for it until it has.
  halt(websocket_handler(env) || 400) if Monadic::Utils::LocalRequestGate.upgrade?(env)

  # Use bundle file mtime for cache busting — changes only when bundle is rebuilt.
  # In dev mode, Cache-Control: no-cache (above) ensures fresh assets regardless.
  bundle_path = File.join(settings.public_folder, "js/monadic.bundle.min.js")
  @timestamp = File.exist?(bundle_path) ? File.mtime(bundle_path).to_i : Time.now.to_i

  # Dev mode (host Falcon, not the baked-in container image) loads the raw JS
  # source files instead of the prebuilt bundle, so edits reflect on reload
  # with no rebuild step to get stale. The list/order SSOT is the FILES array
  # in scripts/build_js_bundle.mjs (the bundler is a plain concatenation, so
  # individual <script> tags in that order are equivalent). The same array is
  # parsed by test/frontend/bundle-order.test.js. Falls back to the bundle if
  # the list can't be read for any reason.
  @dev_js_files = nil
  unless Monadic::Utils::Environment.in_container?
    begin
      build_script = File.expand_path("../../../../scripts/build_js_bundle.mjs", settings.public_folder)
      if File.exist?(build_script)
        m = File.read(build_script).match(/const FILES = \[(.*?)\]/m)
        files = m ? m[1].scan(/"([^"]+)"/).flatten : []
        @dev_js_files = files unless files.empty?
      end
    rescue StandardError
      @dev_js_files = nil
    end
  end
  # Always-fresh cache-buster for the raw dev files (one value per request).
  @dev_js_cachebust = Time.now.to_i
  # In dev mode, bust CSS the same way. Keying CSS to the bundle mtime made
  # every stylesheet edit invisible until the JS bundle was next rebuilt —
  # browsers kept serving the cached copy for the unchanged URL.
  @timestamp = @dev_js_cachebust unless @dev_js_files.nil?

  session[:parameters] ||= {}
  session[:messages] ||= []
  session[:version] = Monadic::VERSION
  session[:docker] = Monadic::Utils::Environment.in_container?

  # Get UI language from environment variable (set by Electron app)
  @ui_language = ENV['UI_LANGUAGE'] || 'en'

  # Pass DEBUG_MODE to template for conditional local documentation link
  @debug_mode = CONFIG["DEBUG_MODE"] || false

  erb :index
end

# The work screen's socket: the page watches its chat's browser
# (lib/monadic/work_screen.rb).
get "/work-screen" do
  halt 400 unless Monadic::Utils::LocalRequestGate.upgrade?(env)

  Monadic::WorkScreen.serve(env) || halt(400)
end

# Serve local development documentation in debug mode (internal docs_dev)
# NOTE: This MUST come before the /docs/?* route to avoid matching /docs_dev/ as /docs/_dev/
get "/docs_dev/?*" do
  # Only serve docs_dev in debug mode
  unless CONFIG["DEBUG_MODE"]
    status 404
    return "Documentation not available in production mode"
  end

  # Get the requested path (remove leading /docs_dev/)
  requested_path = params[:splat].first || ""

  # Security: prevent path traversal attacks
  requested_path = requested_path.gsub(/\.\./, "")

  # Determine the docs_dev root directory (relative to lib/monadic.rb)
  # From docker/services/ruby/lib/monadic.rb to docs_dev/
  docs_dev_root = File.expand_path("../../../../../../../docs_dev", __FILE__)

  # Log the request for debugging
  Monadic::Utils::ExtraLogger.log { "[DEBUG_MODE] Docs_dev request: requested_path='#{requested_path}', docs_dev_root='#{docs_dev_root}'" }

  # Build the full file path
  if requested_path.empty?
    file_path = File.join(docs_dev_root, "index.html")
  else
    file_path = File.join(docs_dev_root, requested_path)
  end

  Monadic::Utils::ExtraLogger.log { "[DEBUG_MODE] Trying to serve: #{file_path}" }

  # Check if file exists and is within docs_dev directory
  if File.exist?(file_path) && !File.directory?(file_path)
    real_file_path = File.realpath(file_path)
    real_docs_dev_root = File.realpath(docs_dev_root)

    if real_file_path.start_with?(real_docs_dev_root)
      ext = File.extname(file_path)
      content_type DOCS_CONTENT_TYPE_MAP[ext] || "text/plain"

      Monadic::Utils::ExtraLogger.log { "[DEBUG_MODE] Serving file: #{file_path} (#{DOCS_CONTENT_TYPE_MAP[ext]})" }
      send_file file_path
    else
      Monadic::Utils::ExtraLogger.log { "[DEBUG_MODE] Security violation: #{real_file_path} not within #{real_docs_dev_root}" }
      status 403
      "Access forbidden"
    end
  else
    Monadic::Utils::ExtraLogger.log { "[DEBUG_MODE] File not found or is directory: #{file_path}" }
    status 404
    "File not found: #{requested_path}"
  end
end

# Serve local documentation in debug mode (public docs)
get "/docs/?*" do
  # Only serve docs in debug mode
  unless CONFIG["DEBUG_MODE"]
    status 404
    return "Documentation not available in production mode"
  end

  # Get the requested path (remove leading /docs/)
  requested_path = params[:splat].first || ""

  # Security: prevent path traversal attacks
  requested_path = requested_path.gsub(/\.\./, "")

  # Determine the docs root directory (relative to lib/monadic.rb)
  # From docker/services/ruby/lib/monadic.rb to docs/
  docs_root = File.expand_path("../../../../../../../docs", __FILE__)

  # Log the request for debugging
  Monadic::Utils::ExtraLogger.log { "[DEBUG_MODE] Docs request: requested_path='#{requested_path}', docs_root='#{docs_root}'" }

  # Build the full file path
  if requested_path.empty?
    file_path = File.join(docs_root, "index.html")
  else
    file_path = File.join(docs_root, requested_path)
  end

  Monadic::Utils::ExtraLogger.log { "[DEBUG_MODE] Trying to serve: #{file_path}" }

  # Check if file exists and is within docs directory
  if File.exist?(file_path) && !File.directory?(file_path)
    real_file_path = File.realpath(file_path)
    real_docs_root = File.realpath(docs_root)

    if real_file_path.start_with?(real_docs_root)
      ext = File.extname(file_path)
      content_type DOCS_CONTENT_TYPE_MAP[ext] || "text/plain"

      Monadic::Utils::ExtraLogger.log { "[DEBUG_MODE] Serving file: #{file_path} (#{DOCS_CONTENT_TYPE_MAP[ext]})" }
      send_file file_path
    else
      Monadic::Utils::ExtraLogger.log { "[DEBUG_MODE] Security violation: #{real_file_path} not within #{real_docs_root}" }
      status 403
      "Access forbidden"
    end
  else
    Monadic::Utils::ExtraLogger.log { "[DEBUG_MODE] File not found or is directory: #{file_path}" }
    status 404
    "File not found: #{requested_path}"
  end
end

# Files in the shared folder are written by tools and by code the models
# write. A page among them must not run as the app: served from the app's
# own origin, its scripts could drive the app like the app's own page. So
# documents that can run scripts are sandboxed into an origin of their own
# (scripts still run, e.g. interactive plots; the app's server refuses their
# requests as coming from another origin). Not applied to every file: Chrome
# does not open PDFs in a sandboxed document.
SHARED_ACTIVE_TYPES = %w[text/html application/xhtml+xml image/svg+xml text/xml application/xml text/vtt application/x-subrip].freeze
SHARED_SANDBOX_POLICY = "sandbox allow-scripts allow-forms allow-modals allow-popups allow-popups-to-escape-sandbox allow-downloads"
# What a served file gets for its type. No cache keeps such a file: each
# showing of it is an answer of this server.
SHARED_FILE_HEADERS = lambda do |type|
  SHARED_ACTIVE_TYPES.include?(type) ? { "content-security-policy" => SHARED_SANDBOX_POLICY, "cache-control" => "no-store" } : {}
end

def fetch_file(file_name)
  # Everything (name checks, opening once and never through a link, ranges,
  # 304) is in Monadic::Utils::SharedFilePath.response, so the specs exercise
  # the same code; what is served is the file it opened. A name starting with
  # pub_ (in any case) is a publication: answered from the ledger alone
  # (Monadic::Workspace::Publications.response), never from the shared folder.
  status_code, response_headers, response_body =
    if Monadic::Workspace::Publications.public_name?(file_name)
      Monadic::Workspace::Publications.response(file_name, request.env, extra_headers: SHARED_FILE_HEADERS)
    else
      Monadic::Utils::SharedFilePath.response(file_name, Monadic::Utils::Environment.data_path, request.env,
                                              extra_headers: SHARED_FILE_HEADERS)
    end
  status status_code
  headers response_headers
  body response_body
end

get "/monadic/data/:file_name" do
  fetch_file(params[:file_name])
end

get "/data/:file_name" do
  fetch_file(params[:file_name])
end

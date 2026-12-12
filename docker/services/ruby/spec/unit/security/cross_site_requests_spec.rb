# frozen_string_literal: true

require "spec_helper"
require "json"
require "open3"
require "tmpdir"
require "rbconfig"
require_relative "../../support/app_probe"

# The whole web app, booted from config.ru as the server boots it, asked how
# it treats requests a web page on the same computer could send. Booted in a
# child process with its own HOME, so nothing of the user's config, data or
# keys is read and the specs' own stubs do not shape the answers.
RSpec.describe "Web app and requests from other sites" do
  # Methods, not constants: a constant here would be defined on Object and
  # collide with other specs' constants of the same name.
  def app_root
    File.expand_path("../../..", __dir__)
  end

  def probe_script
    <<~'RUBY'
    require "rack"
    require "rack/mock_request"
    require "tempfile"
    require "json"
    app, = Rack::Builder.parse_file("config.ru")
    req = Rack::MockRequest.new(app)
    # No command runs in a container from this probe: the uploads it sends
    # would otherwise reach the Python container (PDF and document text).
    Monadic::Shell.singleton_class.prepend(Module.new do
      define_method(:capture) do |_argv, **|
        ["", "not run in this probe", Struct.new(:success?, :exitstatus).new(false, 1)]
      end
    end)
    data = File.join(Dir.home, "monadic", "data")
    # A page of a chat (its tab): a file it uploads is kept as that chat's
    # attachment.
    probe_chat = Monadic::Workspace::Ids.generate(:chat)
    WebSocketHelper.singleton_class.prepend(Module.new do
      define_method(:fetch_http_session_state) do |tab_id|
        tab_id == "probe-tab" ? { chat_id: probe_chat, parameters: { "app_name" => "ChatOpenAI" } } : super(tab_id)
      end
    end)
    # A file part (field), with a purpose part when given (an attachment).
    form = lambda do |field, name, body, purpose: nil|
      head = purpose ? "--B\r\nContent-Disposition: form-data; name=\"purpose\"\r\n\r\n#{purpose}\r\n" : ""
      "#{head}--B\r\nContent-Disposition: form-data; name=\"#{field}\"; filename=\"#{name}\"\r\n" \
        "Content-Type: application/octet-stream\r\n\r\n#{body}\r\n--B--\r\n"
    end
    # Every temporary file Rack makes for an upload, held here so garbage
    # collection cannot remove it before it is counted.
    made = []
    factory = lambda do |filename, _type|
      Tempfile.new(["RackMultipart", File.extname(filename.to_s)]).tap { |file| made << file }
    end
    upload = lambda do |name, headers, path: "/attachments?tab_id=probe-tab", field: "file"|
      env = { input: form.call(field, name, "ID3", purpose: "document"), "CONTENT_TYPE" => "multipart/form-data; boundary=B",
              "HTTP_HOST" => "localhost:4567", "rack.multipart.tempfile_factory" => factory }.merge(headers)
      status = req.post("http://localhost:4567#{path}", env).status
      kept = File.exist?(File.join(data, name)) || Dir.glob(File.join(data, "conversations", "*", "inputs", "*__#{name}")).any?
      { "status" => status, "written" => kept }
    end
    ws = lambda do |headers|
      env = { "HTTP_HOST" => "localhost:4567", "HTTP_UPGRADE" => "websocket", "HTTP_CONNECTION" => "Upgrade",
              "HTTP_SEC_WEBSOCKET_VERSION" => "13", "HTTP_SEC_WEBSOCKET_KEY" => "dGhlIHNhbXBsZSBub25jZQ==" }.merge(headers)
      begin
        req.get("http://localhost:4567/", env).status
      rescue StandardError => e
        "raised #{e.class}" # reached the WebSocket handler, which needs a real socket
      end
    end
    out = {
      "upload_other_site" => upload.call("a.txt", { "HTTP_ORIGIN" => "http://evil.example" }),
      "upload_null_origin" => upload.call("b.txt", { "HTTP_ORIGIN" => "null" }),
      "upload_rebinding" => upload.call("c.txt", { "HTTP_HOST" => "evil.example:4567", "HTTP_ORIGIN" => "http://evil.example:4567" }),
      "upload_own_page" => upload.call("d.txt", { "HTTP_ORIGIN" => "http://localhost:4567" }),
      "upload_no_origin" => upload.call("e.txt", {}),
      "attachment_other_site" => upload.call("g.mp4", { "HTTP_ORIGIN" => "http://evil.example" }, path: "/attachments?tab_id=t1", field: "file"),
      "uploads_at_top" => %w[a.txt b.txt c.txt d.txt e.txt].select { |name| File.exist?(File.join(data, name)) },
      "ws_other_site" => ws.call({ "HTTP_ORIGIN" => "http://evil.example" }),
      "ws_null_origin" => ws.call({ "HTTP_ORIGIN" => "null" }),
      "ws_own_page" => ws.call({ "HTTP_ORIGIN" => "http://localhost:4567" }),
      "read_other_host" => req.get("http://localhost:4567/", "HTTP_HOST" => "evil.example:4567").status,
      "read_own_host" => req.get("http://localhost:4567/", "HTTP_HOST" => "localhost:4567").status,
      "protection_reaction" => Sinatra::Application.protection[:reaction].to_s
    }

    # A URL named after an app (GET /<app>) is only the shortcut to a file in
    # the shared folder: any page can send it, and it must start no
    # containers and leave the session alone. Container starts are counted.
    starts = []
    Monadic::Utils::ContainerDependencies.singleton_class.prepend(Module.new do
      define_method(:ensure_services_async) { |name, **| (starts << name) && false }
    end)
    app_url = "/" + APPS.keys.first.to_s.gsub(/\s+/, "_").downcase
    legacy = lambda do |site|
      env = Rack::MockRequest.env_for("http://localhost:4567#{app_url}", "HTTP_HOST" => "localhost:4567")
      env["HTTP_SEC_FETCH_SITE"] = site if site
      status, headers, = app.call(env)
      params = env["rack.session"] && (env["rack.session"][:parameters] || env["rack.session"]["parameters"])
      { "status" => status, "location" => headers["location"].to_s.sub(%r{\Ahttps?://[^/]+}, ""),
        "hint" => params && params["app_name"] }
    end
    # Each upload is capped before its body is read: a request declaring one
    # byte over the limit is refused, an ordinary one is not.
    caps = { "/attachments" => [Monadic::Workspace::UploadLimit::DEFAULT_MAX_BYTES, "file"],
             "/load" => [SESSION_LOAD_MAX_BYTES, "file"],
             "/library/import" => [LIBRARY_IMPORT_MAX_BYTES + 1_000_000, "libraryFile"] }
    out["caps"] = caps.to_h do |path, (limit, field)|
      # An attachment is sent from a chat's page (its tab).
      url = "http://localhost:4567#{path}#{'?tab_id=probe-tab' if path == '/attachments'}"
      over = req.post(url, input: form.call(field, "x.mp3", "ID3"),
                      "CONTENT_TYPE" => "multipart/form-data; boundary=B", "HTTP_HOST" => "localhost:4567",
                      "HTTP_ORIGIN" => "http://localhost:4567", "CONTENT_LENGTH" => (limit + 1).to_s)
      small = req.post(url, input: form.call(field, "x.mp3", "ID3"),
                       "CONTENT_TYPE" => "multipart/form-data; boundary=B", "HTTP_HOST" => "localhost:4567",
                       "HTTP_ORIGIN" => "http://localhost:4567")
      [path, { "over" => over.status, "over_reason" => (JSON.parse(over.body)["reason"] rescue nil), "small" => small.status }]
    end

    out["legacy_url"] = app_url
    out["legacy_bookmark"] = legacy.call("none")
    out["legacy_other_site"] = legacy.call("cross-site")
    out["legacy_starts"] = starts

    # Documents in the shared folder that can run scripts are served in a
    # sandbox of their own origin, under every name the folder is served by.
    { "page.html" => "<p>x</p>", "chart.svg" => "<svg xmlns='http://www.w3.org/2000/svg'/>", "photo.png" => "PNG", "doc.pdf" => "%PDF" }
      .each { |name, body| File.write(File.join(data, name), body) }
    served = lambda do |path|
      r = req.get("http://localhost:4567#{path}", "HTTP_HOST" => "localhost:4567")
      { "status" => r.status, "csp" => r.headers["content-security-policy"], "nosniff" => r.headers["x-content-type-options"] }
    end
    out["serve_html"] = served.call("/data/page.html")
    out["serve_html_alias"] = served.call("/monadic/data/page.html")
    out["serve_svg"] = served.call("/data/chart.svg")
    out["serve_png"] = served.call("/data/photo.png")
    out["serve_pdf"] = served.call("/data/doc.pdf")
    out["serve_root_redirect"] = req.get("http://localhost:4567/page.html", "HTTP_HOST" => "localhost:4567").headers["location"].to_s

    # Every pub_ name, in any case, is answered from the ledger alone: files
    # of those names in the shared folder (an old copy, one of the new form
    # that is not recorded) are not served, by GET, HEAD or a range.
    pub_names = ["pub_a_#{'a' * 16}.mp4", "pub_#{'b' * 16}.mp4", "PUB_#{'b' * 16}.mp4", "Pub_j_#{'c' * 16}.vtt"]
    pub_names.each { |name| File.write(File.join(data, name), "SHARED") }
    out["serve_pub"] = pub_names.flat_map do |name|
      %w[/data/ /monadic/data/].flat_map do |prefix|
        url = "http://localhost:4567#{prefix}#{name}"
        [req.get(url, "HTTP_HOST" => "localhost:4567"), req.head(url, "HTTP_HOST" => "localhost:4567"),
         req.get(url, "HTTP_HOST" => "localhost:4567", "HTTP_RANGE" => "bytes=0-1")].map { |r| [r.status, r.body.include?("SHARED")] }
      end
    end.uniq

    # WebSockets over a real socket: the own page must actually connect and
    # receive the first message, not merely avoid a 403.
    require "async"
    require "async/http/endpoint"
    require "async/http/server"
    require "async/websocket/client"
    require "protocol/rack"
    require "socket"
    port = (probe = TCPServer.new("127.0.0.1", 0)).addr[1]
    probe.close
    endpoint = Async::HTTP::Endpoint.parse("http://127.0.0.1:#{port}")
    Async do |task|
      server = task.async { Async::HTTP::Server.new(Protocol::Rack::Adapter.new(app), endpoint).run }
      task.sleep(0.2)
      # The page asks for a pass over HTTP and shows it as the connection's
      # first message; first: is what a connection sends instead.
      pass = -> { req.post("http://localhost:4567/socket/pass", "HTTP_HOST" => "localhost:4567").body }
      connect = lambda do |origin, first: :pass|
        client_endpoint = Async::HTTP::Endpoint.parse("http://127.0.0.1:#{port}/?tab_id=probe-#{rand(1_000_000)}")
        first = JSON.generate("message" => "AUTH", "pass" => pass.call) if first == :pass
        # As a page opens it: the connection itself carries nothing.
        AsTheApp.without_secret do
          Async::WebSocket::Client.connect(client_endpoint, headers: [["origin", origin]]) do |conn|
            if first
              conn.write(first)
              conn.flush
            end
            messages = Array.new(first ? 2 : 1) { task.with_timeout(10) { conn.read } }
            messages.all? ? "connected:#{messages.map { |message| JSON.parse(message.to_str)["type"] }.join(",")}" : "closed"
          end
        end
      rescue Async::WebSocket::ConnectionError => e
        "refused:#{e.message[/\d{3}/] || "negotiation"}"
      rescue Protocol::WebSocket::ClosedError => e
        "closed:#{e.code}"
      rescue StandardError => e
        "error:#{e.class}"
      end
      own = "http://127.0.0.1:#{port}"
      live_before = WebSocketHelper.class_variable_get(:@@connections_by_session).size
      # The server's wait for the first message, made short for the
      # connection that sends none.
      Monadic::Utils::SocketProof.send(:remove_const, :SECONDS)
      Monadic::Utils::SocketProof.const_set(:SECONDS, 2)
      out["ws_socket_no_proof"] = [
        connect.call(own, first: JSON.generate("message" => "AUTH", "pass" => "0" * 64)),
        connect.call(own, first: JSON.generate("message" => "CHECK_TOKEN")),
        connect.call(own, first: JSON.generate("message" => "AUTH", "pass" => req.post("http://localhost:4567/enter/ticket", "HTTP_HOST" => "localhost:4567").body)),
        connect.call(own, first: nil)
      ]
      used = pass.call
      out["ws_socket_pass_twice"] = [connect.call(own, first: JSON.generate("message" => "AUTH", "pass" => used)),
                                     connect.call(own, first: JSON.generate("message" => "AUTH", "pass" => used))]
      out["ws_socket_no_proof_registered"] = WebSocketHelper.class_variable_get(:@@connections_by_session).size - live_before
      out["ws_socket_own_page"] = connect.call(own)

      # What is the app's alone: a browser the app let in sends the same
      # message over its own proved connection, and nothing changes.
      access = Monadic::Utils::BrowserAccess.shared
      credential = access.exchange(access.issue_ticket)
      mcp_before = CONFIG["MCP_SERVER_ENABLED"]
      mcp_set_by = lambda do |role|
        proof = role == :app ? access.issue_pass(:app) : access.issue_pass(:browser, access.holder_of(credential))
        AsTheApp.without_secret do
          endpoint_for = Async::HTTP::Endpoint.parse("http://127.0.0.1:#{port}/?tab_id=probe-mcp-#{role}")
          Async::WebSocket::Client.connect(endpoint_for, headers: [["origin", own]]) do |conn|
            say = ->(message) { conn.write(JSON.generate(message)); conn.flush }
            say.call("message" => "AUTH", "pass" => proof)
            say.call("message" => "UPDATE_MCP_CONFIG", "enabled" => "set by #{role}")
            say.call("message" => "PING")
            task.with_timeout(10) { nil until JSON.parse(conn.read.to_str)["type"] == "pong" }
          end
        end
        CONFIG["MCP_SERVER_ENABLED"]
      end
      out["mcp_config_unchanged_by_browser"] = mcp_set_by.call(:browser) == mcp_before
      out["mcp_config_by_app"] = mcp_set_by.call(:app)
      CONFIG["MCP_SERVER_ENABLED"] = mcp_before
      out["ws_socket_other_site"] = connect.call("http://evil.example")
      out["ws_socket_null"] = connect.call("null")
      server.stop
    end
    # Uploads leave no temporary files behind once answered.
    out["upload_tempfiles_made"] = made.size
    out["upload_tempfiles_left"] = made.count { |file| file.path && File.exist?(file.path) }
    STDOUT.puts "PROBE #{out.to_json}"
    STDOUT.flush
    exit!(0)
    RUBY
  end

  def probe
    Dir.mktmpdir("cross-site-home") do |home|
      tmp = File.join(home, "tmp")
      Dir.mkdir(tmp)
      env = { "HOME" => home, "IN_CONTAINER" => "false", "EXTRA_LOGGING" => nil, "TMPDIR" => tmp }
      out, status = Open3.capture2e(env, RbConfig.ruby, "-r", AppProbe::AS_THE_APP, "-e", probe_script, chdir: app_root)
      line = out.lines.find { |l| l.start_with?("PROBE ") }
      raise "probe failed (#{status.exitstatus}):\n#{out.lines.last(20).join}" unless line

      JSON.parse(line.delete_prefix("PROBE "))
    end
  end

  # One boot for all examples.
  before(:all) { @result = probe }


  it "caps every upload before reading it, and lets an ordinary one through" do
    expect(@result["caps"].keys).to contain_exactly("/attachments", "/load", "/library/import")
    @result["caps"].each do |path, r|
      expect(r["over"]).to eq(413), path
      expect(r["over_reason"]).to eq("too_large"), path
      expect(r["small"]).not_to eq(413), path
    end
  end

  it "treats a URL named after an app as a file shortcut that starts nothing and changes no session" do
    expected = { "status" => 302, "location" => "/data#{@result['legacy_url']}", "hint" => nil }
    expect(@result["legacy_bookmark"]).to eq(expected)
    expect(@result["legacy_other_site"]).to eq(expected)
    expect(@result["legacy_starts"]).to eq([])
  end

  it "refuses uploads from other sites, null origins and rebinding pages, and writes nothing" do
    %w[upload_other_site upload_null_origin upload_rebinding attachment_other_site].each do |key|
      expect(@result[key]).to eq({ "status" => 403, "written" => false }), key
    end
  end

  it "removes the temporary files of uploads once answered" do
    expect(@result["upload_tempfiles_made"]).to be >= 2
    expect(@result["upload_tempfiles_left"]).to eq(0)
  end

  it "still takes uploads from its own page and from programs, kept in the chat's folder" do
    expect(@result["upload_own_page"]).to eq({ "status" => 201, "written" => true })
    expect(@result["upload_no_origin"]).to eq({ "status" => 201, "written" => true })
    expect(@result["uploads_at_top"]).to eq([])
  end

  it "refuses WebSocket connections from other sites and lets its own page through" do
    expect(@result["ws_other_site"]).to eq(403)
    expect(@result["ws_null_origin"]).to eq(403)
    expect(@result["ws_own_page"]).not_to eq(403)
  end

  it "connects its own page over a real socket and refuses other sites" do
    expect(@result["ws_socket_own_page"]).to eq("connected:proven,apps")
    expect(@result["ws_socket_other_site"]).to start_with("refused")
    expect(@result["ws_socket_null"]).to start_with("refused")
  end

  it "does nothing for a connection until its first message shows a pass, good once" do
    *shown, silent = @result["ws_socket_no_proof"]
    expect(shown).to eq(["closed:4401"] * 3)
    expect(silent).to start_with("closed")
    expect(@result["ws_socket_pass_twice"]).to eq(["connected:proven,apps", "closed:4401"])
    expect(@result["ws_socket_no_proof_registered"]).to be <= 1
  end

  it "changes the MCP server's settings for the app's connection, not for a browser's" do
    expect(@result["mcp_config_unchanged_by_browser"]).to be(true)
    expect(@result["mcp_config_by_app"]).to eq("set by app")
  end

  it "serves shared pages and SVGs sandboxed, and images and PDFs as they are" do
    %w[serve_html serve_html_alias serve_svg].each do |key|
      expect(@result[key]["status"]).to eq(200), key
      expect(@result[key]["csp"]).to start_with("sandbox allow-scripts"), key
      expect(@result[key]["csp"]).not_to include("allow-same-origin"), key
    end
    %w[serve_png serve_pdf].each do |key|
      expect(@result[key]).to include("status" => 200, "csp" => nil), key
    end
    %w[serve_html serve_png serve_pdf].each { |key| expect(@result[key]["nosniff"]).to eq("nosniff"), key }
    expect(@result["serve_root_redirect"]).to end_with("/data/page.html")
  end

  it "answers every pub_ name from the ledger, never with a file of that name in the shared folder" do
    expect(@result["serve_pub"]).to eq([[404, false]])
  end

  it "answers only requests naming this computer" do
    expect(@result["read_other_host"]).to eq(403)
    expect(@result["read_own_host"]).to eq(200)
  end

  it "has Rack::Protection refuse, not just drop the session" do
    expect(@result["protection_reaction"]).to eq("deny")
  end
end

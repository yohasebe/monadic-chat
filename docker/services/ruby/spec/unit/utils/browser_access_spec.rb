# frozen_string_literal: true

require "spec_helper"
require "json"
require "rack/mock_request"
require "securerandom"
require_relative "../../../lib/monadic/utils/local_request_gate"
require "rack/lint"
require_relative "../../../lib/monadic/utils/local_origin_guard"
require_relative "../../../lib/monadic/utils/browser_access"

RSpec.describe Monadic::Utils::BrowserAccess do
  let(:now) { [1000.0] }
  let(:access) { described_class.new(clock: -> { now[0] }) }

  describe "a ticket" do
    it "is good for one credential, once" do
      ticket = access.issue_ticket
      credential = access.exchange(ticket)

      expect(credential).to match(described_class::FORM)
      expect(credential).not_to eq(ticket)
      expect(access.match?(credential)).to be(true)
      expect(access.exchange(ticket)).to be_nil
    end

    it "is not a credential itself" do
      expect(access.match?(access.issue_ticket)).to be(false)
    end

    it "is good for a minute" do
      early = access.issue_ticket
      late = access.issue_ticket
      now[0] += described_class::TICKET_SECONDS - 1
      expect(access.exchange(early)).not_to be_nil
      now[0] += 1

      expect(access.exchange(late)).to be_nil
    end

    it "gives one credential when it is handed in by many at once" do
      ticket = access.issue_ticket
      given = Array.new(16) { Thread.new { access.exchange(ticket) } }.map(&:value).compact

      expect(given.length).to eq(1)
    end

    it "is nothing made up, cut short, or not text" do
      real = access.issue_ticket
      [SecureRandom.hex(32), real[0, 63], "#{real}0", "#{real}\n", real.upcase.tr("0-9", "g"), "", nil, 7, [real]].each do |other|
        expect(access.exchange(other)).to be_nil
      end
      expect(access.exchange(real)).not_to be_nil
    end

    it "pushes out the oldest when too many wait" do
      first = access.issue_ticket
      rest = Array.new(described_class::MAX_TICKETS) { access.issue_ticket }

      expect(access.exchange(first)).to be_nil
      expect(rest.map { |ticket| access.exchange(ticket) }).to all(be_a(String))
    end
  end

  describe "a credential" do
    it "is nothing made up, and nothing that is not text" do
      [SecureRandom.hex(32), "", nil, 7, "x" * 64].each { |other| expect(access.match?(other)).to be(false) }
    end

    it "lasts as long as the server, however much time passes" do
      credential = access.exchange(access.issue_ticket)
      now[0] += 1_000_000

      expect(access.match?(credential)).to be(true)
    end

    it "pushes out the oldest when too many browsers were let in" do
      first = access.exchange(access.issue_ticket)
      rest = Array.new(described_class::MAX_BROWSERS) { access.exchange(access.issue_ticket) }

      expect(access.match?(first)).to be(false)
      expect(rest).to all(satisfy { |credential| access.match?(credential) })
    end

    it "is not shown when the store is printed" do
      credential = access.exchange(access.issue_ticket)

      expect(access.inspect).to eq("#<BrowserAccess>")
      expect(access.instance_variables.map { |name| access.instance_variable_get(name).inspect }.join).not_to include(credential)
    end
  end

  # The three in the order config.ru puts them: the door, the gate, the tickets.
  describe "in front of and behind the gate" do
    let(:secret) { SecureRandom.hex(32) }
    let(:reached) { [] }
    let(:public_dir) { File.expand_path("../../../public", __dir__) }
    let(:app) do
      keys = Monadic::Utils::LocalRequestGate::Keys.new(app: Monadic::Utils::LocalRequestGate::AppSecret.new(secret), browser: access)
      inner = ->(env) { reached << env; [200, {}, ["the app"]] }
      tickets = described_class::Tickets.new(inner, access: access)
      door = described_class::Door.new(Monadic::Utils::LocalRequestGate.new(tickets, keys: keys), access: access, dir: public_dir)
      Rack::Lint.new(Monadic::Utils::LocalOriginGuard.new(door))
    end

    def env_for(method, path, input: nil)
      Rack::MockRequest.env_for("http://localhost:4567#{path}", method: method, input: input)
                       .merge("HTTP_HOST" => "localhost:4567", "REMOTE_ADDR" => "127.0.0.1")
    end

    def ask(method, path, bearer: nil, body: nil, headers: {})
      env = env_for(method, path, input: body)
      env["HTTP_AUTHORIZATION"] = "Bearer #{bearer}" if bearer
      env.merge!(headers)
      status, headers, parts = app.call(env)
      body = +""
      parts.each { |part| body << part }
      parts.close if parts.respond_to?(:close)
      [status, headers, body]
    end

    def ticket
      ask("POST", "/enter/ticket", bearer: secret).last
    end

    def credential
      JSON.parse(ask("POST", "/enter/exchange", body: ticket).last).fetch("credential")
    end

    it "lets a browser in: the app's ticket, the browser's exchange, then the browser's own requests" do
      mine = credential

      expect(ask("GET", "/", bearer: mine).first).to eq(200)
      expect(reached.last[Monadic::Utils::LocalRequestGate::REQUESTER]).to eq(:browser)
    end

    it "gives a ticket to the app only" do
      mine = credential

      expect(ask("POST", "/enter/ticket").first).to eq(401)
      expect(ask("POST", "/enter/ticket", bearer: mine)).to eq([403, { "cache-control" => "no-store" }, ""])
      expect(ask("GET", "/enter/ticket", bearer: secret).first).to eq(405)
      expect(reached).to be_empty
    end

    it "takes a ticket once, without a secret, by POST" do
      once = ticket

      expect(ask("GET", "/enter/exchange", body: once).first).to eq(405)
      expect(ask("POST", "/enter/exchange", body: once).first).to eq(200)
      expect(ask("POST", "/enter/exchange", body: once).first).to eq(403)
      expect(reached).to be_empty
    end

    it "refuses what is not a ticket without reading more than one" do
      long = StringIO.new("#{ticket}#{'x' * 100_000}")
      env = env_for("POST", "/enter/exchange", input: long)
      status, = app.call(env)

      expect(status).to eq(403)
      expect(long.pos).to eq(65)
      expect(ask("POST", "/enter/exchange", body: "").first).to eq(403)
      expect(ask("POST", "/enter/exchange", body: secret).first).to eq(403)
    end

    it "refuses a request without a body as any other bad ticket" do
      env = env_for("POST", "/enter/exchange")
      env.delete("rack.input")
      status, = app.call(env)

      expect(status).to eq(403)
    end

    it "takes the ticket alone: anything around it is refused and uses no ticket up" do
      once = ticket
      ["#{once}\n", " #{once}", "#{once} ", "ticket=#{once}", once.upcase, once[0, 63]].each do |body|
        expect(ask("POST", "/enter/exchange", body: body).first).to eq(403), body.length.to_s
      end

      expect(ask("POST", "/enter/exchange", body: once).first).to eq(200)
    end

    it "is asked by a page of this server or by no page: another origin does not use a ticket up" do
      once = ticket
      ["http://localhost:8889", "http://127.0.0.1:8889", "https://example.com", "null"].each do |origin|
        expect(ask("POST", "/enter/exchange", body: once, headers: { "HTTP_ORIGIN" => origin }).first).to eq(403), origin
      end

      expect(ask("POST", "/enter/exchange", body: once, headers: { "HTTP_ORIGIN" => "http://localhost:4567" }).first).to eq(200)
      expect(ask("POST", "/enter/exchange", body: ticket).first).to eq(200)
    end

    it "opens nothing else in front of the gate" do
      %w[/enter/ /enter/exchange/ /enter/exchange/more /Enter/exchange /enter/ticket/ /data/enter/exchange /sw.js/ /js/sw.js
         /enter.html /Enter /SW.js].each do |path|
        expect(ask("POST", path).first).to eq(401), path
        expect(ask("GET", path).first).to eq(401), path
      end
      expect(reached).to be_empty
    end

    it "serves the entry page and the worker without a secret, by GET, never from a cache" do
      [["/enter", "text/html; charset=utf-8"], ["/sw.js", "text/javascript; charset=utf-8"]].each do |path, type|
        status, headers, body = ask("GET", path)

        expect([status, headers["content-type"], headers["cache-control"], headers["x-content-type-options"]])
          .to eq([200, type, "no-store", "nosniff"])
        expect(body).to eq(File.read(File.join(public_dir, path == "/enter" ? "enter.html" : "sw.js")))
        expect(ask("POST", path).first).to eq(405)
        expect(ask("HEAD", path).first).to eq(405)
      end
      expect(reached).to be_empty
    end

    it "lets the entry page run its own script and nothing else" do
      _status, headers, body = ask("GET", "/enter")
      script = body[%r{<script>(.*?)</script>}m, 1]
      policy = headers["content-security-policy"]

      expect(policy).to include("default-src 'none'", "script-src 'sha256-#{OpenSSL::Digest::SHA256.base64digest(script)}'",
                                "connect-src 'self'", "frame-ancestors 'none'")
      expect(policy).not_to include("unsafe")
      expect(body.scan("<script").length).to eq(1)
      expect(body).not_to match(/\bsrc=|\bhref=|<link|<img|<iframe|\bon[a-z]+=/)
    end

    it "names the same places in the page and the worker as the server answers" do
      page = File.read(File.join(public_dir, "enter.html"))
      worker = File.read(File.join(public_dir, "sw.js"))

      expect(page).to include("register('/sw.js', { scope: '/' })", "fetch('/enter/exchange'", "'monadic-access'")
      expect(worker).to include("const OPEN = ['/enter', '/sw.js', '/enter/exchange'];", "const DB = 'monadic-access';")
      expect([described_class::Door::ENTER, described_class::Door::WORKER, described_class::Door::EXCHANGE])
        .to eq(%w[/enter /sw.js /enter/exchange])
    end

    it "keeps tickets and credentials out of every cache and every log line it could write" do
      status, headers, body = ask("POST", "/enter/ticket", bearer: secret)
      expect([status, headers["cache-control"]]).to eq([200, "no-store"])
      status, headers, = ask("POST", "/enter/exchange", body: body)
      expect([status, headers["cache-control"], headers.key?("set-cookie")]).to eq([200, "no-store", false])
      expect(ask("POST", "/enter/exchange", body: body)[1]["cache-control"]).to eq("no-store")
    end

    it "does not hand the app's secret or a credential on to the app" do
      mine = credential
      ask("GET", "/", bearer: mine)
      ask("GET", "/", bearer: secret)

      reached.each { |env| expect(env.values.grep(String).join).not_to include(mine, secret) }
    end
  end
end

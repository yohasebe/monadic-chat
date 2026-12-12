# frozen_string_literal: true

require "spec_helper"
require "json"
require "rack/mock_request"
require "securerandom"
require_relative "../../../lib/monadic/utils/local_request_gate"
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
    let(:app) do
      keys = Monadic::Utils::LocalRequestGate::Keys.new(app: Monadic::Utils::LocalRequestGate::AppSecret.new(secret), browser: access)
      inner = ->(env) { reached << env; [200, {}, ["the app"]] }
      tickets = described_class::Tickets.new(inner, access: access)
      described_class::Door.new(Monadic::Utils::LocalRequestGate.new(tickets, keys: keys), access: access)
    end

    def ask(method, path, bearer: nil, body: nil)
      env = Rack::MockRequest.env_for("http://localhost:4567#{path}", method: method, input: body)
      env["HTTP_AUTHORIZATION"] = "Bearer #{bearer}" if bearer
      status, headers, parts = app.call(env)
      [status, headers, parts.join]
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
      env = Rack::MockRequest.env_for("http://localhost:4567/enter/exchange", method: "POST", input: long)
      status, = app.call(env)

      expect(status).to eq(403)
      expect(long.pos).to eq(65)
      expect(ask("POST", "/enter/exchange", body: "").first).to eq(403)
      expect(ask("POST", "/enter/exchange", body: secret).first).to eq(403)
    end

    it "opens nothing else in front of the gate" do
      %w[/enter /enter/ /enter/exchange/ /enter/exchange/more /Enter/exchange /enter/ticket/ /data/enter/exchange].each do |path|
        expect(ask("POST", path).first).to eq(401), path
      end
      expect(reached).to be_empty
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

# frozen_string_literal: true

require "spec_helper"
require "rack/mock_request"
require "securerandom"
require "tmpdir"
require_relative "../../../lib/monadic/utils/local_request_gate"

RSpec.describe Monadic::Utils::LocalRequestGate do
  let(:secret) { SecureRandom.hex(32) }
  let(:browser_credential) { SecureRandom.hex(32) }
  let(:browsers) { Struct.new(:value) { def holder_of(given) = given == value ? 7 : nil }.new(browser_credential) }
  let(:keys) do
    Monadic::Utils::LocalRequestGate::Keys.new(app: Monadic::Utils::LocalRequestGate::AppSecret.new(secret), browser: browsers)
  end
  let(:reached) { [] }
  let(:downstream) { ->(env) { reached << env; [200, {}, ["ok"]] } }
  let(:gate) { described_class.new(downstream, keys: keys) }

  def request(gate, path: "/", method: "GET", headers: {}, body: nil, remote: "127.0.0.1")
    env = Rack::MockRequest.env_for("http://localhost:4567#{path}", method: method, input: body)
    env["REMOTE_ADDR"] = remote
    headers.each { |name, value| env[name] = value }
    gate.call(env)
  end

  def bearer(value)
    { "HTTP_AUTHORIZATION" => "Bearer #{value}" }
  end

  it "lets a request with the secret through" do
    expect(request(gate, headers: bearer(secret)).first).to eq(200)
    expect(reached.size).to eq(1)
  end

  it "refuses a request without it, whatever else it says about itself" do
    statuses = [
      request(gate),
      request(gate, headers: { "HTTP_HOST" => "localhost:4567" }),
      request(gate, remote: "::1"),
      request(gate, headers: { "HTTP_COOKIE" => "monadic_auth=#{secret}" }),
      request(gate, path: "/?monadic_auth=#{secret}"),
      request(gate, method: "POST", body: secret),
      request(gate, headers: { "HTTP_X_FORWARDED_FOR" => "127.0.0.1" })
    ].map(&:first)

    expect(statuses).to all(eq(401))
    expect(reached).to be_empty
  end

  it "refuses another value, another scheme and a value with more after it" do
    wrong = [
      bearer(SecureRandom.hex(32)),
      bearer(secret[0..-2]),
      bearer("#{secret} more"),
      bearer(""),
      { "HTTP_AUTHORIZATION" => "Basic #{secret}" },
      { "HTTP_AUTHORIZATION" => secret }
    ]

    expect(wrong.map { |headers| request(gate, headers: headers).first }).to all(eq(401))
    expect(reached).to be_empty
  end

  it "refuses every kind of request alike" do
    upgrade = { "HTTP_UPGRADE" => "websocket", "HTTP_CONNECTION" => "Upgrade" }
    statuses = %w[GET HEAD POST PUT DELETE OPTIONS].map { |method| request(gate, method: method, path: "/api/models").first }
    statuses << request(gate, headers: upgrade).first
    statuses << request(gate, path: "/js/monadic.js").first

    expect(statuses).to all(eq(401))
  end

  it "does not read the body of a request it refuses" do
    body = instance_double(StringIO)
    env = Rack::MockRequest.env_for("http://localhost:4567/", method: "POST")
    env["rack.input"] = body

    expect(gate.call(env).first).to eq(401)
  end

  it "says nothing of the secret when it refuses" do
    status, headers, body = request(gate, headers: bearer("#{secret}x"))

    expect(status).to eq(401)
    expect(headers["www-authenticate"]).to eq("Bearer")
    expect(headers["cache-control"]).to eq("no-store")
    expect(headers).not_to have_key("set-cookie")
    expect(body.join + headers.values.join).not_to include(secret)
  end

  it "does not hand the secret on to what comes after" do
    request(gate, headers: bearer(secret))

    expect(reached.first).not_to have_key("HTTP_AUTHORIZATION")
    expect(reached.first.values.grep(String).join).not_to include(secret)
  end

  it "adds nothing to the answer of a request it lets through" do
    _status, headers, = request(gate, headers: bearer(secret))

    expect(headers).to be_empty
  end

  describe "a WebSocket a page opens" do
    let(:gate) { described_class.new(downstream, keys: keys, sockets: %w[/ /work-screen]) }
    let(:upgrade) { { "HTTP_UPGRADE" => "websocket", "HTTP_CONNECTION" => "keep-alive, Upgrade" } }

    it "is let through unproven, as nobody, at the sockets' two places" do
      expect(request(gate, path: "/", headers: upgrade).first).to eq(200)
      expect(request(gate, path: "/work-screen", headers: upgrade).first).to eq(200)

      expect(reached.map { |env| env.values_at(described_class::REQUESTER, described_class::HOLDER) }).to eq([[:unproven, nil]] * 2)
    end

    it "is refused anywhere else, by another method, and when it is no upgrade to a WebSocket" do
      %w[/load /work-screen/ /enter/ticket /socket/pass /data/x //].each do |path|
        expect(request(gate, path: path, headers: upgrade).first).to eq(401), path
      end
      expect(request(gate, method: "POST", path: "/", headers: upgrade).first).to eq(401)
      expect(request(gate, path: "/", headers: upgrade.merge("HTTP_UPGRADE" => "h2c")).first).to eq(401)
      expect(request(gate, path: "/", headers: { "HTTP_UPGRADE" => "websocket" }).first).to eq(401)
      expect(request(gate, path: "/", headers: { "HTTP_CONNECTION" => "Upgrade" }).first).to eq(401)
      expect(reached).to be_empty
    end

    it "is refused with a value that is not good, and is the sender's own with one that is" do
      expect(request(gate, path: "/", headers: upgrade.merge(bearer(secret.reverse))).first).to eq(401)
      expect(request(gate, path: "/", headers: upgrade.merge("HTTP_AUTHORIZATION" => "")).first).to eq(401)
      request(gate, path: "/", headers: upgrade.merge(bearer(secret)))

      expect(reached.map { |env| env[described_class::REQUESTER] }).to eq([:app])
    end

    it "carries no cookie on, proved or not, and a request that is no socket keeps its own" do
      cookie = { "HTTP_COOKIE" => "monadic.session=abc" }
      request(gate, path: "/", headers: upgrade.merge(cookie))
      request(gate, path: "/work-screen", headers: upgrade.merge(cookie).merge(bearer(secret)))
      request(gate, path: "/", headers: cookie.merge(bearer(secret)))
      request(gate, path: "/load", headers: upgrade.merge(cookie).merge(bearer(secret)))

      expect(reached.map { |env| env["HTTP_COOKIE"] }).to eq([nil, nil, "monadic.session=abc", "monadic.session=abc"])
    end

    it "goes by the tokens of Connection, not by what the header happens to contain" do
      ["Upgrade", "keep-alive, upgrade", " UPGRADE ,x"].each do |connection|
        expect(request(gate, path: "/", headers: upgrade.merge("HTTP_CONNECTION" => connection)).first).to eq(200), connection
      end
      ["notupgrade", "upgrade-insecure", "keep-alive", ""].each do |connection|
        expect(request(gate, path: "/", headers: upgrade.merge("HTTP_CONNECTION" => connection)).first).to eq(401), connection
      end
      expect(request(gate, path: "/", headers: upgrade.merge("HTTP_UPGRADE" => "websocket2")).first).to eq(401)
    end

    it "is refused where no socket is named" do
      plain = described_class.new(downstream, keys: keys)

      expect(request(plain, path: "/", headers: upgrade).first).to eq(401)
    end
  end

  describe "who sent the request" do
    it "is the app for the app's secret and a browser for a browser's credential" do
      request(gate, headers: bearer(secret))
      request(gate, headers: bearer(browser_credential))

      expect(reached.map { |env| env[described_class::REQUESTER] }).to eq(%i[app browser])
    end

    it "says which browser, and no browser for the app" do
      request(gate, headers: bearer(browser_credential))
      request(gate, headers: bearer(secret).merge(described_class::HOLDER => 7))

      expect(reached.map { |env| env[described_class::HOLDER] }).to eq([7, nil])
    end

    it "is nobody the sender can name" do
      status, = request(gate, headers: { described_class::REQUESTER => :app, "HTTP_MONADIC_REQUESTER" => "app" })

      expect(status).to eq(401)
      expect(reached).to be_empty
    end

    it "is what the gate found, whatever was written there before the gate" do
      status, = gate.call(Rack::MockRequest.env_for("http://localhost:4567/", method: "GET").merge(
                            "HTTP_AUTHORIZATION" => "Bearer #{browser_credential}", described_class::REQUESTER => :app
                          ))

      expect(status).to eq(200)
      expect(reached.last[described_class::REQUESTER]).to eq(:browser)
    end

    it "is the app alone when no browser was let in" do
      keys = described_class::Keys.new(app: described_class::AppSecret.new(secret))
      gate = described_class.new(downstream, keys: keys)

      expect(request(gate, headers: bearer(browser_credential)).first).to eq(401)
      expect(request(gate, headers: bearer(secret)).first).to eq(200)
    end
  end

  describe described_class::AppSecret do
    it "is read from a file" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "secret")
        File.write(path, "#{secret}\n")

        expect(described_class.read(path).match?(secret)).to be(true)
      end
    end

    it "is an error when the file is missing, empty or short" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "secret")
        expect { described_class.read(path) }.to raise_error(Errno::ENOENT)

        File.write(path, "")
        expect { described_class.read(path) }.to raise_error(ArgumentError)

        File.write(path, "short")
        expect { described_class.read(path) }.to raise_error(ArgumentError)
      end
    end

    it "is an error when the file holds anything but 64 hexadecimal digits" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "secret")
        others = [secret[0, 63], "#{secret}0", "#{secret[0, 63]}g", "z" * 64, "#{secret[0, 32]} #{secret[32, 31]}", "#{secret}\n#{secret}"]

        others.each do |value|
          File.write(path, value)
          expect { described_class.read(path) }.to raise_error(ArgumentError), "took #{value.length} characters"
        end
      end
    end

    it "is made anew at a path, for this user only" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "secret")
        first = File.read(described_class.make(path))
        second = File.read(described_class.make(path))

        expect(first).to match(/\A\h{64}\z/)
        expect(second).not_to eq(first)
        expect(File.stat(path).mode & 0o777).to eq(0o600)
        expect(Dir.children(dir)).to eq(["secret"])
        expect(described_class.read(path).match?(second)).to be(true)
      end
    end

    it "does not show its value" do
      expect(keys.inspect).not_to include(secret)
      expect(keys.instance_variables.map { |name| keys.instance_variable_get(name) }).not_to include(secret)
    end
  end
end

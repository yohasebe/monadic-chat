# frozen_string_literal: true

require "spec_helper"
require "rack/test"
require "securerandom"
require_relative "../../../lib/monadic/version"
require_relative "../../../lib/monadic/utils/model_spec"
require_relative "../../../lib/monadic/utils/container_dependencies"
require_relative "../../../lib/monadic/mcp/server"

# Every request to the MCP server shows the token the user set.
RSpec.describe "MCP server and its token" do
  include Rack::Test::Methods

  def app
    Monadic::MCP::Server.rack_app
  end

  let(:token) { SecureRandom.hex(32) }
  let(:list_tools) { { jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }.to_json }

  before do
    allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).and_return(false)
    Monadic::MCP::Token.set(token)
    header "Host", "127.0.0.1:3100"
  end

  after { Monadic::MCP::Token.set(nil) }

  def ask(authorization = nil, host: nil)
    header "Authorization", authorization
    header "Host", host if host
    post "/mcp", list_tools, "CONTENT_TYPE" => "application/json"
    last_response
  end

  describe Monadic::MCP::Token do
    it "takes a token of 32 to 256 letters, digits and - . _ ~ + / =, and nothing else" do
      ["a" * 32, "A-b_c.d~" * 8, "x" * 256, "Ab0+/=-._~" * 4].each do |good|
        expect(described_class.set(good)).to be(true), good.length.to_s
      end
      ["", nil, "a" * 31, "x" * 257, "#{"a" * 31} b", "#{"a" * 40}\n", "\u3042" * 40, "op://vault/item/#{"a" * 40}",
       "#{"a" * 20}##{"a" * 20}", "#{"a" * 40}\\n", "'#{"a" * 40}'", "\"#{"a" * 40}\"", "#{"a" * 40}$HOME"].each do |bad|
        expect(described_class.set(bad)).to be(false), bad.inspect
        expect(described_class.set?).to be(false)
      end
    end

    it "is read back from the config env file as it was written" do
      written = "Ab0+/=-._~" * 5 + ("a".."z").to_a.join + ("A".."Z").to_a.join + ("0".."9").to_a.join
      expect(written).to match(described_class::FORM)

      Dir.mktmpdir("mcp-token") do |dir|
        path = File.join(dir, "env")
        File.write(path, "MCP_SERVER_ENABLED=true\n#{described_class::SETTING}=#{written}\n")

        expect(Monadic::Utils::EnvFile.parse(path)[described_class::SETTING]).to eq(written)
      end
    end

    it "knows its token and no other value, and nothing when none is set" do
      expect(described_class.who(token)).to eq(:client)
      [nil, "", token[0, 63], "#{token}0", token.upcase, token.reverse].each do |other|
        expect(described_class.who(other)).to be_nil, other.inspect
      end

      described_class.set(nil)
      expect(described_class.who(token)).to be_nil
      expect(described_class.who("")).to be_nil
      expect(described_class.who(nil)).to be_nil
    end

    it "keeps no copy of the token" do
      described_class.set(token)
      kept = described_class.instance_variables.map { |name| described_class.instance_variable_get(name).to_s }

      expect(kept.join).not_to include(token)
      expect(described_class.inspect).not_to include(token)
    end
  end

  it "answers a client that shows the token" do
    answer = ask("Bearer #{token}")

    expect(answer.status).to eq(200)
    expect(JSON.parse(answer.body).dig("result", "tools")).not_to be_empty
  end

  it "refuses a request without the token, whatever host it names and whatever it asks for" do
    expect_any_instance_of(Monadic::MCP::Server).not_to receive(:handle_single_request)
    [nil, "", "Bearer", "Bearer #{token[0, 63]}", "Bearer #{token}x", "Basic #{token}", token, "bearer  #{token} "].each do |shown|
      %w[127.0.0.1:3100 localhost:3100].each do |host|
        answer = ask(shown, host: host)
        expect(answer.status).to eq(401), "#{shown.inspect} #{host}"
        expect(answer.headers["www-authenticate"]).to eq("Bearer")
        expect(answer.body).to eq(Monadic::MCP::Server::REFUSAL)
        expect(answer.body).not_to include(token)
      end
    end

    header "Authorization", nil
    get "/health"
    expect(last_response.status).to eq(401)
    get "/mcp"
    expect(last_response.status).to eq(401)
    post "/mcp", list_tools, "CONTENT_TYPE" => "text/plain"
    expect(last_response.status).to eq(401)
  end

  it "refuses every request when no token is set, also one that shows an empty or a guessed value" do
    Monadic::MCP::Token.set(nil)

    [nil, "Bearer ", "Bearer #{token}", "Bearer #{"0" * 64}"].each do |shown|
      expect(ask(shown).status).to eq(401), shown.inspect
    end
  end

  it "does not hand the token on to the app behind it" do
    seen = nil
    allow_any_instance_of(Monadic::MCP::Server).to receive(:handle_single_request) do |server, request|
      seen = server.request.env.to_a.flatten.map(&:to_s).join(" ")
      { jsonrpc: "2.0", id: request["id"], result: {} }
    end
    ask("Bearer #{token}")

    expect(seen).not_to be_nil
    expect(seen).not_to include(token)
  end

  describe "starting" do
    before do
      stub_const("CONFIG", { "MCP_SERVER_ENABLED" => "true", "MCP_SERVER_PORT" => "3100" })
      allow(Monadic::MCP::Server).to receive(:puts)
    end

    it "does not start without a token, and says which setting is missing" do
      Monadic::MCP::Token.set(nil)
      expect(TCPServer).not_to receive(:new)
      expect(Monadic::MCP::Server).to receive(:puts).with(/MCP_SERVER_TOKEN is not set/)

      Monadic::MCP::Server.start!

      expect(Monadic::MCP::Server.status).to include(enabled: true, token: false)
    end

    it "says in its status whether a token is set, never the token" do
      expect(Monadic::MCP::Server.status).to include(token: true)
      expect(Monadic::MCP::Server.status.to_s).not_to include(token)
    end
  end

  it "is kept out of the settings when the config file is read" do
    loader = File.read(File.expand_path("../../../lib/monadic.rb", __dir__))
    taken = loader.index("if key == Monadic::MCP::Token::SETTING")
    stored = loader.index("CONFIG[key] = Monadic::Utils::SecretReferences.setting_value(key, value)")

    expect(taken).not_to be_nil
    expect(taken).to be < stored
    expect(loader[taken...stored]).to match(/Monadic::MCP::Token\.set\(value\)\s+next\b/)
    expect(Monadic::MCP::Token::SETTING).to eq("MCP_SERVER_TOKEN")
  end

  it "is not left in the environment the server was started with" do
    loader = File.read(File.expand_path("../../../lib/monadic.rb", __dir__))

    # In the ensure of the reading, so that a missing or unreadable file changes nothing.
    expect(loader).to match(/^ensure\n(?:  #[^\n]*\n)*  ENV\.delete\(Monadic::MCP::Token::SETTING\)\nend$/)
  end
end

# frozen_string_literal: true

require "spec_helper"
require "securerandom"
require_relative "../../support/app_probe"

# The whole web app, booted from config.ru with a token for the MCP server
# in its config env file: where the token is afterwards.
RSpec.describe "MCP server token when the app loads its settings" do
  include AppProbe

  TOKEN = SecureRandom.hex(32)

  def probe_script
    <<~RUBY
      require "rack"
      require "json"
      token = #{TOKEN.inspect}
      app, = Rack::Builder.parse_file("config.ru")
      req = Rack::MockRequest.new(app)
      pages = ["/api/environment", "/api/capabilities", "/monadic_state"].map do |path|
        req.get("http://localhost:4567\#{path}", "HTTP_HOST" => "localhost:4567").body.to_s
      end
      out = {
        in_config_by_name: CONFIG.key?(Monadic::MCP::Token::SETTING),
        in_config_by_value: CONFIG.values.any? { |value| value.to_s.include?(token) },
        in_env: ENV.to_h.any? { |name, value| name == Monadic::MCP::Token::SETTING || value.include?(token) },
        in_pages: pages.any? { |page| page.include?(token) },
        pages_answered: pages.count { |page| !page.empty? },
        set: Monadic::MCP::Token.set?,
        known: Monadic::MCP::Token.who(token).to_s,
        other: Monadic::MCP::Token.who(token.reverse).to_s,
        other_settings_loaded: CONFIG["ROUGE_THEME"].to_s,
        status: Monadic::MCP::Server.status.to_s.include?(token)
      }
      puts "PROBE " + JSON.generate(out)
    RUBY
  end

  before(:all) do
    # The MCP server itself is left off: this is about the loading.
    @result, = run_app_probe(probe_script, settings: "ROUGE_THEME=github:light\nMCP_SERVER_TOKEN=#{TOKEN}\n")
  end

  it "is taken by the MCP server, which knows it and no other value" do
    expect(@result).to include("set" => true, "known" => "client", "other" => "")
    expect(@result["other_settings_loaded"]).to eq("github:light")
  end

  it "is not among the settings, by name or by value, and not in the environment" do
    expect(@result).to include("in_config_by_name" => false, "in_config_by_value" => false, "in_env" => false)
  end

  it "is in nothing the app's pages are told" do
    expect(@result["pages_answered"]).to be >= 2
    expect(@result).to include("in_pages" => false, "status" => false)
  end
end

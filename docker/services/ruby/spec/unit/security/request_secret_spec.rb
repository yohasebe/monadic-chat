# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/app_probe"

# The whole web app, booted from config.ru as the server boots it, asked what
# it does with requests that do not carry the app's secret: the ones a
# program on this computer, or in another container, can send.
RSpec.describe "Web app and requests without the app's secret" do
  include AppProbe

  PATHS = [
    ["GET", "/"],
    ["GET", "/js/monadic.js"],
    ["GET", "/css/monadic.css"],
    ["GET", "/api/models"],
    ["GET", "/api/environment"],
    ["GET", "/data/anything.png"],
    ["GET", "/work-screen"],
    ["GET", "/docs/"],
    ["GET", "/workbench/asset/anything"],
    ["GET", "/workbench/capture/anything"],
    ["POST", "/reply/cancel/anything"],
    ["POST", "/load"],
    ["POST", "/attachments"],
    ["POST", "/library/import"],
    ["GET", "/help/database/status"],
    ["POST", "/help/database/install"],
    ["POST", "/enter/ticket"],
    ["GET", "/enter/"],
    ["GET", "/enter.html"],
    ["GET", "/js/sw.js"],
    ["DELETE", "/"],
    ["OPTIONS", "/"]
  ].freeze

  def probe_script
    <<~RUBY
      require "rack"
      require "json"
      app, = Rack::Builder.parse_file("config.ru")
      req = Rack::MockRequest.new(app)
      paths = #{PATHS.inspect}
      local = { "HTTP_HOST" => "localhost:4567", "REMOTE_ADDR" => "127.0.0.1" }
      secret = AsTheApp::SECRET
      reached = 0
      Sinatra::Application.before { reached += 1 }

      ask = ->(method, path, env = {}) { req.request(method, "http://localhost:4567" + path, local.merge(env)) }
      bare = {}
      AsTheApp.without_secret do
        bare[:plain] = paths.map { |method, path| ask.(method, path).status }
        bare[:upgrade] = ask.("GET", "/", "HTTP_UPGRADE" => "websocket", "HTTP_CONNECTION" => "Upgrade", "HTTP_ORIGIN" => "http://localhost:4567").status
        bare[:cookie] = ask.("GET", "/", "HTTP_COOKIE" => "monadic_auth=" + secret).status
        bare[:query] = ask.("GET", "/?monadic_auth=" + secret).status
        bare[:body] = ask.("POST", "/load", :input => secret).status
        bare[:other_value] = ask.("GET", "/", "HTTP_AUTHORIZATION" => "Bearer " + secret.reverse).status
        # What a browser asks before it is let in: answered in front of the
        # check, by its own code.
        bare[:entry] = [["GET", "/enter"], ["GET", "/sw.js"], ["POST", "/enter/exchange"]].map do |method, path|
          entry = ask.(method, path, :input => "0" * 64)
          [entry.status, entry.headers["set-cookie"].nil?, entry.headers["cache-control"]]
        end
        answer = ask.("GET", "/")
        bare[:says] = [answer.headers["set-cookie"].nil?, !(answer.body + answer.headers.to_s).include?(secret)]
      end
      bare[:reached] = reached
      with = ask.("GET", "/").status
      puts "PROBE " + JSON.generate(bare: bare, with: with, reached_with: reached)
    RUBY
  end

  before(:all) { @result, @left = run_app_probe(probe_script) }

  let(:bare) { @result["bare"] }

  it "refuses every kind of request, to every part of the server" do
    expect(bare["plain"]).to eq([401] * PATHS.size)
    expect(bare["upgrade"]).to eq(401)
  end

  it "takes the secret from the Authorization header only" do
    expect(bare.values_at("cookie", "query", "body", "other_value")).to eq([401] * 4)
  end

  it "answers a browser that is not let in yet at three places only, without a session and out of every cache" do
    expect(bare["entry"]).to eq([[200, true, "no-store"], [200, true, "no-store"], [403, true, "no-store"]])
  end

  it "reaches nothing of the app, sets no cookie and says nothing of the secret" do
    expect(bare["reached"]).to eq(0)
    expect(bare["says"]).to eq([true, true])
  end

  it "serves the request that carries it" do
    expect(@result["with"]).to eq(200)
    expect(@result["reached_with"]).to eq(1)
    expect(@left).to be(false)
  end
end

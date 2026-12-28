# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../support/app_probe"

# A file of a chat, read by the whole web app (booted from config.ru in a
# child process with its own HOME): what of the user's own instructions the
# chat it makes holds.
RSpec.describe "A chat file read with own instructions" do
  include AppProbe

  def probe_script
    <<~'RUBY'
    require "rack"
    require "rack/mock_request"
    require "json"
    app, = Rack::Builder.parse_file("config.ru")
    req = Rack::MockRequest.new(app)
    key = Monadic::OwnInstructions::KEY
    limit = Monadic::OwnInstructions::LIMIT
    taking, other = APPS.keys.map(&:to_s).first(2)
    Monadic::OwnInstructions.singleton_class.prepend(Module.new do
      define_method(:allowed?) { |name| name.to_s == taking }
    end)
    staged = nil
    WebSocketHelper.singleton_class.prepend(Module.new do
      define_method(:stage_import) { |_tab, imported| (staged = imported) && "token" }
    end)
    load_file = lambda do |app_name|
      file = { "parameters" => { "app_name" => app_name, key => "Current ones." },
               "messages" => [
                 { "role" => "system", "text" => "You are an assistant.", "mid" => "s", key => "Begin briefly." },
                 { "role" => "user", "text" => "One", "mid" => "u1", key => "Two sentences.", "edited_at" => "2026-01-01T09:00:00+09:00" },
                 { "role" => "assistant", "text" => "Done", "mid" => "a1", key => "Not a reply's.", "edited_at" => "yesterday" },
                 { "role" => "user", "text" => "Two", "mid" => "u2", key => "x" * (limit + 1) },
                 { "role" => "user", "text" => "Three", "mid" => "u3", key => ["a list"] },
                 { "role" => "system", "text" => "A note.", "mid" => "s2", key => "Later." },
                 { "role" => "user", "text" => "Four", "mid" => "u4" }
               ] }
      body = "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"chat.json\"\r\n" \
             "Content-Type: application/json\r\n\r\n#{JSON.generate(file)}\r\n--B--\r\n"
      staged = nil
      response = req.post("http://localhost:4567/load?tab_id=probe-tab", input: body,
                          "CONTENT_TYPE" => "multipart/form-data; boundary=B", "HTTP_HOST" => "localhost:4567")
      { "status" => response.status, "success" => (JSON.parse(response.body)["success"] rescue nil),
        "parameters" => staged && staged[:parameters][key],
        "messages" => staged && staged[:messages].map { |m| m[key] },
        "edited" => staged && staged[:messages].filter_map { |m| [m["mid"], m["edited_at"]] if m.key?("edited_at") } }
    end
    puts "PROBE " + JSON.generate("taking" => load_file.call(taking), "other" => load_file.call(other),
                                  "distinct" => taking != other)
    RUBY
  end

  it "keeps what fits in an app that takes them, and none in another" do
    result, = run_app_probe(probe_script)
    expect(result["distinct"]).to be(true)
    expect(result["taking"]).to eq("status" => 200, "success" => true, "parameters" => "Current ones.",
                                   "messages" => ["Begin briefly.", "Two sentences.", nil, nil, nil, nil, nil],
                                   "edited" => [["u1", "2026-01-01T00:00:00Z"]])
    expect(result["other"]).to eq("status" => 200, "success" => true, "parameters" => nil,
                                  "messages" => [nil] * 7, "edited" => [["u1", "2026-01-01T00:00:00Z"]])
  end
end

# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "rack/lint"
require "rack/mock_request"
require "securerandom"
require "time"
require "tmpdir"
require_relative "../../../lib/monadic/utils/local_request_gate"
require_relative "../../../lib/monadic/utils/local_origin_guard"
require_relative "../../../lib/monadic/utils/browser_access"

# A page of the shared folder is shown in an origin of its own, so what it
# asks for beside itself carries no credential. A browser that opens one is
# sent to an address with a reader, good for reading a file at the top of
# the shared folder and for nothing else.
RSpec.describe "Reading a file of the shared folder by a reader" do
  let(:now) { [1000.0] }
  let(:wall) { [50_000.0] }
  let(:access) { Monadic::Utils::BrowserAccess.new(clock: -> { now[0] }, wall: -> { wall[0] }) }
  let(:secret) { SecureRandom.hex(32) }
  let(:credential) { access.exchange(access.issue_ticket) }
  let(:holder) { access.holder_of(credential) }
  let(:reader) { access.issue_reader(holder) }
  let(:reached) { [] }
  let(:sandbox) { { "content-security-policy" => "sandbox allow-scripts", "cache-control" => "no-store" } }
  let(:headers) { ->(type) { type == "text/html" ? sandbox : {} } }
  let(:published) { ->(name) { name.downcase.start_with?("pub_") } }

  # The order config.ru puts them in: the guard, the reader, the gate, the opener.
  let(:app) do
    keys = Monadic::Utils::LocalRequestGate::Keys.new(app: Monadic::Utils::LocalRequestGate::AppSecret.new(secret), browser: access)
    inner = ->(env) { reached << env["PATH_INFO"]; [200, {}, env["REQUEST_METHOD"] == "HEAD" ? [] : ["the app"]] }
    opener = Monadic::Utils::BrowserAccess::Opener.new(inner, access: access, dir: -> { @root }, headers: headers, published: published)
    gate = Monadic::Utils::LocalRequestGate.new(opener, keys: keys)
    read = Monadic::Utils::BrowserAccess::Reader.new(gate, access: access, dir: -> { @root }, headers: headers, published: published)
    Rack::Lint.new(Monadic::Utils::LocalOriginGuard.new(read))
  end

  around do |example|
    Dir.mktmpdir("shared-reader") do |dir|
      @root = File.join(dir, "data")
      FileUtils.mkdir_p(File.join(@root, "chat"))
      File.write(File.join(@root, "report.html"), "<img src=chart.png>")
      File.write(File.join(@root, "chart.png"), "0123456789")
      File.write(File.join(@root, "two words.html"), "<p>two</p>")
      File.write(File.join(@root, "report?final 1+2 \u65e5\u672c.html"), "<p>odd name</p>")
      File.write(File.join(@root, "report"), "another file, named like the start of the odd name")
      File.write(File.join(@root, "pub_plain.png"), "a file of the folder under a publication's name")
      File.write(File.join(@root, "pub_report.html"), "<p>a page of the folder under a publication's name</p>")
      File.write(File.join(@root, "~notes.txt"), "a file whose name begins like a reader's step")
      File.write(File.join(@root, "chat", "inner.png"), "under a subfolder")
      File.write(File.join(dir, "outside.txt"), "outside the shared folder")
      File.symlink(File.join(@root, "report.html"), File.join(@root, "linked.html"))
      example.run
    end
  end

  before { allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@root) }

  def ask(method, path, bearer: nil, host: "localhost:4567", **given)
    env = Rack::MockRequest.env_for("http://localhost:4567#{path}", method: method)
                           .merge("HTTP_HOST" => host, "REMOTE_ADDR" => "127.0.0.1")
    env["HTTP_AUTHORIZATION"] = "Bearer #{bearer}" if bearer
    given.each { |name, value| env[name.to_s] = value }
    status, response_headers, body = app.call(env)
    text = +""
    body.each { |chunk| text << chunk }
    body.close if body.respond_to?(:close)
    [status, response_headers, text]
  end

  def opening(path, **given)
    ask("GET", path, bearer: credential, HTTP_MONADIC_OPENING: "document", **given)
  end

  describe "a reader" do
    it "is made anew each time, for a browser that is let in, and is not its credential" do
      first = access.issue_reader(holder)
      second = access.issue_reader(holder)

      expect([first, second]).to all(match(Monadic::Utils::BrowserAccess::FORM))
      expect([first, second, credential].uniq.size).to eq(3)
      expect([access.reader?(first), access.reader?(second)]).to eq([true, true])
      expect([access.reader?(credential), access.holder_of(first)]).to eq([false, nil])
      expect(access.issue_reader(holder + 1)).to be_nil
      expect([nil, "", 7, "x" * 64, SecureRandom.hex(32)].map { |value| access.reader?(value) }).to all(be(false))
    end

    it "goes when the browser's credential goes" do
      kept = reader
      Monadic::Utils::BrowserAccess::MAX_BROWSERS.times { access.exchange(access.issue_ticket) }

      expect([access.holder_of(credential), access.reader?(kept)]).to eq([nil, false])
    end

    it "is one of 64 a browser holds at most: its own oldest goes, and no other browser's" do
      expect(Monadic::Utils::BrowserAccess::MAX_READERS).to eq(64)
      mine = reader
      other = access.holder_of(access.exchange(access.issue_ticket))
      theirs = Array.new(65) { access.issue_reader(other) }

      expect(theirs.map { |value| access.reader?(value) }).to eq([false] + [true] * 64)
      expect(access.reader?(mine)).to be(true)
    end

    it "lasts twelve hours from when it was made, however much is read by it" do
      expect(Monadic::Utils::BrowserAccess::READER_SECONDS).to eq(43_200)
      early = reader
      now[0] += 43_200 - 60
      wall[0] += 43_200 - 60
      late = access.issue_reader(holder)
      expect(ask("GET", "/data/~#{early}/chart.png").first).to eq(200)
      now[0] += 60
      wall[0] += 60

      expect([access.reader?(early), access.reader?(late)]).to eq([false, true])
      expect([ask("GET", "/data/~#{early}/chart.png").first, ask("GET", "/data/~#{late}/chart.png").first]).to eq([404, 200])
      expect(access.holder_of(credential)).to eq(holder)
      access.issue_reader(holder)
      expect(access.instance_variable_get(:@readers).size).to eq(2)
    end

    it "ends twelve hours after it was made also when the computer slept meanwhile, and no later when the time of day is set back" do
      slept = reader
      now[0] += 2 * 3600
      wall[0] += 2 * 3600 + 11 * 3600
      expect(access.reader?(slept)).to be(false)

      set_back = access.issue_reader(holder)
      now[0] += 43_200
      wall[0] -= 3600
      expect(access.reader?(set_back)).to be(false)
    end

    it "stays over once it was found over, though the time of day is then set back" do
      kept = reader
      now[0] += 2 * 3600
      wall[0] += 13 * 3600
      expect(access.reader?(kept)).to be(false)
      wall[0] -= 2 * 3600

      expect(access.reader?(kept)).to be(false)
      expect(ask("GET", "/data/~#{kept}/chart.png").first).to eq(404)
    end

    it "is kept as a digest and shown by nothing" do
      value = reader
      expect(access.inspect).not_to include(value)
      expect(access.instance_variable_get(:@readers).keys.map(&:b)).not_to include(value.b)
    end
  end

  describe "a file read by a reader" do
    it "is served without a credential, whole, in part, as a current copy and as HEAD, told to no other site" do
      status, response_headers, text = ask("GET", "/data/~#{reader}/chart.png")
      expect([status, text, response_headers["referrer-policy"]]).to eq([200, "0123456789", "no-referrer"])
      quiet = [{}, { HTTP_RANGE: "bytes=2-4" }, { HTTP_RANGE: "bytes=50-60" }, { HTTP_IF_MODIFIED_SINCE: (Time.now + 3600).httpdate }]
              .map { |given| ask("GET", "/data/~#{reader}/chart.png", **given) } +
              [ask("GET", "/data/~#{reader}/missing.png"), ask("GET", "/data/~#{SecureRandom.hex(32)}/chart.png")]
      expect(quiet.map(&:first)).to eq([200, 206, 416, 304, 404, 404])
      expect(quiet.map { |_status, given, _text| given.values_at("cache-control", "referrer-policy") }.uniq).to eq([%w[no-store no-referrer]])
      expect(response_headers.keys).not_to include("access-control-allow-origin", "set-cookie")

      status, response_headers, text = ask("GET", "/data/~#{reader}/chart.png", HTTP_RANGE: "bytes=2-4")
      expect([status, text, response_headers["content-range"], response_headers["referrer-policy"]]).to eq([206, "234", "bytes 2-4/10", "no-referrer"])
      expect(ask("GET", "/data/~#{reader}/chart.png", HTTP_RANGE: "bytes=50-60").values_at(0)).to eq([416])

      since = (Time.now + 3600).httpdate
      status, response_headers, = ask("GET", "/data/~#{reader}/chart.png", HTTP_IF_MODIFIED_SINCE: since)
      expect([status, response_headers["referrer-policy"]]).to eq([304, "no-referrer"])

      status, response_headers, text = ask("HEAD", "/data/~#{reader}/chart.png")
      expect([status, text, response_headers["content-length"]]).to eq([200, "", "10"])
      heads = [ask("HEAD", "/data/~#{reader}/missing.png"), ask("HEAD", "/data/~#{SecureRandom.hex(32)}/chart.png")]
      expect(heads.map { |head_status, _headers, head_text| [head_status, head_text] }).to eq([[404, ""], [404, ""]])
      expect(reached).to be_empty
    end

    it "is shown in an origin of its own when it can run scripts, every time, a current copy included" do
      [{}, { HTTP_IF_MODIFIED_SINCE: (Time.now + 3600).httpdate }].each do |given|
        _status, response_headers, = ask("GET", "/data/~#{reader}/report.html", **given)
        expect(response_headers.values_at("content-security-policy", "cache-control", "referrer-policy"))
          .to eq(["sandbox allow-scripts", "no-store", "no-referrer"])
      end
      expect(ask("GET", "/data/~#{reader}/two%20words.html").first).to eq(200)
    end

    it "ends at the reader as a file that is not there, whatever is wrong with it, and reaches nothing behind the gate" do
      stale = reader
      Monadic::Utils::BrowserAccess::MAX_READERS.times { access.issue_reader(holder) }
      good = access.issue_reader(holder)
      wrong = [
        ["POST", "/data/~#{good}/chart.png", {}], ["PUT", "/data/~#{good}/chart.png", {}], ["DELETE", "/data/~#{good}/chart.png", {}],
        ["GET", "/data/~#{good}/chart.png", { HTTP_UPGRADE: "websocket", HTTP_CONNECTION: "Upgrade" }],
        ["GET", "/data/~#{SecureRandom.hex(32)}/chart.png", {}], ["GET", "/data/~#{stale}/chart.png", {}],
        ["GET", "/data/~#{credential}/chart.png", {}], ["GET", "/data/~#{secret}/chart.png", {}],
        ["GET", "/data/~#{good}/chat%2Finner.png", {}], ["GET", "/data/~#{good}/..", {}], ["GET", "/data/~#{good}/%2E%2E", {}],
        ["GET", "/data/~#{good}/..%2Foutside.txt", {}], ["GET", "/data/~#{good}/chart.png%00.html", {}],
        ["GET", "/data/~#{good}/%FF", {}], ["GET", "/data/~#{good}/missing.png", {}],
        ["GET", "/data/~#{good}/pub_plain.png", {}], ["GET", "/data/~#{good}/PUB_plain.png", {}]
      ]
      answers = wrong.flat_map do |method, path, given|
        [ask(method, path, **given), ask(method, path, bearer: credential, **given), ask(method, path, bearer: secret, **given)]
      end

      expect(answers.map(&:first).uniq).to eq([404])
      expect(answers.map { |_status, response_headers, _text| response_headers["www-authenticate"] }.uniq).to eq([nil])
      expect(reached).to be_empty
    end

    it "is not what an address of another form is: that goes to the gate, which asks for a credential" do
      others = ["/data/~#{reader}", "/data/~#{reader.upcase}/chart.png",
                "/data/~#{reader[2..]}/chart.png", "/api/~#{reader}/chart.png", "/api/data/~#{reader}/chart.png",
                "//data/~#{reader}/chart.png", "/data/%7E#{reader}/chart.png", "/data/~notes.txt", "/data/chart.png", "/"]

      expect(others.map { |path| ask("GET", path).first }.uniq).to eq([401])
      expect(reached).to be_empty
      expect(ask("GET", "/data/~notes.txt", bearer: credential).first).to eq(200)
      expect(reached).to eq(["/data/~notes.txt"])
    end

    it "ends at the reader with any number of steps after it, so that nothing behind the gate sees a reader" do
      deep = ["/data/~#{reader}/", "/data/~#{reader}/chat/inner.png", "/data/~#{reader}/chart.png/more", "/data/~#{reader}/a/b/c.html",
              "/data/~#{reader}//chart.png", "/data/~#{reader}/../chart.png", "/data/~#{reader}/a%0A/b"]
      answers = deep.flat_map { |path| [ask("GET", path), ask("GET", path, bearer: credential), ask("POST", path, bearer: secret)] }

      expect(answers.map(&:first).uniq).to eq([404])
      expect(reached).to be_empty
    end

    it "is not answered to a request that names another computer as Host, reader or not" do
      %w[ruby_service:4567 host.docker.internal:4567 monadic-chat-ruby-container:4567 example.com].each do |host|
        expect(ask("GET", "/data/~#{reader}/chart.png", host: host).first).to eq(403), host
      end
    end
  end

  describe "a browser that opens a page of the shared folder" do
    it "is sent to the address with a reader made for that opening, which reads the page and what is beside it" do
      status, response_headers, = opening("/data/report.html", "QUERY_STRING" => "v=2")
      location = response_headers["location"]

      expect(status).to eq(303)
      expect(location).to match(%r{\A/data/~\h{64}/report\.html\?v=2\z})
      expect(response_headers.values_at("cache-control", "referrer-policy")).to eq(%w[no-store no-referrer])
      expect(ask("GET", location.sub("?v=2", "")).last).to eq("<img src=chart.png>")
      expect(ask("GET", location.sub("report.html?v=2", "chart.png")).last).to eq("0123456789")
      expect(opening("/data/report.html")[1]["location"]).not_to eq(location.sub("?v=2", ""))
      expect(opening("/monadic/data/two%20words.html")[1]["location"]).to match(%r{\A/data/~\h{64}/two%20words\.html\z})
      expect(reached).to be_empty
    end

    it "is sent to the same file whatever its name holds: a space, a plus, a question mark, other scripts" do
      name = "report?final 1+2 \u65e5\u672c.html"
      _status, response_headers, = opening("/data/#{URI.encode_uri_component(name)}", "QUERY_STRING" => "v=2")
      path, query = response_headers["location"].split("?", 2)

      expect(query).to eq("v=2")
      expect(path).to match(%r{\A/data/~\h{64}/[^/?#+ ]+\z})
      expect(ask("GET", path).last).to eq("<p>odd name</p>")
    end

    it "gets no reader for a file that is not there or would not be served (a link)" do
      expect([opening("/data/missing.html").first, opening("/data/linked.html").first]).to eq([200, 200])
      expect(access.instance_variable_get(:@readers)).to be_empty
    end

    it "is not sent anywhere for anything else: the request goes on as it is" do
      as_is = [
        ask("GET", "/data/report.html", bearer: credential),
        ask("GET", "/data/report.html", bearer: credential, HTTP_MONADIC_OPENING: "image"),
        ask("GET", "/data/report.html", bearer: secret, HTTP_MONADIC_OPENING: "document"),
        ask("HEAD", "/data/report.html", bearer: credential, HTTP_MONADIC_OPENING: "document"),
        ask("POST", "/data/report.html", bearer: credential, HTTP_MONADIC_OPENING: "document"),
        opening("/data/chart.png"), opening("/data/pub_plain.png"), opening("/data/pub_report.html"), opening("/data/PUB_report.html"),
        opening("/data/chat/report.html"), opening("/data/chat%2Freport.html"), opening("/api/report.html"), opening("/")
      ]

      expect(as_is.map(&:first).uniq).to eq([200])
      expect(as_is.map { |_status, response_headers, _text| response_headers["location"] }.uniq).to eq([nil])
      expect(reached.size).to eq(as_is.size)
    end

    it "gets no reader without a credential, whatever the request says of itself" do
      expect(ask("GET", "/data/report.html", HTTP_MONADIC_OPENING: "document").first).to eq(401)
      expect(ask("GET", "/data/report.html", bearer: SecureRandom.hex(32), HTTP_MONADIC_OPENING: "document").first).to eq(401)
      expect(access.instance_variable_get(:@readers)).to be_empty
    end
  end
end

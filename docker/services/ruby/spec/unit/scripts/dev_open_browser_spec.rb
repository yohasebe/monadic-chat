# frozen_string_literal: true

require "spec_helper"
require "socket"
require "tmpdir"
require "securerandom"
require_relative "../../../../../../bin/dev_open_browser"

RSpec.describe DevBrowser do
  let(:secret) { SecureRandom.hex(32) }
  let(:ticket) { SecureRandom.hex(32) }
  let(:opened) { [] }
  let(:opener) { ->(url) { opened << url; true } }

  # A server that takes one request and answers it with status and body.
  def serving(status, body)
    server = TCPServer.new("127.0.0.1", 0)
    received = +""
    thread = Thread.new do
      client = server.accept
      while (line = client.gets) && line != "\r\n"
        received << line
      end
      client.write("HTTP/1.1 #{status} X\r\ncontent-length: #{body.bytesize}\r\nconnection: close\r\n\r\n#{body}")
      client.close
    end
    yield server.addr[1]
    thread.join(5)
    received
  ensure
    server.close
  end

  around do |example|
    Dir.mktmpdir("dev-browser") do |dir|
      @secret_file = File.join(dir, "app-secret")
      File.write(@secret_file, "#{secret}\n")
      example.run
    end
  end

  it "asks for a ticket as the app and opens the entry page with it after the #" do
    request = serving(200, ticket) do |port|
      expect(described_class.open(opener: opener, secret_file: @secret_file, port: port)).to be(true)
      expect(opened).to eq(["http://localhost:#{port}/enter##{ticket}"])
    end

    expect(request).to start_with("POST /enter/ticket HTTP/1.1\r\n")
    expect(request).to match(/^Authorization: Bearer #{secret}\r\n/i)
    expect(request).to match(/^Host: localhost:\d+\r\n/i)
  end

  it "opens nothing when the server gives no ticket" do
    [[401, ""], [200, ""], [200, "<html>"], [200, "#{ticket}&x"], [403, ticket]].each do |status, body|
      serving(status, body) do |port|
        expect(described_class.open(opener: opener, secret_file: @secret_file, port: port)).to be(false)
      end
    end
    expect(opened).to be_empty
  end

  it "opens nothing when no server answers or no secret was made" do
    free = TCPServer.new("127.0.0.1", 0).then { |server| server.addr[1].tap { server.close } }

    expect(described_class.open(opener: opener, secret_file: @secret_file, port: free)).to be(false)
    expect(described_class.open(opener: opener, secret_file: "#{@secret_file}.none", port: free)).to be(false)
    expect(opened).to be_empty
  end

  it "says so when the system could not open the browser" do
    serving(200, ticket) do |port|
      expect(described_class.open(opener: ->(_url) {}, secret_file: @secret_file, port: port)).to be(false)
    end
  end

  it "tells a server that gave no ticket from a browser that did not open, in fixed words" do
    no_ticket = not_opened = nil
    serving(401, "") { |port| no_ticket = described_class.problem(opener: opener, secret_file: @secret_file, port: port) }
    serving(200, ticket) { |port| not_opened = described_class.problem(opener: ->(_url) {}, secret_file: @secret_file, port: port) }

    expect(described_class.problem(opener: opener, secret_file: "#{@secret_file}.none")).to eq(described_class::NOT_RUNNING)
    expect(not_opened).to eq(described_class::NOT_OPENED)
    expect([described_class::NOT_RUNNING, described_class::NOT_OPENED].join).not_to include(secret, ticket)
    expect(no_ticket).to eq(described_class::NOT_RUNNING)
    expect(opened).to be_empty
  end

  it "shows nothing the system's command prints" do
    source = File.read(File.expand_path("../../../../../../bin/dev_open_browser.rb", __dir__))

    expect(source).to include("system(*command, url, out: File::NULL, err: File::NULL)")
  end

  it "prints neither the secret nor the ticket" do
    printed = StringIO.new
    original = [$stdout, $stderr]
    $stdout = $stderr = printed
    begin
      serving(200, ticket) { |port| described_class.open(opener: opener, secret_file: @secret_file, port: port) }
    ensure
      $stdout, $stderr = original
    end

    expect(printed.string).to eq("")
  end
end

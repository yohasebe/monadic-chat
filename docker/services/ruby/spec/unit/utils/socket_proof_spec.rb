# frozen_string_literal: true

require "spec_helper"
require "json"
require "async"
require_relative "../../../lib/monadic/utils/browser_access"
require_relative "../../../lib/monadic/utils/socket_proof"

RSpec.describe Monadic::Utils::SocketProof do
  # A connection that gives the messages it was made with, then waits.
  let(:connection_class) do
    Class.new do
      attr_reader :closed, :read_count

      def initialize(*messages, hang: false)
        @messages = messages
        @hang = hang
        @read_count = 0
        @closed = []
      end

      def read
        @read_count += 1
        return @messages.shift unless @messages.empty?

        sleep(60) if @hang
        nil
      end

      def close(*how) = @closed << how

      # The library's own reader of frames: none is read here.
      def framer = (@framer ||= Object.new)
    end
  end

  let(:access) { Monadic::Utils::BrowserAccess.new }

  def auth(pass)
    JSON.generate("message" => "AUTH", "pass" => pass)
  end

  def read(*messages, **options)
    connection = connection_class.new(*messages, **options)
    [Sync { described_class.read(connection, access) }, connection]
  end

  it "takes the first message, a pass, as the proof of who opened the connection" do
    proof, connection = read(auth(access.issue_pass(:app)), "more")

    expect(proof.to_a).to eq([:app, nil])
    expect(connection.read_count).to eq(1)
  end

  it "takes a pass once" do
    pass = access.issue_pass(:app)

    expect(read(auth(pass)).first).not_to be_nil
    expect(read(auth(pass)).first).to be_nil
  end

  it "takes nothing else as proof, and looks at the first message only" do
    pass = access.issue_pass(:app)
    [
      JSON.generate("message" => "PING"), JSON.generate("message" => "auth", "pass" => pass),
      JSON.generate("message" => "AUTH"), JSON.generate("message" => "AUTH", "pass" => [pass]),
      JSON.generate([auth(pass)]), "not json", "", pass, nil
    ].each do |first|
      proof, connection = read(first, auth(pass))

      expect(proof).to be_nil
      expect(connection.read_count).to eq(1)
    end
    expect(read(auth(pass)).first).not_to be_nil
  end

  it "does not look into a message that is too long" do
    pass = access.issue_pass(:app)
    long = JSON.generate("message" => "AUTH", "pass" => pass, "more" => "x" * described_class::BYTES)

    expect(read(long).first).to be_nil
    expect(read(auth(pass)).first).not_to be_nil
  end

  describe "what it takes in before the proof" do
    require "protocol/websocket/framer"
    require "protocol/websocket/text_frame"
    require "protocol/websocket/continuation_frame"

    def framer_reading(*frames)
      io = StringIO.new
      writer = Protocol::WebSocket::Framer.new(io)
      frames.each { |frame| writer.write_frame(frame) }
      writer.flush
      io.rewind
      [Protocol::WebSocket::Framer.new(io), io]
    end

    def text(content, finished: true)
      Protocol::WebSocket::TextFrame.new(finished).tap { |frame| frame.pack(content) }
    end

    it "is one whole frame of the limit at most" do
      framer, = framer_reading(text("x" * described_class::BYTES))
      frame = described_class.limited(Struct.new(:framer).new(framer)) { framer.read_frame }

      expect(frame.unpack.bytesize).to eq(described_class::BYTES)
    end

    it "is not a longer frame, whose content is left unread" do
      framer, io = framer_reading(text("x" * 100_000))

      expect { described_class.limited(Struct.new(:framer).new(framer)) { framer.read_frame } }
        .to raise_error(Protocol::WebSocket::ProtocolError)
      expect(io.pos).to be < 32
    end

    it "is not the first part of a longer message" do
      framer, = framer_reading(text("x" * 10, finished: false), text("y" * 10))

      expect { described_class.limited(Struct.new(:framer).new(framer)) { framer.read_frame } }
        .to raise_error(Protocol::WebSocket::ProtocolError)
    end

    # The reading of the first message itself, on the library's own
    # connection over what a client sent.
    def connection_reading(*frames)
      framer, io = framer_reading(*frames)
      [Protocol::WebSocket::Connection.new(framer), io]
    end

    it "is taken in through the limit when the first message is read: a long one is refused unread" do
      require "protocol/websocket/connection"
      pass = access.issue_pass(:app)
      long = JSON.generate("message" => "AUTH", "pass" => pass, "more" => "x" * 100_000)
      connection, io = connection_reading(text(long))

      expect(Sync { described_class.read(connection, access) }).to be_nil
      # The frame's head and the close the library answers with, no more.
      expect(io.pos).to be < 200
      expect(access.redeem_pass(pass)).not_to be_nil
    end

    it "is not put together from parts when the first message is read" do
      require "protocol/websocket/connection"
      pass = access.issue_pass(:app)
      whole = auth(pass)
      connection, = connection_reading(text(whole[0, 20], finished: false),
                                       Protocol::WebSocket::ContinuationFrame.new(true).tap { |frame| frame.pack(whole[20..]) })

      expect(Sync { described_class.read(connection, access) }).to be_nil
      expect(access.redeem_pass(pass)).not_to be_nil
    end

    it "is read as the proof when it is one short frame, and the next message is not limited" do
      require "protocol/websocket/connection"
      connection, = connection_reading(text(auth(access.issue_pass(:app))), text("x" * 100_000))

      expect(Sync { described_class.read(connection, access) }.to_a).to eq([:app, nil])
      expect(connection.read.to_str.bytesize).to eq(100_000)
    end

    it "takes the limit it is given, for another socket's first message" do
      require "protocol/websocket/connection"
      short, = connection_reading(text("x" * 1000))
      long, io = connection_reading(text("x" * 1001), text("y"))

      expect(Sync { described_class.first_message(short, limit: 1000, seconds: 1) }.bytesize).to eq(1000)
      expect(Sync { described_class.first_message(long, limit: 1000, seconds: 1) }).to be_nil
      expect(io.pos).to be < 200
    end

    it "waits for the first message longer than the page takes to ask for its pass" do
      page = File.read(File.expand_path("../../../public/js/monadic/monadic-ws.js", __dir__))
      asking = page[/PASS_LIMIT_MS = (\d+)/, 1].to_i / 1000.0

      expect(asking).to be > 0
      expect(described_class::SECONDS).to be > asking
    end

    it "is as long as the chat needs once the proof is done, and after a refusal too" do
      framer, = framer_reading(text("AUTH"), text("x" * 100_000))
      described_class.limited(Struct.new(:framer).new(framer)) { framer.read_frame }

      expect(framer.read_frame.unpack.bytesize).to eq(100_000)
      expect(framer.singleton_methods).to be_empty

      framer, = framer_reading(text("x" * 1000), text("y" * 1000))
      begin
        described_class.limited(Struct.new(:framer).new(framer)) { framer.read_frame }
      rescue Protocol::WebSocket::ProtocolError
        nil
      end
      expect(framer.singleton_methods).to be_empty
    end
  end

  it "tells a proved connection so before anything else, and a refused one nothing" do
    written = []
    connection = connection_class.new(auth(access.issue_pass(:app)))
    connection.define_singleton_method(:write) { |text| written << text }
    connection.define_singleton_method(:flush) { nil }
    allow(Async::WebSocket::Adapters::Rack).to receive(:open) { |_env, **_options, &block| block.call(connection) }
    Sync { described_class.open({}, access) { |_connection, proof| written << proof.role } }

    refused = connection_class.new("not a pass")
    refused.define_singleton_method(:write) { |text| written << text }
    allow(Async::WebSocket::Adapters::Rack).to receive(:open) { |_env, **_options, &block| block.call(refused) }
    Sync { described_class.open({}, access) { written << :reached } }

    expect(written).to eq(['{"type":"proven"}', :app])

    said = []
    again = connection_class.new(auth(access.issue_pass(:app)))
    allow(Async::WebSocket::Adapters::Rack).to receive(:open) { |_env, **_options, &block| block.call(again) }
    Sync { described_class.open({}, access, say: ->(to, text) { said << [to, text] }) { nil } }

    expect(said).to eq([[again, described_class::PROVEN]])
    expect(refused.closed).to eq([[described_class::REFUSED, "not let in"]])
  end

  it "waits a short time for the first message and no longer" do
    stub_const("#{described_class}::SECONDS", 0.05)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    proof, = read(hang: true)

    expect(proof).to be_nil
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 5
  end

  it "writes nothing of what the connection sent" do
    pass = access.issue_pass(:app)
    written = StringIO.new
    original = [$stdout, $stderr]
    $stdout = $stderr = written
    begin
      read(auth(pass))
      read("a secret that is no pass")
      read(auth("0" * 64))
    ensure
      $stdout, $stderr = original
    end

    expect(written.string).to eq("")
  end

  it "closes a connection that is refused with its own code" do
    connection = connection_class.new
    described_class.refuse(connection)

    expect(connection.closed).to eq([[described_class::REFUSED, "not let in"]])
  end

  it "has the connection closed when its browser's credential goes" do
    credential = access.exchange(access.issue_ticket)
    proof, connection = read(auth(access.issue_pass(:browser, access.holder_of(credential))))
    Monadic::Utils::BrowserAccess::MAX_BROWSERS.times { access.exchange(access.issue_ticket) }

    expect(proof.role).to eq(:browser)
    expect(connection.closed.first).to eq([described_class::REFUSED, "not let in"])
  end
end

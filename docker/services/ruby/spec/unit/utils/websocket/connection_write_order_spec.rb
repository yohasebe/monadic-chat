# frozen_string_literal: true

require_relative "../../../spec_helper"
require "json"
require "protocol/websocket"
require "protocol/websocket/extension/compression"
require_relative "../../../../lib/monadic/utils/websocket"

# Messages to a browser are compressed with what the connection sent before
# them, so they must reach the wire in the order they were compressed, one
# writer at a time, whichever thread sends them.
RSpec.describe "Writing to a browser's connection" do
  # A connection as the server has it: the real compression, with a pause
  # between compressing a message and putting it on the wire.
  let(:connection_class) do
    Class.new do
      attr_reader :wire, :overlaps

      def initialize
        parent = Class.new do
          def pack_text_frame(buffer, **) = Protocol::WebSocket::TextFrame.new.tap { |frame| frame.pack(buffer) }
        end.new
        @deflate = Protocol::WebSocket::Extension::Compression::Deflate.server(parent)
        @wire = []
        @writing = 0
        @overlaps = 0
      end

      def write(text)
        @overlaps += 1 if @writing.positive?
        @writing += 1
        frame = @deflate.pack_text_frame(text.dup)
        sleep 0.0005
        @wire << frame
      end

      def flush
        sleep 0.0005
        @writing -= 1
      end
    end
  end

  # What the browser reads from the wire, message by message.
  def read_all(wire)
    parent = Class.new { def unpack_frames(frames) = frames.map(&:unpack).join }.new
    inflate = Protocol::WebSocket::Extension::Compression::Inflate.client(parent)
    wire.map { |frame| inflate.unpack_frames([frame]) }
  end

  def messages(sender, count)
    Array.new(count) do |i|
      JSON.generate("type" => "parameters", "from" => sender, "n" => i,
                    "content" => "You are a friendly and professional consultant. " * 12)
    end
  end

  it "keeps every message whole when a reply, a broadcast and the connection write at once" do
    connection = connection_class.new
    WebSocketHelper.add_connection(connection)
    sent = { "reply" => messages("reply", 25), "broadcast" => messages("broadcast", 25), "own" => messages("own", 25) }
    host = Class.new { include WebSocketHelper }.new

    threads = [
      Thread.new { sent["reply"].each { |text| WebSocketHelper.write_to(connection, text) } },
      Thread.new { sent["broadcast"].each { |text| WebSocketHelper.broadcast_to_all(text) } },
      Thread.new { sent["own"].each { |text| host.send(:send_to_client, connection, JSON.parse(text)) } }
    ]
    threads.each(&:join)

    expect(connection.overlaps).to eq(0)
    read = read_all(connection.wire)
    expect(read).to match_array(sent.values.flatten)
    # Each sender's messages arrive in the order it sent them.
    sent.each { |sender, list| expect(read.select { |text| JSON.parse(text)["from"] == sender }).to eq(list) }
  ensure
    WebSocketHelper.remove_connection(connection)
  end

  it "locks each connection by itself: one that is slow does not hold the others' writers" do
    slow = connection_class.new
    quick = connection_class.new
    gate = Queue.new
    allow(slow).to receive(:flush) { gate.pop }
    waiting = Thread.new { WebSocketHelper.write_to(slow, "{}") }
    sleep 0.01
    expect { Timeout.timeout(2) { WebSocketHelper.write_to(quick, "{}") } }.not_to raise_error
    expect(quick.wire.size).to eq(1)
  ensure
    gate << true
    waiting&.join
  end

  it "closes a connection whose write stopped part way, and no other" do
    stopped = connection_class.new
    fine = connection_class.new
    [stopped, fine].each { |c| allow(c).to receive(:close) }
    allow(stopped).to receive(:flush).and_raise(IOError, "broken pipe")
    expect { WebSocketHelper.write_to(stopped, "{}") }.to raise_error(IOError)
    WebSocketHelper.write_to(fine, "{}")
    expect(stopped).to have_received(:close).once
    expect(fine).not_to have_received(:close)
  end

  it "closes a connection whose writer was killed while writing" do
    connection = connection_class.new
    allow(connection).to receive(:close)
    inside = Queue.new
    allow(connection).to receive(:flush) do
      inside << true
      sleep
    end
    writer = Thread.new { WebSocketHelper.write_to(connection, "{}") }
    inside.pop
    writer.kill
    writer.join
    expect(connection).to have_received(:close).once
    # The lock is free again for whoever writes next.
    allow(connection).to receive(:flush)
    expect { Timeout.timeout(2) { WebSocketHelper.write_to(connection, "{}") } }.not_to raise_error
  end

  describe "closing a connection from elsewhere" do
    let(:slow) do
      Class.new do
        attr_reader :closed, :wrote, :ended

        def initialize = (@closed = []) && (@wrote = []) && (@ended = 0)
        def write(text) = sleep(0.05) && @wrote << text
        def flush = nil
        def close(*how) = @closed << how
        def framer = Struct.new(:of) { def close = of.instance_variable_set(:@ended, of.ended + 1) }.new(self)
      end.new
    end

    it "waits for what is being written, then closes with the code and reason" do
      Sync do |task|
        writing = task.async { WebSocketHelper.write_to(slow, "a message") }
        task.async { WebSocketHelper.close_connection(slow, 4401, "not let in") }.wait
        writing.wait
      end

      expect(slow.wrote).to eq(["a message"])
      expect(slow.closed).to eq([[4401, "not let in"]])
    end

    it "does not wait longer than its limit for a writer, and ends the connection without writing to it" do
      stub_const("WebSocketHelper::CLOSE_LIMIT", 0.05)
      slow.define_singleton_method(:write) { |_text| sleep(1) }
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      Sync do |task|
        writing = task.async { WebSocketHelper.write_to(slow, "a message") }
        task.async { WebSocketHelper.close_connection(slow, 4401, "not let in") }.wait
        # The writer, stopped below, closes what it left unfinished itself.
        expect(slow.closed).to be_empty
        expect(slow.ended).to eq(1)
        writing.stop
      end

      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 0.9
    end

    it "ends a real connection underneath: the stream is closed and no frame is written" do
      stream = Class.new do
        attr_reader :written, :closed

        def initialize = (@written = +"") && (@closed = false)
        def write(bytes) = @written << bytes
        def flush = nil
        def close = @closed = true
      end.new
      connection = Protocol::WebSocket::Connection.new(Protocol::WebSocket::Framer.new(stream))
      connection.define_singleton_method(:close) { |*| raise IOError, "held" }

      WebSocketHelper.close_connection(connection, 4401, "not let in")

      expect(stream.closed).to be(true)
      expect(stream.written).to be_empty
    end

    it "tells a proved connection so through the same writer" do
      handler = File.read(File.expand_path("../../../../lib/monadic/utils/websocket.rb", __dir__))

      expect(handler).to include("say = ->(connection, text) { WebSocketHelper.write_to(connection, text) }")
      expect(handler).to match(/SocketProof\.open\(env, [^\n]*close: close, say: say\)/)
    end
  end

  it "accepts a browser's connection without compression" do
    root = File.expand_path("../../../../lib/monadic/utils", __dir__)
    opens = File.read(File.join(root, "socket_proof.rb")).scan(/Async::WebSocket::Adapters::Rack\.open\(([^)]*)\)/).flatten
    expect(opens).to eq(["env, extensions: nil"])
    handler = File.read(File.join(root, "websocket.rb"))
    expect(handler).to include("Monadic::Utils::SocketProof.open(env, ")
    expect(handler).not_to include("Adapters::Rack.open")
  end

  it "is the one place the server writes to a browser's connection" do
    root = File.expand_path("../../../../lib/monadic/utils", __dir__)
    files = [File.join(root, "websocket.rb"), *Dir[File.join(root, "websocket", "*.rb")]]
    expect(files.size).to be > 10
    # A browser's connection is ws or connection in these files; conn is the
    # provider's.
    direct = files.flat_map do |file|
      File.readlines(file).each_with_index.filter_map do |line, at|
        "#{File.basename(file)}:#{at + 1}" if line.match?(/\b(?:ws|connection)\.(?:write|flush)\b/)
      end
    end
    expect(direct.size).to eq(2)
    expect(direct).to all(start_with("connection_manager.rb:"))
  end
end

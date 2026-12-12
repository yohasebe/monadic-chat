# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "async"
require "protocol/websocket/framer"
require "protocol/websocket/text_frame"
require "protocol/websocket/connection"
require_relative "../../../lib/monadic/work_screen"

# The work screen's socket is opened before anything is known of the page:
# its first message, which shows the page's token, is taken in small.
RSpec.describe "The work screen socket's first message" do
  def connection_reading(*contents)
    io = StringIO.new
    writer = Protocol::WebSocket::Framer.new(io)
    contents.each { |content| writer.write_frame(Protocol::WebSocket::TextFrame.new(true).tap { |frame| frame.pack(content) }) }
    writer.flush
    io.rewind
    [Protocol::WebSocket::Connection.new(Protocol::WebSocket::Framer.new(io)), io]
  end

  let(:limit) { Monadic::WorkScreen::Stream::AUTH_BYTES }

  it "is refused unread when it is longer than a token's message" do
    long = JSON.generate("type" => "auth", "token" => "t" * 32, "more" => "x" * 100_000)
    connection, io = connection_reading(long)
    stream = Monadic::WorkScreen::Stream.new(Monadic::WorkScreen::Socket.new(connection))

    Sync { stream.run }

    expect(io.pos).to be < 200
  end

  it "is read whole when it is a token's message, and what follows is not held to that size" do
    connection, = connection_reading(JSON.generate("type" => "auth", "token" => "t" * 32), "x" * 5000)
    socket = Monadic::WorkScreen::Socket.new(connection)

    first = Sync { socket.read_first(limit: limit, seconds: 1) }

    expect(JSON.parse(first)["type"]).to eq("auth")
    expect(first.bytesize).to be <= limit
    expect(socket.read.bytesize).to eq(5000)
  end

  it "is asked for by the stream with its own small limit" do
    asked = []
    socket = Object.new
    socket.define_singleton_method(:read_first) { |limit:, seconds:| asked << [limit, seconds]; nil }
    socket.define_singleton_method(:close) { nil }

    Sync { Monadic::WorkScreen::Stream.new(socket).run }

    expect(asked).to eq([[limit, Monadic::WorkScreen::Stream::AUTH_LIMIT]])
    expect(limit).to be < Monadic::WorkScreen::Stream::INBOUND_LIMIT
  end

  it "is taken without compression, so that the limit is of what the page sent" do
    source = File.read(File.expand_path("../../../lib/monadic/work_screen.rb", __dir__))

    expect(source).to include("Async::WebSocket::Adapters::Rack.open(env, extensions: nil)")
  end
end

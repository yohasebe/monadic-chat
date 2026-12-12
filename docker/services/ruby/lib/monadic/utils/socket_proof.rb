# frozen_string_literal: true

require 'json'
require 'async'
require 'async/websocket/adapters/rack'

module Monadic
  module Utils
    # A WebSocket connection proves who opened it before anything is done
    # for it. Its first message is {"message": "AUTH", "pass": ...}, with a
    # pass the page got over HTTP (BrowserAccess#issue_pass). Until then the
    # connection is read once, with a limit on time and on what is taken in
    # (frames of BYTES at most, and a message of one frame), and nothing of
    # what it sent is written anywhere; a connection that does not prove itself is
    # closed. One that does is told so ({"type": "proven"}) before anything
    # else is sent to it.
    module SocketProof
      # Longer than the page takes to ask for its pass (monadic-ws.js).
      SECONDS = 15
      BYTES = 256
      REFUSED = 4401
      PROVEN = JSON.generate('type' => 'proven').freeze

      module_function

      # Opens the request's connection and yields it with its proof
      # (BrowserAccess::Proof). Returns nil for a request that is no
      # WebSocket. close is how the connection is closed when its browser's
      # credential goes while it lasts.
      # say writes a text to the connection.
      def open(env, access, close: method(:refuse), say: method(:write))
        Async::WebSocket::Adapters::Rack.open(env, extensions: nil) do |connection|
          proof = read(connection, access) { close.call(connection) }
          if proof
            begin
              say.call(connection, PROVEN)
              yield connection, proof
            ensure
              access.ended(proof)
            end
          else
            refuse(connection)
          end
        end
      end

      def read(connection, access, &closer)
        text = first_message(connection, limit: BYTES, seconds: SECONDS)
        return nil unless text

        message = JSON.parse(text)
        return nil unless message.is_a?(Hash) && message['message'] == 'AUTH'

        access.redeem_pass(message['pass'], &(closer || -> { refuse(connection) }))
      rescue StandardError
        nil
      end

      # The connection's first message as text, or nil: read within seconds
      # and through the limit. What the work screen's socket reads first
      # too (lib/monadic/work_screen.rb).
      def first_message(connection, limit:, seconds:)
        text = limited(connection, limit) { Async::Task.current.with_timeout(seconds) { connection.read } }&.to_str
        text unless text.nil? || text.bytesize > limit
      rescue StandardError
        nil
      end

      # While the block runs, the connection takes in frames of limit bytes
      # at most, and no message of more than one frame: a longer frame is
      # refused before its content is read, a frame that is part of a longer
      # message once it is read. The connection's reader of frames is its
      # own and has no read_frame of its own before this.
      def limited(connection, limit = BYTES)
        framer = connection.framer
        framer.define_singleton_method(:read_frame) do |_maximum = nil|
          super(limit).tap do |frame|
            raise Protocol::WebSocket::ProtocolError, 'the first message is too long' unless frame.finished?
          end
        end
        limiting = true
        yield
      ensure
        framer.singleton_class.send(:remove_method, :read_frame) if limiting
      end

      def write(connection, text)
        connection.write(text)
        connection.flush
      end

      def refuse(connection)
        connection.close(REFUSED, 'not let in')
      rescue StandardError
        nil
      end
    end
  end
end

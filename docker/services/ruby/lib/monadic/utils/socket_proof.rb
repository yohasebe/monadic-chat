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
    # (one unfragmented frame of BYTES at most), and nothing of what it sent
    # is written anywhere; a connection that does not prove itself is
    # closed. One that does is told so ({"type": "proven"}) before anything
    # else is sent to it.
    module SocketProof
      SECONDS = 5
      BYTES = 256
      REFUSED = 4401
      PROVEN = JSON.generate('type' => 'proven').freeze

      module_function

      # Opens the request's connection and yields it with its proof
      # (BrowserAccess::Proof). Returns nil for a request that is no
      # WebSocket. close is how the connection is closed when its browser's
      # credential goes while it lasts.
      def open(env, access, close: method(:refuse))
        Async::WebSocket::Adapters::Rack.open(env, extensions: nil) do |connection|
          proof = read(connection, access) { close.call(connection) }
          if proof
            begin
              connection.write(PROVEN)
              connection.flush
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
        text = limited(connection) { Async::Task.current.with_timeout(SECONDS) { connection.read } }&.to_str
        return nil if text.nil? || text.bytesize > BYTES

        message = JSON.parse(text)
        return nil unless message.is_a?(Hash) && message['message'] == 'AUTH'

        access.redeem_pass(message['pass'], &(closer || -> { refuse(connection) }))
      rescue StandardError
        nil
      end

      # While the block runs, the connection takes in one frame of BYTES at
      # most: a longer one, or one that is part of a longer message, is
      # refused before its content is read.
      def limited(connection)
        framer = connection.framer
        framer.define_singleton_method(:read_frame) do |_maximum = nil|
          super(BYTES).tap do |frame|
            raise Protocol::WebSocket::ProtocolError, 'the first message is too long' unless frame.finished?
          end
        end
        yield
      ensure
        framer&.singleton_class&.send(:remove_method, :read_frame)
      end

      def refuse(connection)
        connection.close(REFUSED, 'not let in')
      rescue StandardError
        nil
      end
    end
  end
end

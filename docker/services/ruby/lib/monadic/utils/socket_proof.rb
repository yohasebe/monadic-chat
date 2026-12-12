# frozen_string_literal: true

require 'json'
require 'async'
require 'async/websocket/adapters/rack'

module Monadic
  module Utils
    # A WebSocket connection proves who opened it before anything is done
    # for it. Its first message is {"message": "AUTH", "pass": ...}, with a
    # pass the page got over HTTP (BrowserAccess#issue_pass). Until then the
    # connection is read once, with a limit on time and size, and nothing
    # of what it sent is written anywhere; a connection that does not prove
    # itself is closed with REFUSED.
    module SocketProof
      SECONDS = 5
      BYTES = 256
      REFUSED = 4401

      module_function

      # Opens the request's connection and yields it with its proof
      # (BrowserAccess::Proof). Returns nil for a request that is no
      # WebSocket.
      def open(env, access)
        Async::WebSocket::Adapters::Rack.open(env, extensions: nil) do |connection|
          proof = read(connection, access)
          if proof
            begin
              yield connection, proof
            ensure
              access.ended(proof)
            end
          else
            refuse(connection)
          end
        end
      end

      def read(connection, access)
        text = Async::Task.current.with_timeout(SECONDS) { connection.read }&.to_str
        return nil if text.nil? || text.bytesize > BYTES

        message = JSON.parse(text)
        return nil unless message.is_a?(Hash) && message['message'] == 'AUTH'

        access.redeem_pass(message['pass']) { refuse(connection) }
      rescue StandardError
        nil
      end

      def refuse(connection)
        connection.close(REFUSED, 'not let in')
      rescue StandardError
        nil
      end
    end
  end
end

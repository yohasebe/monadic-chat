# frozen_string_literal: true

require 'openssl'

module Monadic
  module MCP
    # The token an MCP client shows with every request:
    #
    #   Authorization: Bearer <token>
    #
    # The user sets it (MCP_SERVER_TOKEN in the config env file, as a value
    # or a 1Password reference) and gives the same to the client; it stays
    # the same until the user changes it. It is kept here as a digest, not
    # among the settings, and without one the MCP server does not start.
    module Token
      SETTING = 'MCP_SERVER_TOKEN'
      # Long enough not to be guessed: printable characters without spaces.
      FORM = /\A[\x21-\x7e]{32,256}\z/

      module_function

      # Takes value as the token when it is of the form. Returns whether one
      # is set.
      def set(value)
        @digest = value.to_s.match?(FORM) ? digest(value) : nil
        set?
      end

      def set?
        !@digest.nil?
      end

      # :client for the token, nil for anything else (what LocalRequestGate
      # asks of its keys).
      def who(value)
        :client if @digest && value && OpenSSL.fixed_length_secure_compare(@digest, digest(value))
      end

      # Comparing digests keeps the comparison the same length whatever is sent.
      def digest(value)
        OpenSSL::Digest::SHA256.digest(value.to_s)
      end
    end
  end
end

# frozen_string_literal: true

require 'uri'

module Monadic
  module WorkScreen
    # A browser page as the agent is told of it: its title as one line, and
    # its address (only http(s), without user information, query or
    # fragment). A look, the pictures of a turn and the notice of the
    # user's operation all shape them here.
    module PageInfo
      TITLE_CHARS = 200
      URL_CHARS = 500

      module_function

      # The page's title, as text of one line, at most TITLE_CHARS.
      def title(text)
        clean = text.to_s.encode('UTF-8', invalid: :replace, undef: :replace).gsub(/[[:cntrl:]]+/, ' ').strip
        clean.empty? ? 'browser' : clean[0, TITLE_CHARS]
      end

      # scheme://host[:port]/path of an http(s) address, or '' for any
      # other.
      def address(url)
        uri = URI.parse(url.to_s)
        return '' unless %w[http https].include?(uri.scheme) && uri.host

        port = uri.port == uri.default_port ? '' : ":#{uri.port}"
        "#{uri.scheme}://#{uri.host}#{port}#{uri.path}"[0, URL_CHARS]
      rescue URI::InvalidURIError
        ''
      end
    end
  end
end

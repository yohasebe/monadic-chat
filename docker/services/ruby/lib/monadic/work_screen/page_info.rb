# frozen_string_literal: true

require 'uri'

module Monadic
  module WorkScreen
    # A browser page as the agent is told of it: its title as one line, and
    # its address (only http(s), without user information, query or
    # fragment). A look, the pictures of a turn and the notice of the
    # user's operation all shape them here. href is the address as the user
    # sees it, kept for the user only.
    module PageInfo
      TITLE_CHARS = 200
      URL_CHARS = 500
      # Characters of an address kept in full (href).
      HREF_CHARS = 2000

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

        "#{uri.scheme}://#{host(uri)}#{uri.path}"[0, URL_CHARS]
      rescue URI::InvalidURIError
        ''
      end

      # An http(s) address in full but for its user information (user:pass@),
      # for the user's own address bar and to open the page again: never
      # told to the agent. nil for any other, or one longer than HREF_CHARS.
      def href(url)
        uri = URI.parse(url.to_s)
        return nil unless %w[http https].include?(uri.scheme) && uri.host

        text = "#{uri.scheme}://#{host(uri)}#{uri.path}"
        text += "?#{uri.query}" if uri.query
        text += "##{uri.fragment}" if uri.fragment
        text.length <= HREF_CHARS ? text : nil
      rescue URI::InvalidURIError
        nil
      end

      # host[:port] of an http(s) address, as a browser names who is
      # speaking in its own dialogs; '' for any other.
      def origin(url)
        uri = URI.parse(url.to_s)
        return '' unless %w[http https].include?(uri.scheme) && uri.host

        host(uri)[0, URL_CHARS]
      rescue URI::InvalidURIError
        ''
      end

      def host(uri)
        port = uri.port == uri.default_port ? '' : ":#{uri.port}"
        "#{uri.host}#{port}"
      end
    end
  end
end

# frozen_string_literal: true

require 'json'
require_relative '../utils/public_address'

module MonadicSharedTools
  # What a one-off browser (webpage_fetcher.py, viewport_capturer.py) says
  # it received: every answer the page loaded (documents, frames, scripts,
  # fetches, redirects, WebSocket handshakes), each with the address it came
  # from (page_responses.py, one line on stderr). Judged by PublicAddress
  # alone: the page may be used only when there is exactly one report, on
  # stderr and none on stdout, and every answer on the network names a
  # public host and came from a public address. An answer that came from
  # no address (the cache, a service worker) is refused like a local one.
  module ResponseReport
    PREFIX = 'MONADIC_RESPONSES '

    module_function

    def public?(stdout:, stderr:)
      return false if stdout.to_s.include?(PREFIX)

      lines = stderr.to_s.lines.select { |line| line.start_with?(PREFIX) }
      return false unless lines.size == 1

      responses = JSON.parse(lines.first.delete_prefix(PREFIX))['responses']
      responses.is_a?(Array) && !responses.empty? && responses.all? { |answer| answer_public?(answer) }
    rescue JSON::ParserError, NoMethodError, TypeError
      false
    end

    # An answer of the network needs a public host and a public address;
    # one that is not of the network (data:, blob:) has neither.
    def answer_public?(answer)
      return false unless answer.is_a?(Hash) && answer['url'].is_a?(String) && answer['address'].is_a?(String)

      url = answer['url']
      host = Monadic::Utils::PublicAddress.host_of(url)
      return !network?(url) if host.nil?

      address = answer['address'].delete_prefix('[').delete_suffix(']')
      Monadic::Utils::PublicAddress.public?(host) && !address.empty? && Monadic::Utils::PublicAddress.public?(address)
    end

    def network?(url)
      scheme = url[/\A\s*([a-zA-Z][a-zA-Z0-9+.-]*):/, 1].to_s.downcase
      scheme.empty? || Monadic::Utils::PublicAddress::NETWORK_SCHEMES.include?(scheme)
    end
  end
end

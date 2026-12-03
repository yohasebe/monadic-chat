# frozen_string_literal: true

require 'ipaddr'
require 'socket'
require_relative 'environment'
require_relative '../shell'

module Monadic
  module Utils
    # Whether a host is on the public internet, judged one way for every
    # caller: the server's own fetches (check!, which also resolves the
    # name) and the AI's browser tools (public? on the host of an address,
    # as the browser parses it, and on the address a page was loaded from).
    #
    # Not public: loopback, private, link-local, shared (100.64.0.0/10),
    # unspecified, reserved and multicast addresses (also when an IPv6
    # address carries one: IPv4-mapped, NAT64, 6to4), the names of this
    # machine (localhost and any *.localhost), the Docker host's names
    # (*.internal), and Monadic Chat's own services (internal?).
    #
    # Internal, refused to everyone (the user included): the services'
    # names (their containers and their compose services), the addresses of
    # the network they share, and loopback, which in the browser is the
    # browser's own container.
    module PublicAddress
      class Refused < StandardError; end

      # The Docker host's names (host.docker.internal, gateway.docker.internal).
      DOCKER_HOST_SUFFIX = '.internal'
      # Each service's container name and its compose service name.
      INTERNAL_NAMES = Monadic::Shell::CONTAINERS.flat_map { |key, name| [name, "#{key}_service"] }.freeze
      NOT_PUBLIC = %w[0.0.0.0/8 100.64.0.0/10 192.0.0.0/24 198.18.0.0/15 224.0.0.0/4 240.0.0.0/4
                      ::/96 ff00::/8 fec0::/10 64:ff9b:1::/48].map { |range| IPAddr.new(range) }.freeze
      # Addresses that reach the browser's own machine.
      SELF = %w[127.0.0.0/8 0.0.0.0/8 ::1/128 ::/128].map { |range| IPAddr.new(range) }.freeze
      # IPv6 ranges that carry an IPv4 address (NAT64, 6to4): the address
      # they carry must be public too.
      NAT64 = IPAddr.new('64:ff9b::/96')
      SIX_TO_FOUR = IPAddr.new('2002::/16')
      RESOLVE_TIMEOUT = 10
      # Schemes whose addresses name a host on the network.
      NETWORK_SCHEMES = %w[http https ws wss ftp].freeze
      # Dots a browser takes as the separator of a name's labels.
      DOTS = "。．｡"
      HOST_NAME = /\A[^\s\/\\?#@:\[\]<>^|%]+\z/

      @internal_networks = nil
      @networks_lock = Mutex.new

      module_function

      # Raises Refused unless host is a public name or address; the
      # addresses to connect to. resolver: the addresses of a name (strings).
      def check!(host, resolver: method(:resolve))
        name = host_name(host)
        raise Refused, 'no host' if name.nil? || name.empty?
        raise Refused, 'not a public host' unless public?(name)

        addresses = literal?(name) ? [name] : Array(resolver.call(name))
        raise Refused, 'the name does not resolve' if addresses.empty?
        raise Refused, 'not a public address' unless addresses.all? { |address| public?(address) }

        addresses
      end

      # Whether host (a name or an address, as a URL or a browser gives it)
      # is public. A name is judged by its name; what it resolves to is
      # judged where it is resolved.
      def public?(host)
        name = host_name(host)
        return false if name.nil? || name.empty? || local_name?(name) || internal?(name)
        return address_public?(IPAddr.new(name)) if literal?(name)

        name.match?(HOST_NAME)
      end

      # Whether host is one of Monadic Chat's own: refused to everyone.
      def internal?(host)
        name = host_name(host)
        return false if name.nil? || name.empty?
        return true if name == 'localhost' || name.end_with?('.localhost') || INTERNAL_NAMES.include?(name)
        return false unless literal?(name)

        ip = unwrap(IPAddr.new(name))
        [*SELF, *internal_networks].any? { |range| range.family == ip.family && range.include?(ip) }
      end

      # The host of url as the browser parses it (any number of slashes or
      # backslashes after the scheme, user information before the last @,
      # tabs and newlines dropped), in the form host_name gives; nil for an
      # address that names no host on the network (about:, data:, blob:)
      # or one the browser would not take.
      def host_of(url)
        text = url.to_s.gsub(/\A[\u0000- ]+|[\u0000- ]+\z/, '').delete("\t\n\r")
        match = text.match(/\A([a-zA-Z][a-zA-Z0-9+.-]*):(.*)\z/m)
        return nil unless match && NETWORK_SCHEMES.include?(match[1].downcase)

        authority = match[2].sub(%r{\A[/\\]*}, '')[%r{\A[^/\\?#]*}]
        host_port = authority.rpartition('@').last
        host = host_port.start_with?('[') ? host_port[/\A\[[^\]]*\]/] : host_port.split(':', 2).first
        host_name(host)
      end

      # Whether url names a host on the network that is public.
      def public_url?(url)
        host = host_of(url)
        !host.nil? && public?(host)
      end

      # Whether url names a host on the network that is not public (an
      # address with no host, or none, names none).
      def local_url?(url)
        host = host_of(url)
        !host.nil? && !public?(host)
      end

      # Whether url names one of Monadic Chat's own hosts.
      def internal_url?(url)
        host = host_of(url)
        !host.nil? && internal?(host)
      end

      # host as the browser takes it: without brackets, percent escapes,
      # width variants, capitals or trailing dots, and an IPv4 address
      # written as numbers (2130706433, 0x7f.1, 127.1) in its dotted form.
      # nil for a host the browser would not take.
      def host_name(host)
        text = host.to_s.strip
        if text.start_with?('[')
          return nil unless text.end_with?(']')

          return canonical_ipv6(text[1...-1])
        end
        text = text.gsub(/%(\h\h)/) { Regexp.last_match(1).hex.chr }.force_encoding(Encoding::UTF_8).scrub('')
        text = text.unicode_normalize(:nfkc).tr(DOTS, '...').downcase.sub(/\.+\z/, '')
        return canonical_ipv6(text) if text.include?(':')

        numeric_ipv4(text) || text
      rescue ArgumentError, Encoding::CompatibilityError
        nil
      end

      def canonical_ipv6(text)
        ip = IPAddr.new(text)
        ip.ipv6? ? ip.to_s : nil
      rescue IPAddr::Error
        nil
      end

      # The dotted form of a name the browser takes as an IPv4 address (its
      # last label is a number); nil for any other name. Raises
      # ArgumentError for one whose last label is a number but which is no
      # address (the browser does not take it).
      def numeric_ipv4(text)
        labels = text.split('.', -1)
        return nil if labels.empty?

        labels.pop if labels.size > 1 && labels.last.empty?
        return nil unless number?(labels.last)

        values = labels.map { |label| ipv4_number(label) }
        raise ArgumentError, 'not an address' if values.size > 4 || values.any?(&:nil?)

        last = values.pop
        raise ArgumentError, 'not an address' if values.any? { |v| v > 255 } || last >= 256**(4 - values.size)

        value = values.each_with_index.sum { |v, i| v << (8 * (3 - i)) } + last
        IPAddr.new(value, Socket::AF_INET).to_s
      end

      def number?(label)
        label.match?(/\A(?:\d+|0x\h*)\z/i)
      end

      def ipv4_number(label)
        case label
        when /\A0x(\h*)\z/i then Regexp.last_match(1).to_i(16)
        when /\A0[0-7]+\z/ then label.to_i(8)
        when /\A(?:0|[1-9]\d*)\z/ then label.to_i
        end
      end

      def local_name?(name)
        name.end_with?(DOCKER_HOST_SUFFIX)
      end

      # Whether an address (IPAddr) is public.
      def address_public?(ip)
        ip = unwrap(ip)
        carried = carried_ipv4(ip)
        return false if carried && !address_public?(carried)
        return false if internal_networks.any? { |range| range.family == ip.family && range.include?(ip) }

        !(ip.loopback? || ip.private? || ip.link_local? || NOT_PUBLIC.any? { |range| range.family == ip.family && range.include?(ip) })
      end

      def unwrap(ip)
        ip.ipv6? && ip.ipv4_mapped? ? ip.native : ip
      end

      def carried_ipv4(ip)
        return nil unless ip.ipv6?

        value = if NAT64.include?(ip) then ip.to_i & 0xffffffff
                elsif SIX_TO_FOUR.include?(ip) then (ip.to_i >> 80) & 0xffffffff
                end
        value && IPAddr.new(value, Socket::AF_INET)
      end

      def literal?(name)
        IPAddr.new(name)
        true
      rescue IPAddr::Error
        false
      end

      # The networks the services share: those of this server's own
      # interfaces when it runs in its container (the browser's container
      # is on the same network), none otherwise.
      def internal_networks
        @networks_lock.synchronize { @internal_networks ||= own_networks }
      end

      # For tests: the networks taken as the services' (nil: found again).
      def internal_networks=(ranges)
        @networks_lock.synchronize { @internal_networks = ranges&.map { |range| IPAddr.new(range.to_s) } }
      end

      def own_networks
        return [] unless Environment.container_marker?

        Socket.getifaddrs.filter_map do |interface|
          address = interface.addr
          mask = interface.netmask
          next unless address&.ip? && mask&.ip? && !address.ipv4_loopback? && !address.ipv6_loopback?
          next if address.ipv6_linklocal?

          IPAddr.new(address.ip_address.split('%').first).mask(mask.ip_address)
        rescue IPAddr::Error
          nil
        end.uniq
      rescue StandardError
        []
      end

      def resolve(name)
        Addrinfo.getaddrinfo(name, nil, nil, :STREAM, timeout: RESOLVE_TIMEOUT).map(&:ip_address).uniq
      rescue SocketError, IOError, SystemCallError
        []
      end
    end
  end
end

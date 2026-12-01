# frozen_string_literal: true

require_relative "../../spec_helper"
require_relative "../../../lib/monadic/utils/public_address"

RSpec.describe Monadic::Utils::PublicAddress do
  def check(host, addresses = ["93.184.216.34"])
    described_class.check!(host, resolver: ->(_name) { addresses })
  end

  it "takes a name whose addresses are all public, and a public address" do
    expect(check("example.com", ["93.184.216.34", "2606:2800:220:1::1"])).to eq(["93.184.216.34", "2606:2800:220:1::1"])
    expect(check("8.8.8.8")).to eq(["8.8.8.8"])
  end

  it "refuses loopback, private, link-local, shared and unspecified addresses, as written or resolved" do
    %w[127.0.0.1 10.0.0.1 172.16.5.4 192.168.1.1 169.254.169.254 100.64.0.1 0.0.0.0 ::1 [::1] fe80::1 fd12::1
       ::ffff:10.0.0.1].each do |address|
      expect { check(address) }.to raise_error(described_class::Refused), address
    end
    expect { check("example.com", ["93.184.216.34", "10.0.0.5"]) }.to raise_error(described_class::Refused)
  end

  it "refuses an IPv6 address that carries a private IPv4 one (NAT64, 6to4), and site-local addresses" do
    %w[64:ff9b::a00:1 64:ff9b::7f00:1 2002:7f00:1:: 2002:c0a8:101::1 fec0::1].each do |address|
      expect { check(address) }.to raise_error(described_class::Refused), address
    end
    expect(check("64:ff9b::5db8:d822")).to eq(["64:ff9b::5db8:d822"])
    expect(check("2002:5db8:d822::1")).to eq(["2002:5db8:d822::1"])
  end

  it "refuses the names of this machine and of the Docker host, and a name that does not resolve" do
    %w[localhost LOCALHOST. app.localhost host.docker.internal gateway.docker.internal].each do |name|
      expect { check(name) }.to raise_error(described_class::Refused), name
    end
    expect { check("nowhere.example", []) }.to raise_error(described_class::Refused)
    expect { check("") }.to raise_error(described_class::Refused)
  end

  describe "an address as the browser parses it" do
    def public_url?(url)
      described_class.public_url?(url)
    end

    it "takes a public name or address" do
      expect(public_url?("https://example.com/path?q=1")).to be(true)
      expect(public_url?("http://93.184.216.34:8080/")).to be(true)
      expect(public_url?("https://user:pass@example.com/")).to be(true)
    end

    it "refuses loopback, private, link-local, shared and IPv6 local addresses" do
      %w[http://127.0.0.1/ http://10.1.2.3/ http://172.20.0.2/ http://192.168.1.1/ http://169.254.169.254/latest/meta-data
         http://100.64.0.1/ http://[::1]/ http://[fd00::1]/ http://[fe80::1]/ http://[::ffff:127.0.0.1]/
         http://0.0.0.0/].each do |url|
        expect(public_url?(url)).to be(false), url
      end
    end

    it "refuses localhost and every name under it, with or without a trailing dot" do
      %w[http://localhost/ http://LOCALHOST./ http://app.localhost/ http://a.b.localhost:3000/ http://x.localhost./].each do |url|
        expect(public_url?(url)).to be(false), url
      end
    end

    it "refuses the Docker host's names" do
      %w[http://host.docker.internal/ http://gateway.docker.internal:8080/ http://HOST.DOCKER.INTERNAL./].each do |url|
        expect(public_url?(url)).to be(false), url
      end
    end

    it "refuses an IPv4 address written as the browser also takes it" do
      %w[http://2130706433/ http://0x7f.1/ http://127.1/ http://0177.0.0.1/ http://0x7f000001/ http://127.0.0.1./
         http://%31%32%37.0.0.1/ http://3232235777/].each do |url|
        expect(public_url?(url)).to be(false), url
      end
      expect(described_class.host_of("http://2130706433/")).to eq("127.0.0.1")
      expect(described_class.host_of("http://0x7f.1/")).to eq("127.0.0.1")
      expect(described_class.host_of("http://127.1/")).to eq("127.0.0.1")
    end

    it "finds the host after user information and behind backslashes, as the browser does" do
      expect(public_url?("http://example.com@127.0.0.1/")).to be(false)
      expect(public_url?("http:\\\\127.0.0.1\\x")).to be(false)
      expect(public_url?("http:/127.0.0.1/")).to be(false)
      expect(public_url?("http://exam\tple.com@10.0.0.1/")).to be(false)
    end

    it "names no host for an address that is not on the network" do
      expect(described_class.host_of("about:blank")).to be_nil
      expect(described_class.host_of("data:text/html,x")).to be_nil
      expect(public_url?("about:blank")).to be(false)
    end
  end

  describe "Monadic Chat's own services" do
    let(:compose_files) { Dir.glob(File.expand_path("../../../../*/compose.yml", __dir__)) }

    it "are every service and container the compose files define, refused to everyone" do
      require "yaml"
      expect(compose_files).not_to be_empty
      names = compose_files.flat_map do |file|
        YAML.safe_load(File.read(file), aliases: true).fetch("services", {}).flat_map do |service, spec|
          spec.is_a?(Hash) && spec["container_name"] ? [service, spec["container_name"]] : []
        end
      end
      expect(names).not_to be_empty
      names.each do |name|
        expect(described_class.internal?(name)).to be(true), name
        expect(described_class.public_url?("http://#{name}:4444/")).to be(false), name
      end
    end

    it "include the browser's own loopback and the network the services share" do
      described_class.internal_networks = ["172.18.0.0/16"]
      expect(described_class.internal_url?("http://localhost:4444/")).to be(true)
      expect(described_class.internal_url?("http://127.0.0.1:7900/")).to be(true)
      expect(described_class.internal_url?("http://2130706433:7900/")).to be(true)
      expect(described_class.internal_url?("http://vnc.localhost/")).to be(true)
      expect(described_class.internal?("172.18.0.3")).to be(true)
      expect(described_class.internal?("192.168.1.10")).to be(false)
      expect(described_class.internal_url?("http://host.docker.internal/")).to be(false)
    ensure
      described_class.internal_networks = nil
    end
  end

  it "refuses the numeric forms and names under localhost in the server's own fetch too" do
    %w[2130706433 0x7f.1 127.1 app.localhost. selenium_service].each do |host|
      expect { check(host) }.to raise_error(described_class::Refused), host
    end
  end
end

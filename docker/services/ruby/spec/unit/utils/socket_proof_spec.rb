# frozen_string_literal: true

require "spec_helper"
require "json"
require "async"
require_relative "../../../lib/monadic/utils/browser_access"
require_relative "../../../lib/monadic/utils/socket_proof"

RSpec.describe Monadic::Utils::SocketProof do
  # A connection that gives the messages it was made with, then waits.
  let(:connection_class) do
    Class.new do
      attr_reader :closed, :read_count

      def initialize(*messages, hang: false)
        @messages = messages
        @hang = hang
        @read_count = 0
        @closed = []
      end

      def read
        @read_count += 1
        return @messages.shift unless @messages.empty?

        sleep(60) if @hang
        nil
      end

      def close(*how) = @closed << how
    end
  end

  let(:access) { Monadic::Utils::BrowserAccess.new }

  def auth(pass)
    JSON.generate("message" => "AUTH", "pass" => pass)
  end

  def read(*messages, **options)
    connection = connection_class.new(*messages, **options)
    [Sync { described_class.read(connection, access) }, connection]
  end

  it "takes the first message, a pass, as the proof of who opened the connection" do
    proof, connection = read(auth(access.issue_pass(:app)), "more")

    expect(proof.to_a).to eq([:app, nil])
    expect(connection.read_count).to eq(1)
  end

  it "takes a pass once" do
    pass = access.issue_pass(:app)

    expect(read(auth(pass)).first).not_to be_nil
    expect(read(auth(pass)).first).to be_nil
  end

  it "takes nothing else as proof, and looks at the first message only" do
    pass = access.issue_pass(:app)
    [
      JSON.generate("message" => "PING"), JSON.generate("message" => "auth", "pass" => pass),
      JSON.generate("message" => "AUTH"), JSON.generate("message" => "AUTH", "pass" => [pass]),
      JSON.generate([auth(pass)]), "not json", "", pass, nil
    ].each do |first|
      proof, connection = read(first, auth(pass))

      expect(proof).to be_nil
      expect(connection.read_count).to eq(1)
    end
    expect(read(auth(pass)).first).not_to be_nil
  end

  it "does not look into a message that is too long" do
    pass = access.issue_pass(:app)
    long = JSON.generate("message" => "AUTH", "pass" => pass, "more" => "x" * described_class::BYTES)

    expect(read(long).first).to be_nil
    expect(read(auth(pass)).first).not_to be_nil
  end

  it "waits a short time for the first message and no longer" do
    stub_const("#{described_class}::SECONDS", 0.05)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    proof, = read(hang: true)

    expect(proof).to be_nil
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 5
  end

  it "writes nothing of what the connection sent" do
    pass = access.issue_pass(:app)
    written = StringIO.new
    original = [$stdout, $stderr]
    $stdout = $stderr = written
    begin
      read(auth(pass))
      read("a secret that is no pass")
      read(auth("0" * 64))
    ensure
      $stdout, $stderr = original
    end

    expect(written.string).to eq("")
  end

  it "closes a connection that is refused with its own code" do
    connection = connection_class.new
    described_class.refuse(connection)

    expect(connection.closed).to eq([[described_class::REFUSED, "not let in"]])
  end

  it "has the connection closed when its browser's credential goes" do
    credential = access.exchange(access.issue_ticket)
    proof, connection = read(auth(access.issue_pass(:browser, access.holder_of(credential))))
    Monadic::Utils::BrowserAccess::MAX_BROWSERS.times { access.exchange(access.issue_ticket) }

    expect(proof.role).to eq(:browser)
    expect(connection.closed.first).to eq([described_class::REFUSED, "not let in"])
  end
end

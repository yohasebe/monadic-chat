# frozen_string_literal: true

require_relative "../../../lib/monadic/utils/server_mode"

# The server runs standalone, whatever the env file says.
RSpec.describe Monadic::Utils::ServerMode do
  it "turns a server setting off and says so" do
    config = { "DISTRIBUTED_MODE" => "server" }
    expect(described_class.normalize!(config)).to be true
    expect(config["DISTRIBUTED_MODE"]).to eq("off")
  end

  it "leaves standalone as it is" do
    config = { "DISTRIBUTED_MODE" => "off" }
    expect(described_class.normalize!(config)).to be false
    expect(config["DISTRIBUTED_MODE"]).to eq("off")
  end
end

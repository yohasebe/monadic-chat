# frozen_string_literal: true

require "spec_helper"
require_relative "../../../support/turn_settings_turn"
require_relative "../../../../lib/monadic/adapters/vendors/claude_helper"

RSpec.describe ClaudeHelper do
  include TurnSettingsTurn

  let(:helper) { Class.new(MonadicApp) { include ClaudeHelper }.new }

  it "gives the texts a user or an app wrote as their lengths" do
    logged = helper.send(:lengths_of_texts, { "model" => "m", "message" => "Hello Ada", "initial_prompt" => "Be kind.",
                                              "own_instructions" => "Call me Ada.", "context_size" => 5 })
    expect(logged).to eq("model" => "m", "message" => "(9 characters)", "initial_prompt" => "(8 characters)",
                         "own_instructions" => "(12 characters)", "context_size" => 5)
    expect(helper.send(:lengths_of_texts, nil)).to be_nil
  end

  it "logs the chat's parameters at the start of a request without those texts" do
    lines = []
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |message = nil, &block| lines << (block ? block.call : message).to_s }
    allow(Monadic::OwnInstructions).to receive(:allowed?).and_return(true)
    model = Monadic::Utils::ModelSpec.get_provider_models("anthropic", "chat").first
    turn_bodies(ClaudeHelper, format: StreamContract::Claude, kind: :sse, key: "ANTHROPIC_API_KEY", models: [model],
                              message: { "model" => model, "context_size" => "9", "max_tokens" => "300",
                                         "message" => "Where is Zorvath Lane?", "initial_prompt" => "Speak as Quillon.",
                                         "own_instructions" => "Call me Brindlemoor." })
    started = lines.select { |line| line.include?("Session parameters:") }
    expect(started).not_to be_empty
    expect(started.join).to include("(20 characters)")
    expect(started.join).not_to include("Brindlemoor")
    expect(started.join).not_to include("Zorvath")
    expect(started.join).not_to include("Quillon")
  end
end

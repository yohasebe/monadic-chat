# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/agents/claude_code_agent"
require_relative "../../../lib/monadic/utils/error_formatter"

RSpec.describe Monadic::Agents::ClaudeCodeAgent do
  let(:agent) { Class.new { include Monadic::Agents::ClaudeCodeAgent }.new }

  def answer(reply)
    allow(agent).to receive(:send_query).and_return(reply)
    agent.call_claude_code(prompt: "Write it")
  end

  it "takes an error of the provider for an error, not for the code" do
    error = Monadic::Utils::ErrorFormatter.format(category: Monadic::Utils::ErrorFormatter::API_ERROR, message: "Overloaded",
                                                  details: { provider: "Claude" })
    [error, "Error: no key", { error: "x" }, { "content" => "x" }, nil, " "].each do |reply|
      expect(answer(reply)).to include(success: false), reply.inspect
    end
  end

  it "gives the code without a fence around it, and leaves the fences in it" do
    expect(answer("```md\nUse:\n```\nrun\n```\n```")).to include(success: true)
    expect(answer("# Use\n```sh\nrun\n```\n")).to include(success: true, code: "# Use\n```sh\nrun\n```")
  end
end

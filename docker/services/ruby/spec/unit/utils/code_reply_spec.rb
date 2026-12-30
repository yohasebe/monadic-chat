# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/code_reply"

RSpec.describe Monadic::Utils::CodeReply do
  it "takes the fence off a text that is one fenced block, and leaves those inside" do
    expect(described_class.bare("```js\nconst a = '```';\n```")).to eq("const a = '```';")
    readme = "# Tool\n\n```sh\n./tool\n```"
    expect(described_class.bare(readme)).to eq(readme)
    expect(described_class.bare("````md\n#{readme}\n````\n")).to eq(readme)
    expect(described_class.bare(nil)).to eq("")
  end
end

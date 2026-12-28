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

  it "finds the script in a reply, or none" do
    script = "#!/usr/bin/env ruby\nputs '```'"
    expect(described_class.script(script)).to eq(script)
    expect(described_class.script("Here:\n```ruby\n#!/usr/bin/env ruby\nputs 1\n```\nRun it.")).to eq("#!/usr/bin/env ruby\nputs 1")
    expect(described_class.script("I cannot do that.")).to be_nil
  end

  it "finds the whole page in a reply, and none where its end is missing" do
    page = "<!DOCTYPE html>\n<html><body>x</body></html>"
    expect(described_class.page("Here:\n```html\n#{page}\n```\nDone.")).to eq("#{page}\n")
    expect(described_class.page(page.delete_suffix("</html>"))).to be_nil
    expect(described_class.page("no page")).to be_nil
  end
end

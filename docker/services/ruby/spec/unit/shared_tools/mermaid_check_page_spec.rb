# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../lib/monadic/shared_tools/mermaid"

# The page a Mermaid diagram is drawn on to check it. The code is written by
# a model, and the page is opened in a browser that can reach the network and
# the shared folder: the page carries the app's own copy of Mermaid and loads
# nothing, draws as the work screen draws, and takes no settings from the
# diagram.
RSpec.describe MonadicSharedTools::Mermaid::Tools do
  let(:tools) { Class.new { include MonadicSharedTools::Mermaid::Tools }.new }
  let(:code) { "flowchart TD\n  A[Start] --> B[End]" }
  let(:library) { "window.mermaid = { initialize: function () {} }; var s = '</script>';" }

  before { allow(described_class).to receive(:library).and_return(library.gsub(%r{</script}i, '<\\/script')) }

  %w[preview check].each do |kind|
    describe "the #{kind} page" do
      let(:page) { tools.send(:mermaid_page, code, error_box: kind == "check") }

      it "loads nothing: every script and style is in the page, under a policy that allows no load" do
        policy = page[/<meta http-equiv="Content-Security-Policy" content="([^"]+)">/, 1]
        expect(policy).to eq(
          "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'none'; " \
          "font-src 'none'; connect-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none'"
        )
        expect(page.index("Content-Security-Policy")).to be < page.index("<script")
        expect(page).not_to match(/<script[^>]*\ssrc=|<link\b|@import|https?:/i)
      end

      it "carries the app's own Mermaid, which cannot end its script early" do
        expect(page).to include("<script>window.mermaid = { initialize: function () {} }; var s = '<\\/script>';</script>")
        expect(page.scan(%r{</script>}i).size).to eq(2)
      end

      it "draws with the work screen's settings" do
        expect(page).to include(
          "mermaid.initialize({ startOnLoad: true, securityLevel: 'strict', theme: 'default', " \
          "maxTextSize: 50000, maxEdges: 500 });"
        )
        expect(page).not_to include("loose")
      end

      it "holds the code as text" do
        drawn = tools.send(:mermaid_page, %(flowchart TD\n  A["<img src=x onerror=alert(1)>"] --> B), error_box: kind == "check")
        expect(drawn).to include("&lt;img src=x onerror=alert(1)&gt;")
        expect(drawn).not_to include("<img")
      end
    end
  end

  it "reads the library from the app's own files" do
    allow(described_class).to receive(:library).and_call_original
    expect(described_class::LIBRARY_PATH).to end_with("/public/vendor/js/mermaid.min.js")
    expect(File.expand_path(described_class::LIBRARY_PATH)).to start_with(File.expand_path("../../..", __dir__))
  end

  it "takes no settings written inside a diagram, and no diagram longer than the work screen draws" do
    {
      "%%{init: {'securityLevel': 'loose'}}%%\nflowchart TD\n  A --> B" => "Settings inside a diagram",
      "---\nconfig:\n  securityLevel: loose\n---\nflowchart TD\n  A --> B" => "Settings inside a diagram",
      "flowchart TD\n  A[#{'x' * 50_001}] --> B" => "too long"
    }.each do |source, said|
      %i[preview_tool validate_tool].each do |from|
        result = tools.send(:run_full_validation, source, source: from)
        expect(result[:success]).to be(false), source[0, 20]
        expect(result[:errors].join).to include(said)
      end
    end
    expect(tools.send(:run_full_validation, code, source: :preview_tool)[:success]).to be true
  end
end

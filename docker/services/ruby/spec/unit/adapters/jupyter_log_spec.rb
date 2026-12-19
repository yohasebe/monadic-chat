# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../../../lib/monadic/adapters/jupyter_helper"

# What jupyter.log says of the cells added to a notebook.
RSpec.describe "The log of a notebook's cells" do
  let(:helper) { Class.new { include MonadicHelper }.new }
  let(:cells) { [{ "cell_type" => "code", "source" => "name = 'Hawthornby'" }, { "cell_type" => "markdown", "source" => "Notes" }] }

  around do |example|
    Dir.mktmpdir do |dir|
      @log = File.join(dir, "jupyter.log")
      example.run
    end
  end

  before do
    stub_const("MonadicHelper::JUPYTER_LOG_FILE", @log)
    allow(Monadic::Utils::Environment).to receive(:rotate_log)
  end

  it "has the number of the cells added, and none of their text" do
    helper.capture_add_cells(cells)
    written = File.read(@log)
    expect(written).to match(/^Cells: 2 \(\d+ characters\)$/)
    expect(written).not_to include("Hawthornby")
  end

  it "has the number of the cells that could not be added, and none of their text" do
    helper.log_jupyter_error("Failed to add cells", "notes.ipynb", cells, "no such notebook")
    written = File.read(@log)
    expect(written).to include("Error: no such notebook", "Cells attempted: 2")
    expect(written).not_to include("Hawthornby")
  end
end

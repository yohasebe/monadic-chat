# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require "json"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/workbench/look"
require_relative "../../../lib/monadic/workbench/look/record"
require_relative "../../../lib/monadic/shared_tools/workbench_tools"

RSpec.describe "looking at a Jupyter notebook on the work screen" do
  let(:look) { Monadic::Workbench::Look }
  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:request_id) { Monadic::Workspace::Ids.generate(:request) }
  let(:session) { { chat_id: chat, messages: [] } }
  let(:board) { Monadic::Workbench::Board.for(chat, store: store) }
  let(:epoch) { Monadic::Workspace::Chats.epoch(chat) }
  let(:caller) do
    Monadic::Workbench::Caller.new(chat_id: chat, epoch: epoch, request_id: request_id, session: session, tab: "tab-1",
                                   generation: 1)
  end

  around do |example|
    transport = Monadic::Workbench::Capture.transport
    Dir.mktmpdir("look-notebook-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      example.run
    end
  ensure
    Monadic::Workbench::Capture.transport = transport
  end

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(_tab) { 1 }
    Monadic::Workbench::Look::Ledger.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive_messages(data_path: @data, state_path: @state)
  end

  after { Monadic::Workspace::Ledger.clear_unsettled! }

  def open_notebook(cells, name: "n.ipynb")
    open_text(JSON.generate(nbformat: 4, nbformat_minor: 5, metadata: { language_info: { name: "python" } }, cells: cells), name: name)
  end

  def open_text(text, name: "n.ipynb")
    File.binwrite(File.join(@data, name), text)
    board.add_file(path: name, origin: { actor: :user, source: :panel, tab: "tab-1", generation: 1 }, epoch: epoch).first
  end

  def raw(text) = { cell_type: "raw", source: text }

  def code(source, *outputs, run: 1) = { cell_type: "code", execution_count: run, source: source, outputs: outputs }

  # The page answers a capture with range (and note).
  def page_shows(range, note: nil)
    Monadic::Workbench::Capture.transport = lambda do |_tab, _generation, _chat, json|
      id = JSON.parse(json)["id"]
      Thread.new { Monadic::Workbench::Capture.reading(id, 2) { { "range" => range, "note" => note } } }
      true
    end
  end

  def whole(**args) = JSON.parse(look.run(caller, scope: "whole", **args).to_s)

  it "gives its cells by their place, apart from the number of their run, with what the runs left as text" do
    open_notebook([
                    { cell_type: "markdown", source: ["# Title\n", "words"] },
                    code("plot()", { output_type: "stream", name: "stdout", text: ["hi\n"] },
                         { output_type: "display_data", data: { "image/png" => "QUJD" * 100, "text/plain" => "<Figure>" } },
                         { output_type: "execute_result", data: { "text/plain" => ["42"] } },
                         { output_type: "display_data", data: { "application/x-widget" => {} } }, run: 7),
                    code("1/0", { output_type: "error", ename: "E", evalue: "v", traceback: ["\e[0;31mE\e[0m: v"] }, run: 2)
                  ])
    body = whole
    expect(body["item"]).to include("kind" => "notebook", "name" => "n.ipynb")
    expect(body).to include("cells" => { "first" => 1, "last" => 3, "total" => 3 }, "language" => "python", "truncated" => false)
    expect(body["notebook"]).to eq([
                                     { "cell" => 1, "type" => "markdown", "source" => "# Title\nwords" },
                                     { "cell" => 2, "type" => "code", "run" => 7, "source" => "plot()",
                                       "outputs" => [{ "kind" => "stdout", "text" => "hi\n" },
                                                     { "kind" => "image", "text" => "<Figure>", "format" => "image/png" },
                                                     { "kind" => "text", "text" => "42" },
                                                     { "kind" => "other", "formats" => ["application/x-widget"] }] },
                                     { "cell" => 3, "type" => "code", "run" => 2, "source" => "1/0",
                                       "outputs" => [{ "kind" => "error", "text" => "E: v" }] }
                                   ])
    expect(body).not_to have_key("text")
  end

  it "reads the last cell of a notebook whose images are larger than the text a look gives" do
    image = "A" * (look::TEXT_CHARS * 2)
    open_notebook([{ cell_type: "markdown", source: "![x](data:image/png;base64,#{image})" },
                   code("a", { output_type: "display_data", data: { "image/png" => image } }), raw("the end")])
    body = whole
    expect(body["truncated"]).to be(false)
    expect(body["notebook"].last).to include("cell" => 3, "source" => "the end")
    expect(body.to_s).not_to include("AAAA")
  end

  it "gives the cells that fit and says where to go on, and reads from there" do
    size = look::Notebook::SOURCE_CHARS
    open_notebook(Array.new(5) { |i| raw(i.to_s * size) })
    body = whole
    fit = look::TEXT_CHARS / size
    expect(body["cells"]).to eq("first" => 1, "last" => fit, "total" => 5)
    expect(body["truncated"]).to be(true)
    expect(body["more"]).to include("first_cell #{fit + 1}")
    rest = whole(cells: [fit + 1, nil])
    expect(rest["cells"]).to eq("first" => fit + 1, "last" => 5, "total" => 5)
    expect(rest["truncated"]).to be(false)
  end

  it "keeps to the limit in what it gives, also for cells without text, and counts it in what the reply looked at" do
    image = { output_type: "display_data", data: { "image/png" => "QQ==" } }
    html = { output_type: "display_data", data: Array.new(5) { |i| ["x/#{i}#{'y' * 70}", ""] }.to_h }
    { "empty" => [code("")] * 5_000, "no-object" => [0] * 5_000, "images" => [code("", *([image] * 5))] * 1_000,
      "html" => [code("", *([html] * 8))] * 200 }.each do |name, cells|
      open_notebook(cells, name: "#{name}.ipynb")
      look::Ledger.reset!
      text = look.run(caller, scope: "whole").to_s
      expect(text.length).to be_between(look::TEXT_CHARS / 2, look::TEXT_CHARS + 2_000), name
      body = JSON.parse(text)
      expect(body).to include("truncated" => true, "more" => include("first_cell #{body['cells']['last'] + 1}")), name
      counted = look::Ledger.find(chat, request_id).observations([body["observation_id"]]).first.text_chars
      expect(counted).to eq(JSON.generate(body["notebook"]).length - 1), name
    end
  end

  it "keeps to the limits within one cell: outputs without text, and a run's number that is none" do
    image = { output_type: "display_data", data: { "image/png" => "QQ==" } }
    open_notebook([code("", *([image] * 5_000), run: 10**5_000)])
    cell = whole["notebook"].first
    expect(JSON.generate(cell).length).to be <= look::Notebook::OUTPUTS_CHARS + 200
    expect(cell).not_to have_key("run")
    expect(cell["outputs"].size + cell["outputs_left_out"]).to eq(5_000)
  end

  it "gives nothing of the notebook's metadata but the language's name, and bounds the names it gives" do
    forms = Array.new(9) { |i| ["x/#{i}#{'y' * 200}", ""] }.to_h
    open_text(JSON.generate(metadata: { authors: ["someone"], language_info: { name: "l" * 100, version: "9" } },
                            cells: [code("", { output_type: "display_data", data: forms, metadata: { m: 1 } }).merge(metadata: { tags: ["t"] }, id: "x")]))
    body = whole
    expect(body.keys).to contain_exactly("status", "scope", "observation_id", "item", "cells", "language", "truncated", "note", "notebook")
    expect(body["language"]).to eq("l" * 40)
    expect(body["notebook"].first.keys).to contain_exactly("cell", "type", "run", "source", "outputs")
    expect(body["notebook"].first["outputs"]).to eq([{ "kind" => "other", "formats" => forms.keys.first(5).map { |k| k[0, 80] } }])
  end

  it "takes the numbers of cells from a call as digits only" do
    tool = Monadic::Workbench::LookTool
    expect(tool.cells(2, "14")).to eq([2, 14])
    expect(tool.cells(-1, "1234567")).to eq([nil, nil])
    expect(tool.cells("2 cells", 1.5)).to eq([nil, nil])
  end

  it "cuts a long source, the beginning of a long error and the outputs of a cell that has many, and says so" do
    long = "x" * (look::Notebook::OUTPUT_CHARS + 10)
    many = Array.new(6) { { output_type: "stream", name: "stdout", text: long } }
    open_notebook([raw("s" * (look::Notebook::SOURCE_CHARS + 1)),
                   code("", { output_type: "error", traceback: [long, "the reason"] }), code("", *many)])
    first, second, third = whole["notebook"]
    expect(first["source_cut"]).to be(true)
    expect(second["outputs"].first).to include("cut" => true).and include("text" => end_with("the reason"))
    expect(third["outputs"]).not_to be_empty
    expect(JSON.generate(third["outputs"]).length).to be <= look::Notebook::OUTPUTS_CHARS + 2
    expect(third["outputs_left_out"]).to eq(many.size - third["outputs"].size)
  end

  it "gives the cells the page has in view, and the cells named without asking the page" do
    open_notebook([raw("a"), raw("b"), raw("c"), raw("d")])
    page_shows({ "first_cell" => 2, "last_cell" => 3 })
    body = JSON.parse(look.run(caller).to_s)
    expect(body["notebook"].map { |c| c["source"] }).to eq(%w[b c])
    Monadic::Workbench::Capture.transport = ->(*) { raise "the page was asked" }
    tools = Class.new { include MonadicSharedTools::WorkbenchTools }.new
    named = JSON.parse(tools.look_at_workbench(first_cell: "4", workbench: caller).to_s)
    expect(named["notebook"].map { |c| c["cell"] }).to eq([4])
  end

  it "gives the lines in view of one whose source the page shows" do
    open_text(JSON.pretty_generate(cells: [raw("a")]))
    page_shows({ "first_line" => 1, "last_line" => 1 })
    expect(JSON.parse(look.run(caller).to_s)).to include("text", "lines")
  end

  it "refuses cells the notebook does not have" do
    open_notebook([raw("a")])
    [[2, nil], [0, nil], [nil, 0]].each do |cells|
      expect(look.run(caller, cells: cells)).to include("(range_unknown)").and include("1 to 1")
    end
  end

  it "looks at another file as it would without the cells named" do
    open_text("one\ntwo\n", name: "a.txt")
    page_shows({ "first_line" => 2, "last_line" => 2 })
    given = ->(**args) { JSON.parse(look.run(caller, **args).to_s).except("observation_id") }
    %w[visible whole].each do |scope|
      without = given.call(scope: scope)
      expect(without["text"]).to include("two")
      [[1, nil], [1, 1], [0, 0]].each { |cells| expect(given.call(scope: scope, cells: cells)).to eq(without) }
    end
  end

  it "says when it has no cell, names a cell it cannot read, and gives a file that is no notebook as text" do
    open_notebook([])
    expect(whole).to include("empty" => true, "notebook" => [])
    page_shows(nil, note: "empty")
    expect(JSON.parse(look.run(caller).to_s)).to include("empty" => true)
    open_notebook([nil, { cell_type: "code", source: 5, outputs: "x" }], name: "odd.ipynb")
    expect(whole["notebook"]).to eq([{ "cell" => 1, "type" => "unknown" }, { "cell" => 2, "type" => "code", "source" => "" }])
    ["{ not json", '{"cells":"no"}', "[]"].each_with_index do |text, i|
      open_text(text, name: "bad#{i}.ipynb")
      expect(whole["text"]).to include(text)
    end
  end

  it "records which cells were read, and counts their characters" do
    open_notebook([raw("abc"), raw("de")])
    id = whole(cells: [1, 1])["observation_id"]
    ledger = look::Ledger.find(chat, request_id)
    expect(look::Record.clean(ledger.records).first).to include("kind" => "notebook", "cells" => { "first" => 1, "last" => 1, "total" => 2 })
    given = { "cell" => 1, "type" => "raw", "source" => "abc" }
    expect(ledger.observations([id]).first.text_chars).to eq(JSON.generate(given).length + 1)
  end
end

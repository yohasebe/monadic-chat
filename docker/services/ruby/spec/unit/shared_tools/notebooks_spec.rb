# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'
require_relative '../../../lib/monadic/app'
require_relative '../../../lib/monadic/shared_tools/notebooks'

RSpec.describe MonadicSharedTools::Notebooks do
  around do |example|
    Dir.mktmpdir('notebooks-spec') do |dir|
      @data = File.join(File.realpath(dir), 'data')
      @state = File.join(dir, 'state')
      FileUtils.mkdir_p(@data)
      example.run
    end
  end

  let(:app) { Class.new { include MonadicSharedTools::Notebooks }.new }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { chat_id: chat, parameters: { 'app_name' => 'ChatOpenAI' } } }
  let(:workbench) { Struct.new(:chat_id).new(chat) }
  let(:packages) { Monadic::Workspace::Packages }
  let(:runner) { Monadic::Workspace::NotebookRun }
  let(:env) { { 'VIRTUAL_ENV' => '/env/py' } }
  let(:shown) { [] }
  let(:runs) { [] }
  # What the run does to the notebook it was given: a result.
  let(:kernel) do
    lambda do |notebook, _dir|
      count = 0
      notebook['cells'].each do |cell|
        next unless cell['cell_type'] == 'code'

        cell['execution_count'] = (count += 1)
        cell['outputs'] = [{ 'output_type' => 'stream', 'name' => 'stdout', 'text' => "ran #{cell['source']}" }]
      end
      runner::Result.new(state: :ran, notebook: notebook, cut: false)
    end
  end

  before do
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(MonadicSharedTools::WorkbenchTools).to receive(:show_file) do |path, _|
      shown << path
      '{"status":"shown_in_work_screen"}'
    end
    allow(packages).to receive(:check!)
    allow(packages).to receive(:with_env).and_yield(env)
    allow(runner).to receive(:call) do |notebook, dir:, env:|
      runs << { dir: dir, env: env }
      kernel.call(JSON.parse(JSON.generate(notebook)), File.join(@data, dir))
    end
  end

  def text(source)
    { 'type' => 'markdown', 'source' => source }
  end

  def code(source)
    { 'type' => 'code', 'source' => source }
  end

  def make(*cells, **more)
    app.make_notebook(name: 'sales', cells: cells, session: session, workbench: workbench, **more)
  end

  def change(*changes, **more)
    app.change_notebook(notebook: 'sales', changes: changes, session: session, workbench: workbench, **more)
  end

  def path
    Dir.glob(File.join(@data, 'conversations', '*', 'work', 'sales.ipynb')).first
  end

  def cells
    JSON.parse(File.read(path))['cells']
  end

  def sources
    cells.map { |cell| cell['source'] }
  end

  def outputs
    cells.map { |cell| cell['outputs']&.map { |output| output['text'] } }
  end

  describe 'make_notebook' do
    it "makes a notebook in the chat's folder, runs it in the chat's environment and shows it" do
      result = make(text('# Sales'), code('a = 1'))

      relative = path.delete_prefix("#{@data}/")
      expect(packages).to have_received(:with_env).with(workbench, 'make_notebook')
      expect(runs).to eq([{ dir: File.dirname(relative), env: env }])
      expect(sources).to eq(['# Sales', 'a = 1'])
      expect(outputs).to eq([nil, ['ran a = 1']])
      expect(cells.map { |cell| cell['id'] }.uniq.size).to eq(2)
      expect(shown).to eq([relative])
      expect(result).to include('every cell ran', 'ran a = 1', 'work screen')
    end

    it 'is not run when the user asks for that, but still needs the agreement' do
      result = make(code('a = 1'), run: false)

      expect(packages).to have_received(:check!).with(workbench, 'make_notebook')
      expect(runs).to be_empty
      expect(outputs).to eq([[]])
      expect(result).to include('It was not run.')
    end

    it 'makes nothing where running code is not allowed' do
      allow(packages).to receive(:with_env).and_raise(packages::Unavailable, 'Running code is not allowed in this chat.')

      expect(make(code('a = 1'))).to eq('Error: Running code is not allowed in this chat.')
      expect(path).to be_nil
    end

    it 'refuses cells that are none' do
      expect(make).to start_with('Error: Give at least one cell')
      expect(make({ 'type' => 'raw', 'source' => 'x' })).to start_with('Error: The type of a cell')
      expect(make({ 'type' => 'code' })).to start_with('Error: A cell needs its source')
      expect(app.make_notebook(name: 'sales', cells: 'x', session: session, workbench: workbench)).to start_with('Error: cells must be a list')
      expect(make(*Array.new(201) { code('1') })).to start_with('Error: A notebook holds')
      expect(make(code('x' * 200_001))).to start_with('Error: The cells of a notebook hold')
      expect(path).to be_nil
    end

    it 'takes cells written as JSON text' do
      app.make_notebook(name: 'sales', cells: JSON.generate([code('a = 1')]), session: session, workbench: workbench)

      expect(sources).to eq(['a = 1'])
    end

    it 'names the cell that raised an error' do
      allow(runner).to receive(:call) do |notebook, **|
        notebook['cells'][1]['outputs'] = [{ 'output_type' => 'error', 'ename' => 'NameError', 'evalue' => 'b', 'traceback' => [] }]
        runner::Result.new(state: :raised, cell: 2, notebook: notebook)
      end

      expect(make(code('a'), code('b'), code('c'))).to include('cell 2 raised an error', 'cells after it did not run', 'NameError')
    end

    it 'keeps the cells without results when the run could not end' do
      allow(runner).to receive(:call).and_return(runner::Result.new(state: :failed, detail: 'no kernel'))

      expect(make(code('a = 1'))).to include('could not be run. no kernel')
      expect(outputs).to eq([[]])
    end

    it 'tells no saved key a cell printed, and only so much of what the cells gave' do
      allow(Monadic::Utils::SecretRedactor).to receive(:redact_values) { |said| said.gsub('key-0123456789', '[redacted]') }
      expect(make(code('key-0123456789'))).to include('ran [redacted]')

      stub_const('MonadicSharedTools::Notebooks::Work::TOLD_CHARS', 200)
      result = change({ 'action' => 'replace', 'cell' => 1 }.merge(code('first')), { 'action' => 'insert_after', 'cell' => 1, 'type' => 'code', 'source' => 'x' * 200 })
      expect(result).to include('ran first', 'The rest is in the notebook')
      expect(result).not_to include('ran xxx')
    end

    it 'keeps no earlier result of a notebook whose next run gave nothing' do
      make(code('a = 1'))
      allow(runner).to receive(:call).and_return(runner::Result.new(state: :failed, detail: 'no kernel'))
      change
      expect(outputs).to eq([[]])
    end

    it 'shows the files its cells left, the notebook last' do
      allow(runner).to receive(:call) do |notebook, dir:, **|
        File.write(File.join(@data, dir, 'table.csv'), 'a,b')
        File.write(File.join(@data, dir, '.hidden'), 'x')
        runner::Result.new(state: :ran, notebook: notebook)
      end

      result = make(code('a = 1'))
      expect(shown.map { |file| File.basename(file) }).to eq(%w[table.csv sales.ipynb])
      expect(result).to include('table.csv')
      expect(result).not_to include('.hidden')
    end

    it 'does not write over a notebook changed by something else while it ran' do
      allow(runner).to receive(:call) do |notebook, **|
        File.write(path, '{"cells":[]}')
        runner::Result.new(state: :ran, notebook: notebook)
      end

      expect(make(code('a = 1'))).to include('was changed by something else')
      expect(File.read(path)).to eq('{"cells":[]}')
    end
  end

  describe 'math in a text cell' do
    {
      'a \\( x^2 \\) b' => 'a $x^2$ b',
      '\\(a\\)\\(b\\)' => '$a$ $b$',
      "\\[\n\\sqrt{2}\n\\]" => "$$\n\\sqrt{2}\n$$",
      '[w](https://example.com/a_\\(b\\)) \\(x\\)' => '[w](https://example.com/a_\\(b\\)) $x$',
      '\\(f[n](x)\\)' => '$f[n](x)$',
      '$c$ and $$d$$' => '$c$ and $$d$$',
      '`\\(e\\)` and \\(f\\)' => '`\\(e\\)` and $f$',
      "```\n\\(g\\)\n```\n\\(h\\)" => "```\n\\(g\\)\n```\n$h$",
      '\\\\(i\\\\)' => '\\\\(i\\\\)',
      "$$\\begin{matrix}1\\\\[2pt]2\\end{matrix}$$" => "$$\\begin{matrix}1\\\\[2pt]2\\end{matrix}$$"
    }.each do |written, kept|
      it "keeps #{written.inspect} as #{kept.inspect}" do
        make(text(written))
        expect(sources).to eq([kept])
      end
    end

    it 'is put in the marks Jupyter draws, and code is left alone' do
      make(text('\\(a\\)'), code("print('\\\\(a\\\\)')"))
      expect(sources).to eq(['$a$', "print('\\\\(a\\\\)')"])
    end
  end

  describe 'change_notebook' do
    before { make(text('one'), code('two'), code('three')) }

    it 'applies all the changes by the numbers of the notebook before them' do
      ids = cells.map { |cell| cell['id'] }
      change({ 'action' => 'delete', 'cell' => 1 }, { 'action' => 'insert_after', 'cell' => 0, **text('start') },
             { 'action' => 'insert_after', 'cell' => 2, **code('between') }, { 'action' => 'replace', 'cell' => 3, **code('last') })

      expect(sources).to eq(%w[start two between last])
      expect(cells.map { |cell| cell['id'] }.values_at(1, 3)).to eq(ids.values_at(1, 2))
      expect(outputs).to eq([nil, ['ran two'], ['ran between'], ['ran last']])
      expect(runs.size).to eq(2)
    end

    it 'is run again with no changes' do
      change
      expect(runs.size).to eq(2)
    end

    it 'keeps the results without a run when only text changed' do
      change({ 'action' => 'replace', 'cell' => 1, **text('new') })

      expect(runs.size).to eq(1)
      expect(sources).to eq(%w[new two three])
      expect(outputs).to eq([nil, ['ran two'], ['ran three']])
    end

    it 'keeps no result of code after a change that is not run' do
      change({ 'action' => 'replace', 'cell' => 3, **code('new') }, run: false)
      expect(outputs).to eq([nil, ['ran two'], []])

      change({ 'action' => 'delete', 'cell' => 2 }, run: false)
      expect(outputs).to eq([nil, []])
    end

    it 'refuses the whole call for one wrong change' do
      before = File.read(path)
      expect(change({ 'action' => 'delete', 'cell' => 1 }, { 'action' => 'delete', 'cell' => 4 })).to include('1 to 3')
      expect(change({ 'action' => 'delete', 'cell' => 1 }, { 'action' => 'replace', 'cell' => 1, **code('x') })).to include('changed twice')
      expect(change({ 'action' => 'move', 'cell' => 1 })).to include('The action of a change')
      expect(change(*(1..3).map { |n| { 'action' => 'delete', 'cell' => n } })).to include('at least one cell')
      expect(File.read(path)).to eq(before)
      expect(runs.size).to eq(1)
    end

    it 'takes the chat the reply was asked in, not one the session moved to' do
      session[:chat_id] = Monadic::Workspace::Ids.generate(:chat)
      app.make_notebook(name: 'later', cells: [code('a = 1')], session: session, workbench: workbench)
      made = Dir.glob(File.join(@data, 'conversations', '*', 'work', 'later.ipynb'))
      expect(made).to contain_exactly(a_string_including(Monadic::Workspace::Notebooks.work_dir(chat)))
      change({ 'action' => 'replace', 'cell' => 1, **code('a = 2') })
      expect(sources.first).to eq('a = 2')
    end

    it 'neither changes nor runs a notebook made in another chat' do
      before = File.read(path)
      runs.clear
      other = Struct.new(:chat_id).new(Monadic::Workspace::Ids.generate(:chat))
      allow(Monadic::Workspace::Notebooks).to receive(:resolve).and_return(path.delete_prefix("#{@data}/"))
      result = app.change_notebook(notebook: 'sales', changes: [{ 'action' => 'delete', 'cell' => 1 }], session: session, workbench: other)
      expect(result).to include('was not made in this chat')
      expect(File.read(path)).to eq(before)
      expect(runs).to be_empty
    end

    it 'neither changes nor runs a notebook the user brought' do
      brought = File.join(@data, 'mine.ipynb')
      File.write(brought, JSON.generate('cells' => [], 'metadata' => {}, 'nbformat' => 4, 'nbformat_minor' => 5))
      before = File.read(brought)
      result = app.change_notebook(notebook: './mine.ipynb', changes: [], session: session, workbench: workbench)

      expect(result).to include('was not made in this chat', 'look_at_workbench')
      expect(File.read(brought)).to eq(before)
      expect(runs.size).to eq(1)
    end
  end

  describe 'the agreement to run code' do
    it 'covers both tools, in the container that runs them' do
      expect(Monadic::CodeRunConsent::GROUPS).to include('notebooks')
      names = MonadicSharedTools::Registry::TOOL_GROUPS[:notebooks][:tools].map { |tool| tool[:name] }
      expect(names).to eq(%w[make_notebook change_notebook])
      expect(Monadic::Utils::ContainerDependencies::PYTHON_TOOL_GROUPS).to include(:notebooks)
      expect(Monadic::Utils::ProgressiveToolManager::SINK_TOOL_GROUPS[:notebooks]).to eq(:code_run)
    end
  end
end

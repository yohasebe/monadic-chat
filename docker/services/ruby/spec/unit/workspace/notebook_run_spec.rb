# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/workspace/notebook_run'

RSpec.describe Monadic::Workspace::NotebookRun do
  let(:notebook) { { 'cells' => [{ 'cell_type' => 'code', 'source' => 'secret = 1' }] } }
  let(:env) { { 'VIRTUAL_ENV' => '/monadic/data/chat/.packages/py', 'PATH' => 'p' } }

  def answer(said, success: true, stderr: '')
    allow(Monadic::Shell).to receive(:exec).and_return([said.is_a?(String) ? said : JSON.generate(said), stderr, double(success?: success)])
  end

  def call
    described_class.call(notebook, dir: 'conversations/c/work', env: env)
  end

  it "runs in the notebook's folder with the chat's Python, the notebook on stdin only" do
    answer({ 'state' => 'ran', 'notebook' => notebook, 'cut' => true })

    expect(call).to have_attributes(state: :ran, notebook: notebook, cut: true)
    expect(Monadic::Shell).to have_received(:exec) do |container:, argv:, workdir:, env:, stdin:, timeout:, log:, stop_left:|
      expect(container).to eq(:python)
      expect(argv.first(3)).to eq(['/monadic/data/chat/.packages/py/bin/python', '-I', '-c'])
      expect(argv.join).not_to include('secret')
      expect(workdir).to eq('/monadic/data/conversations/c/work')
      expect(env).to include('PATH' => 'p')
      expect(stdin).to eq(JSON.generate(notebook))
      expect(timeout).to be > described_class::CELLS_SECONDS
      expect(log).to be(false)
      expect(stop_left).to be(true)
    end
  end

  it 'gives the cell a run stopped at' do
    answer({ 'state' => 'raised', 'cell' => 2, 'notebook' => notebook })
    expect(call).to have_attributes(state: :raised, cell: 2)
  end

  it 'gives no notebook of a run that failed, gave nothing or ran over its time' do
    answer({ 'state' => 'failed', 'detail' => 'ImportError: x' })
    expect(call).to have_attributes(state: :failed, notebook: nil, detail: 'ImportError: x')
    answer('')
    expect(call).to have_attributes(state: :failed, notebook: nil)
    answer('', success: false, stderr: "a\nno such file\n")
    expect(call).to have_attributes(state: :failed, detail: 'no such file')
    allow(Monadic::Shell).to receive(:exec).and_raise(Monadic::Shell::TimedOut)
    expect(call).to have_attributes(state: :over_time, notebook: nil)
  end

  it 'keeps outputs the work screen can draw' do
    require_relative '../../../lib/monadic/workspace/shared_folder_preview'
    require_relative '../../../lib/monadic/shared_tools/notebooks'
    source = MonadicSharedTools::Notebooks::Work::SOURCE_CHARS * 4
    expect(described_class::OUTPUT_CHARS + source).to be < Monadic::Workspace::SharedFolderPreview::RENDER_LIMIT
  end
end

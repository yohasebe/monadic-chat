# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/workspace/packages'
require_relative '../../../lib/monadic/shared_tools/python_execution'

RSpec.describe Monadic::Workspace::Packages do
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { chat_id: chat, parameters: { 'app_name' => 'Runner' } } }
  let(:caller_ref) do
    Monadic::Workbench::Caller.new(chat_id: chat, epoch: Monadic::Workspace::Chats.epoch(chat), session: session)
  end
  let(:ruby_info) { ['version', 'platform', %w[original system]] }
  let(:runtime) do
    { 'binary' => 'hash', 'python' => '3.12.1', 'abi' => 'abi', 'cpu' => 'cpu', 'path' => 'image-bin', 'ruby' => ruby_info }
  end
  let(:runner) { Class.new { include MonadicSharedTools::PythonExecution }.new }

  around do |example|
    Dir.mktmpdir('packages') do |dir|
      @data = File.realpath(dir)
      example.run
    end
  end

  before do
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(File.join(@data, 'state'))
    allow(described_class).to receive(:runtime).and_return(runtime)
    allow(described_class).to receive(:python) do |script, root, owner, signature, action|
      (@actions ||= []) << action
      expect(script).to eq(described_class::CREATE)
      @root = File.join(@data, root.delete_prefix(Monadic::Shell::SHARED_VOLUME))
      %w[py/bin gems npm].each { |dir| FileUtils.mkdir_p(File.join(@root, dir)) }
      File.write(File.join(@root, 'py/pyvenv.cfg'), 'home = python')
      %w[python python3 pip].each do |exe|
        path = File.join(@root, 'py/bin', exe)
        FileUtils.touch(path)
        File.chmod(0o755, path)
      end
      File.write(File.join(@root, 'owner'), owner)
      File.write(File.join(@root, 'ready'), signature)
    end
  end

  def environment
    described_class.with_env(caller_ref, 'run_code') { |env| env }
  end

  it 'prepares the ledger workspace once and preserves the image search paths' do
    env = environment
    folder = Monadic::Workspace::Ledger.default.workspace_for_chat(chat)
    base = File.join(Monadic::Shell::SHARED_VOLUME, folder[:relative_dir], '.packages')
    expect(env).to include('VIRTUAL_ENV' => "#{base}/py", 'GEM_HOME' => "#{base}/gems",
                           'GEM_PATH' => "#{base}/gems:original:system", 'UV_SYSTEM_PYTHON' => '0',
                           'PYTHONNOUSERSITE' => '1', 'NPM_CONFIG_PREFIX' => "#{base}/npm",
                           'NODE_PATH' => "#{base}/npm/lib/node_modules",
                           'PATH' => "#{base}/py/bin:#{base}/gems/bin:#{base}/npm/bin:image-bin")
    expect(environment).to eq(env)
    expect(described_class).to have_received(:python).once
  end

  it 'keeps the chat and its workspace for an allowed voice run' do
    caller_ref.voice = true
    allow(Monadic::CodeRunConsent).to receive(:allowed?).with(chat).and_return(true)
    expect(environment.fetch('VIRTUAL_ENV')).to include(Monadic::Workspace::Ledger.default.workspace_for_chat(chat)[:relative_dir])
  end

  def run_tool
    described_class.with_env(caller_ref, 'run_code') { 'done' }
  end

  it 'repairs incomplete environments' do
    expect(run_tool).to eq('done')
    %w[ready py/pyvenv.cfg].each do |name|
      File.truncate(File.join(@root, name), 0)
      expect(run_tool).to include(described_class::REPAIRED)
    end
    expect(@actions).to eq(%w[create create create])
  end

  it 'keeps Python packages when Ruby appears or its version and paths change' do
    runtime['ruby'] = nil
    environment
    runtime['ruby'] = ruby_info
    expect(environment.fetch('GEM_PATH')).to end_with(':original:system')
    runtime.update('ruby' => ['new', 'platform', ['new-path']], 'path' => 'bin')
    expect(environment.fetch('GEM_PATH')).to end_with(':new-path')
    expect(@actions).to eq(['create'])
  end

  it 'refreshes copied interpreters for compatible patch and binary changes' do
    environment
    runtime['python'] = '3.12.2'
    expect(run_tool).to eq('done')
    runtime['binary'] = 'replacement'
    expect(run_tool).to eq('done')
    expect(@actions).to eq(%w[create refresh refresh])
  end

  { 'python' => '3.13.0', 'abi' => 'other', 'cpu' => 'other' }.each do |key, value|
    it "rebuilds and reports a change to #{key} once" do
      environment
      runtime[key] = value
      expect(run_tool.lines).to eq(["done\n", described_class::REINSTALL])
      expect(run_tool).to eq('done')
      expect(@actions).to eq(%w[create create])
    end
  end

  it 'resumes cleanup after completion without rebuilding or following links' do
    environment
    retired = File.join(@root, 'retired')
    File.symlink(File.join(@root, 'npm'), retired)
    expect { run_tool }.to raise_error(described_class::Unavailable, /link/)
    File.unlink(retired)
    Dir.mkdir(retired)
    FileUtils.touch(File.join(retired, '.DS_Store'))
    File.symlink(File.join(@root, 'npm'), File.join(retired, 'b' * 32))
    expect(run_tool).to eq('done')
    expect(@actions).to eq(['create'])
    Dir.mkdir(File.join(retired, 'a' * 32))
    owner = File.read(File.join(@root, 'owner'))
    expect(described_class.preparation(@root, owner, described_class.signature(runtime))).to eq(['cleanup', described_class::REPAIRED])
  end

  it 'runs when a replaced environment could not be removed' do
    environment
    Dir.mkdir(File.join(@root, 'retired'))
    Dir.mkdir(File.join(@root, 'retired', 'a' * 32))
    expect(run_tool).to include('done')
    expect(@actions).to eq(%w[create cleanup])
  end

  it 'uses no environment recorded for another owner' do
    environment
    File.write(File.join(@root, 'owner'), 'other')
    run_tool
    expect(@actions).to eq(%w[create create])
  end

  it 'does not wait for a pipe or follow a link in place of a record' do
    environment
    ready = File.join(@root, 'ready')
    kept = File.join(@data, 'kept')
    File.rename(ready, kept)
    File.mkfifo(ready)
    expect(Timeout.timeout(5) { described_class.read(ready, 10) }).to be_nil
    File.unlink(ready)
    File.symlink(kept, ready)
    expect(described_class.read(ready, 10)).to be_nil
  end

  it 'stops waiting for the lock after a while' do
    environment
    stub_const("#{described_class}::LOCK_WAIT", 0.1)
    File.open(File.dirname(@root)) do |dir|
      dir.flock(File::LOCK_EX)
      expect { run_tool }.to raise_error(described_class::Unavailable, /has not finished/)
    end
    expect(run_tool).to eq('done')
  end

  it 'does not run when setup fails or no completion record was written' do
    allow(described_class).to receive(:python).and_return(nil)
    expect(runner).not_to receive(:send_command)
    expect(Monadic::Workbench::Terminal).not_to receive(:installing)
    expect(runner.lib_installer(command: 'demo', workbench: caller_ref)).to include('incomplete')
  end

  it 'keeps pip and uv available without Ruby and refuses gem before marking the turn' do
    runtime['ruby'] = nil
    expect(environment).not_to have_key('GEM_PATH')
    %w[pip uv].each do |manager|
      expect(described_class.with_env(caller_ref, 'lib_installer', packager: manager) { |env| env }).to have_key('VIRTUAL_ENV')
    end
    expect(Monadic::Workbench::Terminal).not_to receive(:installing)
    expect(runner).not_to receive(:send_command)
    expect(runner.lib_installer(command: 'demo', packager: 'gem', workbench: caller_ref)).to include('Ruby and gem are not available')
  end

  it 'serializes initial setup and installs without holding a lock over parallel runs' do
    gate = Queue.new
    first = Thread.new do
      described_class.with_env(caller_ref, 'lib_installer', packager: 'pip') do
        gate << true
        sleep
      end
    end
    begin
      Timeout.timeout(5) { gate.pop }
      waiting = Thread.new { described_class.with_env(caller_ref, 'run_code') { raise 'ran while locked' } }
      expect(waiting.join(0.05)).to be_nil
      expect(waiting.kill.join(1)).to eq(waiting)
      second = Thread.new { environment }
      expect(second.join(0.05)).to be_nil
      first.kill.join
      expect(second.value).to eq(environment)
      expect(described_class.with_env(caller_ref, 'run_code') { environment }).to eq(environment)
      expect(described_class).to have_received(:python).once
    ensure
      first.kill.join
      waiting&.kill&.join
      second&.kill&.join
    end
  end

  it 'refuses missing, switched, expired, anonymized and unapproved callers before setup' do
    expect(described_class).not_to receive(:runtime)
    expect { described_class.with_env(nil, 'run_code') }.to raise_error(described_class::Unavailable)
    caller_ref.voice = true
    expect { environment }.to raise_error(described_class::Unavailable)
    caller_ref.voice = false
    session[:_tainted] = chat
    expect { environment }.to raise_error(described_class::Unavailable)
    session.delete(:_tainted)
    session[:chat_id] = Monadic::Workspace::Ids.generate(:chat)
    expect { environment }.to raise_error(described_class::Unavailable)
    session[:chat_id] = chat
    Monadic::Workspace::Chats.renew_epoch!(chat)
    expect { environment }.to raise_error(described_class::Unavailable)
  end

  it 'checks progressive permission and the ledger owner' do
    policy = Monadic::Utils::ProgressiveToolManager
    allow(policy).to receive(:unallowed_run_tool_names).and_return(Set['run_code'])
    expect { environment }.to raise_error(described_class::Unavailable, /not allowed/)
    allow(policy).to receive(:unallowed_run_tool_names).and_return(Set.new)
    ledger = Monadic::Workspace::Ledger.default
    Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: 'Runner')
    owner = ledger.workspace_for_chat(chat)
    allow(ledger).to receive(:workspace).and_return(owner.merge(chat_id: 'different'))
    expect { environment }.to raise_error(described_class::Unavailable, /changed/)
    expect(described_class).not_to have_received(:python)
  end

  it 'does not add another container exec on repeated runs of the same image' do
    allow(described_class).to receive(:runtime).and_call_original
    image = SecureRandom.hex
    allow(Monadic::Shell).to receive(:run).and_return([image, '', double(success?: true)])
    allow(described_class).to receive(:python).with(described_class::INFO).and_return(runtime.to_json)
    2.times { environment }
    expect(described_class).to have_received(:python).with(described_class::INFO).once
    allow(Monadic::Shell).to receive(:run).and_return([SecureRandom.hex, '', double(success?: true)])
    expect(run_tool).to eq('done')
    expect(described_class).to have_received(:python).with(described_class::INFO).twice
    expect(@actions).to eq(['create'])
  end

  it 'checks the caller again after preparation' do
    allow(described_class).to receive(:prepare) { session.clear }
    expect { described_class.with_env(caller_ref, 'run_code') { raise 'ran' } }.to raise_error(described_class::Unavailable)
  end
end

require 'spec_helper'
require 'open3'
require 'tmpdir'

# deliver-app-secret hands the Ruby container the value every request must
# carry. The container is started again only when it holds another value.
# monadic.sh is run with a stand-in docker first on PATH: it runs the script
# meant for the container on a directory of the test, counts restarts (which
# empty that directory, as a tmpfs is), and reports a start time that
# changes with each of them. No Docker is needed.
RSpec.describe 'monadic.sh deliver-app-secret' do
  let(:root) { File.expand_path('../../../../../..', __dir__) }
  let(:first) { 'a' * 64 }
  let(:second) { 'b' * 64 }

  around do |example|
    Dir.mktmpdir('deliver-app') do |dir|
      @dir = dir
      @held = File.join(dir, 'held')
      Dir.mkdir(@held)
      File.write(File.join(dir, 'restarts'), '')
      File.write(File.join(dir, 'docker'), <<~SH)
        #!/bin/bash
        here="#{dir}"
        # Where the script keeps the value in the container; here, a
        # directory of the test stands in for it.
        there=/run/monadic-secrets
        case "$1" in
          inspect) echo "2026-01-01T00:00:0$(wc -l < "$here/restarts" | tr -d ' ').000000000Z" ;;
          restart) echo restart >> "$here/restarts"; rm -f "$here"/held/* ;;
          exec)
            if [ "$2" = -i ]; then script="$6"; sh -c "${script//$there/$here/held}"; else exit 0; fi ;;
        esac
      SH
      File.chmod(0o755, File.join(dir, 'docker'))
      example.run
    ensure
      File.chmod(0o600, *Dir.glob(File.join(dir, 'held', '*')))
    end
  end

  def deliver(value)
    env = { 'PATH' => "#{@dir}:#{ENV['PATH']}", 'MONADIC_RUBY_CONTAINER' => 'gate-test',
            'DOCKER_HOST' => 'unix:///var/run/docker.sock', 'DOCKER_CONTEXT' => nil }
    out, err, status = Open3.capture3(env, 'bash', File.join(root, 'docker/monadic.sh'), 'deliver-app-secret', stdin_data: value)
    [out.strip, err, status.exitstatus]
  end

  def restarts
    File.readlines(File.join(@dir, 'restarts')).length
  end

  def held
    File.read(File.join(@held, 'app'))
  end

  it 'hands the value to a container that holds none, and reports its start' do
    out, _err, code = deliver(first)

    expect(code).to eq(0)
    expect(out).to eq('2026-01-01T00:00:00.000000000Z')
    expect(held).to eq(first)
    expect(restarts).to eq(0)
  end

  it 'leaves a container that holds the same value as it is' do
    deliver(first)
    out, _err, code = deliver(first)

    expect(code).to eq(0)
    expect(out).to eq('2026-01-01T00:00:00.000000000Z')
    expect(restarts).to eq(0)
  end

  it 'starts a container that holds another value again, once, and reports the new start' do
    deliver(first)
    out, _err, code = deliver(second)

    expect(code).to eq(0)
    expect(out).to eq('2026-01-01T00:00:01.000000000Z')
    expect(held).to eq(second)
    expect(restarts).to eq(1)
  end

  it 'does not start the container again when the values could not be compared' do
    deliver(first)
    File.chmod(0o000, File.join(@held, 'app'))
    out, _err, code = deliver(second)

    expect(code).to eq(1)
    expect(out).to eq('')
    expect(restarts).to eq(0)
  end

  it 'delivers nothing when it is given nothing' do
    _out, _err, code = deliver('')

    expect(code).to eq(1)
    expect(Dir.children(@held)).to be_empty
  end

  it 'prints the value nowhere' do
    out, err, _code = deliver(first)
    more_out, more_err, _code = deliver(second)

    expect([out, err, more_out, more_err].join).not_to include(first, second)
  end

  it 'leaves nothing but the value in the directory' do
    deliver(first)
    deliver(first)

    expect(Dir.children(@held)).to eq(['app'])
    expect(File.stat(File.join(@held, 'app')).mode & 0o777).to eq(0o600)
  end
end

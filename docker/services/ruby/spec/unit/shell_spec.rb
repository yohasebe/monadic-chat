# frozen_string_literal: true

require 'spec_helper'
require 'monadic/shell'

RSpec.describe Monadic::Shell do
  describe '.resolve_container' do
    it 'maps known symbols to the docker container name' do
      expect(described_class.resolve_container(:python)).to eq('monadic-chat-python-container')
      expect(described_class.resolve_container(:ruby)).to eq('monadic-chat-ruby-container')
      expect(described_class.resolve_container(:extractor)).to eq('monadic-chat-extractor-container')
    end

    it 'raises a structured error for unknown containers' do
      expect { described_class.resolve_container(:unknown) }
        .to raise_error(described_class::UnknownContainerError, /unknown/i)
    end
  end

  it 'has no escape helper: commands are argv arrays' do
    expect(described_class).not_to respond_to(:escape)
  end

  describe '.exec' do
    it 'rejects an empty argv' do
      expect { described_class.exec(container: :python, argv: []) }
        .to raise_error(ArgumentError, /argv/)
    end

    it 'builds a docker exec invocation with the container resolved and argv passed through' do
      captured = nil
      allow(Open3).to receive(:capture3) do |*args|
        captured = args
        ['stdout', '', double('Status', success?: true)]
      end

      described_class.exec(container: :python, argv: ['pdf2txt.py', 'file.pdf'], workdir: '/work')

      expect(captured).to eq([
        'docker', 'exec', '-w', '/work', 'monadic-chat-python-container',
        'pdf2txt.py', 'file.pdf'
      ])
    end

    it 'passes env vars via -e flags in argv order' do
      captured = nil
      allow(Open3).to receive(:capture3) do |*args|
        captured = args
        ['', '', double('Status', success?: true)]
      end

      described_class.exec(container: :python, argv: ['env'], env: { 'FOO' => 'bar', 'BAZ' => 'qux' })

      expect(captured).to include('-e', 'FOO=bar', '-e', 'BAZ=qux')
    end

    # Real processes, not a stubbed Open3: the stub once hid that
    # Open3.capture3 has no timeout option, so every timed call raised.
    it 'returns the output of a command that finishes within the timeout' do
      stdout, stderr, status = described_class.capture(['sh', '-c', 'echo out; echo err >&2'], timeout: 5)
      expect([stdout, stderr, status.success?]).to eq(["out\n", "err\n", true])
    end

    it 'stops a command that runs over the timeout and says so' do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { described_class.capture(['sleep', '10'], timeout: 1) }
        .to raise_error(Monadic::Shell::TimedOut, /did not finish within 1 seconds/)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 5
    end

    it 'does not wait past the limit for a child that keeps the output open' do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { described_class.capture(['sh', '-c', 'sleep 30 & wait'], timeout: 1) }
        .to raise_error(Monadic::Shell::TimedOut)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 6
    end

    it 'stops the children too, not only the command' do
      marker = "monadic-shell-spec-#{Process.pid}-#{rand(100_000)}"
      # The child is a shell named by the marker ($0), kept alive by a compound
      # command so it does not exec into sleep and lose the name.
      child = "sh -c 'sleep 30; :' #{marker} >/dev/null 2>&1"
      expect { described_class.capture(["sh", "-c", "#{child} & exec sleep 30"], timeout: 1) }
        .to raise_error(Monadic::Shell::TimedOut)
      sleep 1
      expect(`pgrep -f #{marker}`.strip).to be_empty
    ensure
      system('pkill', '-f', marker.to_s) if marker
    end

    it 'stops the command when the thread running it is killed (as Cancel does)' do
      marker = "monadic-shell-kill-#{Process.pid}-#{rand(100_000)}"
      runner = Thread.new do
        described_class.capture(["sh", "-c", "sh -c 'sleep 30; :' #{marker} >/dev/null 2>&1; :"], timeout: 60)
      end
      sleep 0.1 until !`pgrep -f #{marker}`.strip.empty? || !runner.alive?
      runner.kill
      runner.join(5)
      sleep 1
      expect(`pgrep -f #{marker}`.strip).to be_empty
    ensure
      system('pkill', '-f', marker.to_s) if marker
    end

    it 'marks a run with a time limit, and on stopping it stops what carries the mark in the container' do
      given = {}
      allow(described_class).to receive(:capture) do |argv, **opts|
        given[:run] = argv
        given[:on_stop] = opts[:on_stop]
        ['', '', double(success?: true)]
      end
      described_class.exec(container: :python, argv: %w[python x.py], timeout: 5)
      run = given[:run]
      mark = run[run.index('-e') + 1]
      expect(mark).to match(/\AMONADIC_RUN_ID=\h{32}\z/)
      expect(run.last(3)).to eq(%w[monadic-chat-python-container python x.py])

      allow(described_class).to receive(:capture_with_timeout).and_return(['', '', double(success?: true)])
      given[:on_stop].call
      expect(described_class).to have_received(:capture_with_timeout)
        .with(['docker', 'exec', 'monadic-chat-python-container', 'sh', '-c', described_class::STOP_MARKED,
               'sh', mark.delete_prefix('MONADIC_RUN_ID=')], described_class::STOP_TIMEOUT)
    end

    it 'stops what a run left in the container when it ends, where that is asked' do
      allow(described_class).to receive(:capture).and_return(['said', '', double(success?: true)])
      allow(described_class).to receive(:stop_in_container)
      described_class.exec(container: :python, argv: %w[true], timeout: 5)
      expect(described_class).not_to have_received(:stop_in_container)

      expect(described_class.exec(container: :python, argv: %w[true], timeout: 5, stop_left: true).first).to eq('said')
      expect(described_class).to have_received(:stop_in_container).with('monadic-chat-python-container', /\A\h{32}\z/)
    end

    it 'does not mark a run without a time limit' do
      allow(described_class).to receive(:capture) { |argv, **| [argv.join(' '), '', nil] }
      out, = described_class.exec(container: :python, argv: %w[true])
      expect(out).not_to include('MONADIC_RUN_ID')
    end

    it 'stops a child still holding the output when the thread is killed after the command ended' do
      marker = "monadic-shell-left-#{Process.pid}-#{rand(100_000)}"
      runner = Thread.new do
        described_class.capture(["sh", "-c", "sh -c 'sleep 30; :' #{marker} & echo started"], timeout: 60)
      end
      sleep 0.1 until !`pgrep -f #{marker}`.strip.empty? || !runner.alive?
      sleep 0.5 # the command itself has ended; its child keeps the pipe open
      runner.kill
      runner.join(5)
      sleep 1
      expect(`pgrep -f #{marker}`.strip).to be_empty
    ensure
      system('pkill', '-f', marker.to_s) if marker
    end

    it 'does not wait for a child that the command left running after it ended' do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { described_class.capture(['sh', '-c', 'sleep 30 & echo done'], timeout: 1) }
        .to raise_error(Monadic::Shell::TimedOut)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 6
    end

    it 'passes the timeout from exec to the command it runs' do
      expect(described_class).to receive(:capture).with(array_including('docker', 'exec', 'true'), timeout: 5, on_stop: Proc, stdin: nil, log: true,
                                                                                                  log_as: array_including('docker', 'exec', 'true'))
        .and_return(['', '', double(success?: true)])
      described_class.exec(container: :python, argv: ['true'], timeout: 5)
    end
  end

  describe '.bash' do
    it 'wraps the body in bash -c as a single argv element' do
      captured = nil
      allow(Open3).to receive(:capture3) do |*args|
        captured = args
        ['', '', double('Status', success?: true)]
      end

      body = "echo 'hello world'; echo done"
      described_class.bash(container: :python, body: body)

      # Final three argv elements are bash -c BODY. The whole point of
      # the shape is that BODY is one argv element, so the docker layer
      # cannot split it on whitespace or quotes.
      expect(captured[-3..-1]).to eq(['bash', '-c', body])
    end

    it 'rejects a non-string body' do
      expect { described_class.bash(container: :python, body: nil) }
        .to raise_error(ArgumentError, /String/)
    end
  end

  describe '.cp_to_container' do
    it 'invokes docker cp with the container path joined' do
      captured = nil
      allow(Open3).to receive(:capture3) do |*args|
        captured = args
        ['', '', double('Status', success?: true)]
      end

      described_class.cp_to_container(
        container: :python, host_path: '/tmp/x.txt', container_path: '/monadic/data/x.txt'
      )

      expect(captured).to eq([
        'docker', 'cp', '/tmp/x.txt', 'monadic-chat-python-container:/monadic/data/x.txt'
      ])
    end
  end
end

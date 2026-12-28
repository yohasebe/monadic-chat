# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'

# How the start waits for the Ruby server.
RSpec.describe 'wait_for_ruby_ready in monadic.sh' do
  let(:script) { File.read(File.expand_path('../../../../monadic.sh', __dir__)) }

  def function(name) = script[/^#{name}\(\) \{\n.*?^\}$/m]

  # The waits it makes, with a server ready at the nth check (0: never).
  def waits(settings: nil, ready_at: 0)
    Dir.mktmpdir do |dir|
      if settings
        FileUtils.mkdir_p(File.join(dir, 'monadic/config'))
        File.write(File.join(dir, 'monadic/config/env'), settings)
      end
      code = <<~SH
        #{%w[read_health_settings wait_for_ruby_ready].map { |name| function(name) }.join("\n")}
        checks=0
        docker() { echo starting; }
        DOCKER=docker
        ruby_answers() { checks=$((checks+1)); [ "$checks" -eq #{ready_at} ]; }
        sleep() { echo "$1"; }
        wait_for_ruby_ready && echo ready || echo not_ready
      SH
      out, = Open3.capture2e({ 'HOME_DIR' => dir }, 'bash', '-c', code)
      *slept, outcome = out.lines(chomp: true)
      [slept.map(&:to_f), outcome]
    end
  end

  it 'asks often at first, and for 40 seconds in all' do
    slept, outcome = waits
    expect([slept.first(8), slept.drop(8).uniq, slept.sum, outcome]).to eq([[0.5] * 8, [2.0], 40.0, 'not_ready'])
    expect(waits(ready_at: 3)).to eq([[0.5, 0.5], 'ready'])
  end

  it 'asks as the settings say when either is set, and ignores one that is no whole number' do
    expect(waits(settings: "START_HEALTH_TRIES=3\n").first).to eq([2.0] * 3)
    expect(waits(settings: "START_HEALTH_INTERVAL=3\r\n").first).to eq([3.0] * 20)
    expect(waits(settings: "START_HEALTH_TRIES=2\nSTART_HEALTH_INTERVAL=1\n").first).to eq([1.0] * 2)
    expect(waits(settings: "START_HEALTH_TRIES=many\n").first.sum).to eq(40.0)
  end
end

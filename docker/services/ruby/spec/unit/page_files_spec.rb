# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'

# The page's files that are made from the source, and not tracked, are there
# before an image is built from it, whichever build comes first.
RSpec.describe 'make_page_files in monadic.sh' do
  let(:script) { File.read(File.expand_path('../../../../monadic.sh', __dir__)) }

  def function(name) = script[/^#{name}\(\) \{\n.*?^\}$/m]

  # Runs it in a source tree with an npm that notes what it is asked for.
  def made(present: [], source: true, npm: 'echo "$PWD $*" >> "$NOTES"')
    Dir.mktmpdir do |dir|
      root = File.join(File.realpath(dir), 'app')
      vendor = File.join(root, 'docker/services/ruby/public/vendor')
      bin = File.join(dir, 'bin')
      FileUtils.mkdir_p([bin, File.join(root, 'scripts'), vendor])
      FileUtils.touch(File.join(root, 'scripts/build_js_bundle.mjs')) if source
      present.each { |file| FileUtils.mkdir_p(File.dirname(File.join(vendor, file))) && FileUtils.touch(File.join(vendor, file)) }
      { 'node' => 'exit 0', 'npm' => npm }.each do |name, body|
        File.write(File.join(bin, name), "#!/bin/bash\n#{body}\n")
        File.chmod(0o755, File.join(bin, name))
      end
      notes = File.join(dir, 'notes')
      env = { 'PATH' => "#{bin}:/usr/bin:/bin", 'NOTES' => notes, 'ROOT_DIR' => File.join(root, 'docker') }
      out, status = Open3.capture2e(env, 'bash', '-c', "set -e\n#{function('make_page_files')}\nmake_page_files")
      asked = File.exist?(notes) ? File.readlines(notes, chomp: true).map { |line| line.delete_prefix("#{root} ") } : []
      { out: out, ok: status.success?, asked: asked }
    end
  end

  it 'is a step of both builds, before the image is built' do
    { 'build_ruby_container' => /\$\{DOCKER\} build /, 'build_docker_compose' => /compose .*COMPOSE_FILES.* build / }.each do |name, build|
      body = function(name).lines.reject { |line| line.strip.start_with?('#', 'echo') }
      step = body.index { |line| line.strip == 'make_page_files' }
      expect(step).not_to be_nil, name
      expect(step).to be < body.index { |line| line.match?(build) }, name
    end
  end

  it 'makes every file that is missing' do
    expect(made).to include(ok: true, out: '', asked: ['run --silent build:js', 'run --silent build:maxgraph', 'run --silent build:vega'])
  end

  it 'makes the bundle of the page anew each time, and the others once' do
    present = %w[js/maxgraph.bundle.js vega/vega-worker.mjs]
    expect(made(present: present)).to include(ok: true, asked: ['run --silent build:js'])
  end

  it 'makes nothing in the packaged app' do
    expect(made(source: false)).to include(ok: true, out: '', asked: [])
  end

  it 'says what to do when a file could not be made, and goes on' do
    result = made(npm: 'exit 1')
    expect(result[:ok]).to be(true)
    expect(result[:out]).to include("build:js failed. Run 'npm ci'", 'build:vega failed')
  end
end

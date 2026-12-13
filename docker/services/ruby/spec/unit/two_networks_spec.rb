# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'
require 'yaml'

# The services that take requests without asking who sends them are on the
# core network only; what runs code or a browser for the model is on the
# other; the Ruby service, which checks every request, is on both.
RSpec.describe 'the two networks of the services' do
  services_dir = File.expand_path('../../..', __dir__)
  script = File.read(File.expand_path('../../../../monadic.sh', __dir__))

  tools = 'monadic-chat-network'
  core = 'monadic-chat-core-network'
  inner = %w[qdrant embeddings privacy extractor]

  networks_of = lambda do |service|
    definition = YAML.safe_load(File.read(File.join(services_dir, service, 'compose.yml')))
    definition.fetch('services').fetch("#{service}_service").fetch('networks')
  end

  it 'puts every service on a network that is defined, and leaves none on the default one' do
    root = YAML.safe_load(File.read(File.join(services_dir, 'compose.yml')))
    expect(root.fetch('networks').keys).to contain_exactly(tools, core)

    included = root.fetch('include').map { |path| File.dirname(path) }
    expect(included).to contain_exactly('ruby', 'python', 'selenium', *inner)
    included.each { |service| expect(networks_of.call(service) - [tools, core]).to be_empty, service }
  end

  it 'keeps the services without a check of their own on the core network only' do
    inner.each { |service| expect(networks_of.call(service)).to eq([core]), service }
  end

  it 'keeps what runs code or a browser for the model off the core network' do
    %w[python selenium].each { |service| expect(networks_of.call(service)).to eq([tools]), service }
  end

  it 'has the Ruby service, which checks every request, on both' do
    expect(networks_of.call('ruby')).to contain_exactly(tools, core)
  end

  it 'publishes no port of an inner service outside development' do
    inner.each do |service|
      definition = YAML.safe_load(File.read(File.join(services_dir, service, 'compose.yml')))
      expect(definition.fetch('services').fetch("#{service}_service")).not_to have_key('ports'), service
    end
  end

  it 'defines both networks in the files the start script writes' do
    written = script.scan(/^networks:\n(?:  [\w-]+:\n    driver: bridge\n)+/)
    expect(written.size).to eq(2)
    written.each { |block| expect(block.scan(/^  ([\w-]+):$/).flatten).to contain_exactly(tools, core) }
  end

  it 'names the same inner services where the server and the start script judge them' do
    require_relative '../../lib/monadic/utils/container_dependencies'
    deps = Monadic::Utils::ContainerDependencies

    expect(deps::INNER_SERVICES.map(&:to_s)).to eq(inner)
    expect(script[/^INNER_SERVICES="(.*)"$/, 1].split).to eq(inner)
    expect(deps::CORE_NETWORK).to eq(core)
    expect(script[/^CORE_NETWORK="(.*)"$/, 1]).to eq(core)
  end

  describe 'an inner container that is not on the core network alone' do
    function = ->(name) { script[/^#{name}\(\) \{.*?^\}$/m] or raise "#{name} not found" }
    core_name = 'monadic-chat_monadic-chat-core-network'
    tools_name = 'monadic-chat_monadic-chat-network'

    # A docker that answers from files in its folder: one per container,
    # holding what `inspect` prints of it (whether it runs, then its
    # networks). A container's id is its name, with "#2" after it once it
    # has become what `later` gives for it, which happens after it was first
    # inspected ("gone": the engine no longer tells about it). `stop` marks
    # a container as not running; `rm` takes it away, and fails on one that
    # runs or is named in `stuck`; each is noted with the id it was given. A
    # subcommand named in `fails` fails; `core` holds what `network ls`
    # prints.
    def engine(dir, on:, core:, stuck: [], fails: [], later: {})
      FileUtils.mkdir_p(File.join(dir, 'monadic', 'log'))
      on.each { |name, state| File.write(File.join(dir, "monadic-chat-#{name}-container"), state) }
      later.each { |name, state| File.write(File.join(dir, "monadic-chat-#{name}-container.later"), state) }
      File.write(File.join(dir, 'core'), core.to_s)
      File.write(File.join(dir, 'stuck'), stuck.map { |name| "monadic-chat-#{name}-container" }.join("\n"))
      File.write(File.join(dir, 'fails'), fails.join("\n"))
      File.write(File.join(dir, 'docker'), <<~SH)
        #!/bin/bash
        here="$(dirname "$0")"
        grep -qx "$1" "$here/fails" && exit 1
        # The container named or meant by an id, as it is by now.
        present() {
          name="${1%%#*}"
          if [ -f "$here/$name.seen" ] && [ -f "$here/$name.later" ]; then
            mv "$here/$name.later" "$here/$name"; touch "$here/$name.second"
          fi
        }
        id_of() { if [ -f "$here/$1.second" ]; then echo "$1#2"; else echo "$1"; fi; }
        case "$1" in
          network) cat "$here/core" ;;
          ps) name="${5#name=^}"; name="${name%\\$}"; present "$name"; [ -f "$here/$name" ] && id_of "$name" ;;
          inspect)
            present "${@: -1}"
            [ "$(id_of "$name")" = "${@: -1}" ] || exit 1
            grep -qx gone "$here/$name" && exit 1
            touch "$here/$name.seen"; cat "$here/$name" ;;
          stop|rm)
            present "$2"
            echo "$1 ${2#monadic-chat-}" >> "$here/done"
            [ "$(id_of "$name")" = "$2" ] || exit 1
            grep -qx "$name" "$here/stuck" && exit 1
            if [ "$1" = stop ]; then sed -i.bak 's/^true/false/' "$here/$name"
            elif grep -q '^true' "$here/$name"; then exit 1
            else rm -f "$here/$name"; fi ;;
        esac
        exit 0
      SH
      File.chmod(0o755, File.join(dir, 'docker'))
    end

    def kept_apart(function, dir, *arguments)
      body = %w[core_network_name inner_container_state keep_inner_services_apart].map { |name| function.call(name) }.join("\n")
      out, status = Open3.capture2(
        'bash', '-c',
        "DOCKER=\"$1/docker\"; HOME_DIR=\"$1\"; CORE_NETWORK='monadic-chat-core-network'\n" \
        "INNER_SERVICES='qdrant embeddings privacy extractor'\n#{body}\n" \
        "keep_inner_services_apart #{arguments.join(' ')}; echo \"status=$? left=${INNER_SERVICES_LEFT}\"",
        'bash', dir
      )
      raise 'did not run' unless status.success?

      done = File.exist?(File.join(dir, 'done')) ? File.read(File.join(dir, 'done')).lines.map { |l| l.strip.sub('-container', '') } : []
      [out.strip, done]
    end

    it 'is stopped when it runs, then removed, before the services are brought up; one on the core network alone stays' do
      Dir.mktmpdir do |dir|
        engine(dir, core: core_name, on: { 'qdrant' => "true #{tools_name}", 'embeddings' => "true #{core_name}",
                                           'privacy' => "false #{tools_name}", 'extractor' => "false #{core_name}" })
        out, done = kept_apart(function, dir, 'move')

        expect(out).to eq('status=0 left=')
        expect(done).to eq(['stop qdrant', 'rm qdrant', 'rm privacy'])
        expect(File.read(File.join(dir, 'monadic', 'log', 'network_check.log'))).to include('monadic-chat-qdrant-container', 'none')
      end
    end

    it 'counts as not apart on two networks or on none, whether the engine labels its networks or not' do
      [core_name, ''].each do |labelled|
        Dir.mktmpdir do |dir|
          engine(dir, core: labelled, on: { 'qdrant' => "false #{tools_name} #{core_name}", 'embeddings' => 'false',
                                            'privacy' => 'false bridge', 'extractor' => "false #{core_name}" })
          expect(kept_apart(function, dir, 'move')).to eq(['status=0 left=', ['rm qdrant', 'rm embeddings', 'rm privacy']]), labelled.inspect
        end
      end
    end

    it 'fails the start, by name, when it cannot be removed' do
      Dir.mktmpdir do |dir|
        engine(dir, core: core_name, on: { 'privacy' => "true #{tools_name}" }, stuck: ['privacy'])
        expect(kept_apart(function, dir, 'move').first).to eq('status=1 left= privacy')
      end
    end

    it 'fails a check without being touched' do
      Dir.mktmpdir do |dir|
        engine(dir, core: core_name, on: { 'qdrant' => "true #{tools_name}", 'embeddings' => "true #{core_name}" })
        expect(kept_apart(function, dir, 'check')).to eq(['status=1 left= qdrant', []])
      end
    end

    it 'is not taken for apart, and is not removed, when the engine does not say' do
      all = ' qdrant embeddings privacy extractor'
      { 'network' => all, 'ps' => all, 'inspect' => ' qdrant embeddings' }.each do |failing, left|
        Dir.mktmpdir do |dir|
          engine(dir, core: core_name, on: { 'qdrant' => "true #{core_name}", 'embeddings' => "true #{tools_name}" }, fails: [failing])
          expect(kept_apart(function, dir, 'move')).to eq(["status=1 left=#{left}", []]), failing
        end
      end
    end

    it 'is not judged when the engine names two core networks or says what cannot be read' do
      Dir.mktmpdir do |dir|
        engine(dir, core: "#{core_name}\nother_monadic-chat-core-network", on: { 'qdrant' => "true #{core_name}" })
        expect(kept_apart(function, dir, 'move')).to eq(['status=1 left= qdrant embeddings privacy extractor', []])
      end
      Dir.mktmpdir do |dir|
        engine(dir, core: core_name, on: { 'qdrant' => "restarting #{tools_name}" })
        expect(kept_apart(function, dir, 'move')).to eq(['status=1 left= qdrant', []])
      end
    end

    it 'goes by the name the engine gives the core network, whatever the separator' do
      Dir.mktmpdir do |dir|
        engine(dir, core: 'monadic-chat-monadic-chat-core-network',
                    on: { 'qdrant' => 'true monadic-chat-monadic-chat-core-network', 'embeddings' => 'true monadic-chat-monadic-chat-network' })
        expect(kept_apart(function, dir, 'move')).to eq(['status=0 left=', ['stop embeddings', 'rm embeddings']])
      end
    end

    it 'is left running when another service is the one started, and nothing is removed then; a stopped one is removed' do
      Dir.mktmpdir do |dir|
        engine(dir, core: core_name, on: { 'qdrant' => "true #{tools_name}", 'privacy' => "false #{tools_name}" })
        expect(kept_apart(function, dir, 'move', 'python')).to eq(['status=1 left= qdrant', []])
      end
      Dir.mktmpdir do |dir|
        engine(dir, core: core_name, on: { 'qdrant' => "true #{tools_name}", 'privacy' => "false #{tools_name}" })
        expect(kept_apart(function, dir, 'move', 'qdrant')).to eq(['status=0 left=', ['stop qdrant', 'rm qdrant', 'rm privacy']])
      end
    end

    it 'is acted on only as it was judged: what changed meanwhile is left, and fails the check' do
      now_running = "true #{tools_name}"
      { now_running => 'rm qdrant', "false #{tools_name}" => 'rm qdrant', 'gone' => 'rm qdrant' }.each do |later, done|
        Dir.mktmpdir do |dir|
          engine(dir, core: core_name, on: { 'qdrant' => "false #{tools_name}" }, later: { 'qdrant' => later })
          # Found stopped, so removed without a stop; by then it is another
          # container (another id): the engine refuses, and nothing more is
          # asked of the one now there.
          expect(kept_apart(function, dir, 'move', 'python')).to eq(['status=1 left= qdrant', [done]]), later
        end
      end
    end

    it 'is not taken for the core network by a name that only resembles it, where the engine labels no network' do
      Dir.mktmpdir do |dir|
        engine(dir, core: '', on: { 'qdrant' => "false #{core_name}-old", 'embeddings' => 'false monadic-chat_xmonadic-chat-core-network',
                                    'privacy' => "false #{core_name}" })
        expect(kept_apart(function, dir, 'move')).to eq(['status=0 left=', ['rm qdrant', 'rm embeddings']])
      end
    end

    it 'is looked for after a bring-up that failed as well, and the services are stopped when the check fails' do
      outcome = lambda do |up_status, apart|
        out, = Open3.capture2(
          'bash', '-c',
          "keep_inner_services_apart() { echo \"asked:$1\"; return #{apart ? 0 : 1}; }\n" \
          "refuse_start_for_networks() { echo stopped; }\n#{function.call('after_bring_up')}\n" \
          "after_bring_up #{up_status}; echo \"status=$?\""
        )
        out.split
      end

      expect(outcome.call(0, true)).to eq(%w[asked:check status=0])
      expect(outcome.call(1, true)).to eq(%w[asked:check status=1])
      expect(outcome.call(0, false)).to eq(%w[asked:check stopped status=1])
      expect(outcome.call(1, false)).to eq(%w[asked:check stopped status=1])
    end

    it 'has stopped, when the check after one start fails, what that start brought up, by the id it then had' do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, 'monadic', 'log'))
        # A docker whose `compose up` sets the service running under an id
        # (none for one named in `no-id`; for one named in `up-fails` it
        # fails, and a container of that name runs all the same, as another
        # call's would), and whose `ps` tells that id (and fails for a
        # service named in `ps-fails`).
        File.write(File.join(dir, 'no-id'), "selenium\n")
        File.write(File.join(dir, 'up-fails'), "extractor\n")
        File.write(File.join(dir, 'ps-fails'), "embeddings\n")
        File.write(File.join(dir, 'docker'), <<~SH)
          #!/bin/bash
          here="$(dirname "$0")"
          case "$1" in
            compose) service="${@: -1}"; service="${service%_service}"; echo "$service" >> "$here/up"
                     grep -qx "$service" "$here/no-id" || echo "$service-id" > "$here/id-$service"
                     grep -qx "$service" "$here/up-fails" && exit 1 ;;
            ps) name="${5#name=^monadic-chat-}"; name="${name%-container\\$}"
                grep -qx "$name" "$here/ps-fails" && exit 1
                cat "$here/id-$name" 2>/dev/null ;;
            stop) echo "$2" >> "$here/stopped"; [ "$2" != privacy-id ] || exit 1 ;;
          esac
          exit 0
        SH
        File.chmod(0o755, File.join(dir, 'docker'))
        body = %w[bring_up_one stop_started_here].map { |name| function.call(name) }.join("\n")
        out, status = Open3.capture2(
          'bash', '-c',
          "DOCKER=\"$1/docker\"; HOME_DIR=\"$1\"; COMPOSE_FILES=''; STARTED_HERE=''\n#{body}\n" \
          "echo ruby-id > \"$1/id-ruby\"; echo qdrant-id > \"$1/id-qdrant\"; echo embeddings-id > \"$1/id-embeddings\"\n" \
          "for one in python selenium privacy qdrant embeddings extractor; do bring_up_one $one; echo \"$one=$?\"; done\n" \
          'stop_started_here',
          'bash', dir
        )

        expect(status).to be_success
        # One that runs already is not brought up; neither is one the engine
        # does not tell about.
        expect(out.split).to eq(%w[python=0 selenium=0 privacy=0 qdrant=0 embeddings=1 extractor=1])
        expect(File.read(File.join(dir, 'up')).split).to eq(%w[python selenium privacy extractor])
        # Stopped: what this call made run, by its id. Not what ran before
        # (qdrant, embeddings), nor the container found after a bring-up that
        # failed (extractor).
        expect(File.read(File.join(dir, 'stopped')).split).to eq(%w[python-id privacy-id])
        log = File.read(File.join(dir, 'monadic', 'log', 'network_check.log'))
        expect(log).to include('selenium: its container is not known; not stopped', 'privacy: could not be stopped',
                               'embeddings: the engine did not say whether it runs', 'extractor: its bring-up failed')
        expect(log).not_to include('python', 'qdrant')
      end
    end

    it 'is looked for before and after each place the services are brought up' do
      start = script[/^start_docker_compose\(\) \{.*?^\}$/m]
      before = start.index('if ! keep_inner_services_apart move; then')
      up = start.index('${ALL_PROFILES_UP} -p \"monadic-chat\" up -d')
      after = start.index('if ! keep_inner_services_apart check; then')

      expect([before, up, after]).to all(be_a(Integer))
      expect(before).to be < up
      expect(start[before, 130]).to match(/report_inner_services_left\n\s*return 1/)
      expect(after).to be > start.index('if ! ruby_container_running; then')
      # Each bring-up in the start is followed by a check that stops the
      # services and ends the start when it fails.
      expect(start.scan(/up -d"/).size).to eq(2)
      expect(start.scan(/if ! keep_inner_services_apart check; then\n\s*refuse_start_for_networks\n\s*return 1/).size).to eq(2)
      expect(function.call('refuse_start_for_networks')).to match(/stop_docker_compose.*report_inner_services_left/m)
      # Also when the server itself did not come up.
      expect(start).to match(/if ! ruby_container_running; then\n.*\n\s*keep_inner_services_apart check \|\| stop_docker_compose/)

      one = script[/^ensure-service\)\n.*?^  ;;$/m]
      first = one.index('if ! keep_inner_services_apart move "${SERVICE_NAME}"; then')
      expect(first).to be < one.index('case "$SERVICE_NAME" in')
      expect(one.index('if ! keep_inner_services_apart check; then')).to be > one.index('esac')
      expect(one.scan(/echo "NETWORKS_NOT_APART"\n\s*exit 1/).size).to eq(2)
      # What this call started is stopped when the check after it fails.
      expect(one).not_to match(/ up -d /)
      expect(one.scan(/^\s*bring_up_one (\w+)$/).flatten.uniq).to contain_exactly('python', 'selenium', *inner)
      expect(one).to match(/if ! keep_inner_services_apart check; then\n\s*stop_started_here\n/)

      expect(script).to match(/up -d"\n\s*if after_bring_up \$\?; then\n/)
      expect(script).to include("start_docker_compose silent || return 1\n")
    end
  end
end

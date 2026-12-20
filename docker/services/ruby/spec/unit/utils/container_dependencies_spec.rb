# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/container_dependencies"
require "open3"
require "tmpdir"

RSpec.describe Monadic::Utils::ContainerDependencies do
  describe ".required_services" do
    context "apps with no app-specific extras" do
      it "still returns the base services (qdrant + embeddings)" do
        # Help system depends on these, so they are always required.
        settings = { "app_name" => "Chat", "group" => "OpenAI" }
        expect(described_class.required_services(settings))
          .to eq(Set.new([:qdrant, :embeddings]))
      end

      it "returns base services for translate app" do
        settings = { "app_name" => "Translate", "group" => "Claude" }
        expect(described_class.required_services(settings))
          .to include(:qdrant, :embeddings)
      end

      it "returns base services for image_generator app" do
        settings = { "app_name" => "Image Generator", "group" => "OpenAI" }
        expect(described_class.required_services(settings))
          .to include(:qdrant, :embeddings)
      end
    end

    context "apps that need Python container" do
      it "detects python need from imported_tool_groups with python_execution" do
        settings = {
          "app_name" => "Code Interpreter",
          "imported_tool_groups" => [{ "name" => :python_execution, "visibility" => "always" }]
        }
        result = described_class.required_services(settings)
        expect(result).to include(:python)
      end

      it "detects python need from imported_tool_groups with parallel_python_execution" do
        settings = {
          "app_name" => "Code Interpreter",
          "imported_tool_groups" => [
            { "name" => :python_execution, "visibility" => "always" },
            { "name" => :parallel_python_execution, "visibility" => "always" }
          ]
        }
        result = described_class.required_services(settings)
        expect(result).to include(:python)
      end

      it "detects python need from jupyter flag" do
        settings = { "app_name" => "Jupyter Notebook", "jupyter" => true }
        result = described_class.required_services(settings)
        expect(result).to include(:python)
      end

      it "detects python need from jupyter_operations tool group" do
        settings = {
          "app_name" => "Jupyter Notebook",
          "imported_tool_groups" => [{ "name" => :jupyter_operations, "visibility" => "always" }]
        }
        result = described_class.required_services(settings)
        expect(result).to include(:python)
      end
    end

    context "apps that need Selenium container" do
      it "detects selenium need from a tool that runs a browser, in any provider's shape" do
        [
          [{ "type" => "function", "function" => { "name" => "debug_application" } }],
          [{ "name" => "debug_application", "input_schema" => {} }],
          { "function_declarations" => [{ "name" => "debug_application" }] }
        ].each do |tools|
          result = described_class.required_services({ "app_name" => "AutoForge", "tools" => tools })
          expect(result).to include(:selenium, :python, :qdrant, :embeddings) # Selenium always requires Python
        end
      end

      it "does not start Selenium for the browser on the work screen, which starts it when it opens a page" do
        settings = {
          "app_name" => "Research Assistant",
          "tools" => [{ "name" => "fetch_web_content" }],
          "imported_tool_groups" => [
            { "name" => :python_execution, "visibility" => "always" },
            { "name" => :browser, "visibility" => "always" }
          ]
        }
        result = described_class.required_services(settings)
        expect(result).to include(:python)
        expect(result).not_to include(:selenium)
      end
    end

    context "symbol vs string key handling" do
      it "works with symbol keys" do
        settings = { jupyter: true, app_name: "Jupyter Notebook" }
        result = described_class.required_services(settings)
        expect(result).to include(:python)
      end

      it "works with string keys" do
        settings = { "jupyter" => true, "app_name" => "Jupyter Notebook" }
        result = described_class.required_services(settings)
        expect(result).to include(:python)
      end
    end
  end

  describe ".ensure_services_for_app" do
    it "ensures base services even when no app extras are needed" do
      settings = { "app_name" => "Chat" }
      allow(described_class).to receive(:container_running?).and_return(false)
      allow(described_class).to receive(:start_service).and_return(:started)

      result = described_class.ensure_services_for_app(settings)
      expect(result[:started]).to include(:qdrant, :embeddings)
      expect(result[:failed]).to eq([])
    end

    it "returns list of services that were ensured" do
      settings = {
        "app_name" => "Code Interpreter",
        "imported_tool_groups" => [{ "name" => :python_execution, "visibility" => "always" }]
      }
      allow(described_class).to receive(:container_running?).and_return(false)
      allow(described_class).to receive(:start_service).and_return(:started)

      result = described_class.ensure_services_for_app(settings)
      expect(result[:started]).to include(:python, :qdrant, :embeddings)
    end

    it "skips services that are already running" do
      settings = {
        "app_name" => "Code Interpreter",
        "imported_tool_groups" => [{ "name" => :python_execution, "visibility" => "always" }]
      }
      allow(described_class).to receive(:container_running?).and_return(true)
      allow(described_class).to receive(:start_service) # stub to verify not called

      result = described_class.ensure_services_for_app(settings)
      expect(result).to eq({ started: [], failed: [] })
      expect(described_class).not_to have_received(:start_service)
    end

    it "starts both Python and Selenium for an app with a tool that runs a browser" do
      settings = {
        "app_name" => "AutoForge",
        "tools" => [{ "name" => "debug_application" }]
      }
      allow(described_class).to receive(:container_running?).and_return(false)
      allow(described_class).to receive(:start_service).and_return(:started)

      result = described_class.ensure_services_for_app(settings)
      expect(result[:started]).to include(:python, :selenium)
    end

    it "reports failed services in :failed instead of dropping them silently" do
      settings = {
        "app_name" => "Code Interpreter",
        "imported_tool_groups" => [{ "name" => :python_execution, "visibility" => "always" }]
      }
      allow(described_class).to receive(:container_running?).and_return(false)
      allow(described_class).to receive(:start_service) do |service|
        service == :python ? :not_built : :started
      end

      result = described_class.ensure_services_for_app(settings)
      expect(result[:failed]).to eq([:python])
      expect(result[:started]).to include(:qdrant, :embeddings)
    end

    it "treats disabled services as neither started nor failed" do
      settings = {
        "app_name" => "Code Interpreter",
        "imported_tool_groups" => [{ "name" => :python_execution, "visibility" => "always" }]
      }
      allow(described_class).to receive(:container_running?).and_return(false)
      allow(described_class).to receive(:start_service) do |service|
        service == :python ? :disabled : :started
      end

      result = described_class.ensure_services_for_app(settings)
      expect(result[:started]).not_to include(:python)
      expect(result[:failed]).not_to include(:python)
    end
  end

  # Every ensure-service outcome must be handled explicitly. The original
  # extractor bug (beta.16) survived because non-matching statuses fell
  # through to a broken `docker compose` fallback and the result was
  # discarded — a dependency container could fail to start with zero trace.
  describe ".start_service status handling" do
    before do
      allow(described_class).to receive(:find_monadic_sh).and_return("/fake/monadic.sh")
      allow(Monadic::Utils::DegradationNotifier).to receive(:report)
    end

    def stub_ensure_service_output(output)
      allow(described_class).to receive(:start_output).and_return(output.strip)
    end

    it "returns :started when STARTED and the container is verifiably up" do
      stub_ensure_service_output("STARTED\n")
      allow(described_class).to receive(:container_running?).with(:python).and_return(true)
      expect(described_class.start_service(:python)).to eq(:started)
      expect(Monadic::Utils::DegradationNotifier).not_to have_received(:report)
    end

    it "returns :failed and reports when STARTED but the container is not up" do
      stub_ensure_service_output("STARTED\n")
      allow(described_class).to receive(:container_running?).with(:python).and_return(false)
      expect(described_class.start_service(:python)).to eq(:failed)
      expect(Monadic::Utils::DegradationNotifier).to have_received(:report)
        .with(hash_including(component: "container:python", severity: :error))
    end

    it "returns :already_running without reporting" do
      stub_ensure_service_output("ALREADY_RUNNING")
      expect(described_class.start_service(:selenium)).to eq(:already_running)
      expect(Monadic::Utils::DegradationNotifier).not_to have_received(:report)
    end

    it "returns :failed and reports when the networks could not be confirmed, also after another answer" do
      ["NETWORKS_NOT_APART", "ALREADY_RUNNING\nNETWORKS_NOT_APART"].each do |answer|
        stub_ensure_service_output(answer)
        allow(described_class).to receive(:container_running?).and_return(true)
        expect(described_class.start_service(:qdrant)).to eq(:failed), answer
      end
      expect(Monadic::Utils::DegradationNotifier).to have_received(:report)
        .with(hash_including(component: "container:qdrant", severity: :error)).twice
    end

    it "returns :disabled for *_DISABLED without reporting (user opt-out is not a failure)" do
      stub_ensure_service_output("PRIVACY_DISABLED")
      expect(described_class.start_service(:privacy)).to eq(:disabled)
      expect(Monadic::Utils::DegradationNotifier).not_to have_received(:report)
    end

    it "returns :not_built and reports for *_NOT_BUILT" do
      stub_ensure_service_output("EMBEDDINGS_NOT_BUILT")
      expect(described_class.start_service(:embeddings)).to eq(:not_built)
      expect(Monadic::Utils::DegradationNotifier).to have_received(:report)
        .with(hash_including(component: "container:embeddings", severity: :error))
    end

    it "returns :failed and reports for unrecognized output" do
      stub_ensure_service_output("something unexpected")
      expect(described_class.start_service(:python)).to eq(:failed)
      expect(Monadic::Utils::DegradationNotifier).to have_received(:report)
        .with(hash_including(component: "container:python"))
    end

    it "returns :failed and reports for empty output" do
      stub_ensure_service_output("")
      expect(described_class.start_service(:python)).to eq(:failed)
      expect(Monadic::Utils::DegradationNotifier).to have_received(:report)
    end

    context "without monadic.sh (inside the Ruby container)" do
      before { allow(described_class).to receive(:find_monadic_sh).and_return(nil) }

      it "starts a container that exists and is stopped" do
        allow(described_class).to receive(:container_running?).with(:python).and_return(false, true)
        expect(described_class).to receive(:system)
          .with("docker", "start", "monadic-chat-python-container", out: File::NULL, err: File::NULL)
        expect(described_class.start_service(:python)).to eq(:started)
        expect(Monadic::Utils::DegradationNotifier).not_to have_received(:report)
      end

      it "starts a stopped inner service only when the engine has it on the core network alone" do
        answers = {
          "monadic-chat_monadic-chat-core-network\n" => :started,
          "monadic-chat_monadic-chat-network\n" => :failed,
          "monadic-chat_monadic-chat-core-network\nmonadic-chat_monadic-chat-network\n" => :failed,
          "" => :failed
        }
        answers.each do |networks, outcome|
          allow(described_class).to receive(:container_running?).with(:qdrant).and_return(false, true)
          allow(Open3).to receive(:capture2).with("docker", "inspect", any_args)
            .and_return([networks, instance_double(Process::Status, success?: true)])
          allow(described_class).to receive(:system)
          expect(described_class.start_service(:qdrant)).to eq(outcome), networks.inspect
        end
        expect(described_class).to have_received(:system).once
      end

      it "does not start a stopped inner service when the engine does not say where it is" do
        allow(described_class).to receive(:container_running?).with(:embeddings).and_return(false)
        allow(Open3).to receive(:capture2).with("docker", "inspect", any_args)
          .and_return(["monadic-chat_monadic-chat-core-network\n", instance_double(Process::Status, success?: false)])
        expect(described_class).not_to receive(:system)
        expect(described_class.start_service(:embeddings)).to eq(:failed)
        expect(Monadic::Utils::DegradationNotifier).to have_received(:report)
          .with(hash_including(component: "container:embeddings", severity: :error))
      end

      it "does not start a stopped inner service when the engine cannot be asked" do
        allow(described_class).to receive(:container_running?).with(:qdrant).and_return(false)
        allow(Open3).to receive(:capture2).with("docker", "inspect", any_args).and_raise(Errno::ENOENT)
        expect(described_class).not_to receive(:system)
        expect(described_class.start_service(:qdrant)).to eq(:failed)
      end

      it "leaves a running container as it is" do
        allow(described_class).to receive(:container_running?).with(:python).and_return(true)
        expect(described_class).not_to receive(:system)
        expect(described_class.start_service(:python)).to eq(:already_running)
      end

      it "returns :failed and reports when the container does not come up" do
        allow(described_class).to receive(:container_running?).with(:python).and_return(false)
        allow(described_class).to receive(:system)
        expect(described_class.start_service(:python)).to eq(:failed)
        expect(Monadic::Utils::DegradationNotifier).to have_received(:report)
          .with(hash_including(component: "container:python", severity: :error))
      end

      it "does not start the privacy container the user turned off" do
        stub_const("CONFIG", { "PRIVACY_FILTER" => "false" })
        expect(described_class).not_to receive(:system)
        expect(described_class.start_service(:privacy)).to eq(:disabled)
      end
    end

    it "returns :failed for unknown services" do
      expect(described_class.start_service(:bogus)).to eq(:failed)
    end
  end

  describe ".container_running? status check" do
    around do |example|
      path = ENV.fetch("PATH")
      Dir.mktmpdir do |dir|
        @docker = File.join(dir, "docker")
        @pidfile = File.join(dir, "pid")
        ENV["PATH"] = "#{dir}#{File::PATH_SEPARATOR}#{path}"
        example.run
      ensure
        ENV["PATH"] = path
      end
    end

    def docker_ps(script)
      File.write(@docker, <<~SH)
        #!/bin/sh
        [ "$1" = ps ] || exit 1
        #{script}
      SH
      File.chmod(0o700, @docker)
    end

    it "distinguishes a match, an empty list and a failed query" do
      docker_ps("echo monadic-chat-python-container")
      expect(described_class.container_running?(:python)).to be(true)
      docker_ps("exit 0")
      expect(described_class.container_running?(:python)).to be(false)
      docker_ps("exit 1")
      expect(described_class.container_running?(:python)).to be_nil
    end

    it "does not take another container whose name contains the name for it" do
      docker_ps("echo monadic-chat-python-container-old")
      expect(described_class.container_running?(:python)).to be(false)
    end

    ["open", "closed"].each do |pipe|
      it "bounds the wait and reaps the process with stdout #{pipe}" do
        stub_const("Monadic::Utils::ContainerDependencies::PS_TIMEOUT", 0.3)
        docker_ps(<<~SH)
          trap '' TERM
          echo $$ > "#{@pidfile}"
          echo monadic-chat-python-container
          #{'exec 1>&-' if pipe == "closed"}
          exec sleep 60
        SH
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        expect { expect(described_class.container_running?(:python)).to be_nil }
          .to output("[container-deps] docker_ps_timeout\n").to_stderr
        expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 20
        pid = Integer(File.read(@pidfile))
        expect { Process.kill(0, pid) }.to raise_error(Errno::ESRCH)
        expect { Process.waitpid(pid, Process::WNOHANG) }.to raise_error(Errno::ECHILD)
      end
    end

    it "does not schedule a start after a timed out status check" do
      allow(described_class).to receive(:required_services).and_return(Set[:python])
      expect(described_class).to receive(:container_running?).once.and_return(nil)
      expect(described_class).not_to receive(:start_service)
      expect(described_class.ensure_services_for_app({})).to eq(started: [], failed: [:python])
      expect(described_class.starting?(:python)).to be(false)
    end

    it "does not start an existing container after a timed out status check" do
      allow(described_class).to receive(:find_monadic_sh).and_return(nil)
      expect(described_class).to receive(:container_running?).once.and_return(nil)
      expect(described_class).not_to receive(:system)
      expect(described_class.start_service(:python)).to eq(:failed)
    end

    it "does not retry or report a stopped container after docker start when verification times out" do
      allow(described_class).to receive(:find_monadic_sh).and_return(nil)
      expect(described_class).to receive(:container_running?).twice.and_return(false, nil)
      expect(described_class).to receive(:system).once
      expect(Monadic::Utils::DegradationNotifier).not_to receive(:report)
      expect(described_class.start_service(:python)).to eq(:failed)
    end

    it "does not report a stopped container when the status check after start times out" do
      allow(described_class).to receive(:find_monadic_sh).and_return("monadic.sh")
      expect(described_class).to receive(:start_output).once.and_return("STARTED")
      expect(described_class).to receive(:container_running?).once.and_return(nil)
      expect(Monadic::Utils::DegradationNotifier).not_to receive(:report)
      expect(described_class.start_service(:python)).to eq(:failed)
    end
  end

  describe ".service_to_compose_name" do
    it "maps :python to compose service name" do
      expect(described_class.service_to_compose_name(:python)).to eq("python_service")
    end

    it "maps :selenium to compose service name" do
      expect(described_class.service_to_compose_name(:selenium)).to eq("selenium_service")
    end

    it "maps :qdrant to compose service name" do
      expect(described_class.service_to_compose_name(:qdrant)).to eq("qdrant_service")
    end

    it "maps :embeddings to compose service name" do
      expect(described_class.service_to_compose_name(:embeddings)).to eq("embeddings_service")
    end

    it "returns nil for unknown service" do
      expect(described_class.service_to_compose_name(:unknown)).to be_nil
    end
  end

  describe ".service_to_container_name" do
    it "maps :python to container name" do
      expect(described_class.service_to_container_name(:python)).to eq("monadic-chat-python-container")
    end

    it "maps :selenium to container name" do
      expect(described_class.service_to_container_name(:selenium)).to eq("monadic-chat-selenium-container")
    end

    it "maps :qdrant to container name" do
      expect(described_class.service_to_container_name(:qdrant)).to eq("monadic-chat-qdrant-container")
    end

    it "maps :embeddings to container name" do
      expect(described_class.service_to_container_name(:embeddings)).to eq("monadic-chat-embeddings-container")
    end
  end

  # A start command (a compose pull, for one) runs in a process group of its
  # own: it is stopped with what it started when the thread waiting for it
  # is killed, as it is when the process that started it ends.
  describe ".start_output" do
    around do |example|
      Dir.mktmpdir("start-output") do |dir|
        @dir = dir
        @script = File.join(dir, "start.sh")
        File.write(@script, "sleep 30 &\necho \"$$ $!\" > \"$1\"\nwait\n")
        example.run
      end
    end

    def pids_in(file)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
      until File.size?(file)
        raise "the start command did not run" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05
      end
      File.read(file).split.map(&:to_i)
    end

    def left(pids, wait: 3.0)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + wait
      loop do
        alive = pids.select do |pid|
          Process.kill(0, pid)
          true
        rescue Errno::ESRCH
          false
        end
        return alive if alive.empty? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05
      end
    end

    it "returns what the command printed" do
      expect(described_class.start_output("echo", " STARTED ")).to eq("STARTED")
    end

    it "stops the command and what it started when the waiting thread is killed" do
      pidfile = File.join(@dir, "pids")
      thread = Thread.new { described_class.start_output("bash", @script, pidfile) }
      pids = pids_in(pidfile)
      thread.kill.join(5)
      expect(left(pids)).to be_empty
    end

    it "stops the command and what it started when the process ends" do
      pidfile = File.join(@dir, "pids")
      lib = File.expand_path("../../../lib/monadic/utils/container_dependencies", __dir__)
      program = <<~RUBY
        require #{lib.dump}
        deps = Monadic::Utils::ContainerDependencies
        Thread.new { deps.start_output("bash", #{@script.dump}, #{pidfile.dump}) }
        sleep 0.05 until File.size?(#{pidfile.dump})
        exit 0
      RUBY
      _out, status = Open3.capture2(RbConfig.ruby, "-e", program, err: File::NULL)
      expect(status.success?).to be(true)
      expect(left(pids_in(pidfile))).to be_empty
    end
  end

  # Regression: path resolution for monadic.sh in dev layout (2026-04).
  # Prior to the fix, the candidate paths in find_monadic_sh resolved to
  # `docker/services/monadic.sh` and `docker/docker/monadic.sh` — neither
  # file exists. As a result, on-demand container startup fell through to
  # the `docker compose` fallback which also failed in packaged environments,
  # and the Python container never auto-started when the user selected
  # Code Interpreter / Jupyter Notebook apps.
  describe ".find_monadic_sh" do
    it "resolves to the real docker/monadic.sh in the dev repository" do
      found = described_class.find_monadic_sh
      expect(found).not_to be_nil,
        "find_monadic_sh returned nil — monadic.sh cannot be located from container_dependencies.rb"
      expect(File.exist?(found)).to be true
      expect(File.basename(found)).to eq("monadic.sh")
    end

    it "finds a file whose parent directory is `docker`" do
      # Sanity: the found file must live under the project's `docker/` folder,
      # not a spurious `docker/docker/` or similar doubled path.
      found = described_class.find_monadic_sh
      expect(File.basename(File.dirname(found))).to eq("docker")
    end
  end

  # ensure_services_async is the fire-and-forget wrapper called by three
  # call sites: UPDATE_PARAMS (handle_ws_update_params), LOAD reconnect
  # (handle_load_message), and the legacy bookmark route (monadic.rb).
  # These tests lock down the contract so drift between call sites can't
  # reintroduce the "wire is there but never fires" class of bug.
  describe ".ensure_services_async" do
    before do
      # The rescue path reports through DegradationNotifier, which writes to
      # the real ~/monadic/log/degradation.log and broadcasts to any live
      # WebSocket — stub it so test-injected failures never leave artifacts
      # on the developer's machine.
      allow(Monadic::Utils::DegradationNotifier).to receive(:report)
      # APPS is the global module-level registry of apps. Stub it here so the
      # helper's lookup path is exercised without loading the full app set.
      code_interpreter_settings = {
        imported_tool_groups: [{ name: :python_execution, visibility: "always" }]
      }
      stub_const("APPS", {
        "CodeInterpreterOpenAI" => Struct.new(:settings).new(code_interpreter_settings)
      })
      # Avoid actually starting containers during the test.
      allow(described_class).to receive(:ensure_services_for_app)
        .and_return({ started: [], failed: [] })
      # Run the spawned thread inline so expectations are synchronous.
      allow(Thread).to receive(:new) { |&blk| blk.call; Thread.current }
    end

    it "returns true and calls ensure_services_for_app when app exists" do
      expect(described_class).to receive(:ensure_services_for_app)
        .with(hash_including(imported_tool_groups: an_instance_of(Array)))
      result = described_class.ensure_services_async("CodeInterpreterOpenAI", reason: "test")
      expect(result).to be true
    end

    it "returns false and does nothing when app_name is nil" do
      expect(described_class).not_to receive(:ensure_services_for_app)
      expect(described_class.ensure_services_async(nil)).to be false
    end

    it "returns false and does nothing when app_name is empty string" do
      expect(described_class).not_to receive(:ensure_services_for_app)
      expect(described_class.ensure_services_async("")).to be false
      expect(described_class.ensure_services_async("   ")).to be false
    end

    it "returns false when the app is not in APPS" do
      expect(described_class).not_to receive(:ensure_services_for_app)
      expect(described_class.ensure_services_async("NonexistentApp")).to be false
    end

    it "swallows errors from ensure_services_for_app without raising" do
      allow(described_class).to receive(:ensure_services_for_app).and_raise("boom")
      expect {
        described_class.ensure_services_async("CodeInterpreterOpenAI", reason: "test-fail")
      }.not_to raise_error
    end
  end
end

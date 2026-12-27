# frozen_string_literal: true

require 'open3'
require_relative '../shell'
require_relative 'degradation_notifier'

# Determines which Docker containers an app requires based on its MDSL settings.
# Used for on-demand container startup: only start containers that the selected
# app actually needs, rather than starting all containers at boot.

module Monadic
  module Utils
    module ContainerDependencies
      # Tool groups that indicate Python container dependency
      PYTHON_TOOL_GROUPS = %i[
        python_execution
        parallel_python_execution
        notebooks
        jupyter_operations
      ].freeze

      # Tools of an app's own that run a browser in the Selenium container
      # (AutoForge's debug_application)
      SELENIUM_TOOLS = %w[
        debug_application
      ].freeze

      # Compose service names for each logical service
      COMPOSE_SERVICES = {
        python: "python_service",
        selenium: "selenium_service",
        qdrant: "qdrant_service",
        embeddings: "embeddings_service",
        privacy: "privacy_service"
      }.freeze

      # Docker container names for each logical service
      CONTAINER_NAMES = {
        python: "monadic-chat-python-container",
        selenium: "monadic-chat-selenium-container",
        qdrant: "monadic-chat-qdrant-container",
        embeddings: "monadic-chat-embeddings-container",
        privacy: "monadic-chat-privacy-container"
      }.freeze

      # Services that ask no credential. Each is on the core network only
      # (services/compose.yml), which the containers that run code or a
      # browser for the model are not on.
      INNER_SERVICES = %i[qdrant embeddings privacy extractor].freeze
      CORE_NETWORK = "monadic-chat-core-network"

      # Always-on services. The Help system + PDF KB rely on Qdrant (storage)
      # and the embeddings_service (e5-base inference), so we treat them as
      # base dependencies rather than per-app extras. Listed here so callers
      # can request the baseline without inspecting every app's settings.
      BASE_SERVICES = %i[qdrant embeddings].freeze

      # Services whose start was asked for and has not finished (for what
      # waits on a service that may still be coming up).
      @starting = {}
      @starting_lock = Mutex.new

      # Seconds to read docker ps and wait for it to exit.
      PS_TIMEOUT = 3
      PYTHON_UNAVAILABLE = "❌ The Python container status could not be checked."

      # Seconds a stopped start command is given to end before it is killed.
      START_STOP_GRACE = 1.0

      module_function

      # Asked for and not finished: waiting its turn in a start that has
      # been scheduled, or being started now. Counted, so a start scheduled
      # twice is still seen until both have handled it.
      def starting?(service)
        @starting_lock.synchronize { @starting.fetch(service, 0).positive? }
      end

      def mark_starting(services, on)
        @starting_lock.synchronize do
          Array(services).each do |service|
            count = @starting.fetch(service, 0) + (on ? 1 : -1)
            count.positive? ? @starting[service] = count : @starting.delete(service)
          end
        end
      end

      # Determine which extra services an app requires.
      # Returns a Set of symbols. Base services (qdrant + embeddings) are
      # always included so the Help system works regardless of app choice.
      def required_services(settings)
        services = Set.new(BASE_SERVICES)

        # Normalize key access (support both symbol and string keys)
        get = ->(key) { settings[key.to_sym].nil? ? settings[key.to_s] : settings[key.to_sym] }

        # Check imported tool groups
        tool_groups = get.call(:imported_tool_groups) || []
        group_names = tool_groups.map { |g| (g[:name] || g["name"]).to_sym }

        # Python: needed for code execution, Jupyter, data analysis
        if group_names.any? { |name| PYTHON_TOOL_GROUPS.include?(name) }
          services << :python
        end

        # Python: also needed if jupyter flag is set
        if get.call(:jupyter)
          services << :python
        end

        # Selenium: needed for a tool that runs a browser (always implies Python too)
        if tool_names(get.call(:tools)).any? { |name| SELENIUM_TOOLS.include?(name) }
          services << :selenium
          services << :python # Selenium operations run through Python
        end

        services
      end

      # The names of an app's tools (settings[:tools], in any provider's shape).
      def tool_names(tools)
        MonadicDSL.tool_entries(tools).filter_map { |tool| MonadicDSL.tool_name_of(tool) }
      end

      # Ensure all required services for an app are running.
      # Returns a Hash with two keys:
      #   :started — services newly started by this call
      #   :failed  — services the app needs but which could not be started
      #              (status unknown, image missing, start error).
      # Services already running or explicitly disabled by the user appear
      # in neither list.
      def ensure_services_for_app(settings)
        needed = required_services(settings)
        result = { started: [], failed: [] }

        # Each service is marked as starting until its turn is over (once
        # each: what is left unhandled is unmarked at the end).
        remaining = needed.dup
        mark_starting(remaining, true)
        needed.each do |service|
          running = container_running?(service)
          next if running
          if running.nil?
            result[:failed] << service
            next
          end

          case start_service(service)
          when :started
            result[:started] << service
          when :not_built, :failed
            result[:failed] << service
          end
          # :already_running and :disabled require no action
        ensure
          # Taken off the list and unmarked together (not split by a kill).
          Thread.handle_interrupt(Object => :never) do
            mark_starting(service, false) if remaining.delete(service)
          end
        end
        result
      ensure
        mark_starting(remaining, false) if remaining
      end

      # Fire-and-forget background trigger to ensure containers for a given
      # app name. Looks up APPS[app_name], schedules a background thread to
      # run ensure_services_for_app, and swallows errors after logging them.
      #
      # Used by callers that want to kick off startup without waiting (WebSocket
      # UPDATE_PARAMS, LOAD, and legacy HTTP redirect). Centralising the
      # Thread.new + rescue + log pattern here keeps those call sites in sync
      # and avoids per-site drift in error handling.
      #
      # @param app_name [String, nil] app_name key into APPS
      # @param reason [String] short tag for log messages
      # @return [Boolean] true if a thread was scheduled, false otherwise
      def ensure_services_async(app_name, reason: "trigger")
        return false if app_name.nil? || app_name.to_s.strip.empty?
        return false unless defined?(APPS) && APPS[app_name]

        target_settings = APPS[app_name].settings
        # Seen as starting from now, not only once its turn comes.
        scheduled = required_services(target_settings)
        mark_starting(scheduled, true)
        begin
          start_thread(scheduled, target_settings, reason)
        rescue ThreadError
          mark_starting(scheduled, false) # the start never began
          raise
        end
        true
      end

      # Start one service in the background; it is seen as starting from now.
      def start_service_async(service, reason: "trigger")
        mark_starting([service], true)
        begin
          Thread.new do
            start_service(service)
          rescue StandardError => e
            DegradationNotifier.report(
              component: "container-deps",
              message: "background container startup failed (#{reason}): #{e.message}",
              severity: :error
            )
          ensure
            mark_starting([service], false)
          end
        rescue ThreadError
          mark_starting([service], false)
          raise
        end
      end

      def start_thread(scheduled, target_settings, reason)
        Thread.new do
          ensure_services_for_app(target_settings)
        rescue StandardError => e
          # Infrastructure degradation must be visible without EXTRA_LOGGING:
          # if this thread dies, dependency containers were never ensured and
          # the selected app will misbehave with no other trace.
          DegradationNotifier.report(
            component: "container-deps",
            message: "background container startup failed (#{reason}): #{e.message}",
            severity: :error
          )
        ensure
          mark_starting(scheduled, false)
        end
      end

      # nil when Docker cannot answer: only false is a reason to start a container.
      def container_running?(service)
        container_name = CONTAINER_NAMES[service]
        return false unless container_name

        argv = ["docker", "ps", "--format", "{{.Names}}", "--filter", "name=#{container_name}"]
        output, _err, status = Monadic::Shell.run(argv: argv, timeout: PS_TIMEOUT, log: false)
        status.success? ? output.each_line(chomp: true).include?(container_name) : nil
      rescue SystemCallError
        nil
      rescue Monadic::Shell::TimedOut
        warn "[container-deps] docker_ps_timeout"
        nil
      end

      # Return the observed state, scheduling a start only if stopped.
      def python_ready?(reason:)
        running = container_running?(:python)
        start_service_async(:python, reason: reason) if running == false
        running
      end

      # What a start command (an argv, no shell) printed on stdout, stripped;
      # "" when it could not be run. It runs in a process group of its own,
      # stopped together with what it started (a compose pull, for one) when
      # the waiting thread is killed, as it is when this process ends.
      def start_output(*argv)
        Open3.popen2(*argv, err: File::NULL, pgroup: true) do |stdin, out, wait|
          stdin.close
          finished = false
          begin
            output = out.read
            wait.value
            finished = true
            output.strip
          ensure
            stop_group(wait.pid) unless finished
          end
        end
      rescue SystemCallError, IOError
        ""
      end

      # TERM to the group, then KILL when it is still there after the grace.
      def stop_group(pgid)
        Process.kill("TERM", -pgid)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + START_STOP_GRACE
        while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
          sleep 0.05
          Process.kill(0, -pgid)
        end
        Process.kill("KILL", -pgid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end

      # Start a service via `monadic.sh ensure-service`.
      #
      # Returns a status symbol; every ensure-service outcome is handled
      # explicitly so a failed dependency start can never pass silently
      # (the original extractor bug pattern). Failures are reported through
      # DegradationNotifier — always logged, surfaced once in the UI.
      #
      #   :started         — container came up (verified via docker ps)
      #   :already_running — nothing to do
      #   :disabled        — user opted out via flag (normal skip, no report)
      #   :not_built       — image missing / pull failed (reported)
      #   :failed          — anything else (reported)
      def start_service(service)
        service_name = service.to_s
        return :failed unless COMPOSE_SERVICES[service]

        monadic_sh = find_monadic_sh
        return start_existing_container(service) unless monadic_sh

        output = start_output("bash", monadic_sh, "ensure-service", service_name)

        case output
        when "STARTED"
          # ensure-service echoes STARTED without checking the `up -d` exit
          # status, so trust it only after the container is actually visible.
          running = container_running?(service)
          return :failed if running.nil?

          if running
            :started
          else
            DegradationNotifier.report(
              component: "container:#{service_name}",
              message: "container did not come up after start; dependent app features will be unavailable. Check ~/monadic/log/.",
              severity: :error
            )
            :failed
          end
        when "ALREADY_RUNNING"
          :already_running
        when /(\A|\n)NETWORKS_NOT_APART\z/
          report_networks_not_apart(service_name)
          :failed
        when /\A[A-Z]+_DISABLED\z/
          # User opted out (e.g. PRIVACY_FILTER=false): expected, not a failure.
          :disabled
        when /\A[A-Z]+_NOT_BUILT\z/
          DegradationNotifier.report(
            component: "container:#{service_name}",
            message: "container image is missing and could not be pulled; dependent app features will be unavailable. Check the network or rebuild via Actions menu.",
            severity: :error
          )
          :not_built
        else
          DegradationNotifier.report(
            component: "container:#{service_name}",
            message: "failed to start (ensure-service returned #{output.empty? ? 'no output' : output.inspect})",
            severity: :error
          )
          :failed
        end
      end

      # Whether the engine has the container on the core network and on no
      # other. False as well when the engine does not say.
      def on_core_network_only?(container_name)
        out, status = Open3.capture2(
          "docker", "inspect", "--format",
          "{{range $name, $_ := .NetworkSettings.Networks}}{{println $name}}{{end}}",
          container_name, err: File::NULL
        )
        names = out.split("\n").map(&:strip).reject(&:empty?)
        status.success? && names.size == 1 && names.first.match?(/(\A|[_-])#{Regexp.escape(CORE_NETWORK)}\z/)
      rescue SystemCallError
        false
      end

      def report_networks_not_apart(service_name)
        DegradationNotifier.report(
          component: "container:#{service_name}",
          message: "not started: the networks of the services could not be confirmed. " \
                   "Stop and start Monadic Chat to set them up again.",
          severity: :error
        )
      end

      # Without monadic.sh (inside the Ruby container): a container that
      # exists and is stopped is started as it is. One that was never
      # created cannot be made from here.
      def start_existing_container(service)
        return :disabled if service == :privacy && defined?(CONFIG) && CONFIG["PRIVACY_FILTER"].to_s == "false"
        running = container_running?(service)
        return :failed if running.nil?
        return :already_running if running

        name = CONTAINER_NAMES[service]
        if name && INNER_SERVICES.include?(service) && !on_core_network_only?(name)
          report_networks_not_apart(service.to_s)
          return :failed
        end
        system("docker", "start", name, out: File::NULL, err: File::NULL) if name
        running = container_running?(service)
        return :failed if running.nil?
        return :started if running

        DegradationNotifier.report(
          component: "container:#{service}",
          message: "container is not running and could not be started; dependent app features will be unavailable. " \
                   "Stop and start Monadic Chat to bring it up.",
          severity: :error
        )
        :failed
      end

      # Locate monadic.sh in dev or packaged app environments.
      #
      # This file lives at `docker/services/ruby/lib/monadic/utils/` (5 levels
      # deep under the `docker/` folder that also contains `monadic.sh`).
      # The canonical candidate goes 5 levels up (utils → monadic → lib → ruby
      # → services → docker) then appends `monadic.sh`. Extra candidates are
      # kept for packaged Electron environments where the Ruby files may be
      # laid out slightly differently.
      def find_monadic_sh
        base = File.dirname(__FILE__)
        candidates = [
          File.expand_path("../../../../../monadic.sh", base), # dev layout: docker/monadic.sh
          File.expand_path("../../../../monadic.sh", base),    # flattened layout (no services/)
          File.expand_path("../../../../../docker/monadic.sh", base),
          File.expand_path("../../../../docker/monadic.sh", base)
        ]
        candidates.find { |path| File.exist?(path) }
      end

      # Map logical service name to Docker Compose service name
      def service_to_compose_name(service)
        COMPOSE_SERVICES[service]
      end

      # Map logical service name to Docker container name
      def service_to_container_name(service)
        CONTAINER_NAMES[service]
      end
    end
  end
end

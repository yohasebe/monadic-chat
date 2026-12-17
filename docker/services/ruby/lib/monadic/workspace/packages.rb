# frozen_string_literal: true

require 'json'
require_relative 'folders'
require_relative '../utils/progressive_tool_manager'

module Monadic
  module Workspace
    # Only code run for a chat receives this environment. The image's
    # interpreters prepare it without loading anything in the chat.
    module Packages
      class Unavailable < StandardError; end

      APT = Mutex.new
      PROBE = Mutex.new
      PYTHON = '/usr/local/bin/python3'
      REINSTALL = 'The Python version or platform changed. Reinstall the Python packages needed in this chat.'
      REPAIRED = 'The Python environment was incomplete and was rebuilt. Reinstall the Python packages needed in this chat.'
      # How long a run waits for another installation in its chat.
      LOCK_WAIT = 120
      RETIRED_NAME = /\A[0-9a-f]{32}\z/
      module_function

      def check!(caller, tool)
        chat = caller&.chat_id
        session = caller&.session
        unless Ids.valid?(:chat, chat) && session && session[Chats::SESSION_KEY] == chat &&
               Chats.epoch(chat) == caller.epoch
          raise Unavailable, 'There is no chat folder for this request or the chat changed.'
        end

        policy = Utils::ProgressiveToolManager
        unless CodeRunConsent.allowable?(chat) && Utils::Privacy::Taint.allows?(session, :code_run) &&
               !policy.unallowed_run_tool_names(session).include?(tool) && (!caller.voice || CodeRunConsent.allowed?(chat))
          raise Unavailable, 'Running code is not allowed in this chat.'
        end
      end

      def with_env(caller, tool, packager: nil)
        check!(caller, tool)
        folder = Folders.ensure_for_chat!(caller.chat_id, app_name: OnlyTools.app_of(caller.session))
        raise Unavailable, 'The chat folder is missing.' unless folder[:status] == :ready

        # Lock the workspace, not the connection. Ordinary runs release
        # the lock before execution so parallel tasks can run together.
        run = lambda do |env, notice|
          check!(caller, tool)
          result = yield env
          notice && result.is_a?(String) ? "#{result}\n#{notice}" : result
        end
        prepared = locked(folder, caller, tool, packager) do |env, notice|
          return run.call(env, notice) if packager && packager != 'apt'
          if packager == 'apt'
            return APT.synchronize do
              run.call(env, notice)
            ensure
              PROBE.synchronize { @runtime = nil }
            end
          end
          [env, notice]
        end
        run.call(*prepared)
      rescue Folders::Unavailable, Ledger::Unreadable => e
        raise Unavailable, e.message
      end

      def locked(folder, caller, tool, packager)
        File.open(folder[:path], File::RDONLY | File::NOFOLLOW) do |dir|
          lock!(dir)
          check!(caller, tool)
          owner = Ledger.default.workspace(folder[:workspace_id])
          unless owner && owner[:chat_id] == caller.chat_id && owner[:relative_dir] == folder[:relative_dir] &&
                 Folders.real_path(folder[:relative_dir], :directory)
            raise Unavailable, 'The chat folder changed.'
          end
          info = runtime
          if packager == 'gem' && !info['ruby']
            raise Unavailable, 'Ruby and gem are not available in this Python container.'
          end
          yield(*prepare(folder, caller, tool, info))
        end
      rescue SystemCallError, Shell::TimedOut, JSON::ParserError => e
        raise Unavailable, "Cannot prepare the chat packages (#{e.class})."
      end

      # Code in the containers can hold this lock too, so the wait ends.
      def lock!(dir)
        limit = Process.clock_gettime(Process::CLOCK_MONOTONIC) + LOCK_WAIT
        until dir.flock(File::LOCK_EX | File::LOCK_NB)
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= limit
            raise Unavailable, 'Another installation in this chat has not finished. Try again later.'
          end

          sleep 0.05
        end
      end

      # An image ID identifies the installed interpreters and their
      # defaults. Read them once per image, never from the host's ENV.
      INFO = <<~'PY'
        import hashlib, json, os, platform, subprocess, sys, sysconfig
        ruby = None
        if all(os.access('/usr/bin/' + exe, os.X_OK) for exe in ('ruby', 'gem')):
            probe = subprocess.run(['/usr/bin/ruby', '-rjson', '-e',
                'puts JSON.generate([RUBY_VERSION, RUBY_PLATFORM, Gem.path])'], capture_output=True, text=True)
            if probe.returncode == 0:
                ruby = json.loads(probe.stdout)
        with open(sys.executable, 'rb') as exe:
            binary = hashlib.file_digest(exe, 'sha256').hexdigest()
        print(json.dumps(dict(python=sys.version, binary=binary, abi=sysconfig.get_config_var('SOABI'),
                              cpu=platform.machine(), path=os.environ['PATH'], ruby=ruby)))
      PY

      def runtime
        id, _, status = Shell.run(argv: ['docker', 'inspect', '--format', '{{.Image}}', Shell::CONTAINERS[:python]],
                                  timeout: 10, log: false)
        id = id.strip
        raise Unavailable, 'Cannot identify the Python image.' unless status.success? && !id.empty?

        PROBE.synchronize do
          return @runtime if @runtime && @image == id

          @runtime = JSON.parse(python(INFO))
          @image = id
          @runtime
        end
      end

      def python(script, *args)
        out, err, status = Shell.exec(container: :python, argv: [PYTHON, '-I', '-S', '-', *args],
                                      stdin: script, workdir: '/', timeout: 120, log: false)
        raise Unavailable, "Cannot prepare chat packages: #{Utils::SecretRedactor.redact(err.lines.last.to_s.strip)}" unless status.success?

        out
      end

      # The marker belongs to the final absolute path (venv scripts use
      # it in their shebang). A compatible refresh replaces the copied
      # interpreters atomically, even when an old one is still running.
      CREATE = <<~'PY'
        import os, pathlib, secrets, shutil, subprocess, sys
        root = pathlib.Path(sys.argv[1])
        owner, signature, action = sys.argv[2:]
        if root.resolve() != root:
            sys.exit("The package folder must not be a link.")
        identity = root / "owner"
        ready = root / "ready"
        if not root.exists():
            root.mkdir()
        if root.name not in (p.name for p in root.parent.iterdir()):
            sys.exit("The spelling of the package folder differs.")
        py = root / "py"
        retired = root / "retired"
        shared = [root / "gems", root / "npm"]

        # A record is written whole or not at all.
        def record(path, text):
            tmp = root / (".record-" + secrets.token_hex(8))
            with tmp.open("x") as f:
                f.write(text)
            tmp.replace(path)

        if not any(os.path.lexists(p) for p in [identity, ready, py, retired, *shared]):
            record(identity, owner)
        if identity.is_symlink() or not identity.is_file() or identity.stat().st_size != len(owner) or identity.read_text() != owner:
            sys.exit("The package folder does not belong to this workspace.")
        if any(p.is_symlink() for p in [ready, py, retired, *shared]):
            sys.exit("The package environment contains a replaced link.")
        for directory in shared:
            directory.mkdir(exist_ok=True)
        if action == "refresh":
            # venv --upgrade can leave existing python and python3 aliases
            # untouched. Refresh each copy without importing site-packages.
            if (py / "bin").is_symlink() or (py / "pyvenv.cfg").is_symlink():
                sys.exit("The Python environment contains a replaced link.")
            for name in ("python", "python3", f"python{sys.version_info.major}.{sys.version_info.minor}"):
                target = py / "bin" / name
                tmp = target.with_name(".refresh-" + secrets.token_hex(8))
                with open(sys.executable, "rb") as src, tmp.open("xb") as dest:
                    shutil.copyfileobj(src, dest)
                    os.fchmod(dest.fileno(), 0o755)
                tmp.replace(target)
            cfg = py / "pyvenv.cfg"
            lines = cfg.read_text().splitlines()
            version = ".".join(map(str, sys.version_info[:3]))
            lines = ["version = " + version if line.startswith("version = ") else line for line in lines]
            tmp = py / (".cfg-" + secrets.token_hex(8))
            with tmp.open("x") as f:
                f.write("\n".join(lines) + "\n")
            tmp.replace(cfg)
        elif action == "create":
            ready.unlink(missing_ok=True)
            if py.exists():
                retired.mkdir(exist_ok=True)
                py.rename(retired / secrets.token_hex(16))
            setup = subprocess.run([sys.executable, "-I", "-m", "venv", "--copies", "--system-site-packages", py])
            if setup.returncode:
                sys.exit(setup.returncode)
            subprocess.run([py / "bin/python", "-I", "-m", "pip", "--version"], check=True)
        if action != "cleanup":
            record(ready, signature)
        # The environment is complete: what cannot be removed stays.
        if retired.is_dir():
            if not ready.is_file():
                sys.exit("The replacement environment is incomplete.")
            for old in retired.iterdir():
                if len(old.name) == 32 and all(c in "0123456789abcdef" for c in old.name):
                    shutil.rmtree(old, ignore_errors=True)
            try:
                retired.rmdir()
            except OSError:
                pass
      PY

      def signature(info)
        version = info.fetch('python')
        { 'compatibility' => [version.split('.').first(2), info.fetch('abi'), info.fetch('cpu')],
          'build' => [version, info.fetch('binary')] }
      end

      def prepare(folder, caller, tool, info)
        name = Utils::SharedPathGuard::PACKAGES
        local = File.join(folder[:path], name)
        root = File.join(Shell::SHARED_VOLUME, folder[:relative_dir], name)
        owner = JSON.generate([caller.chat_id, folder[:workspace_id], root])
        wanted = signature(info)
        action, notice = preparation(local, owner, wanted)
        if action
          check!(caller, tool)
          python(CREATE, root, owner, JSON.generate(wanted), action)
          left = preparation(local, owner, wanted).first
          raise Unavailable, 'The package environment is incomplete.' unless left.nil? || left == 'cleanup'
        end
        [environment(root, info), notice]
      end

      def preparation(root, owner, wanted)
        if File.symlink?(root) || %w[py retired gems npm].any? { |name| File.symlink?("#{root}/#{name}") }
          raise Unavailable, 'The package environment contains a replaced link.'
        end
        previous = completed(root, owner)
        retired = retired?("#{root}/retired")
        unless previous
          return ['create', (REPAIRED if retired || File.exist?("#{root}/py"))]
        end
        return ['create', REINSTALL] unless previous['compatibility'] == wanted['compatibility']
        return ['refresh', (REPAIRED if retired)] unless previous['build'] == wanted['build']
        return ['cleanup', (REPAIRED if retired)] if retired || !%w[gems npm].all? { |d| File.directory?("#{root}/#{d}") }

        [nil, nil]
      end

      # Whether a replaced environment is still to be removed.
      def retired?(dir)
        File.directory?(dir) && Dir.children(dir).any? do |name|
          name.match?(RETIRED_NAME) && File.lstat(File.join(dir, name)).directory?
        end
      end

      def completed(root, owner)
        return unless [root, "#{root}/py", "#{root}/py/bin"].all? { |p| File.lstat(p).directory? }
        return unless read("#{root}/owner", owner.bytesize + 1) == owner && read("#{root}/py/pyvenv.cfg", 1)
        return unless %w[python python3 pip].all? do |exe|
          stat = File.lstat("#{root}/py/bin/#{exe}")
          stat.file? && (stat.mode & 0o111).positive?
        end

        marker = JSON.parse(read("#{root}/ready", 4096).to_s)
        marker if marker.is_a?(Hash)
      rescue Errno::ENOENT, Errno::ENOTDIR, JSON::ParserError
        nil
      end

      # The start of a regular file. Code in the chat can replace the file
      # at any time: a link is not followed and a pipe is not waited for.
      def read(path, limit)
        File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) { |file| file.read(limit) if file.stat.file? }
      rescue Errno::ELOOP
        nil
      end

      def environment(root, info)
        py = File.join(root, 'py')
        gems = File.join(root, 'gems')
        npm = File.join(root, 'npm')
        env = { 'VIRTUAL_ENV' => py, 'PYTHONNOUSERSITE' => '1', 'UV_SYSTEM_PYTHON' => '0',
                'PATH' => "#{py}/bin:#{gems}/bin:#{npm}/bin:#{info.fetch('path')}", 'GEM_HOME' => gems,
                'NPM_CONFIG_PREFIX' => npm, 'NODE_PATH' => "#{npm}/lib/node_modules" }
        env['GEM_PATH'] = [gems, *info['ruby'].last].join(':') if info['ruby']
        env
      end
    end
  end
end

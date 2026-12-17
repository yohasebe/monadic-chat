# frozen_string_literal: true

require 'rspec'
require_relative '../../lib/monadic/workspace/packages'

RSpec.describe Monadic::Workspace::Packages, type: :integration do
  let(:shell) { Monadic::Shell }
  let(:scratch) { File.join(shell::SHARED_VOLUME, 'device-check-terminal-runs') }

  def execute(argv, env = {}, input = nil)
    out, err, status = shell.exec(container: :python, argv: argv, env: env, stdin: input,
                                  workdir: @folder || scratch, timeout: 90, log: false)
    expect(status.success?).to be(true), err
    out.strip
  end

  def wheel(version)
    execute(['python3', '-I', '-', version], {}, <<~'PY')
      import sys, zipfile
      version = sys.argv[1]
      stem = "chat_spec_wheel-" + version
      wheel = stem + "-py3-none-any.whl"
      info = stem + ".dist-info/"
      with zipfile.ZipFile(wheel, "w") as z:
          z.writestr("chat_spec_wheel.py", f"def main(): print('{version}')\n")
          z.writestr(info+"METADATA", f"Metadata-Version: 2.1\nName: chat-spec-wheel\nVersion: {version}\n")
          z.writestr(info+"WHEEL", "Wheel-Version: 1.0\nRoot-Is-Purelib: true\nTag: py3-none-any\n")
          z.writestr(info+"entry_points.txt", "[console_scripts]\nchat-spec-cli = chat_spec_wheel:main\n")
          z.writestr(info+"RECORD", "".join(p + ",,\n" for p in z.namelist()+[info+"RECORD"]))
      print(wheel)
    PY
  end

  it 'runs each offline wheel and its CLI only in its own environment' do
    skip 'requires the Python container' unless ENV['CHAT_PACKAGES_INTEGRATION'] == '1'

    @folder = described_class.python(<<~'PY', scratch).strip
      import pathlib, sys, tempfile
      base = pathlib.Path(sys.argv[1])
      assert base.resolve() == base
      base.mkdir(exist_ok=True)
      print(tempfile.mkdtemp(dir=base, prefix="packages-"))
    PY
    begin
      info = described_class.runtime
      absent = described_class.python("import os\nos.access = lambda *args: False\n" + described_class::INFO)
      expect(JSON.parse(absent)['ruby']).to be_nil
      offline = { 'PIP_NO_INDEX' => '1', 'PIP_DISABLE_PIP_VERSION_CHECK' => '1', 'UV_OFFLINE' => '1',
                  'UV_NO_INDEX' => '1', 'HOME' => @folder, 'UV_CACHE_DIR' => File.join(@folder, 'cache') }
      signature = described_class.signature(info).to_json
      chats = %w[1.0 2.0].map.with_index do |version, index|
        base = File.join(@folder, index.to_s)
        described_class.python(described_class::CREATE, base, version, signature, 'create')
        env = described_class.environment(base, index.zero? ? JSON.parse(absent) : info).merge(offline)
        expect(execute(['python', '-c', 'import sys; print(sys.prefix)'], env)).to eq(env['VIRTUAL_ENV'])
        installer = index.zero? ? %w[pip install] : %w[uv pip install --no-cache]
        execute([*installer, wheel(version)], env)
        [version, env]
      end
      chats.each do |version, env|
        expect(execute(%w[chat-spec-cli], env)).to eq(version)
        expect(execute(['python', '-c', 'import numpy, chat_spec_wheel as w; w.main()'], env)).to eq(version)
      end
      base = File.join(@folder, '0')
      [JSON.parse(absent), info.merge('ruby' => ['other', 'platform', ['lib']], 'path' => info['path'] + ':/extra')].each do |runtime|
        expect(described_class.signature(runtime).to_json).to eq(signature)
        expect(execute(%w[chat-spec-cli], described_class.environment(base, runtime).merge(offline))).to eq('1.0')
      end
      # A file named pip.py where pip runs is not run in its place.
      described_class.python("import sys; open(sys.argv[1] + '/pip.py', 'w').write('print(\"planted\")')", @folder)
      expect(execute(['python', '-I', '-m', 'pip', '--version'], chats.first.last)).to start_with('pip ')
      # A folder holding only a system file or a half-written record is set up.
      fresh = File.join(@folder, 'fresh')
      described_class.python("import pathlib, sys; p = pathlib.Path(sys.argv[1]); p.mkdir(); (p / '.DS_Store').touch(); (p / '.record-0').touch()", fresh)
      described_class.python(described_class::CREATE, fresh, 'fresh', signature, 'create')
      described_class.python(<<~'PY', base)
        import pathlib, sys
        root = pathlib.Path(sys.argv[1])
        for name in ("gems", "npm"):
            (root / name / "keep").touch()
        for name in ("python", "python3", f"python{sys.version_info.major}.{sys.version_info.minor}"):
            exe = root / "py/bin" / name
            assert exe.is_file() and not exe.is_symlink()
            exe.write_bytes(b"old")
      PY
      described_class.python(described_class::CREATE, base, '1.0', signature, 'refresh')
      described_class.python(<<~'PY', base)
        import filecmp, pathlib, sys
        root = pathlib.Path(sys.argv[1])
        for name in ("python", "python3", f"python{sys.version_info.major}.{sys.version_info.minor}"):
            assert filecmp.cmp(root / "py/bin" / name, sys.executable, shallow=False)
      PY
      expect(execute(%w[chat-spec-cli], chats.first.last)).to eq('1.0')
      # Stop after moving the old venv, before creating its replacement.
      interrupt = "import subprocess\nsubprocess.run = lambda *args, **kwargs: sys.exit(1)\n"
      expect do
        described_class.python(interrupt + described_class::CREATE, base, '1.0', signature, 'create')
      end.to raise_error(described_class::Unavailable)
      described_class.python(<<~'PY', base)
        import pathlib, sys
        root = pathlib.Path(sys.argv[1])
        assert not (root / "ready").exists()
        old, = (root / "retired").iterdir()
        assert (old / "bin/chat-spec-cli").is_file()
        (old / "link").symlink_to(root / "npm")
      PY
      described_class.python(described_class::CREATE, base, '1.0', signature, 'create')
      described_class.python(<<~'PY', base, signature)
        import pathlib, sys
        root = pathlib.Path(sys.argv[1])
        assert (root / "ready").read_text() == sys.argv[2]
        assert not (root / "retired").exists()
        assert all((root / name / "keep").exists() for name in ("npm", "gems"))
      PY
      # Resume cleanup after a completed setup without removing the new venv.
      described_class.python(<<~'PY', base)
        import pathlib, sys
        root = pathlib.Path(sys.argv[1])
        (root / "py/keep").touch()
        (root / "retired" / ("a" * 32)).mkdir(parents=True)
      PY
      # Entries nobody put there on purpose never stop the cleanup.
      described_class.python(<<~'PY', base)
        import pathlib, sys
        retired = pathlib.Path(sys.argv[1]) / "retired"
        (retired / ".DS_Store").touch()
        (retired / ("b" * 32)).symlink_to(retired.parent / "npm")
      PY
      2.times { described_class.python(described_class::CREATE, base, '1.0', signature, 'cleanup') }
      described_class.python(<<~'PY', base)
        import pathlib, sys
        root = pathlib.Path(sys.argv[1])
        retired = root / "retired"
        assert sorted(p.name for p in retired.iterdir()) == [".DS_Store", "b" * 32]
        assert (root / "npm/keep").exists()
        for p in retired.iterdir():
            p.unlink()
      PY
      described_class.python(described_class::CREATE, base, '1.0', signature, 'cleanup')
      described_class.python(<<~'PY', base)
        import pathlib, sys
        root = pathlib.Path(sys.argv[1])
        assert (root / "py/keep").exists() and not (root / "retired").exists()
      PY
      expect(execute(['python', '-c', 'import importlib.util; print(importlib.util.find_spec("chat_spec_wheel"))'], chats.first.last)).to eq('None')
      expect(execute(['python3', '-c', 'import importlib.util, shutil; print(importlib.util.find_spec("chat_spec_wheel"), shutil.which("chat-spec-cli"))'])).to eq('None None')
    ensure
      described_class.python(<<~'PY', scratch, @folder)
        import pathlib, shutil, sys
        folder = pathlib.Path(sys.argv[2])
        assert folder.parent == pathlib.Path(sys.argv[1]) and folder.name.startswith("packages-")
        shutil.rmtree(folder)
      PY
    end
  end
end

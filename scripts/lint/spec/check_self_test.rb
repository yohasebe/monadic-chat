#!/usr/bin/env ruby
# frozen_string_literal: true

# Meta-test for the anti-pattern lint scripts.
#
# Each lint rule scans the codebase for a specific anti-pattern. If the
# rule's regex breaks, an allow-list silently swallows the target, or a
# SCAN_ROOT is removed by a refactor, the rule will keep returning "OK"
# while no longer catching anything. This script proves each rule still
# fires on a synthetic violation:
#
#   1. Write a temporary file containing a known violation into a path
#      the rule actually scans.
#   2. Invoke the rule via Open3.capture3.
#   3. Assert non-zero exit *and* that the violation file is mentioned
#      in stdout. Cleanup runs in an ensure block.
#
# Run from repo root:
#   ruby scripts/lint/spec/check_self_test.rb
# Exit 0 = all rules detect their target. Exit 1 = some rule is silent.

require 'open3'
require 'fileutils'
require 'pathname'
require 'tmpdir'

ROOT = Pathname.new(__dir__).join('..', '..', '..').realpath
LINT_DIR = ROOT.join('scripts/lint')

# Fixture targets live inside scanned directories so the rules will
# actually pick them up. The names are deliberately conspicuous and
# leading-underscored so a stray copy is easy to spot in git status.
RUBY_FIXTURE_DIR = ROOT.join('docker/services/ruby/lib/monadic')
ROUTE_FIXTURE_DIR = ROOT.join('docker/services/ruby/lib/monadic/routes')
JS_FIXTURE_DIR = ROOT.join('docker/services/ruby/public/js/monadic')
PY_FIXTURE_DIR = ROOT.join('docker/services/python/scripts/utilities')

DOCS_FIXTURE_DIR = ROOT.join('docs')

FIXTURES = {
  ruby: RUBY_FIXTURE_DIR.join('_lint_self_check_fixture.rb'),
  route: ROUTE_FIXTURE_DIR.join('_lint_self_check_route.rb'),
  js: JS_FIXTURE_DIR.join('_lint_self_check.js'),
  py: PY_FIXTURE_DIR.join('_lint_self_check.py'),
  docs: DOCS_FIXTURE_DIR.join('_lint_self_check.md')
}.freeze

@results = []

def run_lint(script)
  stdout, stderr, status = Open3.capture3('ruby', LINT_DIR.join(script).to_s, chdir: ROOT.to_s)
  [stdout, stderr, status]
end

def with_temp_file(path, content)
  FileUtils.mkdir_p(File.dirname(path))
  File.write(path, content)
  yield
ensure
  File.unlink(path) if File.exist?(path)
end

def assert(name, condition, detail = nil)
  if condition
    @results << [:pass, name]
    puts "  PASS  #{name}"
  else
    @results << [:fail, name, detail]
    puts "  FAIL  #{name}"
    puts "        #{detail}" if detail
  end
end

def section(label)
  puts ''
  puts "[#{label}]"
end

# ---------------------------------------------------------------------------
# 1. check_personal_paths.rb — must flag a hardcoded /Users/<name>/ literal.
# ---------------------------------------------------------------------------
section 'check_personal_paths.rb'
fixture = FIXTURES[:ruby]
violation = <<~'RUBY'
  # frozen_string_literal: true
  module LintFixture
    HARDCODED = "/Users/someone/monadic/data/file.txt"
  end
RUBY
with_temp_file(fixture, violation) do
  stdout, _stderr, status = run_lint('check_personal_paths.rb')
  assert(
    'detects /Users/<name>/ literal',
    !status.success? && stdout.include?(fixture.relative_path_from(ROOT).to_s),
    "exit=#{status.exitstatus}, stdout did not name fixture\n#{stdout}"
  )
end

# Each form is checked on its own, in a file type the old extension list
# skipped, and the matched text must never reach the output (CI logs are public).
json_fixture = ROOT.join('docker/services/ruby/public/js/monadic/_lint_self_check.json')
[
  '{"path": "/Users/someone/monadic/data"}',
  '{"path": "/home/someone/monadic/data"}',
  '{"tmp": "/var/folders/ab/xyz/T/upload"}',
  '{"tmp": "/private/var/folders/ab/xyz/T/upload"}',
  '{"profile": "~/.secrets.zsh"}'
].each_with_index do |source, index|
  with_temp_file(json_fixture, source) do
    stdout, _stderr, status = run_lint('check_personal_paths.rb')
    assert("detects personal path form #{index + 1} in JSON",
           !status.success? && stdout.include?(json_fixture.relative_path_from(ROOT).to_s), stdout)
    matched = source[/"([^"]+)"\}\z/, 1]
    assert("does not echo personal path form #{index + 1}", !stdout.include?(matched), stdout)
  end
end
with_temp_file(json_fixture, '{"data": "~/monadic/data", "up": "~/../shared"}') do
  stdout, _stderr, status = run_lint('check_personal_paths.rb')
  assert('accepts portable tilde paths', status.success?, stdout)
end
['{"profile": "$HOME/.secrets.zsh"}', '{"config": "${HOME}/.config/tool"}'].each_with_index do |source, index|
  with_temp_file(json_fixture, source) do
    stdout, _stderr, status = run_lint('check_personal_paths.rb')
    assert("detects $HOME dotfile form #{index + 1}",
           !status.success? && stdout.include?(json_fixture.relative_path_from(ROOT).to_s), stdout)
  end
end

# Binary files are matched as bytes (ASCII and UTF-16LE) and reported by name
# only. The ignored __pycache__ copy proves git-ignored files are not read.
personal = '/Users/someone/monadic/data'
{
  'ASCII inside a binary' => ["\x7FELF\0\0\0#{personal}\0\x01".b, '_lint_self_check.bin'],
  'UTF-16LE text' => ["\uFEFFpath=#{personal}\n".encode('UTF-16LE').b, '_lint_self_check_utf16.txt'],
  'UTF-16LE at an odd offset' => ["\0".b + "#{personal}".encode('UTF-16LE').b, '_lint_self_check.bin']
}.each do |label, (bytes, name)|
  fixture_path = JS_FIXTURE_DIR.join(name)
  with_temp_file(fixture_path, bytes) do
    stdout, _stderr, status = run_lint('check_personal_paths.rb')
    assert("detects a personal path in #{label}",
           !status.success? && stdout.include?("#{fixture_path.relative_path_from(ROOT)} (binary)"), stdout)
    assert("does not echo the path found in #{label}", !stdout.include?('someone'), stdout)
  end
end
ignored_dir = PY_FIXTURE_DIR.join('__pycache__')
ignored_dir_existed = ignored_dir.exist?
begin
  with_temp_file(ignored_dir.join('_lint_self_check.pyc'), "\0\0#{personal}\0".b) do
    stdout, _stderr, status = run_lint('check_personal_paths.rb')
    assert('skips git-ignored files', status.success?, stdout)
  end
ensure
  FileUtils.rm_rf(ignored_dir) unless ignored_dir_existed
end

# A copy whose root resolves to an empty tree reads no files. It must fail on
# the scan floors instead of reporting a clean tree.
Dir.mktmpdir do |dir|
  copy = File.join(dir, 'scripts', 'lint', 'check_personal_paths.rb')
  FileUtils.mkdir_p(File.dirname(copy))
  FileUtils.cp(LINT_DIR.join('check_personal_paths.rb'), copy)
  stdout, _stderr, status = Open3.capture3('ruby', copy, chdir: dir)
  assert('fails when the scan reads no files', !status.success? && stdout.include?('expected at least'), stdout)
end

# ---------------------------------------------------------------------------
# 2. check_shell_strings.rb — must flag each form of a command built as a
#    shell string, leave argv arrays (and a fixed body with its values as
#    arguments) alone, and fail when an allow entry matches nothing.
# ---------------------------------------------------------------------------
section 'check_shell_strings.rb'
{
  '`docker exec c bash -c "ls #{name}"`' => true,
  'Shellwords.escape(name)' => true,
  'Shellwords.join(["a", name])' => true,
  'name.shellescape' => true,
  'Monadic::Shell.escape(name)' => true,
  'Monadic::Shell.bash(container: :python, body: "ls")' => true,
  'system("ls #{name}")' => true,
  'system(name)' => true,
  'Open3.capture3(name)' => true,
  'IO.popen(name)' => true,
  'x = "bash -c \'ls #{name}\'"' => true,
  'send_command(command: "tool.py #{name}", container: "python")' => true,
  'send_command(command: "sysinfo.sh", container: "python")' => true,
  'line = "tool.py #{name}"; send_command(command: line, container: "python")' => true,
  'line = ["tool.py", name].join(" "); capture_command(line)' => true,
  'code = "print(#{name})"; run_code(code: code, command: "python", extension: "py")' => true,
  'send_command(command: ["tool.py", "--name=#{name}"], container: "python")' => false,
  'Monadic::Shell.exec(container: :python, argv: ["bash", "-c", BODY, "bash", name])' => false,
  'system("ls", name)' => false,
  'system("docker ps")' => false,
  'Open3.capture2("docker", "ps", "--filter", "name=#{name}")' => false,
  'run_bash_command(command: name)' => false,
  'Shellwords.split(name)' => false
}.each do |code, flagged|
  body = "module LintShellStringsFixture\n  def form(name)\n    #{code}\n  end\nend\n"
  with_temp_file(fixture, body) do
    stdout, _stderr, status = run_lint('check_shell_strings.rb')
    found = stdout.lines.grep(/#{Regexp.escape(fixture.relative_path_from(ROOT).to_s)}:/)
    assert("#{flagged ? 'flags' : 'leaves'} #{code}",
           flagged ? (!status.success? && !found.empty?) : found.empty?,
           "exit=#{status.exitstatus}\nstdout:\n#{stdout}")
  end
end
Dir.mktmpdir do |dir|
  lint_dir = File.join(dir, 'scripts', 'lint')
  FileUtils.mkdir_p(lint_dir)
  %w[check_shell_strings.rb scan_floor.rb].each { |f| FileUtils.cp(LINT_DIR.join(f), lint_dir) }
  File.write(File.join(lint_dir, 'shell_strings.allow'),
             "docker/services/ruby/lib/gone.rb | Shellwords.escape(gone) | code that is gone\n")
  stdout, stderr, status = Open3.capture3('ruby', File.join(lint_dir, 'check_shell_strings.rb'), chdir: dir)
  assert('check_shell_strings.rb fails when the scan reads no files', !status.success? && stdout.include?('expected at least'), stdout + stderr)
  root = File.join(dir, 'docker', 'services', 'ruby')
  { 'lib' => 340, 'scripts' => 10, 'apps' => 50 }.each do |sub, count|
    FileUtils.mkdir_p(File.join(root, sub))
    count.times { |i| File.write(File.join(root, sub, "f#{i}.rb"), "x = #{i}\n") }
  end
  stdout, stderr, status = Open3.capture3('ruby', File.join(lint_dir, 'check_shell_strings.rb'), chdir: dir)
  assert('check_shell_strings.rb fails on an allow entry that matches nothing',
         !status.success? && stdout.include?('match nothing'), stdout + stderr)
end

# ---------------------------------------------------------------------------
# 3. check_data_path_literals.rb — must flag bare "/monadic/data" literal.
# ---------------------------------------------------------------------------
section 'check_data_path_literals.rb'
violation = <<~'RUBY'
  # frozen_string_literal: true
  module LintFixture
    DATA = "/monadic/data/somewhere"
  end
RUBY
with_temp_file(fixture, violation) do
  stdout, _stderr, status = run_lint('check_data_path_literals.rb')
  assert(
    'detects bare /monadic/data literal',
    !status.success? && stdout.include?(fixture.relative_path_from(ROOT).to_s),
    "exit=#{status.exitstatus}, stdout did not name fixture\n#{stdout}"
  )
end

# ---------------------------------------------------------------------------
# 4. check_xhr_pair.rb — must flag a fetch() callsite without
#    X-Requested-With when its target route uses request.xhr?.
# ---------------------------------------------------------------------------
section 'check_xhr_pair.rb'
route_fixture = FIXTURES[:route]
js_fixture = FIXTURES[:js]
route_body = <<~RUBY
  # frozen_string_literal: true
  # Sinatra fixture — registered globally when loaded, but the lint reads
  # this as static text only, so the registration never executes.
  post "/_lint_self_check_route" do
    if request.xhr?
      content_type :json
      { ok: true }.to_json
    else
      "fallback"
    end
  end
RUBY
js_body = <<~JS
  // Lint fixture: deliberately omits the X-Requested-With header.
  async function callIt() {
    const res = await fetch("/_lint_self_check_route", {
      method: "POST",
      body: JSON.stringify({})
    });
    return res.json();
  }
JS

begin
  FileUtils.mkdir_p(File.dirname(route_fixture))
  File.write(route_fixture, route_body)
  FileUtils.mkdir_p(File.dirname(js_fixture))
  File.write(js_fixture, js_body)

  stdout, _stderr, status = run_lint('check_xhr_pair.rb')
  assert(
    'detects fetch() without X-Requested-With for xhr-gated route',
    !status.success? && stdout.include?('/_lint_self_check_route'),
    "exit=#{status.exitstatus}\nstdout:\n#{stdout}"
  )
ensure
  File.unlink(route_fixture) if File.exist?(route_fixture)
  File.unlink(js_fixture) if File.exist?(js_fixture)
end

# ---------------------------------------------------------------------------
# 5. check_bare_ws_send.rb — must flag a bare ws.send() callsite that
#    lives outside the monadic-ws.js helper.
# ---------------------------------------------------------------------------
section 'check_bare_ws_send.rb'
ws_fixture = FIXTURES[:js]
ws_body = <<~JS
  // Lint fixture: deliberately calls bare ws.send instead of safeWsSend.
  function _selfCheckWs() {
    ws.send(JSON.stringify({ message: 'PING' }));
    window.ws.send(JSON.stringify({ message: 'LOAD' }));
  }
JS
with_temp_file(ws_fixture, ws_body) do
  stdout, _stderr, status = run_lint('check_bare_ws_send.rb')
  assert(
    'detects bare ws.send() outside the monadic-ws.js helper',
    !status.success? && stdout.include?(ws_fixture.relative_path_from(ROOT).to_s),
    "exit=#{status.exitstatus}\nstdout:\n#{stdout}"
  )
end

# ---------------------------------------------------------------------------
# 6. check_global_shadow_delegation.rb — must flag a top-level same-name
#    wrapper delegating to window (infinite recursion in classic scripts).
# ---------------------------------------------------------------------------
section 'check_global_shadow_delegation.rb'
shadow_fixture = FIXTURES[:js]
shadow_body = <<~JS
  // Lint fixture: top-level same-name delegation wrapper (classic-script
  // shadowing → infinite recursion at runtime).
  function shadowedHelper(text) {
    return window.shadowedHelper(text);
  }
JS
with_temp_file(shadow_fixture, shadow_body) do
  stdout, _stderr, status = run_lint('check_global_shadow_delegation.rb')
  assert(
    'detects top-level same-name window-delegation wrapper',
    !status.success? && stdout.include?(shadow_fixture.relative_path_from(ROOT).to_s),
    "exit=#{status.exitstatus}\nstdout:\n#{stdout}"
  )
end

# ---------------------------------------------------------------------------
# 7. check_http_timeout.rb — must flag an outbound http gem call whose chain
#    carries no timeout (the gem has no default, so the thread hangs forever).
#    The fixture also pins that a `.timeout(` belonging to a LATER, unrelated
#    statement does not clear the earlier violation.
# ---------------------------------------------------------------------------
section 'check_http_timeout.rb'
http_fixture = FIXTURES[:ruby]
http_body = <<~'RUBY'
  # Lint fixture: untimed outbound HTTP call.
  module LintHttpFixture
    def untimed(url, headers, body)
      HTTP.headers(headers).post(url, json: body)
    end

    def timed(url, headers, body)
      HTTP.headers(headers)
          .timeout(connect: 30, read: 120, write: 60)
          .post(url, json: body)
    end
  end
RUBY
with_temp_file(http_fixture, http_body) do
  stdout, _stderr, status = run_lint('check_http_timeout.rb')
  assert(
    'detects an outbound HTTP call with no timeout in its chain',
    !status.success? && stdout.include?(http_fixture.relative_path_from(ROOT).to_s),
    "exit=#{status.exitstatus}\nstdout:\n#{stdout}"
  )
end

# ---------------------------------------------------------------------------
# 7b. check_shared_writes.rb — must flag a raw write (one that would follow a
#     link in the shared folder) that is not in shared_writes.allow, leave the
#     guard's own calls and HTTP::FormData::File.new alone, and fail when an
#     allow entry matches nothing.
# ---------------------------------------------------------------------------
section 'check_shared_writes.rb'
writes_fixture = FIXTURES[:ruby]
writes_body = <<~'RUBY'
  # Lint fixture: raw writes into the shared folder.
  module LintSharedWritesFixture
    def raw(path)
      File.write(path, "x")
      FileUtils.mkdir_p(File.dirname(path))
    end

    def guarded(path)
      Monadic::Utils::SharedPathGuard.write_file!(path, "x")
      HTTP::FormData::File.new(path)
      File.open(path, "rb") { |source| source.read(10) }
    end

    def variable_mode(path, mode)
      File.open(File.join(path, "x"), mode, 0o600)
    end

    def nested_and_flags(path)
      File.open(File.join(path, "x"), "wb") { |f| f.write("x") }
      File.open(
        File.join(path, "y"),
        File::WRONLY | File::CREAT
      )
      File.open(File.join(path, "z"), File::RDONLY | File::NOFOLLOW) { |f| f.read(1) }
    end
  end
RUBY
with_temp_file(writes_fixture, writes_body) do
  stdout, _stderr, status = run_lint('check_shared_writes.rb')
  rel = writes_fixture.relative_path_from(ROOT).to_s
  flagged = stdout.lines.grep(/#{Regexp.escape(rel)}:/)
  assert(
    'detects raw writes outside the guard (a path in parentheses, a call over lines, write flags), and only those',
    !status.success? && flagged.size == 5 && flagged.none? { |l| l.include?('FormData') || l.include?('SharedPathGuard') || l.include?('"rb"') || l.include?('NOFOLLOW') },
    "exit=#{status.exitstatus}\nstdout:\n#{stdout}"
  )
end
# Each form of File.open on its own: flagged when it may write, left alone
# when it only reads.
{
  'File.open(path, "r", flags: File::TRUNC) { |f| f }' => true,
  'File.open(path, 1)' => true,
  'File.open(path, **options)' => true,
  'File.open(*args)' => true,
  'File.open(path, mode: "r+")' => true,
  '::File.open(path, "w")' => true,
  'File.open(path, File::RDONLY | 1) { |f| f }' => true,
  'File.open(path, "r", flags: File::RDONLY | 1024) { |f| f }' => true,
  'File.open(path, 0)' => false,
  'File.open(path, File::RDONLY | 0)' => false,
  'File.open(path, File::RDONLY | File::NOFOLLOW)' => false
}.each do |code, writes|
  body = "module LintSharedWritesFormFixture\n  def form(path, options, args)\n    #{code}\n  end\nend\n"
  with_temp_file(writes_fixture, body) do
    stdout, _stderr, status = run_lint('check_shared_writes.rb')
    flagged = stdout.lines.grep(/#{Regexp.escape(writes_fixture.relative_path_from(ROOT).to_s)}:/)
    assert("#{writes ? 'flags' : 'leaves'} #{code}",
           writes ? (!status.success? && flagged.size == 1) : flagged.empty?,
           "exit=#{status.exitstatus}\nstdout:\n#{stdout}")
  end
end
Dir.mktmpdir do |dir|
  lint_dir = File.join(dir, 'scripts', 'lint')
  FileUtils.mkdir_p(lint_dir)
  %w[check_shared_writes.rb scan_floor.rb].each { |f| FileUtils.cp(LINT_DIR.join(f), lint_dir) }
  File.write(File.join(lint_dir, 'shared_writes.allow'),
             "docker/services/ruby/lib/gone.rb | File.write(gone | log | code that is gone\n")
  stdout, stderr, status = Open3.capture3('ruby', File.join(lint_dir, 'check_shared_writes.rb'), chdir: dir)
  assert('check_shared_writes.rb fails when the scan reads no files', !status.success? && stdout.include?('expected at least'), stdout + stderr)
  root = File.join(dir, 'docker', 'services', 'ruby')
  { 'lib' => 200, 'scripts' => 10, 'apps' => 34 }.each do |sub, count|
    FileUtils.mkdir_p(File.join(root, sub))
    count.times { |i| File.write(File.join(root, sub, "f#{i}.rb"), "x = #{i}\n") }
  end
  stdout, stderr, status = Open3.capture3('ruby', File.join(lint_dir, 'check_shared_writes.rb'), chdir: dir)
  assert('check_shared_writes.rb fails on an allow entry that matches nothing',
         !status.success? && stdout.include?('match nothing'), stdout + stderr)
end

# ---------------------------------------------------------------------------
section 'check_docs_links.rb'
docs_fixture = FIXTURES[:docs]

# A heading anchor is whatever docsify's slugify() produces, so the cases
# below pin the parts that are easy to get wrong: an explicit :id= wins over
# the heading text, and Japanese punctuation is kept rather than stripped.
docs_body = <<~'MARKDOWN'
  # Lint fixture

  ## Known Good Heading :id=lint-self-check-good

  ## 日本語の見出し（丸括弧）

  - [resolves via the explicit id](#lint-self-check-good)
  - [resolves via the Japanese slug](#日本語の見出し（丸括弧）)
  - [does not resolve: id typo](#lint-self-check-typo)
  - [does not resolve: parentheses dropped](#日本語の見出し丸括弧)
MARKDOWN

with_temp_file(docs_fixture, docs_body) do
  stdout, _stderr, status = run_lint('check_docs_links.rb')
  relative = docs_fixture.relative_path_from(ROOT).to_s

  assert(
    'detects a heading anchor that no heading produces',
    !status.success? && stdout.include?('lint-self-check-typo'),
    "exit=#{status.exitstatus}\nstdout:\n#{stdout}"
  )
  assert(
    'applies docsify slug rules to non-ASCII headings',
    stdout.include?('日本語の見出し丸括弧'),
    "stdout:\n#{stdout}"
  )
  assert(
    'accepts the anchors that do resolve',
    !stdout.include?('lint-self-check-good') &&
      !stdout.include?('#日本語の見出し（丸括弧）'),
    "stdout:\n#{stdout}"
  )
  assert(
    'reports the file the broken anchors live in',
    stdout.include?(relative),
    "stdout:\n#{stdout}"
  )
end

# Links written as published-site URLs name files in docs/, so they are
# resolved rather than skipped as external. Both spellings docsify accepts
# for a heading anchor are covered.
site_body = <<~'MARKDOWN'
  # Lint fixture

  ## Known Good Heading :id=lint-self-check-good

  - [resolves](https://yohasebe.github.io/monadic-chat/#/_lint_self_check#lint-self-check-good)
  - [resolves via ?id=](https://yohasebe.github.io/monadic-chat/#/_lint_self_check?id=lint-self-check-good)
  - [missing page](https://yohasebe.github.io/monadic-chat/#/_lint_self_check_absent)
  - [missing anchor](https://yohasebe.github.io/monadic-chat/#/_lint_self_check#lint-self-check-absent)
MARKDOWN

with_temp_file(docs_fixture, site_body) do
  stdout, _stderr, status = run_lint('check_docs_links.rb')

  assert(
    'follows a published-site URL to a page that does not exist',
    !status.success? && stdout.include?('_lint_self_check_absent'),
    "exit=#{status.exitstatus}\nstdout:\n#{stdout}"
  )
  assert(
    'checks the anchor of a published-site URL',
    stdout.include?('lint-self-check-absent'),
    "stdout:\n#{stdout}"
  )
  assert(
    'accepts both the # and ?id= anchor spellings',
    !stdout.include?('lint-self-check-good'),
    "stdout:\n#{stdout}"
  )
end

# An image written with no alt text is still a link to a file that has to
# exist, so it must not fall outside the link pattern.
image_body = <<~'MARKDOWN'
  # Lint fixture

  ![](./assets/images/monadic-chat-logo.png ':size=200')
  ![](./assets/images/_lint_self_check_absent.png ':size=200')
MARKDOWN

with_temp_file(docs_fixture, image_body) do
  stdout, _stderr, status = run_lint('check_docs_links.rb')

  assert(
    'detects an image with no alt text whose file is missing',
    !status.success? && stdout.include?('_lint_self_check_absent.png'),
    "exit=#{status.exitstatus}\nstdout:\n#{stdout}"
  )
  assert(
    'accepts an image whose file is present',
    !stdout.include?('monadic-chat-logo.png'),
    "stdout:\n#{stdout}"
  )
end

# ---------------------------------------------------------------------------
section 'help dump shipping gate'

# The help dump is generated rather than tracked, so the only thing standing
# between a developer dump and a release is this gate. It runs at build time,
# never in CI, which is exactly the shape that rots unnoticed.
#
# These cases drive HelpDumpGuard against fixtures in a temporary directory.
# Checking the real dump instead would make the whole section skip on a clean
# checkout (the dump is generated) and would rewrite build output as a side
# effect of running the tests.
require 'json'
require 'tmpdir'
require_relative '../../help_dump_guard'

# Shaped like what process_documentation.rb writes: every point carries an id,
# a vector, a payload hash and a boolean is_internal.
def help_vector
  { 'content' => [0.0] * Monadic::Help::ValidatedDump::DIMENSION }
end

def help_item_point(id = 1, is_internal: false)
  { 'id' => id, 'vector' => help_vector,
    'payload' => { 'doc_id' => 1, 'text' => 'body', 'is_internal' => is_internal } }
end

def help_dump_fixture(docs: [], items: [help_item_point])
  { 'version' => Monadic::Help::ValidatedDump::VERSION,
    'embedding_model' => Monadic::Help::ValidatedDump::MODEL,
    'embedding_dimension' => Monadic::Help::ValidatedDump::DIMENSION,
    'collections' => { 'help_docs' => { 'points' => docs },
                       'help_items' => { 'points' => items } } }
end

def help_doc_point(path, is_internal: false, root_doc: false, id: 1)
  payload = { 'file_path' => path, 'is_internal' => is_internal }
  payload['metadata'] = { 'is_root_doc' => true } if root_doc
  { 'id' => id, 'vector' => help_vector, 'payload' => payload }
end

# Every case names a file that really is (or really is not) in the tree, so the
# fixtures stay honest about what the guard resolves paths against.
Dir.mktmpdir('help_dump_guard') do |tmp|
  dump = Pathname.new(tmp).join('help_db.json')
  # A guard that raises is as broken as a guard that returns nothing, and a
  # dead script reports neither. Turn the exception into a problem string that
  # deliberately shares no wording with the real messages, so an assertion
  # looking for specific wording still fails.
  check = lambda do |data|
    dump.write(JSON.generate(data))
    begin
      HelpDumpGuard.problems(dump_path: dump, root: ROOT)
    rescue StandardError => e
      ["guard raised #{e.class}: #{e.message}"]
    end
  end

  real_doc = 'advanced-topics/help-system.md'

  problems = check.call(help_dump_fixture(docs: [help_doc_point(real_doc)]))
  assert('accepts a public-only help dump', problems.empty?, problems.join("\n"))

  { 'another version' => { 'version' => '0' }, 'another embedding model' => { 'embedding_model' => 'other' },
    'another dimension' => { 'embedding_dimension' => 1 } }.each do |name, change|
    problems = check.call(help_dump_fixture(docs: [help_doc_point(real_doc)]).merge(change))
    assert("refuses a help dump of #{name}, which the app would refuse",
           problems.any? { |m| m.include?('the app would refuse') }, problems.join("\n"))
  end

  problems = check.call(help_dump_fixture(docs: [help_doc_point(real_doc).merge('vector' => { 'content' => [0.0] })]))
  assert('refuses a help dump whose vector has another size',
         problems.any? { |m| m.include?('the app would refuse') }, problems.join("\n"))

  problems = check.call(help_dump_fixture(
    docs: [help_doc_point(real_doc), help_doc_point('developer/notes.md', is_internal: true, id: 2)]
  ))
  assert(
    'refuses a help dump whose help_docs carry internal documents',
    problems.any? { |m| m.include?('internal point') }, problems.join("\n")
  )

  # Internal content can sit in help_items alone: the chunks ship the text even
  # when no document-level point names the file.
  problems = check.call(help_dump_fixture(
    docs: [help_doc_point(real_doc)],
    items: [help_item_point(2, is_internal: true)]
  ))
  assert(
    'refuses a help dump whose internal content is only in help_items',
    problems.any? { |m| m.include?('internal point') }, problems.join("\n")
  )

  problems = check.call(help_dump_fixture(
    docs: [help_doc_point(real_doc), help_doc_point('basic-usage/_absent_page.md', id: 2)]
  ))
  assert(
    'refuses a help dump that names a deleted document',
    problems.any? { |m| m.include?('_absent_page.md') }, problems.join("\n")
  )

  # The beta.34 dump shipped docs_dev/external_apis/README.md, which .gitignore
  # excludes but which sits in the working tree. Deciding membership by "the
  # file is there" passed it; deciding by "git tracks it" does not. The fixture
  # is created and removed here so the case holds on any checkout.
  ignored_doc = ROOT.join('docs/_lint_self_check_untracked.md')
  begin
    ignored_doc.write("# untracked\n")
    problems = check.call(help_dump_fixture(
      docs: [help_doc_point('_lint_self_check_untracked.md')]
    ))
    assert(
      'refuses a source file that git does not track, even though it exists',
      problems.any? { |m| m.include?('_lint_self_check_untracked.md') },
      "present=#{ignored_doc.file?} problems=#{problems.join("\n")}"
    )
  ensure
    ignored_doc.delete if ignored_doc.exist?
  end

  # Root README/CHANGELOG are stored bare with is_root_doc. Resolving them
  # under docs/ sends the changelog to docs/CHANGELOG.md, which only exists on
  # a case-insensitive filesystem -- green on macOS, red on CI.
  problems = check.call(help_dump_fixture(
    docs: [help_doc_point('README.md', root_doc: true, id: 1),
           help_doc_point('CHANGELOG.md', root_doc: true, id: 2)]
  ))
  assert(
    'accepts root README and CHANGELOG stored with is_root_doc',
    problems.empty?, problems.join("\n")
  )

  problems = check.call(help_dump_fixture(docs: [help_doc_point('CHANGELOG.md')]))
  assert(
    'refuses a docs-relative path whose case does not match the tree',
    problems.any? { |m| m.include?('CHANGELOG.md') }, problems.join("\n")
  )

  # A text check would pass on any file that merely mentions git, so load the
  # generator and ask it about a real untracked file. This is the root cause
  # of the shipped dump: the walk read the working tree, so a gitignored
  # document was indexed before any gate could see it.
  generator_probe = <<~RUBY
    src_path = File.expand_path('scripts/utilities/process_documentation.rb', Dir.pwd)
    src = File.read(src_path).sub(/^if __FILE__ == \\$0.*\\z/m, '')
    eval(src, TOPLEVEL_BINDING, src_path)
    d = ProcessDocumentation.new
    root = ProcessDocumentation::PROJECT_ROOT
    probe = File.join(root, 'docs/_lint_self_check_untracked.md')
    File.write(probe, "# untracked\n")
    begin
      puts "UNTRACKED=" + d.send(:tracked?, probe).to_s
      puts "TRACKED=" + d.send(:tracked?, File.join(root, 'docs/advanced-topics/help-system.md')).to_s
    ensure
      File.delete(probe) if File.exist?(probe)
    end
  RUBY
  # The generator pulls in dotenv and http, which this job deliberately does
  # not install ("the rules use only Ruby's stdlib"), so `bundle exec` here
  # produced no output on CI and the assertion failed on an empty string --
  # green locally, red on CI. Neither gem is involved in deciding what to
  # index: dotenv only reads ~/monadic/config/env, and HTTP is touched at
  # request time, not at load. Stubbing both lets plain ruby load the real
  # generator, so `tracked?` is still the code being asked.
  stubs = {
    'dotenv.rb' => "module Dotenv\n  def self.load(*) = nil\nend\n",
    'http.rb' => "module HTTP\n  class Error < StandardError; end\nend\n"
  }
  Dir.mktmpdir('lint_generator_probe') do |dir|
    probe_file = Pathname.new(dir).join('probe.rb')
    probe_file.write(generator_probe)
    stubs.each { |name, body| Pathname.new(dir).join(name).write(body) }
    out, err, = Open3.capture3(
      'ruby', '-I', dir, probe_file.to_s,
      chdir: ROOT.join('docker/services/ruby').to_s
    )
    assert(
      'the generator indexes only what git tracks',
      out.include?('UNTRACKED=false') && out.include?('TRACKED=true'),
      "stdout:\n#{out}\nstderr:\n#{err.lines.last(5).join}"
    )
  end

  problems = check.call({})
  assert(
    'refuses a dump with no collections',
    problems.any? { |m| m.include?('collections') }, problems.join("\n")
  )

  problems = check.call(help_dump_fixture(docs: [help_doc_point(real_doc)], items: []))
  assert(
    'refuses a dump with an empty help_items collection',
    problems.any? { |m| m.include?('help_items') }, problems.join("\n")
  )

  # A point the guard cannot read is a point it cannot clear for shipping.
  # Skipping it would let a dump full of nulls look like a clean public dump.
  problems = check.call(help_dump_fixture(docs: [nil], items: [nil]))
  assert(
    'refuses a dump whose points are null',
    problems.any? { |m| m.include?('malformed') }, problems.join("\n")
  )

  problems = check.call(help_dump_fixture(docs: [{ 'id' => 1 }]))
  assert(
    'refuses a point with no payload',
    problems.any? { |m| m.include?('malformed') }, problems.join("\n")
  )

  problems = check.call(help_dump_fixture(
    docs: [{ 'id' => 1, 'payload' => { 'file_path' => real_doc, 'is_internal' => 'no' } }]
  ))
  assert(
    'refuses a point whose is_internal is not a boolean',
    problems.any? { |m| m.include?('malformed') }, problems.join("\n")
  )

  problems = check.call(
    { 'collections' => { 'help_docs' => [], 'help_items' => { 'points' => [help_item_point] } } }
  )
  assert(
    'reports a non-hash collection instead of raising',
    problems.any? { |m| m.include?('help_docs') }, problems.join("\n")
  )
end

# ---------------------------------------------------------------------------
section 'before_pack.js (packaging entry point)'

# electron-builder copies the staged payload via extraResources, so the npm
# build scripts never run stage_docker_payload.rb. The hook is the only thing
# checking the dump on that path.
assert(
  'npm packaging runs the help dump check via beforePack',
  JSON.parse(ROOT.join('package.json').read).dig('build', 'beforePack').to_s
      .include?('before_pack'),
  'package.json build.beforePack does not point at the hook'
)

# Asserting that the file mentions the staged path only proves the wiring. Run
# the hook against a fixture payload root so its resolve/reject behaviour is
# checked too -- that is where a "missing dump is fine" branch would hide.
def run_before_pack(payload_root)
  # The heredoc interpolates, so the JS avoids backslash escapes entirely:
  # a literal "\n" here would reach node as a real newline and break the script.
  script = <<~JS
    const hook = require(#{ROOT.join('scripts/before_pack.js').to_s.dump});
    try {
      hook.verifyStagedHelpDump(#{payload_root.to_s.dump}, #{ROOT.to_s.dump});
      console.log('RESOLVED');
    } catch (e) {
      console.log('REJECTED: ' + String(e.message).split(String.fromCharCode(10)).join(' | '));
    }
  JS
  stdout, stderr, status = Open3.capture3('node', '-e', script)
  stdout.empty? ? "no output (exit=#{status.exitstatus})\nstderr:\n#{stderr}" : stdout
end

Dir.mktmpdir('before_pack') do |tmp|
  staged = Pathname.new(tmp).join('build/app-payload/docker/services/ruby/help_data')
  staged.mkpath
  dump = staged.join('help_db.json')

  # app-builder-lib's copyFiles only logs `file source doesn't exist` for a
  # missing extraResources source, so an unstaged payload would otherwise
  # produce an installer with no help database at all.
  assert(
    'the beforePack hook refuses a payload with no staged dump',
    run_before_pack(tmp).include?('REJECTED'),
    run_before_pack(tmp)
  )

  dump.write(JSON.generate(help_dump_fixture(
    docs: [help_doc_point('advanced-topics/help-system.md')]
  )))
  assert(
    'the beforePack hook accepts a staged public-only dump',
    run_before_pack(tmp).include?('RESOLVED'),
    run_before_pack(tmp)
  )

  dump.write(JSON.generate(help_dump_fixture(
    docs: [help_doc_point('advanced-topics/help-system.md'),
           help_doc_point('developer/notes.md', is_internal: true, id: 2)]
  )))
  assert(
    'the beforePack hook refuses a staged dump carrying internal documents',
    run_before_pack(tmp).include?('REJECTED'),
    run_before_pack(tmp)
  )
end

# Credential URL rule: each positive case is checked independently. Negative
# controls prove that headers, keyword arguments and prose are not violations.
section 'check_api_key_urls.rb'
[
  'url = "https://example.invalid/models?key=#{api_key}"',
  'url = "#{endpoint}&key=#{token}"',
  'query = "key=#{URI.encode_www_form_component(api_key)}"',
  'url = "https://example.invalid/?key=" + api_key',
  'url = "https://example.invalid/?key=obviously-fake-lint-fixture"',
  'url = "#{endpoint}&" + "key=" + api_key',
  "url = \"\#{endpoint}&\" + 'key=' +\n  api_key"
].map { |source| [:ruby, source] }.concat([
  'const url = `${base}?key=${apiKey}`;',
  'const query = "key=" + apiKey;',
  'const query = `key=${this.apiKey}`;',
  "const url = base + '&api_key=' + apiKey;"
].map { |source| [:js, source] }).concat([
  'url = f"{base}?key={api_key}"',
  'query = "key=" + api_key',
  'query = f"key={api_key}"'
].map { |source| [:py, source] }).each_with_index do |(kind, source), index|
  with_temp_file(FIXTURES[kind], source) do
    stdout, _stderr, status = run_lint('check_api_key_urls.rb')
    assert("detects credential URL case #{index + 1} (#{kind})",
           !status.success? && stdout.include?(FIXTURES[kind].relative_path_from(ROOT).to_s))
    assert("does not echo credential source case #{index + 1} (#{kind})", !stdout.include?(source))
  end
end
safe_source = <<~'RUBY'
  headers = { "x-goog-api-key" => api_key, "Authorization" => "Bearer #{api_key}" }
  call_api(api_key: api_key)
  message = "API key is required"
  # Migration note: never build "?key=#{api_key}".
  matcher = /[?&]key=/
  literal_matcher = /\?key=/
RUBY
with_temp_file(FIXTURES[:ruby], safe_source) do
  stdout, _stderr, status = run_lint('check_api_key_urls.rb')
  assert('accepts header auth, keyword arguments, comments and regexp matchers',
         status.success? && !stdout.include?(FIXTURES[:ruby].relative_path_from(ROOT).to_s))
end
{
  js: <<~'JS',
    const headers = { "x-goog-api-key": apiKey };
    // Migration note: never build "?key=" + apiKey.
    const sortKey = `sort_key=${column}`;
    const apiKeyMissing = "API key is required";
  JS
  py: <<~'PY'
    headers = {"x-goog-api-key": api_key}
    # Migration note: never build f"?key={api_key}".
    sort_query = f"sort_key={column}"
    message = "API key is required"
  PY
}.each do |kind, source|
  with_temp_file(FIXTURES[kind], source) do
    stdout, _stderr, status = run_lint('check_api_key_urls.rb')
    assert("accepts header auth, comments and unrelated key names (#{kind})",
           status.success? && !stdout.include?(FIXTURES[kind].relative_path_from(ROOT).to_s))
  end
end

# A copy whose root resolves to an empty tree reads no files. It must fail on
# the scan floors instead of reporting zero violations.
Dir.mktmpdir do |dir|
  copy = File.join(dir, 'scripts', 'lint', 'check_api_key_urls.rb')
  FileUtils.mkdir_p(File.dirname(copy))
  FileUtils.cp(LINT_DIR.join('check_api_key_urls.rb'), copy)
  stdout, _stderr, status = Open3.capture3('ruby', copy, chdir: dir)
  assert('fails when the scan reads no files', !status.success? && stdout.include?('expected at least'), stdout)
end

# Every lint that shares scan_floor.rb must fail on an empty tree instead of
# reporting it clean. Each copy gets scan_floor.rb beside it, as in the repo.
section 'scan floors (shared)'
%w[
  check_bare_ws_send.rb check_data_path_literals.rb check_docs_links.rb
  check_docs_parity.rb check_global_shadow_delegation.rb check_http_timeout.rb
  check_xhr_pair.rb
].each do |script|
  Dir.mktmpdir do |dir|
    lint_dir = File.join(dir, 'scripts', 'lint')
    FileUtils.mkdir_p(lint_dir)
    FileUtils.cp(LINT_DIR.join(script), lint_dir)
    FileUtils.cp(LINT_DIR.join('scan_floor.rb'), lint_dir)
    stdout, stderr, status = Open3.capture3('ruby', File.join(lint_dir, script), chdir: dir)
    assert("#{script} fails when the scan reads no files",
           !status.success? && stdout.include?('expected at least'), stdout + stderr)
  end
end

# Tracked-path allow list: exercised in a throwaway git repository so the
# real index is never touched. Hooks are disabled for the test commits.
section 'check_tracked_paths.rb'
def git_in(dir, *args)
  Open3.capture3('git', '-C', dir, '-c', 'core.hooksPath=/dev/null', '-c', 'user.name=lint',
                 '-c', 'user.email=lint@example.invalid', *args)
end

def tracked_paths_repo(allow_lines, files)
  Dir.mktmpdir do |dir|
    lint_dir = File.join(dir, 'scripts', 'lint')
    FileUtils.mkdir_p(lint_dir)
    FileUtils.cp(LINT_DIR.join('check_tracked_paths.rb'), lint_dir)
    File.write(File.join(lint_dir, 'tracked_paths.allow'), allow_lines.join("\n") + "\n")
    files.each do |name|
      FileUtils.mkdir_p(File.dirname(File.join(dir, name)))
      File.write(File.join(dir, name), "x\n")
    end
    git_in(dir, 'init', '-q')
    git_in(dir, 'add', '-A')
    yield dir, ->(*extra) { Open3.capture3('ruby', File.join(lint_dir, 'check_tracked_paths.rb'), *extra) }
  end
end

base_allow = %w[scripts/lint/*.{rb,allow} docs/**/*.md]
tracked_paths_repo(base_allow, %w[docs/a.md docs/sub/b.md]) do |_dir, run|
  stdout, _stderr, status = run.call
  assert('tracked_paths accepts allowed files', status.success?, stdout)
end
tracked_paths_repo(base_allow, %w[docs/a.md docs/.env]) do |_dir, run|
  stdout, _stderr, status = run.call
  assert('tracked_paths rejects a file no line allows', !status.success? && stdout.include?('docs/.env'), stdout)
end
tracked_paths_repo(base_allow, %w[docs/a.md docs/_lint_self_check.md]) do |_dir, run|
  stdout, _stderr, status = run.call
  assert('tracked_paths rejects a file of the lint self-test in an allowed place',
         !status.success? && stdout.include?('docs/_lint_self_check.md') && stdout.include?('self-test'), stdout)
end
tracked_paths_repo(base_allow + %w[icons/*.png], %w[docs/a.md]) do |_dir, run|
  stdout, _stderr, status = run.call
  assert('tracked_paths rejects a line that matches nothing', !status.success? && stdout.include?('icons/*.png'), stdout)
end
tracked_paths_repo(base_allow, %w[docs/a.md]) do |dir, run|
  git_in(dir, 'commit', '-q', '-m', 'clean')
  File.write(File.join(dir, 'docs', 'debug.log'), "x\n")
  git_in(dir, 'add', 'docs/debug.log')
  stdout, _stderr, status = run.call('--tree', 'HEAD')
  assert('tracked_paths --tree checks the commit, not the index', status.success?, stdout)
  stdout, _stderr, status = run.call
  assert('tracked_paths checks the index by default', !status.success? && stdout.include?('docs/debug.log'), stdout)
end
tracked_paths_repo(base_allow, %w[docs/a.md docs/debug.log]) do |dir, run|
  git_in(dir, 'commit', '-q', '-m', 'with a log')
  File.write(File.join(dir, 'scripts', 'lint', 'tracked_paths.allow'), (base_allow + %w[docs/*.log]).join("\n") + "\n")
  stdout, _stderr, status = run.call('--tree', 'HEAD')
  assert('tracked_paths --tree judges by the allow list in that commit', !status.success? && stdout.include?('docs/debug.log'), stdout)
end
tracked_paths_repo(base_allow, %w[docs/a.md docs/debug.log]) do |dir, run|
  File.write(File.join(dir, 'scripts', 'lint', 'tracked_paths.allow'), (base_allow + %w[docs/*.log]).join("\n") + "\n")
  stdout, _stderr, status = run.call
  assert('tracked_paths ignores an unstaged edit to the allow list', !status.success? && stdout.include?('docs/debug.log'), stdout)
end
tracked_paths_repo(base_allow, %w[docs/a.md]) do |_dir, run|
  stdout, _stderr, status = run.call('--tree')
  assert('tracked_paths --tree without a revision fails', !status.success? && stdout.include?('needs a revision'), stdout)
end
tracked_paths_repo(%w[scripts/lint/*.{rb,allow} docs/**/*.{md,txt}], %w[docs/a.md]) do |_dir, run|
  stdout, _stderr, status = run.call
  assert('tracked_paths rejects an unused brace alternative', !status.success? && stdout.include?('docs/**/*.txt'), stdout)
end
Dir.mktmpdir do |dir|
  lint_dir = File.join(dir, 'scripts', 'lint')
  FileUtils.mkdir_p(lint_dir)
  FileUtils.cp(LINT_DIR.join('check_tracked_paths.rb'), lint_dir)
  File.write(File.join(lint_dir, 'tracked_paths.allow'), "docs/**/*.md\n")
  stdout, _stderr, status = Open3.capture3('ruby', File.join(lint_dir, 'check_tracked_paths.rb'))
  assert('tracked_paths fails outside a git checkout', !status.success? && stdout.include?('refusing to pass'), stdout)
end

# ---------------------------------------------------------------------------
# Summary.
# ---------------------------------------------------------------------------
puts ''
failures = @results.count { |r| r.first == :fail }
total = @results.size
if failures.zero?
  puts "[lint:self_check] OK — #{total}/#{total} rule(s) detected their target."
  exit 0
else
  puts "[lint:self_check] #{failures}/#{total} rule(s) failed to detect their target."
  exit 1
end

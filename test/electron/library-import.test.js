// What `monadic.sh import-db` runs on the Library: wherever it fails or is
// stopped, the Library is the old one or the imported one, whole.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync, spawnSync } = require('child_process');

const MONADIC_SH = path.join(__dirname, '../../docker/monadic.sh');
const SCRIPT = fs.readFileSync(MONADIC_SH, 'utf8').match(/^library_import_script\(\) \{\n {2}cat <<'SCRIPT'\n([\s\S]*?)^SCRIPT$/m)[1];
const COMMANDS = ['mv', 'mkdir', 'cp', 'rm', 'rmdir', 'tar', 'chown', 'ls', 'stat'];
const PARTLY = 'for a; do case $a in -*) ;; *) find "$a" -type f 2>/dev/null | head -n 1 | while read -r f; do /bin/rm "$f"; done ;; esac; done; ';
const sha = (c) => c.repeat(64);

// Files of a folder with their contents, by path.
function tree(dir, at = '') {
  return Object.assign({}, ...fs.readdirSync(path.join(dir, at), { withFileTypes: true }).map((e) => {
    const name = path.join(at, e.name);
    return e.isDirectory() ? { [`${name}/`]: null, ...tree(dir, name) } : { [name]: fs.readFileSync(path.join(dir, name), 'utf8') };
  }));
}

function write(dir, files) {
  for (const [name, text] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(dir, name)), { recursive: true });
    fs.writeFileSync(path.join(dir, name), text);
  }
}

const OLD = { 'collections/library/config.json': '{}', 'collections/only_old/config.json': '{}', 'collections/library/a': 'old a', 'collections/only_old/b': 'old b', 'aliases/data.json': 'old', 'raft_state.json': 'old' };
const NEW = { 'collections/library/config.json': '{}', 'collections/only_new/config.json': '{}', 'collections/library/a': 'new a', 'collections/only_new/c': 'new c', 'raft_state.json': 'new', '.version': 'new' };

describe('importing the Library', () => {
  let bin;

  beforeAll(() => {
    bin = fs.mkdtempSync(path.join(os.tmpdir(), 'library-import-bin-'));
    for (const command of COMMANDS) {
      const real = command === 'stat' ? 'sh -c \'echo "$(id -u):$(id -g)"\''
        : execFileSync('sh', ['-c', `PATH=/usr/bin:/bin:/usr/sbin:/sbin command -v ${command}`], { encoding: 'utf8' }).trim();
      fs.writeFileSync(path.join(bin, command), `#!/bin/sh
echo ${command} >> "$COUNT"
if [ "$(wc -l < "$COUNT")" -eq "$NTH" ]; then
  [ "$MODE" = kill ] || exit 1
  ${command === 'rm' ? PARTLY : ''}kill -9 0
fi
exec ${real} "$@"
`, { mode: 0o755 });
    }
  });

  afterAll(() => {
    fs.rmSync(bin, { recursive: true, force: true });
  });

  let home;
  let db;
  let library;
  let file;

  const state = () => ({ db: tree(db), originals: tree(path.join(library, 'originals')), beside: fs.readdirSync(library) });

  beforeEach(() => {
    home = fs.mkdtempSync(path.join(os.tmpdir(), 'library-import-'));
    reset();
  });

  afterEach(() => {
    fs.rmSync(home, { recursive: true, force: true });
  });

  function reset() {
    for (const dir of ['db', 'library', 'made', 'count']) fs.rmSync(path.join(home, dir), { recursive: true, force: true });
    [db, library, file] = ['db', 'library', 'export.tar.gz'].map((name) => path.join(home, name));
    write(db, OLD);
    write(library, { [`originals/${sha('a')}`]: 'old original' });
  }

  function pack(files, names = ['qdrant', 'library']) {
    const made = path.join(home, 'made');
    fs.rmSync(made, { recursive: true, force: true });
    write(made, files);
    execFileSync('tar', ['czf', file, '-C', made, ...names]);
  }
  const packNew = () => pack({
    ...Object.fromEntries(Object.entries(NEW).map(([name, text]) => [`qdrant/${name}`, text])),
    [`library/originals/${sha('b')}`]: 'new original',
    'library/originals/notes.txt': 'not an original',
  });

  // Commands that do what they are named for (stat: GNU's -c, which the
  // import's container has, on any system), but for the nth one called:
  // it fails ("fail"), or everything is killed before it runs, or with one
  // file removed if it is rm ("kill").
  function run(mode = 'none', nth = 0, what = 'import') {
    const count = path.join(home, 'count');
    fs.writeFileSync(count, '');
    const ran = spawnSync('sh', ['-c', SCRIPT, 'library-import', what, path.basename(file), db, library, home], {
      detached: true, // a process group of its own, for "kill"
      encoding: 'utf8',
      env: { PATH: `${bin}:/usr/bin:/bin:/usr/sbin:/sbin`, COUNT: count, MODE: mode, NTH: String(nth) },
    });
    return { ...ran, calls: fs.readFileSync(count, 'utf8').split('\n').length - 1 };
  }

  const recover = () => {
    const ran = run('none', 0, 'recover');
    expect(ran.stderr).toBe('');
    expect(ran.status).toBe(0);
  };

  function wholeStates() {
    const old = state();
    packNew();
    const ran = run();
    expect(ran.stderr).toBe('');
    expect(ran.status).toBe(0);
    return { old, imported: state(), calls: ran.calls };
  }

  test('replaces the database and the originals, and leaves nothing beside them', () => {
    const { imported } = wholeStates();
    const files = Object.fromEntries(Object.entries(imported.db).filter(([, text]) => text !== null));
    expect(files).toEqual(NEW);
    expect(imported.originals).toEqual({ [sha('b')]: 'new original' });
    expect(imported.beside).toEqual(['originals']);
  });

  test('takes an older export, of the database alone, and keeps the originals', () => {
    pack(NEW, ['.']);
    expect(run().status).toBe(0);
    expect(Object.fromEntries(Object.entries(tree(db)).filter(([, text]) => text !== null))).toEqual(NEW);
    expect(tree(path.join(library, 'originals'))).toEqual({ [sha('a')]: 'old original' });
  });

  test('changes nothing for a file that is damaged or holds something else', () => {
    const old = state();
    fs.writeFileSync(file, 'not an archive');
    expect(run().status).not.toBe(0);
    expect(state()).toEqual(old);
    for (const files of [{ 'qdrant/readme.txt': 'x' }, { 'qdrant/collections/library/a': 'no settings' }]) {
      pack({ ...files, 'library/originals/y': 'y' });
      expect(run().status).not.toBe(0);
      expect(state()).toEqual(old);
    }
  });

  test('takes an export of an empty Library', () => {
    pack({ 'qdrant/collections/.keep': '', 'qdrant/raft_state.json': 'new' }, ['qdrant']);
    expect(run().status).toBe(0);
    expect(tree(db)).toEqual({ 'collections/': null, 'collections/.keep': '', 'raft_state.json': 'new' });
    expect(tree(path.join(library, 'originals'))).toEqual({});
  });

  test('keeps the old Library whole when any step fails', () => {
    const { old, imported, calls } = wholeStates();
    expect(calls).toBeGreaterThan(20);
    const ended = new Set();
    for (let nth = 1; nth <= calls; nth += 1) {
      reset();
      const ran = run('fail', nth);
      if (ran.status === 0) recover(); // only what was left to remove
      expect({ nth, ...state() }).toEqual({ nth, ...(ran.status === 0 ? imported : old) });
      ended.add(ran.status === 0);
    }
    expect(ended.size).toBe(2);
  }, 60000);

  // After a kill the mark is there for whatever uses the data next, and
  // ending the import gives the old Library or the new one, whole; also
  // when that is killed too, at any step.
  test('is the old Library or the new one, whole, after being killed at any step', () => {
    const { old, imported, calls } = wholeStates();
    const seen = new Set();
    const again = {};
    const settled = (at) => {
      recover();
      const now = state();
      const which = now.db['raft_state.json'];
      expect({ ...at, ...now }).toEqual({ ...at, ...(which === 'new' ? imported : old) });
      return which;
    };
    for (let nth = 1; nth <= calls; nth += 1) {
      reset();
      expect(run('kill', nth).signal).toBe('SIGKILL');
      const marked = fs.existsSync(path.join(library, '.import-unfinished'));
      if (!marked) expect({ nth, ...state() }).toEqual({ nth, ...(seen.has('new') ? imported : old) });
      for (const at of ['.import-leaving', '.import-old', '.import-done']) {
        if (fs.existsSync(path.join(db, at))) again[at] = nth;
      }
      seen.add(settled({ nth }));
    }
    expect([...seen]).toEqual(['old', 'new']);
    expect(Object.keys(again)).toHaveLength(3);
    for (const nth of Object.values(again)) {
      for (let second = 1, ended = false; !ended; second += 1) {
        reset();
        run('kill', nth);
        ended = run('kill', second, 'recover').signal !== 'SIGKILL';
        settled({ nth, second });
      }
    }
  }, 60000);
});

// What monadic.sh does around it, with docker replaced by a stand-in: the
// names of the containers that run are the files of a folder.
describe('using the Library', () => {
  const text = fs.readFileSync(MONADIC_SH, 'utf8');
  const fn = (name) => text.match(new RegExp(`^${name}\\(\\) \\{\\n[\\s\\S]*?^\\}$`, 'm'))[0];
  const QDRANT = 'monadic-chat-qdrant-container';
  let home;
  let mark;

  // ends: how the import's container ends, by what it is asked for
  function call(name, { running = [], marked = false, ends = {}, stops = true, silent = false, lockable = true, volumes = 'monadic-chat-qdrant-data' } = {}) {
    ['up', 'calls'].forEach((left) => fs.rmSync(path.join(home, left), { recursive: true, force: true }));
    fs.mkdirSync(path.join(home, 'up'));
    running.forEach((container) => fs.writeFileSync(path.join(home, 'up', container), ''));
    fs.mkdirSync(path.join(home, 'monadic/library'), { recursive: true });
    write(home, { 'monadic/data/monadic-qdrant.tar.gz': 'x' });
    if (marked) fs.writeFileSync(mark, '');
    const script = `
      docker_stub() {
        case "$1" in
          ps) ${silent ? 'return 1' : 'ls "$HOME/up"'} ;;
          volume) ${volumes ? `[ "$2" = inspect ] || echo "${volumes}"` : '[ "$2" = inspect ]'} ;;
          stop) echo stop >> "$HOME/calls"; ${stops ? 'rm -f "$HOME/up/$2"' : 'return 1'} ;;
          start) echo start >> "$HOME/calls" ;;
          run)
            case "$*" in *"library-import import "*) what=import ;; *"library-import recover "*) what=recover ;; *) what=export ;; esac
            echo "$what" >> "$HOME/calls"
            case "$what" in
              import) ${ends.import || 'true'} ;;
              recover) ${ends.recover || 'rm -f "$MARK"'} ;;
              export) ${ends.export || 'true'} ;;
            esac ;;
        esac
      }
      DOCKER=docker_stub; HOME_DIR=$HOME; MARK="${mark}"; LIBRARY_COPY_CONTAINER=monadic-chat-library-copy; LIBRARY_LOCK_TRIES=2; LIBRARY_LOCK_FILE=$HOME/${lockable ? 'lock' : 'none/lock'}
      attr_text() { printf '%s' "$1"; }
      library_import_script() { echo true; }
      ${['container_runs', 'stop_library_service', 'library_copy_run', 'library_import_run', 'report_library_busy', 'report_library_lock_failed', 'file_lock', 'library_lock', 'library_unlock', 'library_begin', 'report_docker_unusable', 'library_copy_idle', 'settle_library_import', 'library_file', 'import_db', 'export_db'].map(fn).join('\n')}
      ${name}`;
    const ran = spawnSync('bash', ['-c', script], { encoding: 'utf8', env: { PATH: process.env.PATH, HOME: home } });
    expect(ran.stderr).toBe('');
    const calls = path.join(home, 'calls');
    return { status: ran.status, said: (ran.stdout.match(/console\.\w+/g) || []), calls: fs.existsSync(calls) ? fs.readFileSync(calls, 'utf8').trim().split('\n') : [] };
  }

  beforeEach(() => {
    home = fs.mkdtempSync(path.join(os.tmpdir(), 'library-use-'));
    mark = path.join(home, 'monadic/library/.import-unfinished');
  });

  afterEach(() => {
    fs.rmSync(home, { recursive: true, force: true });
  });

  test('keeps the mark while docker does not say, and drops it when the data was removed', () => {
    const again = (given) => {
      fs.rmSync(home, { recursive: true, force: true });
      fs.mkdirSync(home);
      return [call('settle_library_import', { marked: true, ...given }), fs.existsSync(mark)];
    };
    expect(again({ silent: true })).toEqual([{ status: 1, said: ['console.dockerUnusable'], calls: [] }, true]);
    expect(again({ silent: true, marked: false })[0]).toEqual({ status: 1, said: ['console.dockerUnusable'], calls: [] });
    expect(again({ volumes: '' })).toEqual([{ status: 1, said: ['console.dbRecoverFailed'], calls: [] }, true]);
    expect(again({ volumes: 'another' })).toEqual([{ status: 0, said: [], calls: [] }, false]);
  });

  test('an export says how it ended, and is not made with the service running', () => {
    const each = (name, given) => {
      fs.rmSync(home, { recursive: true, force: true });
      fs.mkdirSync(home);
      return call(name, { running: [QDRANT], ...given });
    };
    expect(each('export_db', {})).toEqual({ status: 0, said: ['console.dbExported'], calls: ['stop', 'export', 'start'] });
    expect(each('export_db monadic-qdrant-temp-0123456789abcdef.tar.gz', {})).toEqual({ status: 0, said: [], calls: ['stop', 'export', 'start'] });
    expect(each('export_db', { ends: { export: 'return 1' } })).toEqual({ status: 1, said: ['console.dbExportFailed'], calls: ['stop', 'export', 'start'] });
    expect(each('export_db', { stops: false }).calls).not.toContain('export');
    expect(each('export_db', { silent: true }).calls).toEqual([]);
    expect(each('import_db', { silent: true }).calls).toEqual([]);
  });

  test('takes no file but the export and the app\'s temporary ones', () => {
    for (const name of ['../x', 'other.tar.gz', 'monadic-qdrant-temp-../x.tar.gz', 'monadic-qdrant-temp-a b.tar.gz', 'monadic-qdrant-temp-.tar.gz', 'monadic-qdrant-temp-0123456789abcdef.tar.gz\\nx', '--help']) {
      fs.rmSync(home, { recursive: true, force: true });
      fs.mkdirSync(home);
      expect(call(`import_db '${name}'`)).toEqual({ status: 1, said: [], calls: [] });
    }
  });

  test('asks nothing of docker when no import was stopped', () => {
    expect(call('settle_library_import')).toEqual({ status: 0, said: [], calls: [] });
  });

  test('ends a stopped import first, with the service stopped', () => {
    expect(call('settle_library_import', { marked: true, running: [QDRANT] })).toEqual({ status: 0, said: [], calls: ['stop', 'recover'] });
  });

  test.each([
    ['the old data could not be put back', { marked: true, ends: { recover: 'return 1' } }, 'console.dbRecoverFailed'],
    ['the service could not be stopped', { marked: true, running: [QDRANT], stops: false }, 'console.dbRecoverFailed'],
    ['an import or export runs', { running: ['monadic-chat-library-copy'] }, 'console.dbBusy']
  ])('is refused when %s', (_name, given, message) => {
    for (const name of ['settle_library_import', 'export_db', 'import_db']) {
      fs.rmSync(home, { recursive: true, force: true });
      fs.mkdirSync(home);
      const { status, said, calls } = call(name, given);
      expect(status).not.toBe(0);
      expect(said).toEqual([message]);
      expect(calls).not.toEqual(expect.arrayContaining(['export']));
      expect(calls).not.toEqual(expect.arrayContaining(['import']));
      expect(calls).not.toEqual(expect.arrayContaining(['start']));
    }
  });

  test('an import says how it ended, and the service starts again on whole data only', () => {
    const each = (given) => {
      fs.rmSync(home, { recursive: true, force: true });
      fs.mkdirSync(home);
      return call('import_db', { running: [QDRANT], ...given });
    };
    expect(each({})).toEqual({ status: 0, said: ['console.dbImported'], calls: ['stop', 'import', 'start'] });
    expect(each({ ends: { import: 'return 1' } })).toEqual({ status: 1, said: ['console.dbImportFailed'], calls: ['stop', 'import', 'start'] });
    expect(each({ ends: { import: ': > "$MARK"; return 1', recover: 'return 1' } }))
      .toEqual({ status: 1, said: ['console.dbImportFailed', 'console.dbRecoverFailed'], calls: ['stop', 'import', 'recover'] });
    const unstopped = each({ stops: false });
    expect(unstopped.status).toBe(1);
    expect(unstopped.calls).not.toContain('import');
  });

  test('whatever starts the service settles first', () => {
    const before = (body, what) => {
      expect(body.indexOf(what)).toBeGreaterThan(0);
      const at = body.lastIndexOf('library_begin || ', body.indexOf(what));
      expect(at).toBeGreaterThan(0);
      return body.slice(at, body.indexOf(what));
    };
    const build = text.match(/^build\)\n[\s\S]*?^ {2};;$/m)[0];
    // A first look, and the lock let go for the long part
    expect(before(build, 'remove_containers')).toMatch(/library_unlock/);
    expect(before(fn('start_docker_compose'), 'build_docker_compose')).toMatch(/library_unlock/);
    // Right before every bring-up of the whole, with nothing slow between
    const ups = [fn('start_docker_compose'), build].flatMap((body) => body.split(' up -d"').slice(0, -1)
      .filter((part) => part.split('\n').at(-1).includes('ALL_PROFILES_UP')));
    expect(ups).toHaveLength(3);
    for (const part of ups) expect(part.match(/library_begin (?![\s\S]*library_begin )[\s\S]*$/)[0]).not.toMatch(/build_|pull|sleep/);
  });

  // Whether another process finds the lock taken
  const held = '! bash "$HOME/take.sh"';
  const takeScript = () => fs.writeFileSync(path.join(home, 'take.sh'), `${fn('file_lock')}\nexec 9>>"$HOME/lock"; file_lock take`);

  test.each(['import_db', 'export_db'])('%s holds the lock while it copies, and lets go of it', (name) => {
    takeScript();
    expect(call(name, { ends: { import: held, export: held } }).status).toBe(0);
    expect(call(`${name} && { bash "$HOME/take.sh"; exit $?; }`).status).toBe(0);
  });

  test('nothing uses the data when it cannot be locked', () => {
    for (const name of ['import_db', 'export_db', 'library_begin']) {
      expect(call(name, { lockable: false, marked: true, running: [QDRANT] })).toEqual({ status: 1, said: ['console.dbLockFailed'], calls: [] });
      expect(call(`file_lock() { return 2; }; ${name}`, { running: [QDRANT] })).toEqual({ status: 1, said: ['console.dbLockFailed'], calls: [] });
    }
  });

  // Two scripts at once: whichever comes second waits until the first has
  // brought the service up, or is done with the data.
  test('one brings the service up or copies the data at a time', () => {
    const script = path.join(home, 'one.sh');
    fs.writeFileSync(script, `
      LIBRARY_LOCK_FILE=$HOME/lock; LIBRARY_LOCK_TRIES=$2
      ${['report_library_busy', 'report_library_lock_failed', 'file_lock', 'library_lock', 'library_unlock'].map(fn).join('\n')}
      library_lock || { echo "$1 refused" >> "$HOME/calls"; exit 1; }
      echo "$1 in" >> "$HOME/calls"; sleep "$3"; echo "$1 out" >> "$HOME/calls"
      [ "$4" != killed ] || kill -9 $$
      [ "$4" != copying ] || { sleep 2 & kill -9 $$; }
      library_unlock; library_lock; exit 0`);
    const go = (lines) => {
      fs.rmSync(path.join(home, 'calls'), { force: true });
      spawnSync('bash', ['-c', lines.replace(/RUN/g, `bash "${script}"`)], { env: { PATH: process.env.PATH, HOME: home } });
      return fs.readFileSync(path.join(home, 'calls'), 'utf8').trim().split('\n');
    };
    expect(go('RUN one 5 1 & sleep 0.4; RUN two 5 0; wait')).toEqual(['one in', 'one out', 'two in', 'two out']);
    expect(go('RUN one 5 2 & sleep 0.4; RUN two 1 0; wait')).toEqual(['one in', 'two refused', 'one out']);
    expect(go('RUN one 5 0 killed; RUN two 0 0')).toEqual(['one in', 'one out', 'two in', 'two out']);
    // Killed with its docker command still at work
    expect(go('RUN one 5 0 copying; RUN two 0 0; sleep 2; RUN three 0 0')).toEqual(['one in', 'one out', 'two refused', 'three in', 'three out']);
  }, 20000);

  test('an import or export is not stopped in the middle by a rebuild or an uninstall', () => {
    expect(fn('remove_containers')).toMatch(/\[ "\$\{container\}" = "\$\{LIBRARY_COPY_CONTAINER\}" \] \|\| remove_container/);
    expect(text).toMatch(/^remove\)\n {2}library_lock && library_copy_idle \|\| exit 1\n {2}remove_containers$/m);
    expect(text.match(/library_copy_run \\$/gm)).toHaveLength(2);
    expect(text).toMatch(/library_begin \|\| exit 1\n\s*bring_up_one qdrant\n\s*library_unlock\n/);
    expect(text.match(/bring_up_one qdrant/g)).toHaveLength(1);
  });
});

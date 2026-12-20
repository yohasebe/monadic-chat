// 1Password references in config/env are read on the host by the app. These
// cases run the real reader against a stand-in op CLI (a script; no 1Password
// is involved) and pin: one `op inject` for all references, per-key reads only
// to explain a failure, failures reported as codes (op's message, which can
// repeat the reference, is never passed on), and values kept for the app run.
const fs = require('fs');
const os = require('os');
const path = require('path');

const {
  isReference, injectCall, referencesIn, opCandidates, isRunnable, locateOp, run, classify, startedAtFrom,
  resolveReferences, resolveOne, failureNotices, SecretCache
} = require('../../app/op_references');

// A fake op: `inject` replaces each `{{ op://V/ITEM/f }}` in the template on
// stdin with `value-ITEM`, as op does, and fails when an item is "missing",
// with the reference in the message. A file named "locked" beside it makes
// every call fail as not signed in. Like op 2.41, it takes stdin only from
// a pipe (a child of Node gets a socket). Each call's command is appended to
// calls.log beside it, and its whole argv to argv.log. (Files, not
// environment variables: changes to process.env in a test do not reach
// spawned children.)
const FAKE_OP = `#!/usr/bin/env node
const fs = require('fs');
const path = require('path');
const here = path.dirname(process.argv[1]);
const [cmd] = process.argv.slice(2);
fs.appendFileSync(path.join(here, 'calls.log'), cmd + '\\n');
fs.appendFileSync(path.join(here, 'argv.log'), process.argv.slice(2).join(' ') + '\\n');
if (process.platform !== 'win32' && !fs.fstatSync(0).isFIFO()) {
  process.stderr.write('[ERROR] expected data on stdin but none found');
  process.exit(1);
}
const input = fs.readFileSync(0, 'utf8');
const item = ref => ref.split('/')[3];
if (fs.existsSync(path.join(here, 'locked'))) {
  process.stderr.write('[ERROR] You are not currently signed in. Please run op signin');
  process.exit(1);
}
if (cmd === 'inject') {
  const out = input.replace(/\\{\\{\\s*(op:\\/\\/[^}\\s]+)\\s*\\}\\}/g, (_m, ref) => {
    if (item(ref) === 'missing') {
      process.stderr.write('[ERROR] "' + ref + '" isn\\'t an item');
      process.exit(1);
    }
    const special = { multiline: 'first\\nsecond', trailingcr: 'end\\r', cronly: '\\r', trailingnl: 'end\\n' };
    return special[item(ref)] !== undefined ? special[item(ref)] : 'value-' + item(ref);
  });
  // Like op, it ends its output with one newline.
  process.stdout.write(out.endsWith('\\n') ? out : out + '\\n');
} else {
  process.stderr.write('[ERROR] unexpected command ' + cmd);
  process.exit(1);
}
`;

let dir;
let op;
let log;
const calls = () => (fs.existsSync(log) ? fs.readFileSync(log, 'utf8').split('\n').filter(Boolean) : []);

beforeEach(() => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), 'op-refs-'));
  op = path.join(dir, 'op');
  log = path.join(dir, 'calls.log');
  fs.writeFileSync(op, FAKE_OP, { mode: 0o755 });
});

afterEach(() => {
  fs.rmSync(dir, { recursive: true, force: true });
});

const REFS = {
  OPENAI_API_KEY: 'op://Test/OPENAI/credential',
  GEMINI_API_KEY: 'op://Test/GEMINI/credential'
};

describe('finding references', () => {
  test('only values that start with op:// are references', () => {
    expect(isReference('op://Test/A/credential')).toBe(true);
    expect(isReference('sk-plain-value')).toBe(false);
    expect(isReference(' op://Test/A/credential')).toBe(false);
    expect(isReference(undefined)).toBe(false);
    expect(referencesIn({ A_API_KEY: 'op://Test/A/credential', B_API_KEY: 'plain', DISTRIBUTED_MODE: 'off' }))
      .toEqual({ A_API_KEY: 'op://Test/A/credential' });
  });

  test('looks beyond PATH for op, since a GUI app does not inherit the shell PATH', () => {
    const mac = opCandidates('darwin', { PATH: '/usr/bin' });
    expect(mac).toEqual(expect.arrayContaining(['/usr/bin/op', '/opt/homebrew/bin/op', '/usr/local/bin/op']));
    expect(opCandidates('darwin', { MONADIC_OP_CLI: '/x/op' })).toEqual(['/x/op']);
    expect(locateOp(['/nope/op', op])).toBe(op);
    expect(locateOp(['/nope/op'])).toBeNull();
  });

  test('skips a candidate it may not run and takes the next one', () => {
    const stray = path.join(dir, 'stray-op');
    fs.writeFileSync(stray, '', { mode: 0o644 });
    expect(isRunnable(stray, 'darwin')).toBe(false);
    expect(isRunnable(dir, 'darwin')).toBe(false);
    expect(isRunnable(op, 'darwin')).toBe(true);
    expect(locateOp([stray, dir, op])).toBe(op);
  });
});

describe('talking to monadic.sh', () => {
  test('gives up on a command that does not answer, instead of waiting for ever', async () => {
    const stuck = path.join(dir, 'stuck');
    fs.writeFileSync(stuck, '#!/bin/sh\nsleep 30\n', { mode: 0o755 });
    const started = Date.now();
    const result = await run(stuck, [], 'payload', 300);
    expect(result.code).toBe(-1);
    expect(classify(result.stderr)).toBe('timeout');
    expect(Date.now() - started).toBeLessThan(5000);
  });

  test('takes only a Docker timestamp from a successful call as the container start', () => {
    const at = '2026-10-04T13:45:01.123456789Z';
    expect(startedAtFrom({ code: 0, stdout: `${at}\n` })).toBe(at);
    expect(startedAtFrom({ code: 0, stdout: `${at}\r\n` })).toBe(at);
    expect(startedAtFrom({ code: 0, stdout: `Welcome to Ubuntu\n${at}\n` })).toBe(at);
    expect(startedAtFrom({ code: 0, stdout: '' })).toBeNull();
    expect(startedAtFrom({ code: 1, stdout: `${at}\n` })).toBeNull();
    expect(startedAtFrom({ code: -1, stdout: '' })).toBeNull();
    expect(startedAtFrom({ code: 0, stdout: 'Error: No such object\n' })).toBeNull();
    expect(startedAtFrom({ code: 0, stdout: `${at}\nsomething after\n` })).toBeNull();
  });
});

describe('the op inject command', () => {
  test('hands the template to op through a pipe, with op\'s path as an argument', () => {
    const [cmd, args] = injectCall('/opt/op dir/op', 'darwin');
    expect(cmd).toBe('/bin/sh');
    expect(args[0]).toBe('-c');
    expect(args[2]).toBe('/opt/op dir/op');
    expect(args[1]).not.toContain('/opt/op dir/op');
    expect(injectCall('/opt/op', 'linux')[0]).toBe('/bin/sh');
  });

  test('runs op directly on Windows', () => {
    expect(injectCall('C:\\op.exe', 'win32')).toEqual(['C:\\op.exe', ['inject']]);
  });

  test('stops op itself, not only the shell, at the timeout', async () => {
    if (process.platform === 'win32') return;
    const stuck = path.join(dir, 'stuck-op');
    fs.writeFileSync(stuck, '#!/bin/sh\necho $$ > "$(dirname "$0")/stuck.pid"\nexec sleep 30\n', { mode: 0o755 });
    const [cmd, args] = injectCall(stuck);
    const result = await run(cmd, args, 'payload', 500);
    expect(classify(result.stderr)).toBe('timeout');
    const pid = Number(fs.readFileSync(path.join(dir, 'stuck.pid'), 'utf8'));
    await new Promise(resolve => setTimeout(resolve, 300));
    expect(() => process.kill(pid, 0)).toThrow();
  });
});

describe('reading references', () => {
  test('reads every reference with a single op inject', async () => {
    const { values, failures } = await resolveReferences(REFS, { op });
    expect(values).toEqual({ OPENAI_API_KEY: 'value-OPENAI', GEMINI_API_KEY: 'value-GEMINI' });
    expect(failures).toEqual({});
    expect(calls()).toEqual(['inject']);
  });

  test('when one fails, reads each on its own to tell which, and keeps the rest', async () => {
    const refs = { ...REFS, XAI_API_KEY: 'op://Test/missing/credential' };
    const { values, failures } = await resolveReferences(refs, { op });
    expect(values).toEqual({ OPENAI_API_KEY: 'value-OPENAI', GEMINI_API_KEY: 'value-GEMINI' });
    expect(failures).toEqual({ XAI_API_KEY: 'notFound' });
    expect(calls()).toEqual(['inject', 'inject', 'inject', 'inject']);
  });

  test('keeps a value that spans lines whole, in one read and in the per-key reads', async () => {
    const refs = { ...REFS, SERVICE_PASSWORD: 'op://Test/multiline/password' };
    const together = await resolveReferences(refs, { op });
    expect(together.values.SERVICE_PASSWORD).toBe('first\nsecond');
    expect(together.values.OPENAI_API_KEY).toBe('value-OPENAI');
    expect(calls()).toEqual(['inject']);

    const oneByOne = await resolveReferences({ ...refs, XAI_API_KEY: 'op://Test/missing/credential' }, { op });
    expect(oneByOne.values.SERVICE_PASSWORD).toBe('first\nsecond');
  });

  test('keeps a carriage return that belongs to the value', async () => {
    const refs = { A_PASSWORD: 'op://Test/trailingcr/password', B_PASSWORD: 'op://Test/cronly/password' };
    const together = await resolveReferences(refs, { op });
    expect(together.values).toEqual({ A_PASSWORD: 'end\r', B_PASSWORD: '\r' });
    const oneByOne = await resolveReferences({ ...refs, XAI_API_KEY: 'op://Test/missing/credential' }, { op });
    expect(oneByOne.values).toEqual({ A_PASSWORD: 'end\r', B_PASSWORD: '\r' });
  });

  test('keeps no newline of op\'s own, and a value\'s own trailing newline, read together or one by one', async () => {
    const refs = { OPENAI_API_KEY: 'op://Test/openai/credential', A_PASSWORD: 'op://Test/trailingnl/password' };
    const together = await resolveReferences(refs, { op });
    expect(together.values).toEqual({ OPENAI_API_KEY: 'value-openai', A_PASSWORD: 'end\n' });
    const oneByOne = await resolveReferences({ ...refs, XAI_API_KEY: 'op://Test/missing/credential' }, { op });
    expect(oneByOne.values).toEqual({ OPENAI_API_KEY: 'value-openai', A_PASSWORD: 'end\n' });
    expect(await resolveOne('op://Test/openai/credential', { op })).toEqual({ value: 'value-openai' });
  });

  test('never puts a reference in argv', async () => {
    const refs = { ...REFS, XAI_API_KEY: 'op://Test/missing/credential' };
    await resolveReferences(refs, { op });
    const argv = fs.readFileSync(path.join(dir, 'argv.log'), 'utf8');
    expect(argv.split('\n').filter(Boolean)).toEqual(['inject', 'inject', 'inject', 'inject']);
    expect(argv).not.toContain('op://');
  });

  test('reports a locked 1Password per key, with a code and not op\'s message', async () => {
    fs.writeFileSync(path.join(dir, 'locked'), '');
    const { values, failures } = await resolveReferences(REFS, { op });
    expect(values).toEqual({});
    expect(failures).toEqual({ OPENAI_API_KEY: 'notSignedIn', GEMINI_API_KEY: 'notSignedIn' });
  });

  test('asks a locked 1Password for each key once', async () => {
    fs.writeFileSync(path.join(dir, 'locked'), '');
    const refs = { ...REFS, XAI_API_KEY: 'op://Test/XAI/credential' };
    const { failures } = await resolveReferences(refs, { op });
    expect(Object.keys(failures)).toEqual(Object.keys(refs));
    expect(calls()).toEqual(['inject', 'inject', 'inject', 'inject']);
  });

  test('reports every key when op is not installed, without running anything', async () => {
    const { values, failures } = await resolveReferences(REFS, { op: null });
    expect(values).toEqual({});
    expect(failures).toEqual({ OPENAI_API_KEY: 'opMissing', GEMINI_API_KEY: 'opMissing' });
    expect(calls()).toEqual([]);
  });

  test('a failure never carries the reference text', async () => {
    const refs = { XAI_API_KEY: 'op://SecretVault/missing/credential' };
    const result = await resolveReferences(refs, { op });
    expect(JSON.stringify(result)).not.toContain('SecretVault');
    expect(classify('[ERROR] "op://SecretVault/x/y" isn\'t an item')).toBe('notFound');
  });
});

// A runner that answers from a script instead of running anything. Each read
// of one reference takes the next answer listed for its item: 'ok', 'empty'
// (op succeeds with no value) or the text op prints for a failure. The read
// of all references fails with the text given as `all`.
const scripted = (answers, all = '[ERROR] something else') => {
  const left = Object.fromEntries(Object.entries(answers).map(([item, list]) => [item, [...list]]));
  const asked = [];
  const runner = async (_cmd, _args, template) => {
    const items = [...template.matchAll(/op:\/\/Test\/([^/]+)\//g)].map(match => match[1]);
    if (items.length !== 1) {
      asked.push('all');
      return { code: 1, stdout: '', stderr: all };
    }
    asked.push(items[0]);
    const answer = left[items[0]].shift();
    if (answer === 'ok') return { code: 0, stdout: `value-${items[0]}\n`, stderr: '' };
    if (answer === 'empty') return { code: 0, stdout: '\n', stderr: '' };
    return { code: 1, stdout: '', stderr: answer };
  };
  return { runner, asked };
};
const DECLINED = '[ERROR] authorization prompt dismissed';
const LOCKED = '[ERROR] You are not currently signed in. Please run op signin';
const OTHER = '[ERROR] something else';
const THREE = { ...REFS, XAI_API_KEY: 'op://Test/XAI/credential' };

describe('reading one by one', () => {
  test('keeps what was read before 1Password declined, and reads no further', async () => {
    const { runner, asked } = scripted({ OPENAI: ['ok'], GEMINI: [DECLINED], XAI: ['ok'] });
    const { values, failures } = await resolveReferences(THREE, { op: 'op', runner });
    expect(values).toEqual({ OPENAI_API_KEY: 'value-OPENAI' });
    expect(failures).toEqual({ GEMINI_API_KEY: 'cancelled', XAI_API_KEY: 'cancelled' });
    expect(asked).toEqual(['all', 'OPENAI', 'GEMINI']);
  });

  test('reads no further after 1Password did not answer in time', async () => {
    const { runner, asked } = scripted({ OPENAI: ['timeout'], GEMINI: ['ok'], XAI: ['ok'] });
    const { values, failures } = await resolveReferences(THREE, { op: 'op', runner });
    expect(values).toEqual({});
    expect(failures).toEqual({ OPENAI_API_KEY: 'timeout', GEMINI_API_KEY: 'timeout', XAI_API_KEY: 'timeout' });
    expect(asked).toEqual(['all', 'OPENAI']);
  });

  test('reads a key again when it failed for no reason of its own and another key was read', async () => {
    const { runner, asked } = scripted({ OPENAI: ['[ERROR] something else', 'ok'], GEMINI: ['ok'], XAI: ['ok'] });
    const { values, failures } = await resolveReferences(THREE, { op: 'op', runner });
    expect(values).toEqual({ OPENAI_API_KEY: 'value-OPENAI', GEMINI_API_KEY: 'value-GEMINI', XAI_API_KEY: 'value-XAI' });
    expect(failures).toEqual({});
    expect(asked).toEqual(['all', 'OPENAI', 'GEMINI', 'XAI', 'OPENAI']);
  });

  test('reads a key again once only', async () => {
    const { runner, asked } = scripted({ OPENAI: ['[ERROR] something else', '[ERROR] something else', 'ok'], GEMINI: ['ok'], XAI: ['ok'] });
    const { failures } = await resolveReferences(THREE, { op: 'op', runner });
    expect(failures).toEqual({ OPENAI_API_KEY: 'failed' });
    expect(asked).toEqual(['all', 'OPENAI', 'GEMINI', 'XAI', 'OPENAI']);
  });

  test('reads no key again when none was read', async () => {
    const error = ['[ERROR] something else', 'ok'];
    const { runner, asked } = scripted({ OPENAI: [...error], GEMINI: [...error], XAI: [...error] });
    const { values, failures } = await resolveReferences(THREE, { op: 'op', runner });
    expect(values).toEqual({});
    expect(failures).toEqual({ OPENAI_API_KEY: 'failed', GEMINI_API_KEY: 'failed', XAI_API_KEY: 'failed' });
    expect(asked).toEqual(['all', 'OPENAI', 'GEMINI', 'XAI']);
  });

  test('does not read again a key whose reference points nowhere', async () => {
    const { runner, asked } = scripted({ OPENAI: ['[ERROR] item not found'], GEMINI: ['ok'], XAI: ['ok'] });
    const { failures } = await resolveReferences(THREE, { op: 'op', runner });
    expect(failures).toEqual({ OPENAI_API_KEY: 'notFound' });
    expect(asked).toEqual(['all', 'OPENAI', 'GEMINI', 'XAI']);
  });
});

describe('reading while 1Password is locked or declines', () => {
  test('reads a key again when 1Password was locked for it and another key was read', async () => {
    const { runner, asked } = scripted({ OPENAI: [LOCKED, 'ok'], GEMINI: ['ok'], XAI: ['ok'] });
    const { values, failures } = await resolveReferences(THREE, { op: 'op', runner });
    expect(Object.keys(values).sort()).toEqual(Object.keys(THREE).sort());
    expect(failures).toEqual({});
    expect(asked).toEqual(['all', 'OPENAI', 'GEMINI', 'XAI', 'OPENAI']);
  });

  test('reads no key on its own when the read of all was declined or not answered', async () => {
    for (const [text, code] of [[DECLINED, 'cancelled'], ['timeout', 'timeout']]) {
      const { runner, asked } = scripted({ OPENAI: ['ok'], GEMINI: ['ok'], XAI: ['ok'] }, text);
      const { values, failures } = await resolveReferences(THREE, { op: 'op', runner });
      expect(values).toEqual({});
      expect(failures).toEqual({ OPENAI_API_KEY: code, GEMINI_API_KEY: code, XAI_API_KEY: code });
      expect(asked).toEqual(['all']);
    }
  });

  test('reads no key again after 1Password declined', async () => {
    const { runner, asked } = scripted({ OPENAI: [OTHER, 'ok'], GEMINI: ['ok'], XAI: [DECLINED] });
    const { values, failures } = await resolveReferences(THREE, { op: 'op', runner });
    expect(values).toEqual({ GEMINI_API_KEY: 'value-GEMINI' });
    expect(failures).toEqual({ OPENAI_API_KEY: 'failed', XAI_API_KEY: 'cancelled' });
    expect(asked).toEqual(['all', 'OPENAI', 'GEMINI', 'XAI']);
  });

  test('stops reading again once 1Password declines', async () => {
    const { runner, asked } = scripted({ OPENAI: [OTHER, DECLINED], GEMINI: [OTHER, 'ok'], XAI: ['ok'] });
    const { values, failures } = await resolveReferences(THREE, { op: 'op', runner });
    expect(values).toEqual({ XAI_API_KEY: 'value-XAI' });
    expect(failures).toEqual({ OPENAI_API_KEY: 'cancelled', GEMINI_API_KEY: 'cancelled' });
    expect(asked).toEqual(['all', 'OPENAI', 'GEMINI', 'XAI', 'OPENAI']);
  });

  test('does not read again a key op read as empty', async () => {
    const { runner, asked } = scripted({ OPENAI: ['empty', 'ok'], GEMINI: ['ok'], XAI: ['ok'] });
    const { failures } = await resolveReferences(THREE, { op: 'op', runner });
    expect(failures).toEqual({ OPENAI_API_KEY: 'failed' });
    expect(asked).toEqual(['all', 'OPENAI', 'GEMINI', 'XAI']);
  });
});

describe('a name that reads like a reason', () => {
  const NAMED = [
    '[ERROR] "Sign in with X" isn\'t an item in the "Test" vault',
    '[ERROR] "Locked" isn\'t a vault in this account',
    '[ERROR] "Cancelled plan" isn\'t an item in the "Test" vault',
    '[ERROR] could not read secret \'op://Test/Authorization/credential\': item not found'
  ];

  test('is not taken for the reason', () => {
    for (const text of NAMED) expect(classify(text)).toBe('notFound');
    expect(classify('[ERROR] something about "Locked" and op://Test/denied/credential')).toBe('failed');
    expect(classify('[ERROR] item Locked not found')).toBe('notFound');
    expect(classify('[ERROR] could not read op://Test/locked/credential: server error')).toBe('failed');
    expect(classify(LOCKED)).toBe('notSignedIn');
    expect(classify(DECLINED)).toBe('cancelled');
  });

  test('a reference that points nowhere is told so, with its name in quotes or not', () => {
    expect(classify('[ERROR] could not read secret \'op://Test/Plain/key\': "Plain" isn\'t an item in the "Test" vault')).toBe('notFound');
  });

  test('only what op says about its prompt counts as declined', () => {
    expect(classify('[ERROR] access denied to vault Test')).toBe('failed');
    expect(classify('[ERROR] could not read op://My Cancelled plans/a/k: server error')).toBe('failed');
    expect(classify('[ERROR] authorization denied')).toBe('cancelled');
  });

  test('a key op may not read costs that key only, in the read of all too', async () => {
    for (const text of ['[ERROR] access denied to vault Test', '[ERROR] could not read op://My Cancelled plans/a/k: server error']) {
      const { runner, asked } = scripted({ OPENAI: [text, text], GEMINI: ['ok'], XAI: ['ok'] }, text);
      const { values, failures } = await resolveReferences(THREE, { op: 'op', runner });
      expect(values).toEqual({ GEMINI_API_KEY: 'value-GEMINI', XAI_API_KEY: 'value-XAI' });
      expect(failures).toEqual({ OPENAI_API_KEY: 'failed' });
      expect(asked).toEqual(['all', 'OPENAI', 'GEMINI', 'XAI', 'OPENAI']);
    }
  });

  test('costs that key only', async () => {
    for (const text of NAMED) {
      const { runner } = scripted({ OPENAI: [text], GEMINI: ['ok'], XAI: ['ok'] });
      const { values, failures } = await resolveReferences(THREE, { op: 'op', runner });
      expect(values).toEqual({ GEMINI_API_KEY: 'value-GEMINI', XAI_API_KEY: 'value-XAI' });
      expect(failures).toEqual({ OPENAI_API_KEY: 'notFound' });
    }
  });
});

describe('telling the user what failed', () => {
  test('one notice for the keys 1Password kept back, and one for each other key', () => {
    const notices = failureNotices({ OPENAI_API_KEY: 'notFound', GEMINI_API_KEY: 'cancelled', XAI_API_KEY: 'cancelled' });
    expect(notices).toEqual([
      { message: 'opReferencesIncomplete', code: 'cancelled', count: 2 },
      { message: 'opReferenceFailed', code: 'notFound', key: 'OPENAI_API_KEY' }
    ]);
  });

  test('one notice for each reason 1Password kept keys back', () => {
    const notices = failureNotices({ OPENAI_API_KEY: 'notSignedIn', GEMINI_API_KEY: 'cancelled', XAI_API_KEY: 'cancelled' });
    expect(notices).toEqual(expect.arrayContaining([
      { message: 'opReferencesIncomplete', code: 'notSignedIn', count: 1 },
      { message: 'opReferencesIncomplete', code: 'cancelled', count: 2 }
    ]));
    expect(notices).toHaveLength(2);
  });

  test('nothing when every key was read', () => {
    expect(failureNotices({})).toEqual([]);
  });

  test('every language has both notices, with their placeholders', () => {
    const folder = path.join(__dirname, '../../app/translations');
    const files = fs.readdirSync(folder).filter(name => name.endsWith('.json'));
    expect(files.length).toBeGreaterThan(0);
    for (const name of files) {
      const { messages } = JSON.parse(fs.readFileSync(path.join(folder, name), 'utf8'));
      expect(messages.opReferencesIncomplete).toEqual(expect.stringContaining('{{reason}}'));
      expect(messages.opReferencesIncomplete).toEqual(expect.stringContaining('{{count}}'));
      expect(messages.opReferenceFailed).toEqual(expect.stringContaining('{{key}}'));
    }
  });
});

describe('keeping values for the app run', () => {
  test('reads once, then serves the same values without running op', async () => {
    const resolver = jest.fn(refs => resolveReferences(refs, { op }));
    const cache = new SecretCache({ resolver });
    const first = await cache.ensure(REFS);
    const second = await cache.ensure({ ...REFS });
    expect(first.fresh).toBe(true);
    expect(second.fresh).toBe(false);
    expect(resolver).toHaveBeenCalledTimes(1);
    expect(JSON.parse(cache.payload())).toEqual({ OPENAI_API_KEY: 'value-OPENAI', GEMINI_API_KEY: 'value-GEMINI' });
  });

  test('reads again when the references change or the last read was incomplete', async () => {
    const resolver = jest.fn(refs => resolveReferences(refs, { op }));
    const cache = new SecretCache({ resolver });
    await cache.ensure({ XAI_API_KEY: 'op://Test/missing/credential' });
    expect(cache.needsRead({ XAI_API_KEY: 'op://Test/missing/credential' })).toBe(true);
    await cache.ensure(REFS);
    expect(cache.needsRead(REFS)).toBe(false);
    expect(cache.needsRead({ OPENAI_API_KEY: 'op://Test/OTHER/credential' })).toBe(true);
    expect(resolver).toHaveBeenCalledTimes(2);
  });

  test('clear() drops the values', async () => {
    const cache = new SecretCache({ resolver: refs => resolveReferences(refs, { op }) });
    await cache.ensure(REFS);
    cache.clear();
    expect(cache.hasValues()).toBe(false);
    expect(cache.payload()).toBe('{}');
  });
});

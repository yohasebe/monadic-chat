'use strict';

// Values in ~/monadic/config/env may be 1Password references
// (`OPENAI_API_KEY=op://Vault/Item/field`) instead of the secret itself.
//
// The Ruby container reads config/env but has no op CLI, so the app reads the
// references here, on the host, and streams the results into the container's
// memory-only mount (`monadic.sh deliver-secrets`). The results stay in this
// process's memory until the app quits. They are never written to a file,
// passed in argv or in a child's environment, or printed; neither is the
// reference text, which names the vault and item. Messages carry the key
// name and a reason code only.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { spawn } = require('child_process');

const REFERENCE = /^op:\/\//;
const OP_TIMEOUT_MS = 120000; // leaves time to answer a Touch ID / Hello prompt

function isReference(value) {
  return typeof value === 'string' && REFERENCE.test(value);
}

// { KEY: 'op://...' } for the entries of a parsed env file that are references.
function referencesIn(envConfig) {
  const refs = {};
  for (const [key, value] of Object.entries(envConfig || {})) {
    if (isReference(value)) refs[key] = value;
  }
  return refs;
}

// A GUI app does not inherit the login shell's PATH, so the usual install
// locations are tried as well. MONADIC_OP_CLI names the binary outright.
function opCandidates(platform = process.platform, env = process.env) {
  if (env.MONADIC_OP_CLI) return [env.MONADIC_OP_CLI];
  const exe = platform === 'win32' ? 'op.exe' : 'op';
  const dirs = (env.PATH || env.Path || '').split(path.delimiter).filter(Boolean);
  if (platform === 'darwin') dirs.push('/opt/homebrew/bin', '/usr/local/bin');
  if (platform === 'linux') dirs.push('/usr/bin', '/usr/local/bin', '/snap/bin');
  if (platform === 'win32') {
    if (env.LOCALAPPDATA) dirs.push(path.join(env.LOCALAPPDATA, 'Microsoft', 'WinGet', 'Links'));
    if (env.ProgramFiles) dirs.push(path.join(env.ProgramFiles, '1Password CLI'));
  }
  return [...new Set(dirs)].map(dir => path.join(dir, exe));
}

// A candidate counts only if it is a file this process may run, so a stray
// non-executable `op` earlier on PATH does not hide a working one later.
function isRunnable(file, platform = process.platform) {
  try {
    if (!fs.statSync(file).isFile()) return false;
    if (platform !== 'win32') fs.accessSync(file, fs.constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function locateOp(candidates = opCandidates(), runnable = isRunnable) {
  return candidates.find(candidate => runnable(candidate)) || null;
}

// Runs a command with input on stdin. No shell, so nothing is interpreted.
function run(cmd, args, input, timeoutMs = OP_TIMEOUT_MS) {
  return new Promise(resolve => {
    let stdout = '';
    let stderr = '';
    let settled = false;
    let timer = null;
    const finish = result => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(result);
    };
    let child;
    try {
      child = spawn(cmd, args, { stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true });
    } catch (error) {
      finish({ code: -1, stdout: '', stderr: String(error && error.message) });
      return;
    }
    timer = setTimeout(() => {
      child.kill();
      finish({ code: -1, stdout: '', stderr: 'timeout' });
    }, timeoutMs);
    child.stdout.on('data', d => { stdout += d.toString(); });
    child.stderr.on('data', d => { stderr += d.toString(); });
    child.on('error', error => finish({ code: -1, stdout: '', stderr: String(error && error.message) }));
    child.on('close', code => finish({ code, stdout, stderr }));
    child.stdin.on('error', () => {});
    child.stdin.end(input || '');
  });
}

// A reason code for a failed op call. op's own message is not shown: it can
// repeat the reference. A reference that points nowhere is told from the
// whole message. For the other reasons the names it quotes and the reference
// are set aside first, so an item called "Locked" is not read as a locked
// 1Password, and only what op says about its prompt counts as declined.
function classify(stderr) {
  const whole = String(stderr || '').toLowerCase();
  if (/isn't (an item|a vault|a field)|not found|could not find|no item|invalid secret reference|invalid reference/.test(whole)) return 'notFound';
  const text = whole
    .replace(/op:\/\/\S+/g, ' ')
    .replace(/"[^"]*"|'[^']*'|`[^`]*`/g, ' ');
  if (text === 'timeout') return 'timeout';
  if (/not (currently )?signed in|sign in|session expired|no accounts|locked/.test(text)) return 'notSignedIn';
  if (/prompt dismissed|authorization (denied|timeout|cancel)|cancell?ed by/.test(text)) return 'cancelled';
  return 'failed';
}

// Reasons that are about 1Password as a whole, not about one reference.
const ACCESS_REASONS = new Set(['timeout', 'notSignedIn', 'cancelled']);
function isAccessFailure(code) {
  return ACCESS_REASONS.has(code);
}

// After these no further key is read: the user declined, or a prompt went
// unanswered for the whole wait.
const STOP_REASONS = new Set(['timeout', 'cancelled']);

// After these a key is read once more when another key was read: 1Password
// may have been unlocked in between.
const AGAIN_REASONS = new Set(['notSignedIn', 'failed']);

// What to tell the user about failed reads: one notice for each reason
// 1Password as a whole kept keys back, then one for each other key.
function failureNotices(failures) {
  const entries = Object.entries(failures || {});
  const notices = [];
  for (const reason of ACCESS_REASONS) {
    const count = entries.filter(([, code]) => code === reason).length;
    if (count > 0) notices.push({ message: 'opReferencesIncomplete', code: reason, count });
  }
  for (const [key, code] of entries) {
    if (!isAccessFailure(code)) notices.push({ message: 'opReferenceFailed', code, key });
  }
  return notices;
}

// The command for `op inject` with its template on stdin. op (2.41 and
// later) takes stdin only from a pipe, and a child of Node gets a socket on
// macOS and Linux, so there the template goes through `cat` into a pipe.
// The script is fixed and op's path is its $0, so nothing is interpreted;
// the reference stays on stdin. A TERM from the timeout reaches op too.
const INJECT_THROUGH_PIPE =
  'exec 3<&0 0</dev/null; trap \'kill "$p" 2>/dev/null\' TERM; ' +
  'cat <&3 | "$0" inject & p=$!; wait "$p"; s=$?; wait "$p" 2>/dev/null; exit "$s"';
function injectCall(op, platform = process.platform) {
  if (platform === 'win32') return [op, ['inject']];
  return ['/bin/sh', ['-c', INJECT_THROUGH_PIPE, op]];
}

// Reads every reference with one `op inject`, so 1Password asks at most once.
// op inject fails as a whole when any reference fails; only then is each one
// read on its own, to tell which keys failed and why. Each of those reads is
// an `op inject` of that reference alone, so the reference goes on stdin and
// never in argv, where other processes can list it. No key is read after
// 1Password declined or did not answer, in the read of all or of one, so the
// prompt is not shown again for every key; the keys not yet read fail for
// the same reason. A key op could not read while 1Password was locked, or
// for no reason of its own, is read once more when another key was read.
async function resolveReferences(refs, { op = locateOp(), runner = run, platform = process.platform } = {}) {
  const keys = Object.keys(refs);
  const values = {};
  const failures = {};
  if (keys.length === 0) return { values, failures };
  if (!op) {
    for (const key of keys) failures[key] = 'opMissing';
    return { values, failures };
  }

  // Each value sits between two copies of a random boundary, so a value
  // that spans lines is kept whole.
  const boundary = `--monadic-${crypto.randomBytes(16).toString('hex')}--`;
  const template = keys.map(key => `${boundary}${key}\n{{ ${refs[key]} }}\n`).join('') + boundary;
  const [cmd, args] = injectCall(op, platform);
  const all = await runner(cmd, args, template);
  if (all.code === 0) {
    for (const part of all.stdout.split(boundary)) {
      const nl = part.indexOf('\n');
      if (nl <= 0) continue;
      const key = part.slice(0, nl);
      // Only the newline the template put after the value comes off.
      const value = part.slice(nl + 1).replace(/\n$/, '');
      if (refs[key] && value) values[key] = value;
    }
    for (const key of keys) if (!values[key]) failures[key] = 'failed';
    return { values, failures };
  }

  const held = classify(all.stderr);
  if (STOP_REASONS.has(held)) {
    for (const key of keys) failures[key] = held;
    return { values, failures };
  }

  const again = [];
  const readOne = async key => {
    const one = await runner(cmd, args, `{{ ${refs[key]} }}\n`);
    const value = one.code === 0 ? injected(one.stdout) : '';
    if (value) {
      values[key] = value;
      delete failures[key];
      return null;
    }
    failures[key] = one.code === 0 ? 'failed' : classify(one.stderr);
    if (one.code !== 0 && AGAIN_REASONS.has(failures[key])) again.push(key);
    return failures[key];
  };
  const readEach = async list => {
    for (const [index, key] of list.entries()) {
      const reason = await readOne(key);
      if (!STOP_REASONS.has(reason)) continue;
      for (const rest of list.slice(index + 1)) failures[rest] = reason;
      return false;
    }
    return true;
  };
  if (await readEach(keys) && Object.keys(values).length > 0) {
    await readEach(again.splice(0));
  }
  return { values, failures };
}

// The value from `op inject` of a template that ends in a newline after the
// expression: op ends its output with one newline (adding one only when the
// output has none), so exactly that newline comes off and a value's own
// newline or carriage return stays.
function injected(stdout) {
  return String(stdout || '').replace(/\n$/, '');
}

// Reads one reference for a one-off use (the Settings key check): a single
// op call with no retry, so a cancelled prompt is not asked again. The
// reference must be one line with no template braces, so the template holds
// exactly one expression.
async function resolveOne(ref, { op = locateOp(), runner = run, platform = process.platform } = {}) {
  if (!isReference(ref) || /[\u0000-\u001f\u007f]/.test(ref) || /\{\{|\}\}/.test(ref)) return { failure: 'notFound' };
  if (!op) return { failure: 'opMissing' };
  const [cmd, args] = injectCall(op, platform);
  const result = await runner(cmd, args, `{{ ${ref} }}\n`);
  const value = result.code === 0 ? injected(result.stdout) : '';
  if (value) return { value };
  return { failure: result.code === 0 ? 'failed' : classify(result.stderr) };
}

// The Ruby container's start time from `monadic.sh ruby-started-at`, or null.
// It identifies one start of the container, so anything else on stdout (a
// failed command, a shell banner from WSL) must not be taken for it. Only the
// last line is considered, and only a Docker timestamp is accepted.
const STARTED_AT = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/;
function startedAtFrom({ code, stdout } = {}) {
  if (code !== 0) return null;
  const lines = String(stdout || '').split(/\r?\n/).map(line => line.trim()).filter(Boolean);
  const last = lines[lines.length - 1];
  return last && STARTED_AT.test(last) ? last : null;
}

// Resolved values for the app's lifetime. Read again only when the set of
// references changes or the last attempt left some keys unresolved.
class SecretCache {
  constructor({ resolver = resolveReferences } = {}) {
    this.resolver = resolver;
    this.signature = null;
    this.refs = {};
    this.values = {};
    this.failures = {};
    this.deliveredFor = null;
  }

  static signatureOf(refs) {
    return JSON.stringify(Object.keys(refs).sort().map(key => [key, refs[key]]));
  }

  // Whether ensure(refs) would run op.
  needsRead(refs) {
    const complete = Object.keys(this.failures).length === 0;
    return !(SecretCache.signatureOf(refs) === this.signature && complete);
  }

  // Returns { values, failures, fresh } where fresh tells whether op ran.
  async ensure(refs) {
    const signature = SecretCache.signatureOf(refs);
    if (!this.needsRead(refs)) {
      return { values: this.values, failures: this.failures, fresh: false };
    }
    const { values, failures } = await this.resolver(refs);
    this.signature = signature;
    this.refs = { ...refs };
    this.values = values;
    this.failures = failures;
    this.deliveredFor = null;
    return { values, failures, fresh: true };
  }

  // The value read for key, only when it was read from this same reference.
  // Changes nothing.
  lookup(key, ref) {
    if (!Object.prototype.hasOwnProperty.call(this.refs, key) || this.refs[key] !== ref) return null;
    return typeof this.values[key] === 'string' && this.values[key] ? this.values[key] : null;
  }

  // Whether references were read, whatever came of them.
  hasReferences() {
    return this.signature !== null && Object.keys(this.refs).length > 0;
  }

  hasValues() {
    return Object.keys(this.values).length > 0;
  }

  // The payload for the container: JSON, so no value needs escaping.
  payload() {
    return JSON.stringify(this.values);
  }

  clear() {
    this.signature = null;
    this.refs = {};
    this.values = {};
    this.failures = {};
    this.deliveredFor = null;
  }
}

module.exports = {
  isReference,
  injectCall,
  referencesIn,
  opCandidates,
  isRunnable,
  locateOp,
  run,
  classify,
  isAccessFailure,
  failureNotices,
  startedAtFrom,
  resolveReferences,
  resolveOne,
  SecretCache
};

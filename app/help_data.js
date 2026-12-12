'use strict';

// The help data (the manual the AI searches) of the running server, for the
// settings window: its state, and starting its installation. The server
// holds the rules (what is installed, from what, and when it may start);
// this only asks it, at its loopback address.

const http = require('http');
const appSecret = require('./app_secret');

const HOST = '127.0.0.1';
const PORT = 4567;
const TIMEOUT_MS = 10000;
const MAX_BODY = 64 * 1024;

const STATES = ['not_installed', 'installing', 'installed', 'update_available', 'legacy', 'failed', 'unavailable'];
const STAGES = ['validating', 'preparing', 'loading', 'verifying', 'completed'];
const UNAVAILABLE = Object.freeze({ state: 'unavailable' });

// The server's JSON answer to method path as { status, data }, or null when
// it cannot be reached or read.
function ask(method, path, { request = http.request } = {}) {
  return new Promise((resolve) => {
    const req = request({
      host: HOST,
      port: PORT,
      method,
      path,
      headers: appSecret.withSecret({ Host: `${HOST}:${PORT}`, Accept: 'application/json' }),
      timeout: TIMEOUT_MS
    }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => {
        body += chunk;
        if (body.length > MAX_BODY) {
          req.destroy();
          resolve(null);
        }
      });
      res.on('end', () => {
        try {
          const data = JSON.parse(body);
          resolve(data && typeof data === 'object' ? { status: res.statusCode, data } : null);
        } catch (_) {
          resolve(null);
        }
      });
    });
    req.on('timeout', () => { req.destroy(); resolve(null); });
    req.on('error', () => resolve(null));
    req.end();
  });
}

const count = (value) => (Number.isFinite(value) && value >= 0 ? value : null);

// What the settings window shows of the server's answer: the state, the
// stage and counts of an installation under way, and whether the last one
// failed. No text of the server's is passed on.
function snapshot(data) {
  if (!data || !STATES.includes(data.state)) return UNAVAILABLE;
  const shown = { state: data.state };
  const progress = data.progress;
  if (data.state === 'installing' && progress && STAGES.includes(progress.stage)) {
    shown.stage = progress.stage;
    const processed = count(progress.processed);
    const total = count(progress.total);
    if (progress.stage === 'loading' && processed !== null && total !== null) {
      shown.processed = processed;
      shown.total = total;
    }
  }
  if (data.last_attempt && data.last_attempt.state === 'failed') shown.lastFailed = true;
  return shown;
}

async function status(options) {
  const answer = await ask('GET', '/help/database/status', options);
  return answer && answer.status === 200 ? snapshot(answer.data) : UNAVAILABLE;
}

// The state once the help data service answers: it starts after the server
// does, so the state is asked again while it is unavailable.
async function settled({ tries = 12, wait = 5000, ...options } = {}) {
  let shown = await status(options);
  for (let asked = 1; asked < tries && shown.state === 'unavailable'; asked += 1) {
    await new Promise((resolve) => setTimeout(resolve, wait));
    shown = await status(options);
  }
  return shown;
}

// Starts the installation: 'started', 'busy' (one is under way, or the data
// is in use: asked again later) or 'failed'. A server that does not answer,
// or is not ready, is asked once more after a wait.
async function install({ again = 1, wait = 3000, ...options } = {}) {
  const answer = await ask('POST', '/help/database/install', options);
  if (answer && answer.status === 202 && answer.data.accepted === true) return 'started';
  if (answer && answer.status === 409) return answer.data.retryable === true ? 'busy' : 'failed';
  if ((answer && answer.status !== 503) || again < 1) return 'failed';
  await new Promise((resolve) => setTimeout(resolve, wait));
  return install({ again: again - 1, wait, ...options });
}

module.exports = { status, settled, install, snapshot, STATES, STAGES };

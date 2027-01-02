// Voice input (recording.js) in a real browser with a fake microphone: what
// the page sends for a recording and how it is left afterwards. Prints one
// JSON object, a key for each way a recording ends.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { launchBrowser } from './launch-browser.mjs';

const PUBLIC = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../../docker/services/ruby/public');
const REALTIME = 'realtime-model';
const BATCH = 'batch-model';
const SPEECH = 'speech-model';
const HELPER_DELAY = 600;

const page = `<!doctype html><body>
<input id="message" placeholder="Type here"><button id="voice" class="btn-warning">Speech Input</button>
<button id="send"></button><button id="clear"></button><button id="cancel_query" style="display:none"></button>
<select id="stt-model"><option>${BATCH}</option><option>${REALTIME}</option></select>
<select id="conversation-language"><option>auto</option></select>
<select id="model"><option>chat-model</option><option>${SPEECH}</option></select>
<div id="monadic-spinner" style="display:none"><span></span></div>
<span id="amplitude"><canvas id="amplitude-chart"></canvas></span>
<span id="asr-p-value"></span><div id="message-partial-overlay"></div>
<script>
window.sent = []; window.alerts = []; window.sendWorks = true;
window.$id = (id) => document.getElementById(id);
window.$show = (el) => { if (el) el.style.display = ''; };
window.$hide = (el) => { if (el) el.style.display = 'none'; };
window.$on = (el, name, fn) => { if (el) el.addEventListener(name, fn); };
window.$dispatch = (el, name) => el.dispatchEvent(new Event(name));
window.setAlert = (text, kind) => alerts.push(kind);
window.getTranslation = (key, fallback) => fallback;
window.ws = {};
window.reconnect_websocket = (ws, fn) => fn();
window.safeWsSend = (payload) => {
  if (!window.sendWorks) return { sent: false, queued: false };
  sent.push({ message: payload.message, chat_model: payload.chat_model, stt_model: payload.stt_model, recording_id: payload.recording_id, bytes: (payload.content || '').length });
  return { sent: true, queued: false };
};
window.OpusMediaRecorder = function () {};
window.streams = [];
const getUserMedia = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
navigator.mediaDevices.getUserMedia = async (constraints) => {
  const stream = await getUserMedia(constraints);
  streams.push(stream);
  return stream;
};
window.modelSpec = {
  '${REALTIME}': { stt_capability: true, stt_provider: 'openai', supports_realtime_streaming: true },
  '${BATCH}': { stt_capability: true, stt_provider: 'openai' }, 'chat-model': {}, '${SPEECH}': { supports_speech_to_speech: true }
};
</script>
<script src="/js/monadic/stt-gate.js"></script><script src="/js/monadic/recording.js"></script>`;

let helper = 'served';
const server = http.createServer((req, res) => {
  const name = req.url.split('?')[0];
  if (name === '/') {
    res.setHeader('content-type', 'text/html');
    res.end(page);
    return;
  }
  const serve = () => {
    res.setHeader('content-type', 'text/javascript');
    res.end(fs.readFileSync(path.join(PUBLIC, name)));
  };
  if (!name.startsWith('/js/')) {
    res.statusCode = 404;
    res.end();
  } else if (name.includes('worklet') && helper === 'missing') {
    res.statusCode = 404;
    res.end();
  } else if (name.includes('worklet') && helper === 'slow') {
    setTimeout(serve, HELPER_DELAY);
  } else {
    serve();
  }
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const url = `http://localhost:${server.address().port}/`;

const browser = await launchBrowser([
  '--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream', '--autoplay-policy=no-user-gesture-required'
]);
const wait = (ms) => new Promise((done) => setTimeout(done, ms));

async function run(model, helperMode, act, before = null) {
  helper = helperMode;
  const context = await browser.createBrowserContext();
  const p = await context.newPage();
  const errors = [];
  p.on('pageerror', (e) => errors.push(e.message));
  p.on('console', (c) => { if (c.type() === 'warn') errors.push(c.text()); });
  await p.goto(url);
  await p.select('#stt-model', model);
  if (before) await before(p);
  await p.click('#voice');
  await act(p);
  const state = await p.evaluate(() => ({
    sent, alerts,
    disabled: ['send', 'clear', 'voice'].filter((id) => $id(id).disabled),
    spinner: $id('monadic-spinner').style.display !== 'none',
    cancel: $id('cancel_query').style.display !== 'none',
    label: $id('voice').textContent.trim(),
    placeholder: $id('message').getAttribute('placeholder'),
    opened: streams.length,
    live: streams.some((stream) => stream.getTracks().some((track) => track.readyState === 'live'))
  }));
  await context.close();
  return { ...state, errors };
}
const chunks = (p) => p.waitForFunction(() => sent.filter((s) => s.message === 'AUDIO_CHUNK').length >= 3, { timeout: 5000 }).catch(() => {});

const out = {};
out.recorded = await run(REALTIME, 'served', async (p) => {
  await chunks(p);
  await p.click('#voice');
  await wait(200);
});
out.stoppedBeforeStart = await run(REALTIME, 'slow', async (p) => {
  await p.click('#voice');
  await wait(HELPER_DELAY + 500);
});
out.stoppedAtOnceBatch = await run(BATCH, 'served', async (p) => {
  await p.evaluate(() => $id('voice').click());
  await wait(600);
});
out.notSent = await run(REALTIME, 'served', async (p) => {
  await chunks(p);
  await p.evaluate(() => { window.sendWorks = false; });
  await p.click('#voice');
  await wait(200);
});
out.fallback = await run(REALTIME, 'missing', async (p) => {
  await p.waitForFunction(() => !!mediaRecorder && mediaRecorder.state === 'recording');
  await wait(800);
  await p.click('#voice');
  await p.waitForFunction(() => sent.some((s) => s.message === 'AUDIO'), { timeout: 4000 }).catch(() => {});
});
out.stoppedWhilePreparing = await run(REALTIME, 'slow', async (p) => {
  await p.waitForFunction(() => streams.length > 0 && !!localStream);
  await p.click('#voice');
  await wait(HELPER_DELAY + 300);
});
// The microphone opened, and the recording refused.
const refused = (p) => p.waitForFunction(() => streams.length > 0 && alerts.at(-1) === 'error', { timeout: 10000 }).catch(() => {});
out.notStarted = await run(BATCH, 'served', refused, (p) => p.evaluate(() => {
  MediaRecorder.prototype.start = () => { throw new Error('refused'); };
}));
out.speechNotStarted = await run(BATCH, 'missing', refused, (p) => p.select('#model', SPEECH));
await browser.close();
server.close();
console.log(JSON.stringify(out));

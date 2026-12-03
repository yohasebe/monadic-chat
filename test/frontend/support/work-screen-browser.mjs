// Drives the work screen in a headless browser with the real stylesheets,
// the pane of views/index.erb and the scripts that run it (workbench.js,
// workbench-places.js, work-screen.js), the server's messages stood in for
// (run by work-screen-browser.test.js as a child process: puppeteer is an
// ES module). Each case prints what it measured as one JSON line.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { launchBrowser } from './launch-browser.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const PUBLIC = path.join(here, '../../../docker/services/ruby/public');
const VIEW = fs.readFileSync(path.join(here, '../../../docker/services/ruby/views/index.erb'), 'utf8');
const between = (from, to) => VIEW.slice(VIEW.indexOf(from), VIEW.indexOf(to, VIEW.indexOf(from))).replace(/<%#[\s\S]*?%>/g, '');
const PANE = between('<div id="work-screen-pane"', '<div id="shared-files-pane"').replace('aria-labelledby="side-tab-work" hidden>', 'aria-labelledby="side-tab-work">');

const PAGE = `<!doctype html><html><head><meta charset="utf-8">
<link rel="stylesheet" href="/css/vendor-layers.css">
<link rel="stylesheet" href="/css/tokens.css">
<link rel="stylesheet" href="/css/buttons.css">
<link rel="stylesheet" href="/css/monadic.css">
<link rel="stylesheet" href="/vendor/css/all.min.css">
</head><body>
<nav class="navbar fixed-top" style="height:65px"></nav>
<div class="container-fluid pt-0 p-3" id="contents">
  <div class="row g-3 mt-0 mb-0 row-no-bottom-margin">
    <div id="main" class="order-md-1 scrollable"><div id="discourse"></div><textarea id="message"></textarea></div>
    <div id="menu" class="order-md-2 scrollable">${PANE}</div>
  </div>
</div>
<div id="workbench-status"></div>
<script>
  window.sent = [];
  window.safeWsSend = (payload) => { window.sent.push(payload); return true; };
  window.SessionState = { getMessages: () => [] };
  window.setAlert = () => {};
  window.LayoutController = { isMenuHidden: () => false, setMenuHidden: () => {}, selectedPane: () => 'work', setPane: () => {} };
</script>
<script src="/js/monadic/dom-helpers.js"></script>
<script src="/js/monadic/workbench-places.js"></script>
<script src="/js/monadic/workbench.js"></script>
<script src="/js/monadic/work-screen.js"></script>
</body></html>`;

// The buttons the app's main process puts over the Web UI (app/main.js),
// run as it runs them, on a page with the shared stylesheets.
const MAIN = fs.readFileSync(path.join(here, '../../../app/main.js'), 'utf8');
const FLOATING = MAIN.match(/const injectButtonJS = `([\s\S]*?)`;/)[1];
const FLOATING_PAGE = `<!doctype html><html><head><meta charset="utf-8">
<link rel="stylesheet" href="/css/vendor-layers.css">
<link rel="stylesheet" href="/css/tokens.css">
<link rel="stylesheet" href="/css/buttons.css">
<link rel="stylesheet" href="/vendor/css/all.min.css">
</head><body><script>window.electronAPI = {};</script></body></html>`;

const TYPES = { '.js': 'text/javascript', '.css': 'text/css', '.woff2': 'font/woff2', '.woff': 'font/woff', '.ttf': 'font/ttf' };

function serve() {
  const server = http.createServer((req, res) => {
    const url = decodeURIComponent(req.url.split('?')[0]);
    const pages = { '/': PAGE, '/floating': FLOATING_PAGE };
    if (pages[url]) {
      res.writeHead(200, { 'content-type': 'text/html' });
      res.end(pages[url]);
      return;
    }
    const file = path.join(PUBLIC, url);
    if (!file.startsWith(PUBLIC) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
      res.writeHead(404);
      res.end();
      return;
    }
    res.writeHead(200, { 'content-type': TYPES[path.extname(file)] || 'application/octet-stream' });
    fs.createReadStream(file).pipe(res);
  });
  return new Promise((resolve) => server.listen(0, '127.0.0.1', () => resolve(server)));
}

// A chat's work screen: a file and the open whiteboard on the desk.
function board() {
  const item = (fields) => Object.assign({ kind: 'file', preview: 'text', status: 'ok', by: 'user', sha256: 'a'.repeat(64), version: 'a'.repeat(64) }, fields);
  const items = [
    item({ id: 'i_file', area: 'files', place: 'current', name: 'notes.txt', path: 'notes.txt' }),
    item({ id: 'i_wb', area: 'whiteboard', place: 'current', render: 'whiteboard', name: 'whiteboard-1.wb.json', path: 'whiteboard-1.wb.json' })
  ];
  window.Workbench.onView({ board: { board_id: 'b1', chat_id: 'c_1', revision: 1, items: items },
    approvals: Object.fromEntries(items.map((i) => [i.id, `tok-${i.id}`])), assets: {}, selected: null });
}

// The arrow keys, Home and End on the tabs, pressed as the keyboard does
// (to what has the focus), while the Browser tab opens its browser and the
// server says no page is kept (the address bar is shown).
async function keys(page) {
  await page.evaluate(board);
  await page.click('#workbench-tab-files');
  const state = () => page.evaluate(() => ({
    focus: document.activeElement ? document.activeElement.id || document.activeElement.className : null,
    front: ['files', 'whiteboard', 'browser'].find((a) => document.getElementById(`workbench-tab-${a}`).getAttribute('aria-selected') === 'true')
  }));
  const out = { clicked: await state() };
  await page.keyboard.press('ArrowRight');
  out.right = await state();
  await page.keyboard.press('ArrowRight');
  await page.evaluate(() => window.WorkScreen.onNoKeptPage());
  out.browser = await state();
  out.address = await page.evaluate(() => !!document.querySelector('.work-screen-live-address'));
  await page.keyboard.press('ArrowLeft');
  out.left = await state();
  await page.keyboard.press('End');
  out.end = await state();
  await page.keyboard.press('Home');
  out.home = await state();
  return out;
}

// The drawer's top line, dragged and moved with the arrow keys: where the
// desk, the drawer and the pane end.
async function grip(page) {
  await page.evaluate(() => {
    try { localStorage.setItem('monadic.workbench.drawer.open', 'true'); } catch (_) { /* folded: opened below */ }
    const item = (n) => ({ id: `i_away${n}`, kind: 'file', preview: 'text', status: 'ok', by: 'user', area: 'files', place: 'stash',
                           name: `away-${n}.txt`, path: `away-${n}.txt`, sha256: 'b'.repeat(64), version: 'b'.repeat(64) });
    const items = [{ id: 'i_file', kind: 'file', preview: 'text', status: 'ok', by: 'user', area: 'files', place: 'current',
                     name: 'notes.txt', path: 'notes.txt', sha256: 'a'.repeat(64), version: 'a'.repeat(64) }]
      .concat(Array.from({ length: 12 }, (_, n) => item(n)));
    window.Workbench.showArea('files', 'user');
    window.Workbench.onView({ board: { board_id: 'b1', chat_id: 'c_1', revision: 2, items: items },
      approvals: Object.fromEntries(items.map((i) => [i.id, `tok-${i.id}`])), assets: {}, selected: null });
    const drawer = document.querySelector('.workbench-place-stash');
    if (drawer.classList.contains('is-folded')) drawer.querySelector('.workbench-place-head').click();
  });
  // Measured once the page has drawn what was set.
  const measure = () => page.evaluate(async () => {
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
    const box = (el) => el.getBoundingClientRect();
    const view = box(document.getElementById('workbench-view'));
    const desk = box(document.querySelector('.workbench-place-desk'));
    const drawer = box(document.querySelector('.workbench-place-stash'));
    return { viewBottom: view.bottom, deskTop: desk.top, deskBottom: desk.bottom, drawerTop: drawer.top, drawerBottom: drawer.bottom };
  });
  const out = { before: await measure() };
  const line = await page.$('.workbench-drawer-grip');
  const at = await line.boundingBox();
  const x = at.x + at.width / 2;
  const y = at.y + at.height / 2;
  await page.mouse.move(x, y);
  await page.mouse.down();
  await page.mouse.move(x, y - 60, { steps: 4 });
  await page.mouse.up();
  out.up = await measure();
  await page.mouse.move(x, y - 60);
  await page.mouse.down();
  await page.mouse.move(x, y - 20, { steps: 4 });
  await page.mouse.up();
  out.down = await measure();
  await page.focus('.workbench-drawer-grip');
  await page.keyboard.press('ArrowUp');
  out.key = await measure();
  return out;
}

// The floating buttons moved by their grip: dragged, past the window's
// edge, with the arrow keys and Home, and their place after a reload.
async function floating(page, base) {
  const load = async () => {
    await page.goto(`${base}/floating`, { waitUntil: 'load' });
    await page.evaluate((script) => (0, eval)(script), FLOATING);
  };
  const box = () => page.evaluate(() => {
    const grip = document.querySelector('.btn-fab-grip');
    const r = grip.parentElement.getBoundingClientRect();
    return { right: window.innerWidth - r.right, bottom: window.innerHeight - r.bottom, left: r.left, top: r.top,
             label: grip.getAttribute('aria-label'), groups: grip.parentElement.querySelectorAll(':scope > .btn-panel.btn-fab').length };
  });
  await page.evaluate(() => { try { localStorage.clear(); } catch (_) { /* nothing kept */ } });
  await load();
  const out = { start: await box() };
  const grip = await (await page.$('.btn-fab-grip')).boundingBox();
  const x = grip.x + grip.width / 2;
  const y = grip.y + grip.height / 2;
  await page.mouse.move(x, y);
  await page.mouse.down();
  await page.mouse.move(x - 200, y - 100, { steps: 5 });
  await page.mouse.up();
  out.dragged = await box();
  await load();
  out.reloaded = await box();
  const again = await (await page.$('.btn-fab-grip')).boundingBox();
  await page.mouse.move(again.x + 2, again.y + 2);
  await page.mouse.down();
  await page.mouse.move(-500, -500, { steps: 5 });
  await page.mouse.up();
  out.past = await box();
  await page.focus('.btn-fab-grip');
  await page.keyboard.press('ArrowDown');
  out.key = await box();
  await page.keyboard.press('Home');
  out.home = await box();
  return out;
}

const server = await serve();
let browser = null;
let failed = false;
try {
  browser = await launchBrowser();
  const page = await browser.newPage();
  await page.setViewport({ width: 1280, height: 800 });
  await page.goto(`http://127.0.0.1:${server.address().port}/`, { waitUntil: 'load' });
  const out = { keys: await keys(page), grip: await grip(page) };
  out.floating = await floating(page, `http://127.0.0.1:${server.address().port}`);
  process.stdout.write(`RESULT ${JSON.stringify(out)}\n`);
} catch (e) {
  failed = true;
  process.stderr.write(`${e.stack || e}\n`);
} finally {
  if (browser) {
    try { await browser.close(); } catch (e) { failed = true; process.stderr.write(`browser close: ${e}\n`); }
  }
  try { await new Promise((resolve, reject) => server.close((e) => (e ? reject(e) : resolve()))); } catch (e) {
    failed = true;
    process.stderr.write(`server close: ${e}\n`);
  }
}
process.exit(failed ? 1 : 0);

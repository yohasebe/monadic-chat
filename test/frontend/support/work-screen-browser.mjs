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
const FORMATS = fs.readFileSync(path.join(here, '../../../docker/services/ruby/lib/monadic/render_formats.json'), 'utf8');

// The files of the documents' case: longer than the pane, and a tall drawing.
const SVG = (width, height) => `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}" viewBox="0 0 ${width} ${height}"><rect width="${width}" height="${height}" fill="teal"/></svg>`;
const CONTENTS = {
  '/files/long.md': Array.from({ length: 120 }, (_, i) => `Paragraph ${i + 1}`).join('\n\n'),
  '/files/long.txt': Array.from({ length: 200 }, (_, i) => `line ${i + 1}`).join('\n'),
  '/files/tall.svg': SVG(400, 1600)
};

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
    <div id="main" class="order-md-1 scrollable"><input type="checkbox" id="check-easy-submit" checked hidden><div id="main-panel"></div><button id="voice" hidden></button><div id="discourse"></div><textarea id="message"></textarea></div>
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
<script type="application/json" id="render-formats">${FORMATS}</script>
<script src="/vendor/js/purify.min.js"></script>
<script src="/vendor/js/markdown-it.min.js"></script>
<script src="/js/monadic/text-utils.js"></script>
<script src="/js/monadic/workbench-render.js"></script>
<script src="/js/monadic/render-registry.js"></script>
<script src="/js/monadic/workbench-places.js"></script>
<script src="/js/monadic/workbench.js"></script>
<script src="/js/monadic/work-screen.js"></script>
<script src="/js/monadic/workbench-pointer.js"></script>
<script src="/js/monadic/workbench-whiteboard.js"></script>
<script src="/js/monadic/ws-input-handler.js"></script>
</body></html>`;

const TYPES = { '.js': 'text/javascript', '.css': 'text/css', '.woff2': 'font/woff2', '.woff': 'font/woff', '.ttf': 'font/ttf' };

function serve() {
  const server = http.createServer((req, res) => {
    const url = decodeURIComponent(req.url.split('?')[0]);
    const pages = { '/': PAGE };
    if (pages[url]) {
      res.writeHead(200, { 'content-type': 'text/html' });
      res.end(pages[url]);
      return;
    }
    if (CONTENTS[url]) {
      res.writeHead(200, { 'content-type': 'text/plain; charset=utf-8' });
      res.end(CONTENTS[url]);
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
    front: ['files', 'whiteboard', 'browser', 'terminal'].find((a) => document.getElementById(`workbench-tab-${a}`).getAttribute('aria-selected') === 'true')
  }));
  const out = { clicked: await state() };
  await page.keyboard.press('ArrowRight');
  out.right = await state();
  await page.keyboard.press('ArrowRight');
  await page.evaluate(() => window.WorkScreen.onNoKeptPage());
  out.browser = await state();
  out.address = await page.evaluate(() => !!document.querySelector('.work-screen-live-address'));
  out.addressEnds = await page.evaluate(() => {
    const right = (selector) => document.querySelector(selector).getBoundingClientRect().right;
    const ends = () => right('.work-screen-new-frame') - right('.work-screen-live-address');
    const empty = ends();
    const status = document.querySelector('.work-screen-live-bar > .work-screen-live-status');
    status.textContent = 'A message';
    const told = ends();
    status.textContent = '';
    return { empty, told };
  });
  await page.keyboard.press('ArrowLeft');
  out.left = await state();
  await page.keyboard.press('End');
  out.end = await state();
  await page.keyboard.press('Home');
  out.home = await state();
  return out;
}

// One file on the desk at a time: what of it scrolls, whether its end can be
// reached, where it was read to after it was shown another way and back, and
// where a drawing stands in its box.
async function documents(page) {
  const show = async (name, render) => {
    await page.evaluate((file, kind) => {
      const item = { id: `i_${file}`, kind: 'file', preview: 'text', status: 'ok', by: 'ai', area: 'files', place: 'current',
        name: file, path: file, sha256: 'c'.repeat(64), version: 'c'.repeat(64) };
      if (kind) item.render = kind;
      window.Workbench.onView({ board: { board_id: 'b1', chat_id: `c_${file}`, revision: 1, items: [item] },
        approvals: { [item.id]: 'tok' }, assets: { [item.id]: `/files/${file}` },
        renders: kind ? { [item.id]: `/files/${file}` } : {}, selected: item.id });
    }, name, render);
    await page.waitForSelector(render === 'svg' ? '.workbench-svg' : '.workbench-lines li, .workbench-markdown p');
    await page.evaluate(() => Promise.all(Array.from(document.images).map((img) => img.decode().catch(() => {}))));
  };
  const read = () => page.evaluate(async () => {
    const box = document.querySelector('.workbench-rendered, .workbench-text');
    const place = box.closest('.workbench-place-body');
    const inside = [box, ...box.querySelectorAll('*')].filter((n) => n.scrollHeight > n.clientHeight + 1
      && ['auto', 'scroll'].includes(getComputedStyle(n).overflowY)).length;
    place.scrollTop = place.scrollHeight;
    const last = Array.from(box.querySelectorAll('li, p')).pop().getBoundingClientRect();
    const column = document.getElementById('menu').getBoundingClientRect();
    const panel = place.closest('.workbench-place').getBoundingClientRect();
    const out = { inside, below: column.bottom - panel.bottom, placeScrolls: place.scrollHeight > place.clientHeight, endShown: last.bottom <= place.getBoundingClientRect().bottom + 1 };
    place.scrollTop = 700;
    out.at = box.getBoundingClientRect().top - place.getBoundingClientRect().top;
    out.stood = { scrolled: place.scrollTop, height: box.offsetHeight, fonts: document.fonts.status };
    return out;
  });
  const out = {};
  await show('long.txt', null);
  out.text = await read();
  await show('long.md', 'markdown');
  out.markdown = await read();
  // Its lines, and drawn again (as its menu switches it).
  const turnTo = async (label, shown) => {
    await page.evaluate((name) => {
      window.RowMenu = { open: (button, actions) => actions.find((a) => a.label === name).action() };
      document.querySelector('.workbench-place .workbench-section .fa-ellipsis').closest('button').click();
    }, label);
    await page.waitForSelector(shown);
  };
  await turnTo('Show the source', '.workbench-lines li');
  await page.evaluate(() => { document.querySelector('.workbench-text').closest('.workbench-place-body').scrollTop = 0; });
  await turnTo('Show it drawn', '.workbench-markdown p');
  // Where it stands once it has stood there for ten frames.
  out.back = await page.evaluate(() => new Promise((done) => {
    let last = null;
    let still = 0;
    const look = () => {
      const box = document.querySelector('.workbench-rendered');
      const at = box.getBoundingClientRect().top - box.closest('.workbench-place-body').getBoundingClientRect().top;
      still = at === last ? still + 1 : 0;
      last = at;
      if (still >= 10) done({ at, scrolled: box.closest('.workbench-place-body').scrollTop, height: box.offsetHeight, fonts: document.fonts.status });
      else requestAnimationFrame(look);
    };
    requestAnimationFrame(look);
  }));
  await show('tall.svg', 'svg');
  out.drawing = await page.evaluate(() => {
    const rect = (selector) => { const r = document.querySelector(selector).getBoundingClientRect(); return { left: r.left, right: r.right, width: r.width, height: r.height }; };
    return { box: rect('.workbench-rendered'), frame: rect('.workbench-sizable'), img: rect('.workbench-svg'), window: innerHeight };
  });
  return out;
}

// A text typed on a whiteboard, with Easy submit on: its box as large as its
// letters, the arrow keys its own, and the drawn text where it was typed.
async function text(page) {
  await page.evaluate(() => {
    window.voiced = 0;
    document.getElementById('voice').addEventListener('click', () => { window.voiced += 1; });
    const box = document.createElement('div');
    box.id = 'text-board';
    box.style.cssText = 'position:fixed;left:0;top:70px;width:900px;z-index:5000;background:#fff';
    document.body.appendChild(box);
    window.WorkbenchWhiteboard.show(box, null, {});
    box.querySelector('[data-tool="text"]').click();
  });
  const canvas = await page.$('#text-board .workbench-whiteboard-canvas');
  const at = await canvas.boundingBox();
  await page.mouse.click(at.x + 200, at.y + 150);
  await page.waitForFunction(() => document.activeElement.classList.contains('workbench-whiteboard-input'));
  const measure = () => page.evaluate(() => {
    const input = document.activeElement;
    const box = input.getBoundingClientRect();
    const pen = document.createElement('canvas').getContext('2d');
    pen.font = `${getComputedStyle(input).fontSize} sans-serif`;
    return { letters: Math.max(...input.value.split('\n').map((line) => pen.measureText(line).width)), value: input.value, caret: input.selectionStart, width: box.width, height: box.height, left: box.left, top: box.top,
      size: parseFloat(getComputedStyle(input).fontSize), scrolls: input.scrollWidth > input.clientWidth || input.scrollHeight > input.clientHeight };
  });
  const out = {};
  await page.keyboard.type('Lovely day');
  out.typed = await measure();
  await page.keyboard.press('ArrowLeft');
  await page.keyboard.press('ArrowLeft');
  out.left = (await measure()).caret;
  await page.keyboard.press('ArrowRight');
  out.right = (await measure()).caret;
  await page.click('#text-board .workbench-whiteboard-sizes');
  await page.click('#text-board .workbench-whiteboard-size[data-size="72"]');
  out.larger = await measure();
  if (process.env.WHITEBOARD_PICTURE) await page.screenshot({ path: process.env.WHITEBOARD_PICTURE });
  await page.keyboard.down('Shift');
  await page.keyboard.press('Enter');
  await page.keyboard.up('Shift');
  out.lines = await measure();
  await page.keyboard.press('Backspace');
  await page.keyboard.press('Enter');
  out.drawn = await page.evaluate(() => {
    const box = document.querySelector('#text-board text').getBoundingClientRect();
    return { left: box.left, top: box.top, width: box.width, height: box.height };
  });
  out.voiced = await page.evaluate(() => window.voiced);
  await page.evaluate(() => document.getElementById('text-board').remove());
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
  const out = { keys: await keys(page), documents: await documents(page), text: await text(page) };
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

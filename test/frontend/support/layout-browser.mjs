// Drives the page's two columns in a headless browser with the real
// stylesheets (vendor-layers.css with Bootstrap, tokens.css, buttons.css,
// monadic.css) and layout-controller.js (run by layout-browser.test.js as a child
// process: puppeteer is an ES module). The page has the columns' structure
// of views/index.erb with long content; each case prints what it measured
// as one JSON line.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { launchBrowser } from './launch-browser.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const PUBLIC = path.join(here, '../../../docker/services/ruby/public');

// The Files tab as the view has it (its ERB comments left out), with rows
// in the shape shared-folder-panel.js draws.
const VIEW = fs.readFileSync(path.join(here, '../../../docker/services/ruby/views/index.erb'), 'utf8');
const between = (from, to) => VIEW.slice(VIEW.indexOf(from), VIEW.indexOf(to, VIEW.indexOf(from))).replace(/<%#[\s\S]*?%>/g, '');
const ROW = (name) => `<li class="sfp-row"><button type="button" class="sfp-check" role="checkbox" aria-checked="false"><i class="fa-regular fa-square"></i></button>`
  + `<button type="button" class="sfp-name"><i class="fa-regular fa-file sfp-icon sf-kind-other"></i><span class="sfp-text"><span class="sfp-label">${name}</span>`
  + `<span class="sfp-meta">Nov 8, 2026, 08:45 PM · 1.2 MB</span><span class="sfp-meta sfp-what">Generated file</span></span></button>`
  + `<button type="button" class="btn btn-sm sfp-row-menu" aria-haspopup="menu"><i class="fa-solid fa-ellipsis"></i></button></li>`;
// The two buttons of each column's bar, as the view has them.
const [MENU_JUMP, MAIN_JUMP] = VIEW.replace(/<%#[\s\S]*?%>/g, '').match(/<div class="column-jump"[\s\S]*?<\/div>/g);
const LIST_TAG = '<ul id="sfp-list" class="sfp-list mb-2" tabindex="0" aria-label="Files" data-i18n-aria-label="ui.sharedFolderPanel.listLabel"></ul>';
const FILES = between('<div id="shared-files-pane"', '<div id="history-pane"')
  .replace(LIST_TAG, `<ul id="sfp-list" class="sfp-list mb-2" tabindex="0">${Array.from({ length: 30 }, (_, i) => ROW(`notes_${i}_a_rather_long_file_name.txt`)).join('')}</ul>`);

const filler = (n, word) => Array.from({ length: n }, (_, i) => `<p>${word} ${i}</p>`).join('');
const PAGE = `<!doctype html><html><head><meta charset="utf-8">
<link rel="stylesheet" href="/vendor/css/inter.css">
<link rel="stylesheet" href="/vendor/css/montserrat.css">
<link rel="stylesheet" href="/css/vendor-layers.css">
<link rel="stylesheet" href="/css/tokens.css">
<link rel="stylesheet" href="/css/buttons.css">
<link rel="stylesheet" href="/css/monadic.css">
<link rel="stylesheet" href="/vendor/css/all.min.css">
</head><body>
<nav class="navbar fixed-top" style="height:65px"></nav>
<div class="container-fluid pt-0 p-3" id="contents">
  <div class="row g-3 mt-0 mb-0 row-no-bottom-margin">
    <div id="menu" class="order-md-2 scrollable">
      <div class="column-bar"><div id="side-pane-tabs" class="side-pane-tabs rounded" role="tablist">
        <button type="button" id="side-tab-settings" class="side-pane-tab" role="tab" aria-selected="true" aria-controls="settings-pane" data-pane="settings">Menu</button>
        <button type="button" id="side-tab-work" class="side-pane-tab" role="tab" aria-selected="false" aria-controls="work-screen-pane" data-pane="work" tabindex="-1">Work screen</button>
        <button type="button" id="side-tab-files" class="side-pane-tab" role="tab" aria-selected="false" aria-controls="shared-files-pane" data-pane="files" tabindex="-1">Files</button>
        <button type="button" id="side-tab-history" class="side-pane-tab" role="tab" aria-selected="false" aria-controls="history-pane" data-pane="history" tabindex="-1">History</button>
      </div>${MENU_JUMP}</div>
      <div id="settings-pane" role="tabpanel">${filler(80, 'setting')}</div>
      <div id="work-screen-pane" role="tabpanel" hidden></div>
      ${FILES}
      <div id="history-pane" role="tabpanel" hidden></div>
    </div>
    <div id="side-pane-splitter" role="separator" aria-orientation="vertical" tabindex="0" hidden></div>
    <div id="main" class="order-md-1 scrollable">
      <div class="column-bar"><div id="config-summary" class="rounded shaded-panel"><div class="d-flex align-items-center flex-grow-1"><div class="summary-tabs me-3" role="tablist">
        <button type="button" id="summary-tab-settings" class="summary-tab" role="tab" aria-selected="false" tabindex="-1">Current settings</button>
        <button type="button" id="summary-tab-session" class="summary-tab" role="tab" aria-selected="true">Session</button>
      </div><span class="fw-semibold">Chat</span></div></div>${MAIN_JUMP}</div>
      <div id="config-wrapper"><div id="config-body">${filler(40, 'config')}</div></div>
      <div id="main-panel"><pre id="wide">${'x'.repeat(3000)}</pre>${filler(80, 'message')}</div>
    </div>
  </div>
</div>
<script src="/js/monadic/dom-helpers.js"></script>
<script src="/js/monadic/saved-settings.js"></script>
<script src="/js/monadic/layout-controller.js"></script>
<script src="/js/monadic/column-jump.js"></script>
<script src="/js/monadic/row-menu.js"></script>
<script>window.LayoutController.apply();</script>
</body></html>`;

const TYPES = { '.js': 'text/javascript', '.css': 'text/css', '.woff2': 'font/woff2', '.woff': 'font/woff', '.ttf': 'font/ttf' };

function serve() {
  const server = http.createServer((req, res) => {
    const url = decodeURIComponent(req.url.split('?')[0]);
    if (url === '/') {
      res.writeHead(200, { 'content-type': 'text/html' });
      res.end(PAGE);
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

// What the page shows of the columns, once drawn: a width set on the row
// reaches the columns' computed flex in the next frame, so two frames are
// waited for first.
const measure = async () => {
  const frames = () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  await frames();
  await Promise.all(document.getAnimations().filter((a) => a instanceof CSSTransition).map((a) => a.finished.catch(() => {})));
  await frames();
  const box = (id) => {
    const el = document.getElementById(id);
    if (!el) return null;
    const r = el.getBoundingClientRect();
    return { left: r.left, right: r.right, top: r.top, width: r.width, shown: getComputedStyle(el).display !== 'none' && !el.hidden };
  };
  return {
    menu: box('menu'), main: box('main'), handle: box('side-pane-splitter'),
    summary: box('config-summary'), tabs: box('side-pane-tabs'),
    // The two bars and their selected tabs, one height across the columns.
    barHeights: ['config-summary', 'side-pane-tabs'].map((id) => document.getElementById(id).getBoundingClientRect().height),
    selectedTabHeights: ['summary-tab-session', 'side-tab-settings'].map((id) => document.getElementById(id).getBoundingClientRect().height),
    // What lies right under each bar at its top corners (outside its
    // rounding, what shows there): the bar's holder in the page's color,
    // not what scrolls under it.
    corners: ['config-summary', 'side-pane-tabs'].map((id) => {
      const bar = document.getElementById(id);
      const r = bar.getBoundingClientRect();
      return [[r.left + 1, r.top + 1], [r.right - 1, r.top + 1]].map(([x, y]) => {
        const under = document.elementsFromPoint(x, y).find((el) => el !== bar && !bar.contains(el));
        if (!under) return '';
        const filled = getComputedStyle(under).backgroundColor !== 'rgba(0, 0, 0, 0)';
        return filled ? under.className : `${under.className} (transparent)`;
      });
    }),
    width: window.LayoutController.sideWidth(),
    rem: parseFloat(getComputedStyle(document.documentElement).fontSize),
    said: Number(document.getElementById('side-pane-splitter').getAttribute('aria-valuenow')),
    drawnPct: (() => {
      const m = document.getElementById('menu').getBoundingClientRect().width;
      const row = document.getElementById('menu').parentElement.getBoundingClientRect().width;
      return row ? Math.round((m / row) * 100) : null;
    })(),
    // How far the border's middle is from the gap between the columns, and
    // how much of each tab's label does not fit.
    handleOff: (() => {
      const h = document.getElementById('side-pane-splitter').getBoundingClientRect();
      const m = document.getElementById('menu').getBoundingClientRect();
      const c = document.getElementById('main').getBoundingClientRect();
      return h.width ? Math.round(Math.abs((h.left + h.width / 2) - (c.right + m.left) / 2)) : null;
    })(),
    // Where a listed name starts in its row (the Shared folder pane).
    nameIndent: (() => {
      const b = document.querySelector('.sfp-name');
      const l = document.querySelector('.sfp-label');
      return b && l && b.getBoundingClientRect().width ? Math.round(l.getBoundingClientRect().left - b.getBoundingClientRect().left) : null;
    })(),
    // How much the search row and the Files tab do not fit (they wrap or
    // shrink; nothing may stick out).
    findCut: (() => { const f = document.querySelector('#shared-files-pane .sfp-find'); return f && f.clientWidth ? f.scrollWidth - f.clientWidth : null; })(),
    paneCut: (() => { const p = document.getElementById('shared-files-pane'); return p && p.clientWidth ? p.scrollWidth - p.clientWidth : null; })(),
    tabsCut: Array.from(document.querySelectorAll('.side-pane-tab')).map((b) => b.scrollWidth - b.clientWidth),
    stored: (() => { try { return localStorage.getItem('monadic-side-pane-width'); } catch (_) { return null; } })()
  };
};

// The buttons to the top and the end of each column, in a window this wide:
// where they are, what they move, and what they do without room to move.
async function jumps(browser, base, width) {
  const page = await browser.newPage();
  await page.setViewport({ width, height: 800 });
  await page.goto(base);
  await page.evaluate(() => document.fonts.ready);
  const out = await page.evaluate(async () => {
    const frames = async () => { for (let i = 0; i < 4; i += 1) await new Promise((done) => requestAnimationFrame(done)); };
    // At once, so that where it ends can be read.
    const scrollTo = Element.prototype.scrollTo;
    Element.prototype.scrollTo = function (at) { scrollTo.call(this, { top: at.top }); };
    const column = (id) => {
      const el = document.getElementById(id);
      const group = el.querySelector('.column-jump');
      const bar = group.previousElementSibling.getBoundingClientRect();
      const box = group.getBoundingClientRect();
      const [top, end] = group.querySelectorAll('button');
      const last = Array.from(el.querySelectorAll('[role="tab"]')).pop().getBoundingClientRect();
      return { shown: !group.hidden, inBar: box.top >= bar.top && box.bottom <= bar.bottom + 0.5, under: box.top >= bar.bottom,
        rightOver: box.right - bar.right, barOff: Math.round(bar.top - el.getBoundingClientRect().top), offTabs: box.left - last.right, room: parseFloat(getComputedStyle(group.previousElementSibling).paddingRight) - (bar.right - box.left), off: [top.disabled, end.disabled],
        left: Math.round(el.scrollHeight - el.clientHeight - el.scrollTop), at: Math.round(el.scrollTop),
        cut: Array.from(el.querySelectorAll('.column-bar [role="tab"]')).map((b) => b.scrollWidth - b.clientWidth) };
    };
    const press = async (id, to) => { document.querySelector(`#${id} [data-jump="${to}"]`).click(); await frames(); };
    await frames();
    const seen = { start: ['main', 'menu'].map(column) };
    await press('main', 'end');
    await press('menu', 'end');
    seen.end = ['main', 'menu'].map(column);
    await press('main', 'top');
    seen.top = column('main');
    // A part of the work screen that scrolls in its own box is what moves.
    const pane = document.getElementById('work-screen-pane');
    pane.innerHTML = '<div class="workbench-place-body" style="height: 300px"><div style="height: 1000px"></div></div>';
    window.LayoutController.setPane('work');
    await frames();
    await press('menu', 'end');
    const inner = pane.firstElementChild;
    seen.inner = { left: Math.round(inner.scrollHeight - inner.clientHeight - inner.scrollTop), moved: inner.scrollTop > 0, column: document.getElementById('menu').scrollTop, off: column('menu').off };
    inner.firstElementChild.style.height = '100px';
    await frames();
    seen.short = column('menu').shown;
    inner.firstElementChild.style.height = '1000px';
    await frames();
    seen.grown = column('menu').shown;
    return seen;
  });
  await page.close();
  return out;
}

async function wide(browser, base) {
  const page = await browser.newPage();
  await page.setViewport({ width: 1280, height: 800 });
  await page.goto(base);
  await page.evaluate(() => document.fonts.ready);
  const out = { before: await page.evaluate(measure) };
  // Both columns scrolled: the bars stay at the top of their columns.
  await page.evaluate(() => { document.getElementById('main').scrollTop = 1500; document.getElementById('menu').scrollTop = 1500; });
  out.scrolled = await page.evaluate(measure);
  out.scrolledBy = await page.evaluate(() => [document.getElementById('main').scrollTop, document.getElementById('menu').scrollTop]);
  // Dragging the border 128 px to the left (10 % of the row).
  const h = out.scrolled.handle;
  const x = h.left + h.width / 2;
  await page.mouse.move(x, 400);
  await page.mouse.down();
  await page.mouse.move(x - 64, 400, { steps: 4 });
  out.dragging = await page.evaluate(() => document.body.classList.contains('side-pane-resizing'));
  await page.mouse.move(x - 128, 400, { steps: 4 });
  await page.mouse.up();
  out.dragged = await page.evaluate(measure);
  // The same width for every pane.
  await page.evaluate(() => window.LayoutController.setPane('work'));
  out.work = await page.evaluate(measure);
  // A short table and one with long text, in a card.
  out.tables = await page.evaluate(() => {
    const card = document.createElement('div');
    card.className = 'card';
    card.style.width = '600px';
    const table = (text) => `<table><tr><th>No</th><th>Name</th></tr><tr><td>1</td><td>${text}</td></tr></table>`;
    card.innerHTML = `<div class="card-body"><div class="card-text">${table('short')}${table('long text '.repeat(60))}</div></div>`;
    document.body.appendChild(card);
    const room = card.querySelector('.card-text').getBoundingClientRect().width;
    const [short, long] = Array.from(card.querySelectorAll('table')).map((t) => t.getBoundingClientRect().width);
    card.remove();
    return { room, short, long };
  });
  // Names on the work screen's items, short and long.
  out.names = await page.evaluate(() => ['a.txt', `${'long_name_'.repeat(20)}end.jpg`].map((name) => {
    const bar = document.createElement('div');
    bar.className = 'workbench-section-bar';
    bar.style.width = '360px';
    bar.innerHTML = '<button type="button" class="workbench-section-head"></button><span class="workbench-item-tag">AI</span>';
    document.body.appendChild(bar);
    const head = bar.firstElementChild;
    window.$name(head, name);
    const [start, end] = head.children;
    const box = head.getBoundingClientRect();
    const seen = { text: head.textContent, height: box.height, cut: start.scrollWidth > start.clientWidth, apart: end.getBoundingClientRect().left - start.getBoundingClientRect().right, end: end.textContent,
      endShown: end.getBoundingClientRect().right <= box.right + 0.5, beside: box.right <= bar.lastElementChild.getBoundingClientRect().left };
    bar.remove();
    return seen;
  }));
  // A name in a panel of the dark theme keeps its own color, and a mark stays
  // with its letter where the name is cut.
  out.nameParts = await page.evaluate(() => {
    const was = document.documentElement.className;
    document.documentElement.classList.add('dark-theme');
    const panel = document.createElement('div');
    panel.className = 'shaded-panel';
    panel.innerHTML = '<button type="button" class="workbench-section-head"></button>';
    document.body.appendChild(panel);
    const head = panel.firstElementChild;
    window.$name(head, `${'a'.repeat(30)}e\u0301${'b'.repeat(11)}`);
    const seen = { own: getComputedStyle(head).color, parts: [...head.children].map((el) => getComputedStyle(el).color), end: head.lastElementChild.textContent };
    panel.remove();
    document.documentElement.className = was;
    return seen;
  });
  // The fonts drawn with, for each language of a text.
  out.fonts = await page.evaluate(async () => {
    const lines = document.createElement('div');
    lines.innerHTML = '<nav id="main-nav"><span class="nav-text"><span class="text-main">Monadic</span><span class="text-highlight">Chat</span></span></nav>'
      + ['en', 'ja', 'zh', 'ko'].map((lang) => `<p lang="${lang}">text</p>`).join('');
    document.body.appendChild(lines);
    await document.fonts.ready;
    const first = (el) => getComputedStyle(el).fontFamily.split(',').slice(0, 2).map((f) => f.trim().replace(/["']/g, ''));
    const seen = {
      logo: Array.from(lines.querySelectorAll('.nav-text > span')).map((el) => first(el)[0]),
      text: Object.fromEntries(Array.from(lines.querySelectorAll('p')).map((el) => [el.lang, first(el)])),
      loaded: Array.from(new Set(Array.from(document.fonts).filter((f) => f.status === 'loaded').map((f) => f.family.replace(/["']/g, ''))))
    };
    lines.remove();
    return seen;
  });
  // The terminal with a long log, without and with a line in the bar above
  // it, and with that line wrapped over several.
  out.terminal = await page.evaluate(async () => {
    const pane = document.getElementById('work-screen-pane');
    const measured = [];
    for (const words of [0, 8, 120]) {
      pane.innerHTML = '<div class="workbench-head"><div class="workbench-put mb-2"><div class="workbench-tabs rounded"><button type="button" class="workbench-tab">Terminal</button></div></div></div>'
        + '<div class="workbench-view workbench-view-terminal"><div class="workbench-terminal-wrap">'
        + `<div class="workbench-terminal-bar"><span>${'word '.repeat(words)}</span></div>`
        + `<div class="workbench-terminal">${'<div class="workbench-terminal-line">line</div>'.repeat(200)}</div></div></div>`;
      await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
      const log = pane.querySelector('.workbench-terminal');
      const column = document.getElementById('menu').getBoundingClientRect();
      const box = log.getBoundingClientRect();
      measured.push({ below: Math.min(column.bottom, window.innerHeight) - box.bottom, height: box.height, scrolls: log.scrollHeight > log.clientHeight });
    }
    pane.replaceChildren();
    return measured;
  });
  await page.evaluate(() => window.LayoutController.setPane('files'));
  out.files = await page.evaluate(measure);
  // The Files pane scrolled: its controls stay right under the column's bar.
  await page.evaluate(() => { document.getElementById('menu').scrollTop = 600; });
  out.filesScrolled = await page.evaluate(() => {
    const headEl = document.querySelector('#shared-files-pane .sfp-head');
    const head = headEl.getBoundingClientRect();
    const shownControls = Array.from(headEl.children).filter((c) => getComputedStyle(c).display !== 'none');
    const lastControl = shownControls[shownControls.length - 1].getBoundingClientRect();
    const bar = document.querySelector('#menu .column-bar').getBoundingClientRect();
    return { by: document.getElementById('menu').scrollTop, headTop: head.top, barBottom: bar.bottom,
             spaceBelow: head.bottom - lastControl.bottom,
             findHeights: Array.from(headEl.querySelector('.sfp-find').children).map((c) => Math.round(c.getBoundingClientRect().height)),
             upHeight: Math.round(document.getElementById('sfp-up').getBoundingClientRect().height),
             refreshHeight: Math.round(document.getElementById('sfp-refresh').getBoundingClientRect().height),
             tabsHeight: document.getElementById('side-pane-tabs').getBoundingClientRect().height,
             tabsBottom: document.getElementById('side-pane-tabs').getBoundingClientRect().bottom };
  });
  await page.evaluate(() => { document.getElementById('menu').scrollTop = 0; });
  // Hidden column, and back.
  await page.evaluate(() => window.LayoutController.setMenuHidden(true));
  out.hidden = await page.evaluate(measure);
  await page.evaluate(() => window.LayoutController.setMenuHidden(false));
  out.back = await page.evaluate(measure);
  // The side column alone, and side by side again.
  await page.evaluate(() => window.LayoutController.setMode('right'));
  out.rightOnly = await page.evaluate(measure);
  await page.evaluate(() => window.LayoutController.setMode('both'));
  out.bothAgain = await page.evaluate(measure);
  // Narrow (767): the columns take turns at full width; no border.
  await page.setViewport({ width: 767, height: 800 });
  await page.evaluate(() => window.LayoutController.apply());
  out.narrow = await page.evaluate(measure);
  await page.setViewport({ width: 768, height: 800 });
  await page.evaluate(() => window.LayoutController.apply());
  out.at768 = await page.evaluate(measure);
  // At 768 px the side column narrowest: its tabs still fit, and the
  // conversation keeps its room.
  await page.evaluate(() => window.LayoutController.setSideWidth(25));
  await page.evaluate(() => {
    window.LayoutController.setPane('files');
    document.getElementById('sfp-selection').hidden = false;
    document.getElementById('sfp-selection-text').textContent = 'Selected: 12, 34.5 MB in all';
    document.getElementById('sfp-trash').hidden = false;
    document.getElementById('sfp-trash-label').textContent = '12';
  });
  out.narrowest = await page.evaluate(measure);
  // The menu of the last row, after the list is scrolled to it: inside the
  // window, over everything.
  out.menu = await page.evaluate(async () => {
    const buttons = document.querySelectorAll('#sfp-list .sfp-row-menu');
    const button = buttons[buttons.length - 1];
    button.scrollIntoView({ block: 'end' });
    // The scroll is told a frame later, and a scroll closes an open menu.
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
    window.RowMenu.open(button, [{ label: 'Open in the work screen' }, { label: 'Copy the path for a chat' }, 'divider', { label: 'Move to Trash' }]);
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
    const box = document.querySelector('.row-menu').getBoundingClientRect();
    const top = document.elementFromPoint(box.left + 5, box.top + 5);
    // How wide the menu is beside its longest item's words, and how far its
    // first item's words start from its left edge.
    const words = Array.from(document.querySelectorAll('.row-menu .dropdown-item')).map((item) => {
      const range = document.createRange();
      range.selectNodeContents(item);
      return range.getBoundingClientRect();
    });
    const result = { left: box.left, right: box.right, top: box.top, bottom: box.bottom, w: innerWidth, h: innerHeight,
      onTop: !!(top && top.closest('.row-menu')),
      spare: box.width - Math.max(...words.map((w) => w.width)), indent: words[0].left - box.left };
    window.RowMenu.close();
    return result;
  });
  await page.evaluate(() => window.LayoutController.setPane('settings'));
  // One press of ← widens it from the width as drawn.
  await page.focus('#side-pane-splitter');
  await page.keyboard.press('ArrowLeft');
  out.afterKey = await page.evaluate(measure);
  // The row in less room, with no change of the window or of the width asked for.
  await page.evaluate(() => { document.getElementById('menu').parentElement.style.paddingRight = '120px'; });
  out.lessRoom = await page.evaluate(measure);
  await page.evaluate(() => { document.getElementById('menu').parentElement.style.paddingRight = ''; });
  await page.evaluate(() => window.LayoutController.setSideWidth(60));
  out.widest = await page.evaluate(measure);
  await page.evaluate(() => window.LayoutController.setSideWidth(50.1));
  // A new page load keeps the width.
  await page.setViewport({ width: 1280, height: 800 });
  await page.reload();
  out.reloaded = await page.evaluate(measure);
  await page.close();
  return out;
}

const server = await serve();
let browser = null;
let failed = false;
try {
  browser = await launchBrowser();
  const base = `http://127.0.0.1:${server.address().port}/`;
  const measured = Object.assign(await wide(browser, base),
    { jumps: { wide: await jumps(browser, base, 1280), narrow: await jumps(browser, base, 900), phone: await jumps(browser, base, 390) } });
  process.stdout.write(`RESULT ${JSON.stringify(measured)}\n`);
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

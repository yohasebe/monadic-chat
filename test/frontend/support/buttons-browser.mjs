// Measures the shared buttons (buttons.css) in a headless browser, on the
// pages that use them, with the stylesheets each page has in the app: the
// Web UI's message tools row (vendor-layers.css with Bootstrap, tokens.css,
// buttons.css, monadic.css), the console's row (index.html) and the
// settings window's Save and Close (settings.html as it is), each with
// tokens.css and buttons.css put in as the Electron window gets them.
// Run by buttons-browser.test.js as a child process (puppeteer is an ES
// module); prints what it measured as one JSON line.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { launchBrowser } from './launch-browser.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.join(here, '../../..');
const PUBLIC = path.join(ROOT, 'docker/services/ruby/public');
const APP = path.join(ROOT, 'app');

const VIEW = fs.readFileSync(path.join(ROOT, 'docker/services/ruby/views/index.erb'), 'utf8');
const between = (from, to) => {
  const start = VIEW.indexOf(from);
  return VIEW.slice(start, VIEW.indexOf(to, start)).replace(/<%#[\s\S]*?%>/g, '');
};
// The row as the view has it, and the Send and Clear row (not moved yet)
// for the buttons next to it.
const TOOLS = `${between('<div class="d-flex align-items-center flex-wrap message-tools">', '</div>\n                </div>')}</div>`;
const SEND = between('<button id="send"', '<button id="clear"') + between('<button id="clear"', '</button>') + '</button>';

const WEB = `<!doctype html><html><head><meta charset="utf-8">
<link rel="stylesheet" href="/vendor/css/inter.css">
<link rel="stylesheet" href="/vendor/css/montserrat.css">
<link rel="stylesheet" href="/css/vendor-layers.css">
<link rel="stylesheet" href="/css/tokens.css">
<link rel="stylesheet" href="/css/buttons.css">
<link rel="stylesheet" href="/css/monadic.css">
<link rel="stylesheet" href="/vendor/css/all.min.css">
</head><body><div id="main"><div id="user-panel"><div id="tools-holder">${TOOLS}</div>
<div class="d-flex">${SEND}</div></div></div></body></html>`;

// The settings window as Electron loads it, with the shared sheets put in
// (or, for the window that cannot read them, left out).
const SETTINGS = fs.readFileSync(path.join(APP, 'settings.html'), 'utf8');
const CONSOLE = fs.readFileSync(path.join(APP, 'index.html'), 'utf8');
const consolePage = () => CONSOLE.replace('<head>', '<head><base href="/app/"><link rel="stylesheet" href="/css/tokens.css"><link rel="stylesheet" href="/css/buttons.css">');
const settingsPage = (shared) => SETTINGS.replace('<head>', `<head><base href="/app/">${shared
  ? '<link rel="stylesheet" href="/css/tokens.css"><link rel="stylesheet" href="/css/buttons.css">'
  : ''}`);

// The whole view, its ERB and scripts left out: every shared button in it,
// measured where it shows (the page, each modal opened, the holders the app
// shows by script opened one at a time).
const VIEW_PAGE = VIEW.replace(/<%#[\s\S]*?%>/g, '').replace(/<%=[\s\S]*?%>/g, '').replace(/<%[\s\S]*?%>/g, '')
  .replace(/<script\b[\s\S]*?<\/script>/g, '');

const TYPES = { '.js': 'text/javascript', '.css': 'text/css', '.woff2': 'font/woff2', '.woff': 'font/woff', '.ttf': 'font/ttf' };

function serve() {
  const server = http.createServer((req, res) => {
    const url = decodeURIComponent(req.url.split('?')[0]);
    const pages = { '/view': VIEW_PAGE, '/console': consolePage(), '/web': WEB, '/settings': settingsPage(true), '/settings-alone': settingsPage(false) };
    if (pages[url]) {
      res.writeHead(200, { 'content-type': 'text/html' });
      res.end(pages[url]);
      return;
    }
    const base = url.startsWith('/app/') ? APP : PUBLIC;
    const file = path.join(base, url.startsWith('/app/') ? url.slice(5) : url);
    if (!file.startsWith(base) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
      res.writeHead(404);
      res.end();
      return;
    }
    res.writeHead(200, { 'content-type': TYPES[path.extname(file)] || 'application/octet-stream' });
    fs.createReadStream(file).pipe(res);
  });
  return new Promise((resolve) => server.listen(0, '127.0.0.1', () => resolve(server)));
}

// Each button's box and look; hidden ones are left out.
const measure = (ids) => {
  const out = {};
  ids.forEach((id) => {
    const el = document.getElementById(id);
    if (!el) { out[id] = null; return; }
    const r = el.getBoundingClientRect();
    const cs = getComputedStyle(el);
    out[id] = {
      width: r.width, height: r.height, top: r.top,
      bg: cs.backgroundColor, fg: cs.color, radius: cs.borderTopLeftRadius,
      minHeight: cs.minHeight, whiteSpace: cs.whiteSpace, opacity: cs.opacity, outline: cs.outlineStyle,
      cut: el.scrollWidth - el.clientWidth
    };
  });
  return out;
};

// Past the buttons' color transition: every one that runs has ended.
const settled = (page) => page.evaluate(() => Promise.all(document.getAnimations()
  .filter((a) => a instanceof CSSTransition).map((a) => a.finished.catch(() => {}))).then(() => {}));

// Every btn: its size class and what it measures, and the ones never
// shown (none expected).
const everyButton = () => {
  const seen = new Map();
  const take = () => document.querySelectorAll('.btn').forEach((b) => {
    const r = b.getBoundingClientRect();
    if (!r.width || seen.has(b)) return;
    const cs = getComputedStyle(b);
    seen.set(b, {
      id: b.id || b.className, classes: Array.from(b.classList), small: b.classList.contains('btn-sm'), icon: b.classList.contains('btn-icon'), link: b.classList.contains('btn-link'),
      inHeader: !!b.closest('#main-nav'), grouped: b.matches('.btn-panel > .btn, .btn-panel > * > .btn'),
      height: r.height, width: r.width, cut: b.scrollWidth - b.clientWidth,
      meaning: ['btn-primary', 'btn-secondary', 'btn-danger', 'btn-warning'].find((k) => b.classList.contains(k)) || null,
      tool: b.classList.contains('btn-tool'),
      // A tool sits on its group's panel (or on the top bar or a column's); clear, it
      // shows that color.
      panel: b.closest('.btn-panel, .navbar, .column-bar') ? getComputedStyle(b.closest('.btn-panel, .navbar, .column-bar')).backgroundColor : null,
      // What shows behind a clear button: the nearest filled box around it.
      behind: (() => {
        for (let el = b.parentElement; el; el = el.parentElement) {
          const color = getComputedStyle(el).backgroundColor;
          if (color !== 'rgba(0, 0, 0, 0)') return color;
        }
        return 'rgb(255, 255, 255)';
      })(),
      bg: cs.backgroundColor, fg: cs.color
    });
  });
  take();
  document.querySelectorAll('.modal').forEach((m) => {
    m.classList.add('show'); m.style.display = 'block';
    take();
    m.classList.remove('show'); m.style.display = '';
  });
  Array.from(document.querySelectorAll('.btn')).filter((b) => !seen.has(b)).forEach((b) => {
    const undo = [];
    const chain = [];
    for (let el = b; el && el !== document.body; el = el.parentElement) chain.unshift(el);
    chain.forEach((el) => {
      if (el.hidden) { el.hidden = false; undo.push(() => { el.hidden = true; }); }
      if (getComputedStyle(el).display === 'none') {
        const was = el.style.getPropertyValue('display');
        el.style.setProperty('display', 'block', 'important');
        undo.push(() => { el.style.setProperty('display', was); });
      }
    });
    take();
    undo.reverse().forEach((f) => f());
  });
  return { buttons: Array.from(seen.values()), unseen: Array.from(document.querySelectorAll('.btn')).filter((b) => !seen.has(b)).map((b) => b.id || b.className) };
};

const TOOL_IDS = ['anonymize', 'voice'];
const SETTINGS_IDS = ['save-settings-btn', 'close-settings-btn'];
const PANELS = {
  'panel-actions': ['action-start', 'action-build', 'action-open-jupyter', 'action-import-db', 'action-export-db'],
  'panel-about': ['check-for-updates-btn'],
  'panel-voice': ['select-tts-dict']
};
const CONSOLE_IDS = ['start', 'stop', 'restart', 'browser', 'sharedfolder', 'settings', 'exit'];

async function look(page, url, ids, { dark = false, width = 1280 } = {}) {
  await page.setViewport({ width, height: 800 });
  await page.goto(url);
  await page.evaluate(() => document.fonts.ready);
  if (dark) await page.evaluate(() => document.documentElement.classList.add('dark-theme'));
  // The page as in an app that offers hiding words (its Anonymize button).
  await page.evaluate(() => document.body.classList.add('app-cap-anonymize'));
  await settled(page);
  return page.evaluate(measure, ids);
}

async function main() {
  const server = await serve();
  const base = `http://127.0.0.1:${server.address().port}`;
  const browser = await launchBrowser();
  try {
    const page = await browser.newPage();
    page.on('pageerror', () => {}); // settings.html's script needs the window's preload; its look does not
    const out = {};
    out.view = {};
    for (const [name, options] of Object.entries({ wide: {}, narrow: { width: 390 }, dark: { dark: true } })) {
      await look(page, `${base}/view`, [], options);
      out.view[name] = await page.evaluate(everyButton);
      // The layout buttons at the top, and Cancel in the status bar.
      out.view[name].bar = await page.evaluate(() => ['#cancel_query', '#layout-mode', '#header-menus', '#layout-mode > button']
        .flatMap((selector) => Array.from(document.querySelectorAll(selector))).map((el) => {
          if (el.style.display === 'none') el.style.removeProperty('display');
          const r = el.getBoundingClientRect();
          return { id: el.id || el.getAttribute('data-layout'), height: r.height, middle: r.top + r.height / 2 };
        }));
    }
    // The status bar at each width: a state, the work under way with a
    // notice waiting, and a text the bar cuts; what the columns leave to it.
    out.status = {};
    for (const width of [1280, 768, 767, 390, 320]) {
      await look(page, `${base}/view`, [], { width });
      const scripts = ['dom-helpers.js', 'status-bar.js'].map((f) => fs.readFileSync(path.join(PUBLIC, 'js/monadic', f), 'utf8'));
      out.status[width] = await page.evaluate(async (sources) => {
        window.getTranslation = (_key, fallback) => fallback;
        sources.forEach((src) => { (0, eval)(src); });
        const $ = (id) => document.getElementById(id);
        const box = (el) => { const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height }; };
        const settle = () => new Promise((resolve) => { setTimeout(resolve, 100); });
        const seen = async () => {
          await settle();
          const bar = box($('status-bar'));
          const parts = Array.from($('status-bar').children).filter((el) => el.offsetWidth > 0).map((el) => ({ id: el.id, ...box(el) }));
          return {
            bar, shows: $('status-bar').dataset.shows, parts: parts.map((p) => p.id),
            inside: parts.every((p) => p.left >= 0 && p.right <= window.innerWidth && p.top >= bar.top && p.bottom <= bar.bottom),
            apart: parts.every((p, i) => i === 0 || p.left >= parts[i - 1].right),
            line: box($('status-line')).width, named: Boolean($('cancel_query').getAttribute('aria-label')), full: !$('status-full').hidden
          };
        };
        const result = { window: window.innerHeight };
        window.StatusBar.say('<i class="fas fa-check"></i> Ready', 'success');
        result.state = await seen();
        result.columns = ['main', 'menu'].map((id) => $(id)).filter((el) => el.offsetWidth > 0).map((el) => {
          el.insertAdjacentHTML('beforeend', '<div style="height: 3000px"></div>');
          return box(el).bottom;
        });
        window.StatusBar.fail('The provider did not answer.');
        window.StatusBar.say('Connection lost', 'offline');
        await new Promise((resolve) => { setTimeout(resolve, 400); });
        const alarm = box($('status-alarm'));
        result.alarm = { height: alarm.height, gap: result.state.bar.top - alarm.bottom, wide: alarm.width === window.innerWidth,
          columns: ['main', 'menu'].map((id) => $(id)).filter((el) => el.offsetWidth > 0).map((el) => alarm.top - box(el).bottom) };
        window.StatusBar.online();
        window.StatusBar.clearErrors();
        $('monadic-spinner').style.display = '';
        $('cancel_query').style.setProperty('display', 'flex', 'important');
        window.StatusBar.say('Not saved', 'warning');
        result.work = await seen();
        $('monadic-spinner').style.display = 'none';
        $('cancel_query').style.setProperty('display', 'none', 'important');
        const long = 'A sentence that says what to do next. '.repeat(8).trim();
        window.StatusBar.say(long, 'warning');
        result.long = await seen();
        $('status-full').click();
        await settle();
        const panel = box($('status-detail'));
        result.detail = { whole: $('status-detail').textContent === long, inside: panel.left >= 0 && panel.right <= window.innerWidth && panel.top >= 0 && panel.bottom <= result.long.bar.top };
        return result;
      }, scripts);
    }
    // The colors of the header and of the status bar, for each kind of message.
    out.statusColors = {};
    for (const dark of [false, true]) {
      await look(page, `${base}/view`, [], { dark });
      const scripts = ['dom-helpers.js', 'status-bar.js'].map((f) => fs.readFileSync(path.join(PUBLIC, 'js/monadic', f), 'utf8'));
      out.statusColors[dark ? 'dark' : 'light'] = await page.evaluate(async (sources) => {
        window.getTranslation = (_key, fallback) => fallback;
        sources.forEach((src) => { (0, eval)(src); });
        document.getElementById('monadic-spinner').style.display = 'none';
        const css = (id) => getComputedStyle(document.getElementById(id));
        const bars = [];
        for (const kind of ['success', 'progress', 'warning', 'danger', 'stopped', 'offline']) {
          window.StatusBar.clear();
          window.StatusBar.online();
          window.StatusBar.say('A message', kind);
          // Colors change over a moment.
          await new Promise((resolve) => { setTimeout(resolve, 100); });
          bars.push({ kind, face: css('status-bar').backgroundColor, line: css('status-bar').borderTopColor, ink: css('status-message').color });
        }
        return { header: { face: css('main-nav').backgroundColor, line: css('main-nav').borderBottomColor }, group: css('layout-mode').backgroundColor, page: getComputedStyle(document.body).backgroundColor, bars };
      }, scripts);
    }
    // The header at each width with one of its menus open: its parts apart,
    // the menu inside the window; where the keyboard is, and the open mark.
    out.headerMenus = {};
    for (const [width, id, dark] of [[1400, 'header-session', false], [1024, 'header-language', true], [820, 'header-theme', false], [390, 'header-session', true], [320, 'header-language', false]]) {
      await look(page, `${base}/view`, [], { width, dark });
      const scripts = ['js/monadic/dom-helpers.js', 'js/monadic/row-menu.js', 'js/monadic/menu-panels.js', 'js/monadic/app-tools.js'].map((f) => fs.readFileSync(path.join(PUBLIC, f), 'utf8'));
      await page.evaluate((sources) => {
        window.getTranslation = (_key, fallback) => fallback;
        window.electronAPI = { zoomReset() {} };
        const select = document.getElementById('conversation-language');
        select.replaceChildren(...Array.from({ length: 58 }, (_, i) => new Option(`Language ${i}`, `x${i}`, false, i === 30)));
        sources.forEach((src) => { (0, eval)(src); });
      }, scripts);
      await page.focus(`#${id}`);
      await page.keyboard.press('Enter');
      await page.keyboard.press('ArrowDown');
      await settled(page);
      out.headerMenus[width] = await page.evaluate((button) => {
        const box = (el) => { const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom }; };
        const css = (el) => getComputedStyle(el);
        const menu = document.querySelector('.row-menu');
        const list = menu.querySelector('.row-menu-list');
        const at = document.activeElement;
        const chosen = list && list.querySelector('[aria-selected="true"]');
        return {
          parts: [document.querySelector('.navbar-brand'), document.getElementById('header-menus'), document.getElementById('layout-mode')].map(box),
          wide: document.documentElement.scrollWidth, window: { width: window.innerWidth, height: window.innerHeight },
          menu: box(menu), under: box(document.getElementById(button)).bottom,
          ring: { item: at.classList.contains('dropdown-item'), style: css(at).outlineStyle, face: css(at).backgroundColor },
          mark: css(document.getElementById(button)).backgroundImage, rest: css(document.querySelector('#header-menus .btn[aria-expanded="false"]')).backgroundImage,
          names: Array.from(document.querySelectorAll('#header-menus .btn')).map((b) => b.textContent.trim().length > 0 && css(b.querySelector('.header-menu-label')).display !== 'none'),
          middle: chosen && Math.abs((box(chosen).top + box(chosen).bottom) / 2 - (box(list).top + box(list).bottom) / 2)
        };
      }, id);
    }
    // The row above the work screen, at each width of its column, with the
    // tabs' longest names and with all its buttons and marks shown.
    await look(page, `${base}/view`, [], { width: 1470 });
    out.workRow = await page.evaluate(() => {
      const row = document.querySelector('.workbench-put');
      document.body.replaceChildren(row);
      // Measured at once: no width on its way to the next.
      const still = document.createElement('style');
      still.textContent = '*, *::before, *::after { transition: none !important; }';
      document.head.append(still);
      row.querySelectorAll('[hidden]').forEach((el) => { if (!el.matches('input, .workbench-tab-busy')) el.hidden = false; });
      const names = { files: 'Fichiers', whiteboard: 'Tableau blanc', browser: 'Navigateur', terminal: 'Terminal' };
      const japanese = { files: 'ファイル', whiteboard: 'ホワイトボード', browser: 'ブラウザー', terminal: 'ターミナル' };
      const measured = [];
      [names, japanese].forEach((set) => [700, 568, 500, 400, 340].forEach((width) => {
        row.style.width = `${width}px`;
        Object.entries(set).forEach(([id, name]) => { document.querySelector(`#workbench-tab-${id} > span[data-i18n]`).textContent = name; });
        const parts = [document.getElementById('workbench-tabs'), document.getElementById('workbench-put')]
          .map((el) => el.getBoundingClientRect());
        const tabs = Array.from(row.querySelectorAll('.workbench-tab'));
        measured.push({ width, real: row.getBoundingClientRect().width, middles: parts.map((r) => r.top + r.height / 2), apart: parts.slice(1).map((r, i) => r.left - parts[i].right),
          over: parts[1].right - row.getBoundingClientRect().right, cut: tabs.map((t) => t.scrollWidth - t.clientWidth),
          named: tabs.every((t) => t.textContent.trim() && t.getBoundingClientRect().width > 20) });
      }));
      return measured;
    });
    // Live Conversation: its button where the page focuses after a start,
    // Enter pressing it; its colors, at rest and live, in both themes.
    out.live = {};
    for (const dark of [false, true]) {
      await look(page, `${base}/web`, [], { dark });
      const scripts = ['js/monadic/dom-helpers.js', 'js/monadic/utilities.js'].map((f) => fs.readFileSync(path.join(PUBLIC, f), 'utf8'));
      out.live[dark ? 'dark' : 'light'] = await page.evaluate((sources) => {
        sources.forEach((src) => { try { (0, eval)(src); } catch (_) { /* what the page does not need here */ } });
        const button = document.createElement('button');
        button.id = 'lc-toggle';
        button.type = 'button';
        button.className = 'btn btn-sm btn-lc';
        button.textContent = 'Start live conversation';
        window.livePressed = 0;
        button.addEventListener('click', () => { window.livePressed += 1; });
        document.getElementById('user-panel').prepend(button);
        setInputFocus();
        const focused = document.activeElement === button;
        const look = () => {
          const cs = getComputedStyle(button);
          return { bg: cs.backgroundColor, fg: cs.color, height: button.getBoundingClientRect().height };
        };
        const rest = look();
        // The table's tokens, as colors in this theme.
        const probe = document.createElement('div');
        document.body.append(probe);
        const tokens = {};
        ['--btn-live-bg'].forEach((name) => {
          probe.style.backgroundColor = `var(${name})`;
          tokens[name] = getComputedStyle(probe).backgroundColor;
        });
        probe.remove();
        button.classList.add('btn-lc-live');
        return new Promise((resolve) => setTimeout(() => {
          const live = look();
          button.classList.remove('btn-lc-live');
          resolve({ focused, rest, live, tokens });
        }, 300));
      }, scripts);
    }
    await page.keyboard.press('Enter');
    out.liveEnter = await page.evaluate(() => ({ focused: document.activeElement && document.activeElement.id, pressed: window.livePressed }));
    // A choice of one (the reasoning switch): the checked radio's label is
    // the chosen tool; the arrows move the choice; the keyboard's ring shows
    // on the label.
    await look(page, `${base}/web`, []);
    const reasoning = fs.readFileSync(path.join(PUBLIC, 'js/monadic/reasoning-ui-manager.js'), 'utf8')
      .match(/deepseekUI\.innerHTML = `([\s\S]*?)`;/)[1];
    await page.evaluate((html) => {
      const box = document.createElement('div');
      box.id = 'choice-box';
      box.innerHTML = html;
      document.body.prepend(box);
    }, reasoning);
    const labels = () => page.evaluate(() => ['reasoning-off', 'reasoning-on'].map((id) => {
      const l = document.querySelector(`label[for="${id}"]`);
      const cs = getComputedStyle(l);
      return { checked: document.getElementById(id).checked, bg: cs.backgroundColor, outline: cs.outlineStyle, height: l.getBoundingClientRect().height };
    }));
    out.choice = { start: await labels() };
    await page.focus('#reasoning-on');
    await page.keyboard.press('ArrowLeft');
    await settled(page);
    out.choice.arrowed = await labels();
    await page.click('label[for="reasoning-on"]');
    await settled(page);
    out.choice.clicked = await labels();
    out.web = await look(page, `${base}/web`, [...TOOL_IDS, 'send']);
    out.webDark = await look(page, `${base}/web`, TOOL_IDS, { dark: true });
    // Hover, then the keyboard's focus ring.
    await page.hover('#anonymize');
    await settled(page);
    out.webHover = await page.evaluate(() => getComputedStyle(document.getElementById('anonymize')).backgroundColor);
    await page.mouse.move(0, 0);
    await page.focus('#anonymize');
    await page.keyboard.press('Shift');
    out.webFocus = await page.evaluate(() => {
      const el = document.getElementById('anonymize');
      el.blur();
      el.focus({ focusVisible: true });
      return { outline: getComputedStyle(el).outlineStyle, matches: el.matches(':focus-visible') };
    });
    out.webDisabled = await page.evaluate(() => {
      const el = document.getElementById('anonymize');
      el.disabled = true;
      return getComputedStyle(el).opacity;
    });
    // A narrow row with long labels: the buttons wrap their text, nothing
    // is cut or sticks out of the row.
    await look(page, `${base}/web`, TOOL_IDS, { width: 320 });
    out.webNarrow = await page.evaluate((ids) => {
      ids.forEach((id) => { document.getElementById(id).lastChild.textContent = ' A label much longer than the button can hold on one line'; });
      const right = document.documentElement.clientWidth;
      return { out: ids.filter((id) => document.getElementById(id).getBoundingClientRect().right > right + 0.5) };
    }, TOOL_IDS);
    out.webNarrowButtons = await page.evaluate(measure, TOOL_IDS);
    out.settings = await look(page, `${base}/settings`, SETTINGS_IDS);
    out.settingsDark = await look(page, `${base}/settings`, SETTINGS_IDS, { dark: true });
    out.settingsAlone = await look(page, `${base}/settings-alone`, SETTINGS_IDS);

    // The settings panels with buttons, shown one by one as a category does.
    out.panels = {};
    for (const [panel, ids] of Object.entries(PANELS)) {
      await look(page, `${base}/settings`, []);
      out.panels[panel] = await page.evaluate((name, list) => {
        document.querySelectorAll('.settings-panel').forEach((p) => p.classList.toggle('active', p.id === name));
        return list;
      }, panel, ids).then((list) => page.evaluate(measure, list));
    }
    // The show-key button inside its field: within the field's box, and
    // not over the field's text end (the field leaves room for it).
    out.keyField = await page.evaluate(() => {
      document.querySelectorAll('.settings-panel').forEach((p) => p.classList.toggle('active', p.id === 'panel-api-keys'));
      const button = document.querySelector('.toggle-api-key-visibility');
      const input = document.getElementById(button.getAttribute('data-target'));
      const b = button.getBoundingClientRect();
      const i = input.getBoundingClientRect();
      return {
        inside: b.left >= i.left && b.right <= i.right && b.top >= i.top - 0.5 && b.bottom <= i.bottom + 0.5,
        room: parseFloat(getComputedStyle(input).paddingRight) >= b.width - 2,
        width: b.width, height: b.height, inputHeight: i.height
      };
    });

    out.console = await look(page, `${base}/console`, CONSOLE_IDS);
    out.consoleDark = await look(page, `${base}/console`, CONSOLE_IDS, { dark: true });
    // A narrow console: the row wraps, and stays inside the window.
    out.consoleNarrow = await look(page, `${base}/console`, CONSOLE_IDS, { width: 360 });
    out.consoleNarrowBottom = await page.evaluate(() => ({
      row: document.querySelector('.button-group').getBoundingClientRect().bottom,
      window: window.innerHeight
    }));
    process.stdout.write(`RESULT ${JSON.stringify(out)}\n`);
  } finally {
    await browser.close();
    server.close();
  }
}

main().catch((error) => {
  process.stderr.write(`${error && error.stack}\n`);
  process.exit(1);
});

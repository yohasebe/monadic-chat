// Opens the start window's and the settings window's pages from their files,
// as Electron does, with a stand-in for the preload's electronAPI, and says
// what their policy refused. Run by app-pages-browser.test.js as a child
// process (puppeteer is an ES module); prints one JSON line.
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { launchBrowser } from './launch-browser.mjs';

const APP = path.join(path.dirname(fileURLToPath(import.meta.url)), '../../../app');

// electronAPI: every on… keeps its callback, everything else answers nothing.
function standIn() {
  window.__refused = [];
  window.__on = {};
  window.__copied = [];
  document.addEventListener('securitypolicyviolation', (e) => window.__refused.push(`${e.effectiveDirective} ${e.blockedURI}`));
  window.electronAPI = new Proxy({}, {
    get: (_t, name) => (String(name).startsWith('on')
      ? (callback) => { window.__on[name] = callback; }
      : () => Promise.resolve(name === 'getTranslations' ? {} : undefined)),
  });
  Object.defineProperty(navigator, 'clipboard', { value: { writeText: async (text) => { window.__copied.push(text); } } });
}

async function open(browser, file, { bypass = false } = {}) {
  const page = await browser.newPage();
  await page.setBypassCSP(bypass);
  const errors = [];
  page.on('pageerror', (e) => errors.push(e.message));
  await page.evaluateOnNewDocument(standIn);
  await page.goto(pathToFileURL(file).href, { waitUntil: 'load' });
  return { page, errors };
}

// Puts markup with a script of its own into the page; whether it ran.
const inject = (page) => page.evaluate(async () => {
  const holder = document.createElement('div');
  document.body.appendChild(holder);
  const image = new Promise((done) => {
    holder.innerHTML = '<img src="missing.png" onerror="window.__ran = true">';
    holder.firstChild.addEventListener('error', () => setTimeout(done, 0));
  });
  await image;
  return window.__ran === true;
});

const browser = await launchBrowser();
const out = {};
try {
  for (const name of ['index.html', 'settings.html']) {
    const { page, errors } = await open(browser, path.join(APP, name));
    const atLoad = await page.evaluate(() => window.__refused.slice());
    const sheets = await page.evaluate(() => Array.from(document.styleSheets).length);
    const ran = await inject(page);
    out[name] = { errors, atLoad, sheets, ran, refused: await page.evaluate(() => window.__refused.slice()) };
    if (name === 'index.html') {
      out.address = await page.evaluate(async () => {
        window.__on.onDisplayNetworkUrl({}, { localIP: '192.0.2.1' });
        document.querySelector('.network-url').click();
        await new Promise((done) => setTimeout(done, 0));
        const shown = document.querySelector('.network-url').textContent;
        // A message comes while "copied" shows: the area is written anew.
        window.__on.onCommandOutput({}, '[HTML]: <p>A message</p>');
        await new Promise((done) => setTimeout(done, 1200));
        const after = document.querySelector('.network-url').textContent;
        document.querySelector('.network-url').click();
        await new Promise((done) => setTimeout(done, 0));
        return { copied: window.__copied, shown, after };
      });
    }
    if (name === 'settings.html') {
      await page.evaluate(() => {
        document.getElementById('loading-overlay').style.display = 'none';
        settingsI18n.setLanguage('ja');
      });
      const open = () => page.$$eval('.setting-info', (infos) => infos.filter((info) => info.checkVisibility()).map((info) => info.textContent));
      // Where past chats go: read without opening anything, and with the switch
      out.pastChats = await page.evaluate(() => {
        const note = document.getElementById(document.getElementById('history-in-chats').getAttribute('aria-describedby'));
        return [note.checkVisibility(), note.textContent === settingsI18n.t('settings.labels.historyInChatsNote')];
      });
      const button = await page.$('#library-in-chats ~ .info-btn');
      out.info = {
        words: await page.evaluate(() => ['buttons.explanation', 'labels.libraryInChats', 'labels.libraryInChatsDesc'].map((key) => settingsI18n.t(`settings.${key}`))),
        explained: await page.$$eval('.setting-info', (infos) => infos.map((info) => document.querySelectorAll(`[popovertarget="${info.id}"]`).length)),
        name: (await page.accessibility.snapshot({ root: button })).name,
        before: await open()
      };
      await button.click();
      out.info.shown = await open();
      out.info.inside = await page.$eval('.setting-info:popover-open', (info) => {
        const box = info.getBoundingClientRect();
        return box.left >= 0 && box.top >= 0 && box.right <= innerWidth && box.bottom <= innerHeight;
      });
      await page.keyboard.press('Escape');
      out.info.after = await open();
      await button.focus();
      await page.keyboard.press('Enter');
      out.info.byKey = await open();
      await page.keyboard.press('Tab');
      out.info.movedOn = [await open(), await page.evaluate(() => document.activeElement.id)];
      out.info.checked = await page.$eval('#library-in-chats', (box) => box.checked);
    }
    // The same page with its policy not applied: the script runs, so the
    // check above sees one that does.
    out[name].ranWithoutPolicy = await inject((await open(browser, path.join(APP, name), { bypass: true })).page);
  }
} finally {
  await browser.close();
}
process.stdout.write(`RESULT ${JSON.stringify(out)}\n`);

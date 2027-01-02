// Drives the whole page (views/index.erb with its scripts, in the order of
// the bundle) in a headless browser against a stand-in for the server: one
// session, answered as websocket/app_data.rb and misc_handlers.rb do (the app
// list, the session's settings, its messages; a change of app clears them).
// Run by reload-browser.test.js as a child process: puppeteer is an ES
// module. Each case prints what the page showed, kept and sent.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { launchBrowser } from './launch-browser.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.join(here, '../../..');
const PUBLIC = path.join(ROOT, 'docker/services/ruby/public');

const SCRIPTS = fs.readFileSync(path.join(ROOT, 'scripts/build_js_bundle.mjs'), 'utf8')
  .match(/const FILES = \[([\s\S]*?)\];/)[1].match(/"js\/[^"]+"/g).map((file) => `<script src=${file}></script>`).join('\n');
const PAGE = fs.readFileSync(path.join(ROOT, 'docker/services/ruby/views/index.erb'), 'utf8')
  .replace(/<%= Monadic::RenderFormats::FORMATS_JSON %>/, () => fs.readFileSync(path.join(ROOT, 'docker/services/ruby/lib/monadic/render_formats.json'), 'utf8'))
  .replace(/<%= @ui_language %>/, 'en')
  .replace(/<% if @dev_js_files[\s\S]*?<% else %>/, '')
  .replace(/<script src="js\/monadic\.bundle\.min\.js.*<\/script>/, () => SCRIPTS)
  .replace(/<%[\s\S]*?%>/g, '');

// The stand-in server, in the page; its session lasts over a reload.
function standIn() {
  const at = (key, otherwise) => JSON.parse(sessionStorage.getItem(`stand-in:${key}`) || JSON.stringify(otherwise));
  const keep = (key, value) => sessionStorage.setItem(`stand-in:${key}`, JSON.stringify(value));
  localStorage.setItem('stand-in:loads', Number(localStorage.getItem('stand-in:loads')) + 1);
  window.__sent = [];
  window.__standIn = { at, keep };
  // The settings with whether the server only shows the chat (chat_settings).
  const settingsOf = (content) => ({ type: 'parameters', content,
    ...(at('messages', []).length && (at('only-shown', false) || !window.__list.content[content.app_name]) ? { shown_only: true } : {}) });
  const app = (name, model, more) => ({
    app_name: name, display_name: name, group: 'OpenAI', icon: '', description: name, model,
    models: JSON.stringify(window.__models), reasoning_effort: 'low', initial_prompt: `prompt of ${name}`,
    system_prompt: `prompt of ${name}`, disabled: 'false', behaviors: 'iteration,accumulation', easy_submit: false, auto_speech: false, initiate_from_assistant: false,
    all_badges: JSON.stringify({ tools: [{ id: name, label: `tools of ${name}`, icon: 'fa-toolbox', visibility: 'always', type: 'tools' }], capabilities: [] }), ...more
  });
  // Of a provider each way its models think: apps that set Show Thinking on, off, and not at all.
  const thinkers = () => Object.fromEntries(Object.entries({ Claude: 'Anthropic', Grok: 'xAI', Ollama: 'Ollama' }).flatMap(([name, group]) => {
    const model = name === 'Ollama' ? 'local' : window.providerDefaults[group.toLowerCase()].chat[0];
    window.modelSpec.local = { supports_thinking: true };
    return Object.entries({ On: { show_thinking: true }, Off: { show_thinking: false }, Plain: {} }).map(([kind, set]) =>
      [kind + name, app(kind + name, model, { group, models: JSON.stringify([model]), ...set })]);
  }));
  const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  // The app list, the settings and the messages of the session (push_apps_data).
  const answer = async (socket, session = null) => {
    window.__models = window.providerDefaults.openai.chat.slice(0, 2);
    const [first, second] = window.__models;
    const say = (message) => { if (socket.readyState === 1) socket.onmessage({ data: JSON.stringify(message) }); };
    window.__list = {
      type: 'apps', version: '1.0', docker: true,
      content: { ChatOpenAI: app('ChatOpenAI', first), OtherOpenAI: app('OtherOpenAI', first, { context_size: 5 }), ThirdOpenAI: app('ThirdOpenAI', second), ...(at('thinking', false) ? thinkers() : {}) }
    };
    const messages = at('messages', []);
    say(window.__list);
    // What a case has happen between the list and the settings, once.
    const between = at('between', null);
    keep('between', null);
    if (between === 'another answer') answer(socket);
    // To another connection of the tab, which read the session before a change.
    if (between === 'an older answer') answer(socket, { app_name: 'ChatOpenAI', model: 'gone-model' });
    if (between === 'a change') window.broadcastParamsUpdate('tts_voice_change');
    await wait(at('settings-after', 50));
    say(settingsOf(session || at('session', {})));
    if (between === 'another app chosen') setTimeout(() => {
      const apps = document.getElementById('apps');
      apps.value = 'OtherOpenAI';
      apps.dispatchEvent(new Event('change', { bubbles: true }));
    }, 10);
    if (between === 'start pressed') setTimeout(() => document.getElementById('start').click(), 10);
    await wait(50);
    say({ type: 'past_messages', content: messages });
  };
  window.__change = () => [['model', window.__models[0]], ['apps', 'OtherOpenAI']].forEach(([id, value]) => {
    const el = document.getElementById(id);
    el.value = value;
    el.dispatchEvent(new Event('change', { bubbles: true }));
  });
  // A chat from the history or a file (send_chat_to_page).
  window.__takeIn = async (settings, messages, again) => {
    keep('session', settings);
    keep('messages', messages);
    const say = (message) => window.ws.onmessage({ data: JSON.stringify({ ...message, from_import: true }) });
    say(window.__list);
    await wait(200);
    say(settingsOf(settings));
    await wait(50);
    say({ type: 'past_messages', content: messages, again });
  };
  const beginNewChat = () => { keep('messages', []); keep('begun', at('begun', 0) + 1); };
  const handle = async (socket, said) => {
    window.__frames.push(said.message || 'a message');
    if (said.message === 'CHECK_TOKEN') socket.onmessage({ data: JSON.stringify({ type: 'token_verified', token: '', content: '' }) });
    if (said.message === 'LOAD') {
      if (/^fails/.test(at('chat', {}).how)) window.__change();
      keep('session', { ...at('session', {}), ui_language: said.ui_language });
      await answer(socket);
    }
    if (said.message === 'HISTORY_RESUME') {
      const { settings, messages, how } = at('chat', {});
      if (how === 'refused') {
        await wait(100);
        socket.onmessage({ data: JSON.stringify({ type: 'history_resumed', chat_id: said.chat_id, success: false, error: 'history_chat_open' }) });
        return;
      }
      keep('session', settings);
      keep('messages', messages);
      const say = (message) => socket.onmessage({ data: JSON.stringify({ ...message, from_import: true }) });
      await wait(30);
      say(window.__list);
      window.__change();
      await wait(200);
      if (how !== 'fails early') say(settingsOf(settings));
      await wait(50);
      if (how === 'comes') say({ type: 'past_messages', content: messages });
      socket.onmessage({ data: JSON.stringify({ type: 'history_resumed', chat_id: said.chat_id, success: how === 'comes', error: 'history_failed' }) });
    }
    if (said.message === 'RESET') {
      window.__resets += 1;
      keep('session', {});
      beginNewChat();
    }
    if (said.message !== 'UPDATE_PARAMS') return;
    window.__sent.push({ ...said.params, reason: said.reason });
    const session = at('session', {});
    if (session.app_name && session.app_name !== said.params.app_name) {
      // A chat with messages keeps its app: the page is shown it again.
      if (at('messages', []).some((message) => message.role !== 'system')) {
        window.__refused = (window.__refused || 0) + 1;
        await window.__takeIn(session, at('messages', []), 'chat_of_another_app');
        return;
      }
      beginNewChat();
    }
    keep('session', { ...session, ...said.params });
    const answered = { data: JSON.stringify({ type: 'parameters', content: at('session', {}), from_param_update: true }) };
    if (window.__held) window.__held.push(answered);
    else socket.onmessage(answered);
  };
  window.__resets = 0;
  window.__frames = [];
  window.WebSocket = class {
    static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3;
    constructor() {
      // Kept for all tabs: which tab's ID each connection was made with.
      localStorage.setItem('stand-in:connected', JSON.stringify([...JSON.parse(localStorage.getItem('stand-in:connected') || '[]'), sessionStorage.getItem('monadicTabId')]));
      this.readyState = 0;
      this.work = wait(20).then(() => {
        this.readyState = 1;
        this.monadicProven = true;
        if (this.onProven) this.onProven();
        return answer(this);
      });
    }
    addEventListener() {}
    close() { this.readyState = 3; }
    send(text) { this.work = this.work.then(() => wait(5)).then(() => handle(this, JSON.parse(text))); }
  };
}

const server = http.createServer(async (req, res) => {
  const url = decodeURIComponent(req.url.split('?')[0]);
  const file = path.join(PUBLIC, url);
  // Answers later than the stand-in's: the page prepares itself meanwhile.
  if (url.startsWith('/api/')) { setTimeout(() => { res.writeHead(404); res.end(); }, 300); return; }
  if (url === '/') { res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' }); res.end(PAGE); return; }
  if (!file.startsWith(PUBLIC) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) { res.writeHead(404); res.end(); return; }
  // The page's own preparation comes after the server's answer, where a case asks for it.
  if (url === '/js/monadic.js' && (req.headers.cookie || '').includes('page=late')) await new Promise((resolve) => setTimeout(resolve, 600));
  res.writeHead(200, { 'content-type': { '.js': 'text/javascript', '.css': 'text/css' }[path.extname(file)] || 'application/octet-stream' });
  fs.createReadStream(file).pipe(res);
});
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const URL_OF_PAGE = `http://127.0.0.1:${server.address().port}/`;
const browser = await launchBrowser();

const SETTLED = 1200; // after the settings: every delayed step has run
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const shown = (page) => page.evaluate(() => {
  const value = (id) => document.getElementById(id).value;
  const kept = JSON.parse(sessionStorage.getItem('monadicState') || '{}');
  return {
    app: value('apps'), model: value('model'), effort: value('reasoning-effort'), behavior: value('behavior'), prompt: value('initial-prompt'),
    autoSpeech: document.getElementById('check-auto-speech').checked, easySubmit: document.getElementById('check-easy-submit').checked,
    contextSize: document.getElementById('context-size-toggle').checked ? Number(value('context-size')) : null,
    cards: document.querySelectorAll('#discourse .card').length,
    named: ['model-selected', 'summary-indicators'].map((id) => document.getElementById(id).textContent),
    toolsOf: (document.getElementById('base-app-desc').textContent.match(/tools of (\w+)/) || [])[1], keptApp: kept.app && kept.app.current, penalty: params.presence_penalty ?? null, sent: window.__sent, resets: window.__resets, frames: window.__frames, begun: window.__standIn.at('begun', 0), session: window.__standIn.at('session', {}), serverMessages: window.__standIn.at('messages', []).length
  };
});
// The wordings of the question asked before a new chat.
const asksAbout = (page) => page.evaluate(() => [...document.querySelectorAll('#appChangeConfirmation [data-i18n^="ui.modals."]:not(button)')]
  .map((el) => el.dataset.i18n.split('.').pop()).join(' '));
async function open(prepare) {
  const page = await (await browser.createBrowserContext()).newPage();
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));
  await page.evaluateOnNewDocument(standIn);
  await page.goto(URL_OF_PAGE);
  await page.waitForFunction(() => window.initialAppLoaded === true, { timeout: 30000 });
  await pause(SETTLED);
  if (prepare) await prepare(page);
  return { page, errors };
}
const reload = async (page) => {
  await page.reload();
  await page.waitForFunction(() => window.initialAppLoaded === true, { timeout: 30000 });
  await pause(SETTLED);
};
const choose = (page, id, value) => page.evaluate((i, v) => {
  const el = document.getElementById(i);
  el.value = v;
  el.dispatchEvent(new Event('change', { bubbles: true }));
}, id, value);
const MESSAGES = [{ role: 'system', text: 's', mid: 'm0' }, { role: 'user', text: 'hello', mid: 'm1', active: true }, { role: 'assistant', text: 'hi', html: '<p>hi</p>', mid: 'm2', active: true }];
const models = (page) => page.evaluate(() => window.__models);

const CASES = {
  async fresh() {
    const { page, errors } = await open();
    return { ...await shown(page), models: await models(page), errors };
  },
  // The user's choices in an app, then a reload; with or without a chat.
  async chosen(messages = [], extra = {}, cookie = '') {
    const { page, errors } = await open(async (p) => {
      await choose(p, 'apps', 'OtherOpenAI');
      await pause(700);
      await choose(p, 'model', (await models(p))[1]);
      await choose(p, 'reasoning-effort', 'high');
      await p.evaluate(() => document.getElementById('check-easy-submit').click());
      await pause(200);
      await p.evaluate((m, e) => { window.__standIn.keep('messages', m); Object.keys(e).forEach((k) => window.__standIn.keep(k, e[k])); }, messages, extra);
    });
    const before = await shown(page);
    await page.evaluate((c) => { document.cookie = c; }, cookie);
    await reload(page);
    return { before, ...await shown(page), models: await models(page), errors };
  },
  chosenInChat() { return CASES.chosen(MESSAGES); },
  latePage() { return CASES.chosen(MESSAGES, {}, 'page=late'); },
  lateSettings() { return CASES.chosen(MESSAGES, { 'settings-after': 700 }); },
  // A second answer beside the first, for another connection of the session.
  async twoAnswers() {
    const { page, errors } = await open(async (p) => {
      await choose(p, 'model', (await models(p))[1]);
      await choose(p, 'reasoning-effort', 'high');
      await pause(200);
      await p.evaluate((m) => { window.__standIn.keep('messages', m); window.__standIn.keep('between', 'another answer'); }, MESSAGES);
    });
    await reload(page);
    return { ...await shown(page), models: await models(page), errors };
  },
  // The tab kept one app, the server has a chat in another.
  async otherOnServer() {
    const { page, errors } = await open(async (p) => {
      await p.evaluate((m) => {
        const { keep } = window.__standIn;
        keep('session', { app_name: 'ThirdOpenAI', model: window.__models[0], reasoning_effort: 'high', auto_speech: true, context_size: 7, behavior: 'iteration' });
        keep('messages', m);
        keep('settings-after', 700);
      }, MESSAGES);
    });
    await reload(page);
    return { ...await shown(page), models: await models(page), errors };
  },
  async otherAppAfter() {
    const { page, errors } = await open(async (p) => { await choose(p, 'model', (await models(p))[1]); await pause(200); });
    await reload(page);
    await choose(page, 'apps', 'OtherOpenAI');
    await pause(700);
    return { ...await shown(page), models: await models(page), errors };
  },
  async modelGone() {
    const { page, errors } = await open((p) => p.evaluate(() => window.__standIn.keep('session', { app_name: 'ChatOpenAI', model: 'gone-model', reasoning_effort: 'high' })));
    await reload(page);
    return { ...await shown(page), models: await models(page), errors };
  },
  // Show Thinking in one app after another, and chosen by the user, then a reload.
  async thinking() {
    const { page, errors } = await open((p) => p.evaluate(() => window.__standIn.keep('thinking', true)));
    await reload(page);
    const toggle = () => page.evaluate(() => {
      const box = document.getElementById('thinking-display-container');
      return [box.style.display !== 'none', document.getElementById('show-thinking').checked, window.__standIn.at('session', {}).show_thinking];
    });
    const seen = {};
    for (const name of ['Claude', 'Grok', 'Ollama']) {
      const of = (seen[name] = {});
      for (const [step, kind] of [['on', 'On'], ['afterOn', 'Plain'], ['off', 'Off'], ['afterOff', 'Plain']]) {
        await choose(page, 'apps', kind + name);
        await pause(400);
        of[step] = await toggle();
      }
      await page.evaluate(() => document.getElementById('show-thinking').click());
      await pause(100);
      of.chosen = await toggle();
      // An answer to what was sent before the choice comes after it, and another setting is sent then.
      of.afterLateAnswer = await page.evaluate(async () => {
        const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
        const click = () => document.getElementById('show-thinking').click();
        const wanted = document.getElementById('show-thinking').checked;
        click();
        await wait(100);
        window.__held = [];
        window.broadcastParamsUpdate('before');
        click();
        await wait(100);
        window.ws.onmessage(window.__held[0]);
        window.broadcastParamsUpdate('after');
        await wait(100);
        delete window.__held;
        return window.__sent.at(-1).show_thinking === wanted && document.getElementById('show-thinking').checked === wanted;
      });
      // As the message is sent with it, also while the effort is "none".
      of.sent = await page.evaluate(async () => {
        const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
        const effort = document.getElementById('reasoning-effort');
        const before = effort.value;
        const none = [...effort.options].some((option) => option.value === 'none');
        const sent = [window.setParams().show_thinking];
        if (none) {
          effort.value = 'none';
          effort.dispatchEvent(new Event('change', { bubbles: true }));
          sent.push(window.setParams().show_thinking);
          effort.value = before;
          effort.dispatchEvent(new Event('change', { bubbles: true }));
        }
        await wait(100);
        return [...new Set([...sent, document.getElementById('show-thinking').checked])];
      });
      await reload(page);
      of.reloaded = await toggle();
    }
    return { seen, errors };
  },
  async reset() {
    const { page, errors } = await open(async (p) => { await choose(p, 'model', (await models(p))[1]); await pause(200); });
    await page.evaluate(() => doResetActions());
    await pause(2000);
    return { ...await shown(page), models: await models(page), errors };
  },
  // The same, its app not being there any more, over a chat in another app.
  async takenInGone() {
    const { page, errors } = await open((p) => choose(p, 'apps', 'OtherOpenAI'));
    await pause(700);
    await page.evaluate((m) => window.__standIn.keep('messages', m), MESSAGES);
    await reload(page);
    await page.evaluate((m) => { window.__sent = []; window.__before = document.getElementById('apps').value; return window.__takeIn({ app_name: 'ChatOpenAI', model: window.__models[1], reasoning_effort: 'high' }, m); }, MESSAGES);
    await pause(1500);
    const asked = await page.evaluate(() => document.getElementById('appChangeConfirmation').open === true);
    return { asked, before: await page.evaluate(() => window.__before), ...await shown(page), models: await models(page), errors };
  },
  async takenIn() {
    const { page, errors } = await open((p) => p.evaluate((m) => { window.__sent = []; return window.__takeIn({ app_name: 'OtherOpenAI', model: window.__models[1], reasoning_effort: 'high', behavior: 'iteration', initial_prompt: 'of an earlier version' }, m); }, MESSAGES));
    await pause(1500);
    const taken = await shown(page);
    const askedBefore = await page.evaluate(() => document.getElementById('appChangeConfirmation').open === true);
    await choose(page, 'apps', 'ThirdOpenAI');
    const asked = await page.evaluate(() => { const dialog = document.getElementById('appChangeConfirmation'); return dialog.open && dialog.dataset.newApp; });
    return { ...taken, askedBefore, asked, after: await shown(page), models: await models(page), errors };
  },
  // A page that names another app for a chat is shown the chat again.
  async refusedUpdate() {
    const { page, errors } = await open((p) => p.evaluate((m) => {
      window.__standIn.keep('session', { app_name: 'OtherOpenAI', model: window.__models[1], reasoning_effort: 'high' });
      window.__standIn.keep('messages', m);
      window.__sent = [];
      window.safeWsSend({ message: 'UPDATE_PARAMS', params: { app_name: 'ChatOpenAI', model: window.__models[0] } });
    }, MESSAGES));
    await pause(1500);
    return { ...await shown(page), refused: await page.evaluate(() => window.__refused), told: await page.evaluate(() => document.getElementById('status-message').textContent), models: await models(page), errors };
  },
  // The server started again, with no session, under an open page.
  async restarted() {
    const { page, errors } = await open(async (p) => {
      await choose(p, 'model', (await models(p))[1]);
      await pause(200);
      await p.evaluate(() => { window.__standIn.keep('session', {}); window.safeWsSend({ message: 'LOAD' }); });
    });
    await pause(1000);
    return { ...await shown(page), models: await models(page), errors };
  },
  // The session's app is not in the list any more; then the user chooses one.
  appGoneConfirmed() { return CASES.appGone(true); },
  async appGone(confirmed = false) {
    const { page, errors } = await open((p) => p.evaluate((m) => {
      window.__standIn.keep('session', { app_name: 'GoneApp', model: window.__models[1], reasoning_effort: 'high' });
      window.__standIn.keep('messages', m);
    }, MESSAGES));
    await reload(page);
    const before = await shown(page);
    // Going on without choosing: asked first, and nothing sent.
    const pressed = {};
    const words = [];
    for (const way of ['start', 'send', 'ai_user', 'the app shown']) {
      await page.evaluate((id) => {
        window.__frames = [];
        document.getElementById('message').value = 'go on';
        const apps = document.getElementById('apps');
        if (document.getElementById(id)) document.getElementById(id).click();
        else apps.dispatchEvent(new Event('change', { bubbles: true }));
      }, way);
      await pause(200);
      pressed[way] = await page.evaluate(() => ({ asked: document.getElementById('appChangeConfirmation').open, frames: window.__frames }));
      words.push(await asksAbout(page));
      await page.evaluate(() => window.MonadicDialog.of(document.getElementById('appChangeConfirmation')).close());
    }
    if (confirmed) await page.evaluate(() => document.getElementById('start').click());
    else await choose(page, 'apps', 'OtherOpenAI');
    pressed.last = await page.evaluate(() => document.getElementById('appChangeConfirmation').open);
    words.push(await asksAbout(page));
    await page.evaluate(() => document.getElementById('appChangeConfirmed').click());
    await pause(700);
    return { before, pressed, words, ...await shown(page), models: await models(page), errors };
  },
  // The connection made again under an open page with a chat in ChatOpenAI,
  // the session being in another app, or in the same with newer settings.
  async connectedAgain(app = 'ThirdOpenAI', more = { reasoning_effort: 'high', auto_speech: true, behavior: 'iteration' }, between = 'a change', first = MESSAGES) {
    const { page, errors } = await open((p) => p.evaluate((m) => window.__standIn.keep('messages', m), first));
    await reload(page);
    await page.evaluate((name, m, b, chat) => {
      window.__standIn.keep('messages', chat);
      window.__sent = [];
      params.presence_penalty = 0.4; // of the app shown before
      window.__standIn.keep('session', { app_name: name, model: window.__models[name === 'ChatOpenAI' && !m.reasoning_effort ? 0 : 1], ...m });
      window.__standIn.keep('between', b);
      window.ws.close();
      window.ws = window.connect_websocket();
    }, app, more, between, MESSAGES);
    await pause(SETTLED);
    const asked = await page.evaluate(() => document.getElementById('appChangeConfirmation').open === true);
    return { asked, ...await shown(page), models: await models(page), errors };
  },
  connectedAgainNewer() { return CASES.connectedAgain('ChatOpenAI'); },
  connectedAgainLonger() { return CASES.connectedAgain('ChatOpenAI', { context_size: 7 }); },
  // Start pressed after the settings and before the messages, on a page with
  // no chat, the session's app being gone.
  startBeforeMessages() { return CASES.connectedAgain('GoneApp', {}, 'start pressed', []); },
  // Another app chosen then, the session's own being there.
  appBeforeMessages() { return CASES.connectedAgain('ThirdOpenAI', {}, 'another app chosen', []); },
  // A chat opened from the history on a page with none; meanwhile another app
  // and another model are chosen (__change), and the app again after.
  async opened(how = 'comes', app_name = 'ChatOpenAI') {
    const { page, errors } = await open((p) => p.evaluate((messages, h, name) => {
      window.__standIn.keep('chat', { settings: { app_name: name, model: window.__models[1] }, messages, how: h });
      window.__sent = [];
      window.__frames = [];
      window.HistoryPanel.resume('c_1');
      window.__change();
    }, MESSAGES, how, app_name));
    await pause(1500);
    const before = await shown(page);
    await choose(page, 'apps', 'OtherOpenAI');
    const asked = await page.evaluate(() => document.getElementById('appChangeConfirmation').open);
    return { ...before, asked, models: await models(page), errors };
  },
  // A chat of the app shown, over an effort the user chose, each way.
  async openedEffort() {
    const { page, errors } = await open();
    const named = [];
    // (the last with a model not there any more and no effort, only to be read)
    for (const [chosen, kept] of [['high', { reasoning_effort: 'none' }], ['none', { reasoning_effort: 'low' }], ['high', { model: 'gone-model' }]]) {
      await choose(page, 'reasoning-effort', chosen);
      await page.evaluate((messages, settings) => {
        window.__standIn.keep('only-shown', settings.model === 'gone-model');
        window.__standIn.keep('chat', { settings: { app_name: 'ChatOpenAI', model: params.model, ...settings }, messages, how: 'comes' });
        window.HistoryPanel.resume('c_1');
      }, MESSAGES, kept);
      await pause(1200);
      const at = await shown(page);
      named.push([chosen, at.effort, at.named[0].split(' - ')[1], at.named[1]]);
    }
    // The interface language changed, and a model whose effort cannot be chosen.
    const spoken = await page.evaluate(() => {
      const label = () => document.getElementById('model-selected').textContent;
      const before = label();
      webUIi18n.setLanguage('ja');
      const after = label();
      document.getElementById('reasoning-effort').disabled = true;
      window.showModelInUse('OpenAI', 'a-model');
      return { kept: before === after && before.includes('low'), fixed: label() };
    });
    return { named, spoken, errors };
  },
  // The same with a chat of a provider that has no app here, and going on
  // pressed meanwhile and after.
  async openedInOther(how = 'comes') {
    const { page, errors } = await open((p) => p.evaluate((messages, h) => {
      window.__standIn.keep('chat', { settings: { app_name: 'ChatClaude', group: 'Anthropic', model: 'claude-gone' }, messages, how: h });
      const press = () => ['start', 'send', 'ai_user'].forEach((id) => {
        document.getElementById('message').value = 'go on';
        document.getElementById(id).click();
      });
      window.__change = press;
      window.__sent = [];
      window.__frames = [];
      window.HistoryPanel.resume('c_1');
      press();
    }, MESSAGES, how));
    await pause(1500);
    const before = await shown(page);
    const asked = await page.evaluate(() => {
      const dialog = document.getElementById('appChangeConfirmation');
      const early = dialog.open;
      document.getElementById('ai_user').click();
      return [early, dialog.open];
    });
    return { ...before, frames: await page.evaluate(() => window.__frames), asked, errors };
  },
  openedInOtherHalfway() { return CASES.openedInOther('fails early'); },
  openedInAnother() { return CASES.opened('comes', 'ThirdOpenAI'); },
  // The request refused: a model chosen meanwhile is told after all.
  async refused() {
    const { page, errors } = await open((p) => p.evaluate((messages) => {
      window.__standIn.keep('messages', messages);
      window.__standIn.keep('chat', { how: 'refused' });
      window.__sent = [];
      window.HistoryPanel.resume('c_1');
      const model = document.getElementById('model');
      model.value = window.__models[1];
      model.dispatchEvent(new Event('change', { bubbles: true }));
    }, MESSAGES));
    await pause(700);
    return { ...await shown(page), models: await models(page), errors };
  },
  openedHalfway() { return CASES.opened('fails', 'ThirdOpenAI'); },
  // A chat of a provider with no app here, opened over an app of another.
  async takenInOther(settings = { app_name: 'ChatClaude', group: 'Anthropic', model: 'claude-gone' }, again = false) {
    const { page, errors } = await open((p) => p.evaluate((s, m) => {
      window.__sent = [];
      window.__standIn.keep('only-shown', true);
      window.__takeIn(s, m);
    }, settings, MESSAGES));
    await pause(700);
    if (again) await reload(page);
    const pressed = {};
    for (const id of ['start', 'send', 'ai_user']) {
      pressed[id] = await page.evaluate((button) => {
        window.__frames = [];
        document.getElementById('message').value = 'go on';
        document.getElementById(button).click();
        const dialog = document.getElementById('appChangeConfirmation');
        const asked = dialog.open;
        window.MonadicDialog.of(dialog).close();
        return asked;
      }, id);
      await pause(200);
      pressed[id] = { asked: pressed[id], frames: await page.evaluate(() => window.__frames.filter((message) => message !== 'HISTORY_LIST')) };
    }
    await choose(page, 'model', (await models(page))[1]);
    await pause(200);
    return { pressed, ...await shown(page), errors };
  },
  // The same where an app of that name is there.
  takenInRenamed() { return CASES.takenInOther({ app_name: 'ChatOpenAI', model: 'sonar' }); },
  renamedAgain() { return CASES.takenInOther({ app_name: 'ChatOpenAI', model: 'sonar' }, true); },
  // Settings that are 0 in the form, for a model whose default is another.
  async zeros() {
    const { page, errors } = await open();
    const fields = await page.evaluate(() => {
      const other = (key) => (modelSpec[key].temperature || [])[1];
      const model = Object.keys(modelSpec).find((key) => other(key));
      const value = (settings) => {
        loadParams({ app_name: 'ChatOpenAI', model, ...settings });
        return Number(document.getElementById('temperature').value);
      };
      return { byDefault: value({}) === Number(other(model)), number: value({ temperature: 0 }), text: value({ temperature: '0' }) };
    });
    return { fields, errors };
  },
  // Another connection's answer, of the session before, comes in between:
  // its list, then this one's list, its settings, then this one's.
  crossedAnswers() { return CASES.connectedAgain('ThirdOpenAI', { reasoning_effort: 'high' }, 'an older answer'); },
  // The server has no settings of the session; the tab kept the app and model.
  async onlyTheTab() {
    const { page, errors } = await open(async (p) => {
      await choose(p, 'model', (await models(p))[1]);
      await pause(200);
      await p.evaluate(() => { window.SessionState.app.model = { app: 'ChatOpenAI', name: window.__models[1] }; window.SessionState.save(); window.__standIn.keep('session', {}); });
    });
    await reload(page);
    return { ...await shown(page), models: await models(page), errors };
  },
  // A tab copied with what it keeps, as the browser copies one; then the
  // address entered again in each.
  async copied() {
    const { page, errors } = await open((p) => p.evaluate((m) => window.__standIn.keep('messages', m), MESSAGES));
    await reload(page);
    const id = (p) => p.evaluate(() => sessionStorage.getItem('monadicTabId'));
    const connected = (p) => p.evaluate(() => JSON.parse(localStorage.getItem('stand-in:connected')));
    const first = await id(page);
    const before = await connected(page);
    // What the browser gives a copied tab (the stand-in has no chat for it), there from its first page on.
    const copy = await page.browserContext().newPage();
    copy.on('pageerror', (error) => errors.push(error.message));
    await copy.evaluateOnNewDocument(standIn);
    const given = await page.evaluate(() => Object.entries(sessionStorage).filter(([key]) => !key.startsWith('stand-in:')));
    await copy.goto(`${URL_OF_PAGE}css/monadic.css`);
    await copy.evaluate((entries) => { sessionStorage.clear(); entries.forEach(([key, value]) => sessionStorage.setItem(key, value)); }, given);
    await copy.goto(URL_OF_PAGE);
    await copy.waitForFunction(() => window.initialAppLoaded === true, { timeout: 30000 });
    await pause(SETTLED);
    const second = await id(copy);
    const after = (await connected(page)).slice(before.length);
    await reload(page);
    const loadedAgain = (await connected(page)).slice(before.length + after.length);
    const copyState = await copy.evaluate(() => JSON.parse(sessionStorage.getItem('monadicState') || '{}'));
    for (const p of [page, copy]) {
      await p.goto(URL_OF_PAGE);
      await p.waitForFunction(() => window.initialAppLoaded === true, { timeout: 30000 });
      await pause(SETTLED);
    }
    const entered = await page.evaluate(() => performance.getEntriesByType('navigation')[0].type);
    return { first, second, after, loadedAgain, copyKept: ((copyState.conversation || {}).messages || []).length, entered, again: [await id(page), await id(copy)], ...await shown(page), errors };
  },
  // The browser ended the page without telling it, and opens the tab again.
  async ended() {
    const { page, errors } = await open((p) => p.evaluate((m) => window.__standIn.keep('messages', m), MESSAGES));
    await reload(page);
    const id = (p) => p.evaluate(() => sessionStorage.getItem('monadicTabId'));
    const loads = (p) => p.evaluate(() => Number(localStorage.getItem('stand-in:loads')));
    const first = await id(page);
    const loadsBefore = await loads(page);
    await page.evaluate(() => window.addEventListener('pagehide', () => sessionStorage.removeItem('monadicTabHandedOn')));
    await page.reload();
    await pause(500);
    await page.waitForFunction(() => window.initialAppLoaded === true, { timeout: 30000 });
    await pause(SETTLED);
    // And where the page can keep no mark at all.
    await page.evaluateOnNewDocument(() => {
      localStorage.setItem('loads', Number(localStorage.getItem('loads')) + 1);
      const keep = Storage.prototype.setItem;
      Storage.prototype.setItem = function (key, value) {
        if (key === 'monadicTabHandedOn') throw new DOMException('full', 'QuotaExceededError');
        keep.call(this, key, value);
      };
    });
    const back = [await id(page), await shown(page)];
    const loadedTwice = await loads(page) - loadsBefore === 2;
    // Loaded again before it is known whose the ID is.
    const early = await page.browserContext().newPage();
    await early.evaluateOnNewDocument(standIn);
    await early.evaluateOnNewDocument(() => {
      const ask = navigator.locks.request.bind(navigator.locks);
      const first = !sessionStorage.getItem('stand-in:asked');
      sessionStorage.setItem('stand-in:asked', 'true');
      navigator.locks.request = (...args) => (first ? new Promise(() => {}) : ask(...args));
    });
    await early.goto(`${URL_OF_PAGE}css/monadic.css`);
    await early.evaluate(() => { sessionStorage.clear(); sessionStorage.setItem('monadicTabId', 'tab-of-before'); });
    await early.goto(URL_OF_PAGE);
    const undecided = await id(early);
    await early.reload();
    await early.waitForFunction(() => sessionStorage.getItem('monadicTabId') === 'tab-of-before' && window.initialAppLoaded === true, { timeout: 8000 }).catch(() => {});
    const decided = await id(early);
    await page.evaluate(() => window.addEventListener('pagehide', () => sessionStorage.removeItem('monadicTabHandedOn')));
    await page.reload();
    await pause(2500);
    return { ids: [first, back[0]], loadedTwice, undecided, decided, ...back[1], loads: await page.evaluate(() => Number(localStorage.getItem('loads'))), errors };
  },
  // Another app chosen in a chat, and leaving the chat not confirmed.
  async cancelled() {
    const { page, errors } = await open((p) => p.evaluate((m) => window.__standIn.keep('messages', m), MESSAGES));
    await reload(page);
    await choose(page, 'apps', 'OtherOpenAI');
    const asked = await page.evaluate(() => document.getElementById('appChangeConfirmation').open === true);
    await page.evaluate(() => window.MonadicDialog.of(document.getElementById('appChangeConfirmation')).close());
    await pause(500);
    const after = await shown(page);
    await reload(page);
    return { asked, after, ...await shown(page), errors };
  },
};

const only = process.argv.slice(2);
try {
  // A few pages at a time, for a machine busy with other tests.
  const names = Object.keys(CASES).filter((name) => !only.length || only.includes(name));
  const results = {};
  await Promise.all(Array.from({ length: 4 }, async () => {
    while (names.length) {
      const name = names.shift();
      results[name] = await CASES[name]();
    }
  }));
  console.log(`RESULT ${JSON.stringify(results)}`);
} finally {
  await browser.close();
  server.close();
}

// A console page that loads again (a reload, or a window opened later) is
// sent what main has kept (console-restore) and shows the same messages,
// statuses and buttons as before, not an empty page with Start enabled.
const fs = require('fs');
const path = require('path');
const { createConsoleHistory } = require('../../app/console_history');

const APP = path.join(__dirname, '..', '..', 'app');
const table = (lang) => JSON.parse(fs.readFileSync(path.join(APP, 'translations', `${lang}.json`), 'utf8'));

async function openConsole() {
  const html = fs.readFileSync(path.join(APP, 'index.html'), 'utf8')
    .replace(/<script[\s\S]*?<\/script>/g, '').replace(/<link[^>]*>/g, '');
  // A fresh frame per page load: the page script declares top-level constants.
  const frame = document.createElement('iframe');
  document.body.appendChild(frame);
  const w = frame.contentWindow;
  w.document.open(); w.document.write(html); w.document.close();
  const on = {};
  w.electronAPI = new Proxy({ platform: 'darwin', getTranslations: async (lang) => table(lang) }, {
    get: (t, k) => (k in t ? t[k] : (String(k).startsWith('on') ? (cb) => { on[k] = cb; } : () => Promise.resolve()))
  });
  w.console.log = () => {};
  for (const f of ['webUITranslations.js', 'update-ui.js', 'mainScreen.js']) w.eval(fs.readFileSync(path.join(APP, f), 'utf8'));
  w.document.dispatchEvent(new w.Event('DOMContentLoaded'));
  await new Promise((r) => setTimeout(r, 20));
  const $ = (id) => w.document.getElementById(id);
  const enabled = () => ['start', 'stop', 'restart', 'browser'].filter((id) => !$(id).disabled);
  return { w, on, $, enabled };
}

// The page's live listeners and main's history are given the same sends,
// as main's sendToConsole does.
function send(pages, history, channel, ...args) {
  history.record(channel, ...args);
  const listener = {
    'command-output': 'onCommandOutput',
    'display-network-url': 'onDisplayNetworkUrl',
    'update-status-indicator': 'onUpdateStatusIndicator',
    'docker-desktop-status-update': 'onUpdateDockerStatusIndicator',
    'engine-name': 'onEngineName',
    'update-version': 'onUpdateVersion',
    'update-controls': 'onUpdateControls',
    'update-busy': 'onUpdateBusy',
    'clear-messages': 'onClearMessages'
  }[channel];
  pages.forEach((page) => page.on[listener]({}, ...args));
}

function runningServer(page, history) {
  send([page], history, 'update-version', '1.2.3');
  send([page], history, 'engine-name', 'Docker');
  send([page], history, 'docker-desktop-status-update', true);
  send([page], history, 'command-output', '[HTML]: <p><b>Monadic Chat</b></p>');
  send([page], history, 'update-status-indicator', 'Starting');
  send([page], history, 'command-output', 'container log line');
  send([page], history, 'update-status-indicator', 'Running');
  send([page], history, 'update-status-indicator', 'Ready');
  send([page], history, 'command-output', '[HTML]: <p class="ok">System initialization complete</p>');
  send([page], history, 'display-network-url', { localIP: '127.0.0.1' });
  send([page], history, 'update-controls', { status: 'Ready', disableControls: false });
}

describe('console page restored from main', () => {
  test('a reloaded page shows the same messages, statuses and buttons', async () => {
    const history = createConsoleHistory();
    const first = await openConsole();
    runningServer(first, history);

    const reloaded = await openConsole();
    // Before the restore the page is what the owner saw: empty and Start enabled.
    expect(reloaded.$('messages').textContent.trim()).toBe('');
    reloaded.on.onConsoleRestore({}, history.snapshot());

    const shown = (page) => ({
      messages: page.$('messages').textContent,
      log: page.$('output').textContent,
      status: page.$('status').textContent,
      docker: page.$('dockerStatus').textContent,
      engine: page.$('dockerLabel').textContent,
      version: page.$('version').textContent,
      enabled: page.enabled()
    });
    expect(shown(reloaded)).toEqual(shown(first));
    expect(shown(reloaded)).toMatchObject({
      status: 'Started', docker: 'Running', version: '1.2.3', enabled: ['stop', 'restart', 'browser']
    });
    expect(reloaded.$('messages').textContent).toContain('http://127.0.0.1:4567');
    expect(reloaded.$('output').textContent).toContain('container log line');
  });

  test('a later address line is not shown twice, and live messages follow the restore', async () => {
    const history = createConsoleHistory();
    const first = await openConsole();
    runningServer(first, history);
    const reloaded = await openConsole();
    reloaded.on.onConsoleRestore({}, history.snapshot());
    send([reloaded], history, 'display-network-url', { localIP: '127.0.0.1' });
    send([reloaded], history, 'command-output', '[HTML]: <p>after</p>');
    const text = reloaded.$('messages').textContent;
    expect(text.split('http://127.0.0.1:4567').length - 1).toBe(1);
    expect(text.trim().endsWith('after')).toBe(true);
  });

  test('the server shows as started even when its address line has left the kept messages', async () => {
    const history = createConsoleHistory({ limit: 3 });
    const first = await openConsole();
    runningServer(first, history);
    for (let i = 0; i < 5; i++) send([first], history, 'command-output', `later ${i}`);
    const reloaded = await openConsole();
    reloaded.on.onConsoleRestore({}, history.snapshot());
    expect(reloaded.$('status').textContent).toBe('Started');
    expect(reloaded.enabled()).toEqual(['stop', 'restart', 'browser']);
  });

  test('a stopped server restores with Start enabled and the stop time of the message', async () => {
    const history = createConsoleHistory({ now: () => new Date(2026, 0, 2, 3, 4, 5).getTime() });
    const first = await openConsole();
    runningServer(first, history);
    send([first], history, 'update-status-indicator', 'Stopped');
    send([first], history, 'command-output', '[SERVER STOPPED]');
    const reloaded = await openConsole();
    reloaded.on.onConsoleRestore({}, history.snapshot());
    expect(reloaded.enabled()).toEqual(['start']);
    expect(reloaded.$('status').textContent).toBe('Stopped');
    expect(reloaded.$('messages').textContent).toContain(new Date(2026, 0, 2, 3, 4, 5).toLocaleTimeString());
  });

  test('an update in progress and disabled controls stay disabled', async () => {
    const history = createConsoleHistory();
    const first = await openConsole();
    send([first], history, 'update-status-indicator', 'Stopped');
    send([first], history, 'update-busy', true);
    let reloaded = await openConsole();
    reloaded.on.onConsoleRestore({}, history.snapshot());
    expect(reloaded.enabled()).toEqual([]);

    send([first], history, 'update-busy', false);
    send([first], history, 'update-controls', { status: 'Stopped', disableControls: true });
    reloaded = await openConsole();
    reloaded.on.onConsoleRestore({}, history.snapshot());
    expect(reloaded.enabled()).toEqual([]);
  });

  test('a clear in main leaves nothing to restore', async () => {
    const history = createConsoleHistory();
    const first = await openConsole();
    runningServer(first, history);
    send([first], history, 'clear-messages');
    const reloaded = await openConsole();
    reloaded.on.onConsoleRestore({}, history.snapshot());
    expect(reloaded.$('messages').textContent.trim()).toBe('');
    expect(reloaded.$('output').textContent).toBe('');
  });
});

// The console window's messages and state, kept in the main process so a
// console page that loads again shows the same as before.
const fs = require('fs');
const path = require('path');
const { createConsoleHistory, isReloadInput } = require('../../app/console_history');

describe('console history', () => {
  test('keeps messages in order with the time they were sent', () => {
    let t = 1000;
    const history = createConsoleHistory({ now: () => t++ });
    history.record('command-output', '[HTML]: <p>one</p>');
    history.record('display-network-url', { localIP: '127.0.0.1' });
    history.record('command-output', 'log line');
    expect(history.snapshot().entries).toEqual([
      { channel: 'command-output', args: ['[HTML]: <p>one</p>'], at: 1000 },
      { channel: 'display-network-url', args: [{ localIP: '127.0.0.1' }], at: 1001 },
      { channel: 'command-output', args: ['log line'], at: 1002 }
    ]);
  });

  test('is bounded: only the latest messages are kept', () => {
    const history = createConsoleHistory({ limit: 5 });
    for (let i = 0; i < 12; i++) history.record('command-output', `line ${i}`);
    const kept = history.snapshot().entries.map((e) => e.args[0]);
    expect(kept).toEqual(['line 7', 'line 8', 'line 9', 'line 10', 'line 11']);
  });

  test('keeps 500 messages by default', () => {
    const history = createConsoleHistory();
    for (let i = 0; i < 600; i++) history.record('command-output', `line ${i}`);
    const entries = history.snapshot().entries;
    expect(entries).toHaveLength(500);
    expect(entries[0].args[0]).toBe('line 100');
  });

  test('a clear empties the messages and a reset starts them again', () => {
    const history = createConsoleHistory();
    history.record('command-output', 'before');
    history.record('clear-messages');
    expect(history.snapshot().entries).toEqual([]);
    history.record('command-output', 'again');
    history.record('reset-display-to-initial', '[HTML]: <p>update result</p>');
    expect(history.snapshot().entries.map((e) => e.channel)).toEqual(['reset-display-to-initial']);
  });

  test('a line updated in place is kept once, as its latest value', () => {
    const history = createConsoleHistory();
    history.record('pull-progress', { done: false, text: '10 MB' });
    history.record('command-output', 'between');
    history.record('pull-progress', { done: false, text: '20 MB' });
    history.record('pull-progress', { done: true, text: '30 MB' });
    history.record('pull-progress', { done: false, text: 'next 1 MB' });
    history.record('update-download-progress', { percent: 10 });
    history.record('update-download-progress', { percent: 40 });
    expect(history.snapshot().entries.map((e) => [e.channel, e.args[0]])).toEqual([
      ['command-output', 'between'],
      ['pull-progress', { done: true, text: '30 MB' }],
      ['pull-progress', { done: false, text: 'next 1 MB' }],
      ['update-download-progress', { percent: 40 }]
    ]);
  });

  test('keeps the latest state, not as messages', () => {
    const history = createConsoleHistory();
    history.record('update-status-indicator', 'Starting', 'Starting');
    history.record('update-status-indicator', 'Ready', 'Ready');
    history.record('docker-desktop-status-update', true);
    history.record('engine-name', 'Docker');
    history.record('update-version', '1.0.0');
    history.record('update-busy', false);
    history.record('update-controls', { status: 'Ready', disableControls: false });
    const { entries, state } = history.snapshot();
    expect(entries).toEqual([]);
    expect(state).toEqual({
      status: 'Ready',
      dockerStatus: true,
      engineName: 'Docker',
      version: '1.0.0',
      updateBusy: false,
      controls: { status: 'Ready', disableControls: false },
      serverStarted: false
    });
  });

  test('knows the server was shown as started until the status leaves Running/Ready', () => {
    const history = createConsoleHistory();
    history.record('update-status-indicator', 'Ready');
    history.record('display-network-url', { localIP: '127.0.0.1' });
    expect(history.snapshot().state.serverStarted).toBe(true);
    history.record('update-status-indicator', 'Running');
    expect(history.snapshot().state.serverStarted).toBe(true);
    history.record('update-status-indicator', 'Stopping');
    expect(history.snapshot().state.serverStarted).toBe(false);
  });

  test('ignores channels that are not the console\'s', () => {
    const history = createConsoleHistory();
    history.record('ui-language-changed', { language: 'ja' });
    expect(history.snapshot()).toEqual({ entries: [], state: { serverStarted: false } });
  });

  test('a snapshot is a copy', () => {
    const history = createConsoleHistory();
    history.record('command-output', 'one');
    const snap = history.snapshot();
    history.record('command-output', 'two');
    expect(snap.entries).toHaveLength(1);
  });
});

describe('reload keys', () => {
  const key = (k, mods = {}) => ({ type: 'keyDown', key: k, meta: false, control: false, alt: false, shift: false, ...mods });

  test('Cmd+R, Ctrl+R, their Shift forms and F5 reload', () => {
    expect(isReloadInput(key('r', { meta: true }))).toBe(true);
    expect(isReloadInput(key('r', { control: true }))).toBe(true);
    expect(isReloadInput(key('R', { meta: true, shift: true }))).toBe(true);
    expect(isReloadInput(key('F5'))).toBe(true);
  });

  test('other keys, R alone and key-up do not', () => {
    expect(isReloadInput(key('r'))).toBe(false);
    expect(isReloadInput(key('c', { meta: true }))).toBe(false);
    expect(isReloadInput(key('r', { meta: true, alt: true }))).toBe(false);
    expect(isReloadInput({ ...key('r', { meta: true }), type: 'keyUp' })).toBe(false);
    expect(isReloadInput(undefined)).toBe(false);
  });
});

describe('main.js wiring', () => {
  const src = fs.readFileSync(path.join(__dirname, '../../app/main.js'), 'utf8');

  function block(start) {
    const i = src.indexOf(start);
    if (i === -1) throw new Error(`not found: ${start}`);
    let depth = 0; let j = src.indexOf('{', i);
    do { depth += { '{': 1, '}': -1 }[src[j]] || 0; j += 1; } while (depth > 0);
    return src.slice(i, j);
  }

  test('the console window stops the reload keys', () => {
    const handler = block("mainWindow.webContents.on('before-input-event'");
    expect(handler).toMatch(/if \(isReloadInput\(input\)\) \{\s*event\.preventDefault\(\);\s*return;/);
  });

  test('the Web UI window does not stop them', () => {
    expect(block("webviewWindow.webContents.on('before-input-event'")).not.toMatch(/isReloadInput|key\.toLowerCase\(\) === 'r'/);
  });

  test('the menu reloads other windows but not the console', () => {
    expect(src).not.toMatch(/role:\s*'(reload|forceReload)'/);
    const item = src.slice(src.indexOf("label: i18n.t('menu.reload')"));
    expect(item).toMatch(/^label: i18n\.t\('menu\.reload'\),\s*accelerator:[^\n]*\n\s*click: \(_item, win\) => \{\s*if \(win && win !== mainWindow && win\.webContents\) win\.webContents\.reload\(\);/);
  });

  test('messages and state for the console go through sendToConsole', () => {
    const channels = ['command-output', 'display-network-url', 'pull-progress', 'clear-messages',
      'reset-display-to-initial', 'update-status-indicator', 'docker-desktop-status-update',
      'engine-name', 'update-version', 'update-controls'];
    channels.forEach((channel) => {
      expect(src).not.toContain(`mainWindow.webContents.send('${channel}'`);
    });
  });

  test('each load of the console page is sent the kept messages and state', () => {
    expect(src).toMatch(/mainWindow\.webContents\.on\('did-navigate', \(\) => \{\s*mainWindowLoaded = false;/);
    expect(src).toMatch(/mainWindow\.webContents\.on\('did-finish-load', \(\) => \{\s*mainWindow\.webContents\.send\('console-restore', consoleHistory\.snapshot\(\)\);\s*mainWindowLoaded = true;/);
  });
});

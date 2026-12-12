// The Web UI's theme choice is the one theme setting: what it reports
// becomes the native theme, and the last choice is kept for the next start.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createThemeSync, normalizeChoice, fileStore } = require('../../app/theme_sync');

function memoryStore(kept) {
  const store = { kept, writes: [] };
  store.read = () => { if (store.kept === undefined) throw Object.assign(new Error('no file'), { code: 'ENOENT' }); return store.kept; };
  store.write = (choice) => { store.writes.push(choice); store.kept = choice; };
  return store;
}

describe('the theme choice', () => {
  test('is light, dark or system; anything else is system', () => {
    expect(['light', 'dark', 'system', undefined, '', 'Dark', 'blue'].map(normalizeChoice))
      .toEqual(['light', 'dark', 'system', 'system', 'system', 'system', 'system']);
  });

  test('starts from the choice kept last time', () => {
    const nativeTheme = {};
    createThemeSync({ store: memoryStore('dark'), nativeTheme }).start();

    expect(nativeTheme.themeSource).toBe('dark');
  });

  test.each([[undefined], [''], ['blue'], ['dark; rm']])('starts as system when what is kept is %p', (kept) => {
    const nativeTheme = {};
    createThemeSync({ store: memoryStore(kept), nativeTheme }).start();

    expect(nativeTheme.themeSource).toBe('system');
  });

  test('follows what the Web UI reports and keeps it', () => {
    const nativeTheme = {};
    const store = memoryStore(undefined);
    const sync = createThemeSync({ store, nativeTheme });
    sync.start();
    sync.report('dark');

    expect(nativeTheme.themeSource).toBe('dark');
    expect(store.writes).toEqual(['dark']);
    expect(sync.current()).toBe('dark');
  });

  test('keeps nothing new when the report repeats the choice in use', () => {
    const store = memoryStore('light');
    const sync = createThemeSync({ store, nativeTheme: {} });
    sync.start();
    sync.report('light');

    expect(store.writes).toEqual([]);
  });

  test('takes a report that is no choice as system, and keeps only a choice', () => {
    const nativeTheme = {};
    const store = memoryStore('dark');
    const sync = createThemeSync({ store, nativeTheme });
    sync.start();
    sync.report('../../etc');

    expect(nativeTheme.themeSource).toBe('system');
    expect(store.writes).toEqual(['system']);
  });

  test('still follows the report when the choice cannot be kept, logs no value, and tries again at the next report', () => {
    const nativeTheme = {};
    const log = jest.fn();
    const written = [];
    let fails = true;
    const store = {
      read: () => 'light',
      write: (choice) => { if (fails) throw Object.assign(new Error('secret-looking text'), { code: 'EACCES' }); written.push(choice); }
    };
    const sync = createThemeSync({ store, nativeTheme, log });
    sync.start();
    sync.report('dark');

    expect(nativeTheme.themeSource).toBe('dark');
    expect(log).toHaveBeenCalledWith('[theme] the theme setting could not be kept (EACCES)');
    fails = false;
    sync.report('dark');
    sync.report('dark');
    expect(written).toEqual(['dark']);
  });
});

describe('the file the choice is kept in', () => {
  test('holds the one word, for this user only', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'theme-'));
    try {
      const file = path.join(dir, 'theme-choice');
      const store = fileStore(file);
      expect(() => store.read()).toThrow();
      store.write('dark');

      expect(store.read()).toBe('dark');
      expect(fs.statSync(file).mode & 0o777).toBe(0o600);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe('the wiring in the app', () => {
  const main = fs.readFileSync(path.join(__dirname, '../../app/main.js'), 'utf8');
  const preload = fs.readFileSync(path.join(__dirname, '../../app/webview-preload.js'), 'utf8');

  test('takes the report and the reset only from the Web UI\'s own window, in its main frame', () => {
    const check = main.slice(main.indexOf('function fromWebViewPage(event) {')).slice(0, 300);
    expect(check).toContain('event.sender === webviewWindow.webContents');
    expect(check).toContain('event.senderFrame === event.sender.mainFrame && isAppUrl(event.senderFrame.url)');
    const theme = main.slice(main.indexOf("ipcMain.on('theme-choice'")).slice(0, 200);
    expect(theme).toContain('if (fromWebViewPage(event) && appSecret.isServerUrl(event.senderFrame.url)) themeSync.report(value);');
    const reset = main.slice(main.indexOf("ipcMain.on('reset-web-ui'")).slice(0, 200);
    expect(reset).toContain('if (!fromWebViewPage(event) || webUIResetting) return;');
  });

  test('a reset clears the caches only after the page reset its own storage, and never the storage itself', () => {
    const reset = main.slice(main.indexOf("ipcMain.on('reset-web-ui'"), main.indexOf('// Add IPC handler for selecting TTS dictionary file'));
    expect(reset.indexOf('if (reset !== true)')).toBeLessThan(reset.indexOf('clearStorageData'));
    expect(reset).toContain("storages: ['cachestorage', 'shadercache']");
    expect(reset).not.toContain('localstorage');
  });

  test('offers the report to the Web UI through the bridge', () => {
    expect(preload).toContain("themeChoice: (choice) => ipcRenderer.send('theme-choice', String(choice))");
  });
});

describe('the windows', () => {
  const app = path.join(__dirname, '..', '..', 'app');

  test.each(['index.html', 'settings.html', 'passphrase-prompt.html'])('%s marks its theme in <head>, before it is drawn', (page) => {
    const html = fs.readFileSync(path.join(app, page), 'utf8');
    const head = html.slice(0, html.indexOf('</head>'));
    expect(head).toMatch(/<script src="(\.\/)?window-theme\.js"><\/script>/);
  });

  test('the kept theme choice is applied before the app makes its first window', () => {
    const main = fs.readFileSync(path.join(app, 'main.js'), 'utf8');
    const start = main.indexOf('themeSync.start();');
    expect(start).toBeGreaterThan(-1);
    expect(main.indexOf('initializeApp();', start)).toBeGreaterThan(start);
    expect(main.slice(main.indexOf('app.whenReady().then('), start)).not.toContain('initializeApp();');
  });
});

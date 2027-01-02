// The commands the start window and the settings window may give, each for
// itself, and the one way the Library is imported and exported.
const fs = require('fs');
const path = require('path');
const { pathToFileURL } = require('url');
const { COMMANDS, mayCommand } = require('../../app/window_commands');

const APP = path.join(__dirname, '../../app');
const read = (file) => fs.readFileSync(path.join(APP, file), 'utf8');
const main = read('main.js');

const windowOf = (file) => {
  const mainFrame = { url: pathToFileURL(path.join(APP, file)).href };
  return { webContents: { mainFrame }, isDestroyed: () => false };
};
const pages = {
  console: { window: windowOf('index.html'), file: path.join(APP, 'index.html') },
  settings: { window: windowOf('settings.html'), file: path.join(APP, 'settings.html') }
};
const from = (name) => ({ sender: pages[name].window.webContents, senderFrame: pages[name].window.webContents.mainFrame });

test('each window may give the commands of its own buttons, and no other', () => {
  const buttons = {
    console: read('mainScreen.js').match(/function addCommandListeners\(\) \{\s*\[([^\]]+)\]/)[1],
    settings: read('settings-page.js').match(/const actionCommandMap = \{([^}]+)\}/)[1].replace(/'[^']+':/g, '')
  };
  for (const name of ['console', 'settings']) {
    const given = Array.from(buttons[name].matchAll(/'([^']+)'/g), (m) => m[1]);
    expect([...COMMANDS[name]].sort()).toEqual(given.sort());
    given.forEach((command) => expect(mayCommand(from(name), command, pages)).toBe(true));
  }
  ['import-db', 'export-db', 'build'].forEach((command) => expect(mayCommand(from('console'), command, pages)).toBe(false));
  ['exit', 'remove', 'constructor', undefined].forEach((command) => expect(mayCommand(from('settings'), command, pages)).toBe(false));
});

test('no command is taken from another window, page or frame, or a closed window', () => {
  const { webContents } = pages.console.window;
  const others = [
    { sender: { mainFrame: webContents.mainFrame }, senderFrame: webContents.mainFrame },
    { sender: webContents, senderFrame: { url: webContents.mainFrame.url } },
    { sender: webContents, senderFrame: null }
  ];
  others.forEach((event) => expect(mayCommand(event, 'start', pages)).toBe(false));
  expect(mayCommand(from('console'), 'start', { ...pages, console: { ...pages.console, file: path.join(APP, 'other.html') } })).toBe(false);
  const moved = { webContents: { mainFrame: { url: 'https://example.com/' } }, isDestroyed: () => false };
  expect(mayCommand({ sender: moved.webContents, senderFrame: moved.webContents.mainFrame }, 'start',
    { ...pages, console: { ...pages.console, window: moved } })).toBe(false);
  const closed = { ...pages.console.window, isDestroyed: () => true };
  expect(mayCommand(from('console'), 'start', { ...pages, console: { ...pages.console, window: closed } })).toBe(false);
  expect(mayCommand(from('console'), 'start', { ...pages, console: { ...pages.console, window: null } })).toBe(false);
});

test('the menu and the settings window import and export the same way, asked first', () => {
  for (const [command, name] of [['import-db', 'importDocumentDB'], ['export-db', 'exportDocumentDB']]) {
    expect(main).toMatch(new RegExp(`case '${command}':\\s*await ${name}\\(\\);\\s*break;`));
    expect(main).toMatch(new RegExp(`label: i18n\\.t\\('menu\\.${name}'\\),\\s*click: \\(\\) => ${name}\\(\\),`));
    expect(main.split(`runCommand('${command}'`)).toHaveLength(2);
    const body = main.slice(main.indexOf(`async function ${name}() {`));
    expect(body.indexOf('dialog.showMessageBox')).toBeLessThan(body.indexOf(`runCommand('${command}'`));
  }
});

// The main window says which browser it opens: the internal window and the
// external (system) browser have a message each, in every language, with the
// words the Open menu uses for them.
const fs = require('fs');
const path = require('path');

const APP = path.join(__dirname, '..', '..', 'app');
const main = fs.readFileSync(path.join(APP, 'main.js'), 'utf8');
const LANGUAGES = fs.readdirSync(path.join(APP, 'translations')).filter((f) => f.endsWith('.json'));
const words = (file) => JSON.parse(fs.readFileSync(path.join(APP, 'translations', file), 'utf8'));

describe('the messages about opening a browser', () => {
  test('the internal window says so when it is opened', () => {
    const opener = main.slice(main.indexOf('function openWebViewWindow('));
    expect(opener.slice(0, opener.indexOf('\n}\n'))).toContain("'messages.openingInternalBrowser'");
  });

  test.each(LANGUAGES)('%s has a message for each browser, apart from each other', (file) => {
    const { messages } = words(file);
    expect(messages.openingInternalBrowser).toEqual(expect.any(String));
    expect(messages.openingBrowser).toEqual(expect.any(String));
    expect(messages.openingInternalBrowser).not.toBe(messages.openingBrowser);
  });

  test('the English messages name the browser as the Open menu does', () => {
    const { messages, menu } = words('en.json');
    expect(menu.openInternalBrowser).toMatch(/Internal Browser/);
    expect(messages.openingInternalBrowser).toMatch(/internal browser/);
    expect(menu.openBrowser).toMatch(/External Browser/);
    expect(messages.openingBrowser).toMatch(/external browser/);
    expect(messages.webUIOpenFailed).toMatch(/external browser/);
    expect(messages.serverRunningOnPort).not.toMatch(/browser/i);
  });
});

// One theme setting for the whole app: the Web UI's choice (light, dark or
// system) becomes nativeTheme.themeSource, which Electron applies to the
// window frames and to prefers-color-scheme in every window. Each window
// then reads light or dark from Electron (window-theme.js), so nothing here
// works out whether the system is dark.
//
// The Web UI keeps its choice in its own page's storage and reports it when
// it loads and when it changes (webview-preload.js). The last choice
// reported is kept in a file of the app, so the windows made before the Web
// UI opens have it too. A missing or unknown value is system.
const fs = require('fs');

const CHOICES = ['light', 'dark', 'system'];

function normalizeChoice(value) {
  return CHOICES.includes(value) ? value : 'system';
}

// The app's own copy of the choice, one word in a file.
function fileStore(file) {
  return {
    read: () => fs.readFileSync(file, 'utf8').trim(),
    write: (choice) => fs.writeFileSync(file, `${choice}\n`, { mode: 0o600 })
  };
}

function createThemeSync({ store, nativeTheme, log = console.error }) {
  let applied = null;
  let kept = null;

  function apply(choice) {
    if (choice === applied) return;
    applied = choice;
    nativeTheme.themeSource = choice;
  }

  // Before the first window: the choice last reported, or system.
  function start() {
    let read = null;
    try { read = store.read(); } catch (_) { /* nothing kept yet */ }
    if (CHOICES.includes(read)) kept = read;
    apply(normalizeChoice(read));
  }

  // What the Web UI says its choice is. It is kept when it is not the one
  // kept already, so a choice that could not be written is tried again.
  function report(value) {
    const choice = normalizeChoice(value);
    apply(choice);
    if (choice === kept) return;
    try {
      store.write(choice);
      kept = choice;
    } catch (error) {
      try { log(`[theme] the theme setting could not be kept (${reason(error)})`); } catch (_) { /* nothing more to do */ }
    }
  }

  return { start, report, current: () => applied };
}

function reason(error) {
  const code = error && error.code;
  return typeof code === 'string' && /^[A-Z0-9_]+$/.test(code) ? code : 'no error code';
}

module.exports = { createThemeSync, normalizeChoice, fileStore };

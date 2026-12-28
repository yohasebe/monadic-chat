// The shared buttons (buttons.css) in a real browser, with the stylesheets
// each page has in the app: the Web UI's message tools row, the settings
// window's buttons, and the console's row. One small size for the row and for the footer, the
// meaning's colors readable in both themes, the states, long labels wrapping
// at a narrow width, and a window that could not read the shared sheets still
// showing its buttons. Driven by support/buttons-browser.mjs in a child
// process; a run that does not finish is a failure.
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const TOKENS = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/public/css/tokens.css'), 'utf8');
// A token's value, a var() of another token followed to its value.
const token = (name) => {
  const value = TOKENS.match(new RegExp(`${name}:\\s*([^;]+);`))[1].trim();
  const ref = value.match(/^var\((--[\w-]+)\)$/);
  return ref ? token(ref[1]) : value;
};
const HEIGHT = parseFloat(token('--btn-h'));
const GROUPED = 24; // in a group: 30 less its padding and border
// In the header's groups, and the groups themselves: as the columns' tabs
// (--side-pane-tabs-height), a button in its padding and border.
const TABS = HEIGHT + 2 * 3 + 2;
const RADIUS = token('--btn-radius');
const DISABLED = token('--opacity-disabled');

const rgb = (color) => color.match(/[\d.]+/g).slice(0, 3).map(Number);
const luminance = (color) => {
  const [r, g, b] = rgb(color).map((v) => {
    const c = v / 255;
    return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
};
const contrast = (a, b) => {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
};

const TOOLS = ['anonymize', 'voice'];
const FOOTER = ['save-settings-btn', 'close-settings-btn'];
const RUNNING = ['start', 'stop', 'restart', 'browser'];
const OTHERS = ['sharedfolder', 'settings', 'exit'];

describe('The shared buttons in a browser', () => {
  let r;

  beforeAll(() => {
    const run = spawnSync(process.execPath, [path.join(__dirname, 'support/buttons-browser.mjs')], {
      encoding: 'utf8', timeout: 90000
    });
    if (run.error || run.signal || run.status !== 0) {
      throw new Error(`the browser run did not end well (${run.error || run.signal || run.status}): ${(run.stderr || '').slice(-2000)}`);
    }
    const line = (run.stdout || '').split('\n').find((l) => l.startsWith('RESULT '));
    if (!line) throw new Error(`the browser run gave no result: ${(run.stderr || '').slice(-2000)}`);
    r = JSON.parse(line.slice('RESULT '.length));
  }, 120000);

  const near = (a, b, within = 0.5) => expect(Math.abs(a - b)).toBeLessThanOrEqual(within);

  const PARTS = JSON.parse(fs.readFileSync(path.join(__dirname, '../fixtures/button-parts.json'), 'utf8'));

  test.each(['wide', 'narrow', 'dark'])('every shared button in the view (%s) is its size, shows its whole label, and has a readable meaning color or is a tool on a panel', (name) => {
    const { buttons, unseen } = r.view[name];
    expect(unseen).toEqual([]);
    expect(buttons.length).toBeGreaterThan(50);
    buttons.forEach((b) => {
      const label = `${b.id}`;
      // A link is as tall as its line.
      const least = b.grouped && (!b.inHeader || name === 'narrow') ? GROUPED : HEIGHT;
      if (!b.link) expect({ label, at: b.height >= least - 0.5 }).toEqual({ label, at: true });
      if (b.icon) near(b.width, least);
      expect({ label, cut: b.cut }).toEqual({ label, cut: 0 });
      // A meaning color, or a tool on its group's panel.
      const part = b.classes.some((c) => PARTS[c]);
      expect({ label, kind: !!b.meaning || (b.tool && !!b.panel) || b.link || part }).toEqual({ label, kind: true });
      const face = b.bg === 'rgba(0, 0, 0, 0)' ? b.behind : b.bg;
      expect({ label, readable: contrast(b.fg, face) >= 4.5 }).toEqual({ label, readable: true });
    });
  });

  test('Cancel is as tall as the other buttons, the header\'s groups as the columns\' tabs, and a group\'s buttons fit inside it', () => {
    const { bar } = r.view.wide;
    expect(bar.map((b) => b.id)).toEqual(['cancel_query', 'layout-mode', 'header-menus', 'left', 'both', 'right']);
    const [cancel, group, menus, ...buttons] = bar;
    near(cancel.height, HEIGHT);
    [group, menus].forEach((b) => near(b.height, TABS));
    buttons.forEach((b) => near(b.height, HEIGHT));
  });

  test.each(['1400', '1024', '820', '390', '320'])('at %s px the header\'s parts are apart and an open menu is inside the window under its button', (width) => {
    const h = r.headerMenus[width];
    h.parts.forEach((part, i) => {
      if (i) expect(part.left).toBeGreaterThanOrEqual(h.parts[i - 1].right);
      expect(part.right).toBeLessThanOrEqual(h.window.width);
    });
    expect(h.wide).toBeLessThanOrEqual(h.window.width);
    expect(h.menu.left).toBeGreaterThanOrEqual(0);
    expect(h.menu.right).toBeLessThanOrEqual(h.window.width);
    expect(h.menu.top).toBeGreaterThanOrEqual(h.under);
    expect(h.menu.bottom).toBeLessThanOrEqual(h.window.height);
    expect(h.names).toEqual([true, true, true]);
  });

  test('the row above the work screen is one line at every width of its column, and no tab\'s name is cut', () => {
    expect(r.workRow).toHaveLength(10);
    r.workRow.forEach((row) => {
      near(row.real, row.width);
      row.middles.forEach((middle) => near(middle, row.middles[0], 1));
      row.apart.forEach((space) => expect(space).toBeGreaterThanOrEqual(0));
      expect(row.over).toBeLessThanOrEqual(0.5);
      expect(row).toMatchObject({ cut: [0, 0, 0, 0], named: true });
    });
  });

  test('a menu frames where the keyboard is, its button is marked while it is open, and a long list opens at its chosen one', () => {
    Object.values(r.headerMenus).forEach((h) => {
      expect(h.ring).toEqual({ item: true, style: 'solid', face: 'rgba(0, 0, 0, 0)' });
      expect(h.mark).toMatch(/linear-gradient/);
      expect(h.rest).not.toMatch(/linear-gradient/);
      if (h.middle !== null) expect(h.middle).toBeLessThanOrEqual(1);
    });
  });

  test('Live Conversation\'s button is a small shared button in its own violet, red while live, readable in both themes', () => {
    ['light', 'dark'].forEach((theme) => {
      const { rest, live } = r.live[theme];
      [rest, live].forEach((look) => {
        near(look.height, HEIGHT);
        expect(contrast(look.fg, look.bg)).toBeGreaterThanOrEqual(4.5);
      });
      expect(live.bg).not.toBe(rest.bg);
      // Violet: more blue than green in it.
      const [, green, blue] = rgb(rest.bg);
      expect(blue).toBeGreaterThan(green);
    });
  });

  test('the exceptions in the table differ only as listed, in both themes', () => {
    const table = JSON.parse(fs.readFileSync(path.join(__dirname, '../fixtures/button-exceptions.json'), 'utf8'));
    const live = table.find((entry) => entry.element === '#lc-toggle');
    expect(live).toBeDefined();
    ['light', 'dark'].forEach((theme) => {
      const { rest, tokens } = r.live[theme];
      Object.entries(live.expect).forEach(([property, token]) => {
        expect(property).toBe('background-color');
        expect(rest.bg).toBe(tokens[token]);
      });
      // Its size is the shared one.
      near(rest.height, HEIGHT);
    });
  });

  test('after a start the page puts the focus on Live Conversation\'s button, and Enter presses it', () => {
    expect(r.live.light.focused).toBe(true);
    expect(r.live.dark.focused).toBe(true);
    expect(r.liveEnter).toEqual({ focused: 'lc-toggle', pressed: 1 });
  });

  test('a choice of one keeps its radios: the checked one\'s label is the chosen tool, the arrows move it, the keyboard\'s ring shows', () => {
    const filled = (l) => l.bg !== 'rgba(0, 0, 0, 0)';
    expect(r.choice.start.map((l) => [l.checked, filled(l)])).toEqual([[false, false], [true, true]]);
    expect(r.choice.arrowed.map((l) => [l.checked, filled(l), l.outline])).toEqual([[true, true, 'solid'], [false, false, 'none']]);
    expect(r.choice.clicked.map((l) => [l.checked, filled(l)])).toEqual([[false, false], [true, true]]);
    r.choice.start.forEach((l) => near(l.height, GROUPED));
  });

  test('the message tools are one row of small buttons, one height and one look', () => {
    TOOLS.forEach((id) => {
      const b = r.web[id];
      near(b.height, HEIGHT);
      near(b.top, r.web[TOOLS[0]].top);
      expect(b.radius).toBe(RADIUS);
      expect(b.bg).toBe(r.web[TOOLS[0]].bg);
      expect(b.cut).toBe(0);
    });
  });

  test('their yellow is readable in both themes, and darker under the pointer', () => {
    [r.web, r.webDark].forEach((theme) => {
      TOOLS.forEach((id) => expect(contrast(theme[id].fg, theme[id].bg)).toBeGreaterThanOrEqual(4.5));
    });
    expect(r.webHover).not.toBe(r.webDark.anonymize.bg);
    expect(luminance(r.webHover)).toBeLessThan(luminance(r.webDark.anonymize.bg));
  });

  test('the keyboard focus shows a ring, and a disabled button is made lighter once', () => {
    expect(r.webFocus).toEqual({ outline: 'solid', matches: true });
    expect(r.webDisabled).toBe(DISABLED);
  });

  test('the status bar stays one line at the foot, its parts inside it and apart, below both columns', () => {
    Object.values(r.status).forEach((seen) => {
      [seen.state, seen.work, seen.long].forEach((s) => {
        expect(s).toMatchObject({ inside: true, apart: true });
        near(s.bar.bottom, seen.window);
        near(s.bar.height, seen.state.bar.height);
        expect(s.line).toBeGreaterThan(60);
      });
      expect(seen.columns.length).toBeGreaterThan(0);
      seen.columns.forEach((bottom) => { expect(bottom).toBeLessThanOrEqual(seen.state.bar.top + 0.5); });
    });
  });

  test('the status bar has the header\'s color for every kind of message, and tells the kind by its icon', () => {
    Object.values(r.statusColors).forEach(({ header, group, page, bars }) => {
      expect(new Set([header.face, group, page]).size).toBe(3);
      bars.forEach((bar) => { expect(bar).toMatchObject(header); });
      expect(new Set(bars.map((bar) => bar.ink)).size).toBe(1);
      const icon = Object.fromEntries(bars.map((bar) => [bar.kind, bar.icon]));
      expect(icon.stopped).toBe(icon.danger);
      expect(icon.offline).toBe(icon.progress);
      expect(new Set([icon.success, icon.progress, icon.warning, icon.danger]).size).toBe(4);
    });
  });

  test('an error and a lost connection are told in the bar, inside it', () => {
    Object.values(r.status).forEach(({ error, lost }) => {
      expect(error).toMatchObject({ shows: 'notice', inside: true, apart: true });
      expect(error.parts).toContain('status-close');
      expect(lost).toMatchObject({ shows: 'connection', inside: true, apart: true });
    });
  });

  test('the status bar keeps Cancel beside a waiting notice, and opens a text it cuts above itself', () => {
    Object.values(r.status).forEach((seen) => {
      expect(seen.work.shows).toBe('spinner');
      expect(seen.work.parts).toEqual(expect.arrayContaining(['cancel_query', 'status-notices']));
      expect(seen.state.full).toBe(false);
      expect(seen.long).toMatchObject({ shows: 'notice', full: true });
      expect(seen.long.parts).toContain('status-close');
      expect(seen.detail).toEqual({ whole: true, inside: true });
    });
  });

  test('at a narrow width long labels wrap and make the buttons taller, nothing sticks out', () => {
    expect(r.webNarrow.out).toEqual([]);
    TOOLS.forEach((id) => {
      expect(r.webNarrowButtons[id].height).toBeGreaterThan(HEIGHT);
      expect(r.webNarrowButtons[id].cut).toBe(0);
    });
  });

  test('the settings window\'s Save and Close are the same small buttons, blue and grey, readable in both themes', () => {
    [r.settings, r.settingsDark].forEach((theme) => {
      FOOTER.forEach((id) => {
        near(theme[id].height, HEIGHT);
        expect(theme[id].radius).toBe(RADIUS);
        expect(contrast(theme[id].fg, theme[id].bg)).toBeGreaterThanOrEqual(4.5);
      });
      near(theme[FOOTER[0]].top, theme[FOOTER[1]].top);
      expect(theme[FOOTER[0]].bg).not.toBe(theme[FOOTER[1]].bg);
      // Save is the blue: more blue than red in it.
      const [red, , blue] = rgb(theme[FOOTER[0]].bg);
      expect(blue).toBeGreaterThan(red);
    });
  });

  test('the console\'s buttons are one row of small buttons: yellow for running the app, grey for the rest, readable in both themes', () => {
    [r.console, r.consoleDark].forEach((theme) => {
      [...RUNNING, ...OTHERS].forEach((id) => {
        near(theme[id].height, HEIGHT);
        near(theme[id].top, theme.start.top);
        expect(contrast(theme[id].fg, theme[id].bg)).toBeGreaterThanOrEqual(4.5);
      });
      RUNNING.forEach((id) => expect(theme[id].bg).toBe(theme.start.bg));
      OTHERS.forEach((id) => expect(theme[id].bg).toBe(theme.exit.bg));
      expect(theme.start.bg).not.toBe(theme.exit.bg);
      // Stop, Restart and Open Browser start disabled.
      ['stop', 'restart', 'browser'].forEach((id) => expect(theme[id].opacity).toBe(DISABLED));
    });
  });

  test('in a narrow console the row wraps and stays inside the window', () => {
    expect(r.consoleNarrow.exit.top).toBeGreaterThan(r.consoleNarrow.start.top);
    expect(r.consoleNarrowBottom.row).toBeLessThanOrEqual(r.consoleNarrowBottom.window);
  });

  test('the settings panels\' buttons are the same small buttons: blue to take in or write out, grey for the rest', () => {
    Object.values(r.panels).forEach((panel) => Object.values(panel).forEach((b) => near(b.height, HEIGHT)));
    const actions = r.panels['panel-actions'];
    expect(actions['action-import-db'].bg).toBe(r.settings[FOOTER[0]].bg);
    expect(actions['action-export-db'].bg).toBe(r.settings[FOOTER[0]].bg);
    ['action-start', 'action-build', 'action-open-jupyter'].forEach((id) => expect(actions[id].bg).toBe(r.settings[FOOTER[1]].bg));
    expect(r.panels['panel-about']['check-for-updates-btn'].bg).toBe(r.settings[FOOTER[1]].bg);
    expect(r.panels['panel-voice']['select-tts-dict'].bg).toBe(r.settings[FOOTER[1]].bg);
    // Before the app has started, the container actions are disabled.
    Object.values(actions).forEach((b) => expect(b.opacity).toBe(DISABLED));
  });

  test('the show-key button is a small square inside its field, which leaves room for it', () => {
    expect(r.keyField.inside).toBe(true);
    expect(r.keyField.room).toBe(true);
    near(r.keyField.width, HEIGHT);
    near(r.keyField.height, HEIGHT);
  });

  test('a settings window that could not read the shared sheets still shows Save and Close', () => {
    FOOTER.forEach((id) => {
      expect(r.settingsAlone[id].width).toBeGreaterThan(0);
      expect(r.settingsAlone[id].height).toBeGreaterThan(0);
      expect(r.settingsAlone[id].cut).toBe(0);
    });
  });
});

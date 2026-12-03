// The work screen's toolbars share one height: a group on its panel (a
// btn-panel) is as tall as a small button or field beside it, and the
// controls in it fit inside its padding. The work screen's tabs are as tall
// as the side column's. The browser's block is
// outlined only while it is operated or it (or the field that takes keys
// for the page) has the focus, never for its toolbar's controls. jsdom does
// not resolve var() and calc(), so the rules are read as written.
const fs = require('fs');
const path = require('path');

const CSS = path.join(__dirname, '../../docker/services/ruby/public/css');
const tokens = fs.readFileSync(path.join(CSS, 'tokens.css'), 'utf8');
const monadic = fs.readFileSync(path.join(CSS, 'monadic.css'), 'utf8');

// The declarations of the rule whose selector list is exactly selectors.
function rule(css, selectors) {
  const wanted = selectors.join(',');
  for (const m of css.matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
    const list = m[1].replace(/\/\*[\s\S]*?\*\//g, '').split(',').map((s) => s.trim()).filter(Boolean).join(',');
    if (list === wanted) {
      return Object.fromEntries(m[2].split(';').map((d) => d.trim()).filter(Boolean)
        .map((d) => [d.slice(0, d.indexOf(':')).trim(), d.slice(d.indexOf(':') + 1).trim()]));
    }
  }
  return null;
}

describe("the work screen's controls", () => {
  test('a group is as tall as a small control, and its controls take what its padding and border leave', () => {
    expect(tokens).toMatch(/--group-h:\s*var\(--btn-h-sm\);/);
    expect(tokens).toMatch(/--group-pad:\s*2px;/);
    expect(tokens).toMatch(/--group-item-h:\s*calc\(var\(--group-h\) - 2 \* var\(--group-pad\) - 2 \* var\(--border-width\)\);/);
    expect(rule(monadic, ['#work-screen-pane .btn-panel'])).toMatchObject({
      'box-sizing': 'border-box', 'min-block-size': 'var(--group-h)', padding: 'var(--group-pad)'
    });
    expect(rule(monadic, ['#work-screen-pane .btn-panel > .btn',
      '#work-screen-pane .btn-panel > * > .btn'])).toMatchObject({
      'box-sizing': 'border-box', 'min-block-size': 'var(--group-item-h)', 'block-size': 'var(--group-item-h)',
      'padding-block': '0'
    });
  });

  test("the work screen's tabs are as tall as the side column's", () => {
    expect(rule(monadic, ['#config-summary', '.side-pane-tabs', '.workbench-tabs'])).toMatchObject({
      'min-height': 'var(--side-pane-tabs-height)', padding: 'var(--spacing-xs)', 'align-items': 'stretch'
    });
    expect(monadic).not.toMatch(/\.workbench-tabs > \.workbench-tab[^{]*\{[^}]*block-size/);
  });

  test('an item not shown sets nothing apart from the one after it', () => {
    // The selector holds a comma inside :is(), so it is read as written.
    expect(monadic).toMatch(/\.workbench-section:is\(\[hidden\], \.is-away\) \+ \.workbench-section \{\s*margin-top: 0;\s*padding-top: 0;\s*border-top: 0;\s*\}/);
  });

  test('stand-alone small controls are the group height', () => {
    expect(fs.readFileSync(path.join(CSS, 'buttons.css'), 'utf8')).toMatch(/\.btn\.btn-sm \{\s*min-block-size: var\(--btn-h-sm\);/);
    expect(monadic).toMatch(/\.form-control-sm, \.form-select-sm \{ min-height: var\(--btn-h-sm\); \}/);
  });

  test("the browser's block is outlined while operated or focused itself, not for its toolbar", () => {
    expect(rule(monadic, ['.work-screen-live.is-operating', '.work-screen-live:focus-visible',
      '.work-screen-live:has(.work-screen-keys:focus)'])).toMatchObject({ outline: '2px solid var(--focus-outline)' });
    expect(monadic).not.toMatch(/\.work-screen-live:focus-within/);
  });
});

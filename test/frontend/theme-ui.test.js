/**
 * @jest-environment jsdom
 */
// The theme's three buttons are one group, the one of the theme chosen
// pressed (aria-pressed), as the layout buttons are.
const fs = require('fs');
const path = require('path');

const SOURCE = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/public/js/monadic/theme-ui.js'), 'utf8');

describe('the theme buttons', () => {
  let source = 'light';
  beforeAll(() => {
    document.body.innerHTML = `<div class="theme-buttons btn-panel" role="group">
      <button id="theme-system"></button><button id="theme-light"></button><button id="theme-dark"></button></div>`;
    window.$id = (id) => document.getElementById(id);
    window.themeManager = {
      getThemeSource: () => source,
      setTheme: (theme) => { source = theme; return Promise.resolve(); }
    };
    new Function(SOURCE)(); // eslint-disable-line no-new-func
  });

  const pressed = () => ['system', 'light', 'dark'].filter((t) => document.getElementById(`theme-${t}`).getAttribute('aria-pressed') === 'true');

  test('press the theme in use, and only it', async () => {
    expect(pressed()).toEqual(['light']);
    document.getElementById('theme-dark').click();
    await Promise.resolve();
    await Promise.resolve();
    expect(pressed()).toEqual(['dark']);
    source = 'system';
    window.dispatchEvent(new Event('theme-applied'));
    expect(pressed()).toEqual(['system']);
  });

  test('mark the choice by being pressed, not by a class of its own', () => {
    expect(document.querySelectorAll('.theme-selected, .active')).toHaveLength(0);
  });
});

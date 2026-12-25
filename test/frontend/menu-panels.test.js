/**
 * @jest-environment jsdom
 */
// The header's menus and the speech settings by the message box
// (menu-panels.js), with the desktop app's own controls (app-tools.js), on
// the markup of the view.
const fs = require('fs');
const path = require('path');

const ROOT = path.join(__dirname, '../../docker/services/ruby');
const js = (f) => path.join(ROOT, 'public/js/monadic', f);
const VIEW = fs.readFileSync(path.join(ROOT, 'views/index.erb'), 'utf8').replace(/<%[\s\S]*?%>/g, '');

describe('the header\'s menus', () => {
  const $ = (id) => document.getElementById(id);
  const box = () => document.querySelector('.row-menu');
  const labels = () => Array.from(box().querySelectorAll('.dropdown-item')).map((i) => (i.querySelector('.row-menu-label') || i).textContent);
  const item = (label) => Array.from(box().querySelectorAll('.dropdown-item')).find((i) => (i.querySelector('.row-menu-label') || i).textContent === label);

  const load = () => {
    jest.resetModules();
    document.body.innerHTML = new DOMParser().parseFromString(VIEW, 'text/html').body.innerHTML;
    const select = $('conversation-language');
    select.replaceChildren();
    [['auto', 'Automatic', 'Automatic'], ['fr', 'Français (French)', 'Français'], ['ja', '日本語 (Japanese)', '日本語']].forEach(([code, display, native]) => {
      const option = new Option(display, code);
      option.dataset.native = native;
      select.add(option);
    });
    require(js('dom-helpers.js'));
    global.getTranslation = (_key, fallback) => fallback;
    require(js('row-menu.js'));
    require(js('menu-panels.js'));
    require(js('app-tools.js'));
  };

  beforeEach(() => { document.documentElement.lang = 'de'; load(); });

  afterEach(() => {
    window.RowMenu.close();
    delete window.electronAPI;
    delete global.getTranslation;
    document.documentElement.lang = '';
  });

  test('the session menu presses the page\'s own buttons', () => {
    const pressed = [];
    ['load', 'save', 'export-pdf', 'reset'].forEach((id) => $(id).addEventListener('click', () => pressed.push(id)));
    ['Import', 'Export', 'Export PDF', 'Reset Conversation'].forEach((label) => {
      $('header-session').click();
      const found = item(label) || box().querySelectorAll('.dropdown-item')[pressed.length];
      found.click();
      expect(box()).toBeNull();
    });
    expect(pressed).toEqual(['load', 'save', 'export-pdf', 'reset']);
  });

  test('an item whose button is off is off', () => {
    $('export-pdf').disabled = true;
    $('header-session').click();
    expect(Array.from(box().querySelectorAll('.dropdown-item')).map((i) => i.disabled)).toEqual([false, false, true, false]);
  });

  test('each reset says what it leaves; Reset All is the desktop app\'s only', () => {
    $('header-session').click();
    expect(labels()).toHaveLength(4);
    expect(item('Reset Conversation').querySelector('.row-menu-note').textContent).toMatch(/app stays/);
    window.RowMenu.close();

    const app = { zoomIn: jest.fn(), zoomOut: jest.fn(), zoomReset: jest.fn(), focusMainWindow: jest.fn(), resetWebUI: jest.fn() };
    window.electronAPI = app;
    load();
    expect($('app-tools').hidden).toBe(false);
    [['app-zoom-in', 'zoomIn'], ['app-zoom-out', 'zoomOut'], ['app-zoom-reset', 'zoomReset'], ['app-console', 'focusMainWindow']].forEach(([id, act]) => {
      $(id).click();
      expect(app[act]).toHaveBeenCalledTimes(1);
    });
    window.confirm = jest.fn(() => false);
    $('header-session').click();
    expect(item('Reset All').querySelector('.row-menu-note').textContent).toMatch(/history stay/);
    item('Reset All').click();
    expect(app.resetWebUI).not.toHaveBeenCalled();
    window.confirm = jest.fn(() => true);
    $('header-session').click();
    item('Reset All').click();
    expect(app.resetWebUI).toHaveBeenCalledTimes(1);
  });

  test('without the desktop app its controls are not shown', () => {
    expect($('app-tools').hidden).toBe(true);
    expect($('reset-all').hidden).toBe(true);
  });

  test('a language is found by its name in the page\'s language, chosen, and named in the header', () => {
    const changed = jest.fn();
    $('conversation-language').addEventListener('change', changed);
    $('header-language').click();
    const field = box().querySelector('input');
    field.value = 'japanisch';
    field.dispatchEvent(new Event('input'));
    const found = Array.from(box().querySelectorAll('.dropdown-item:not([hidden])'));
    expect(found.map((i) => i.textContent)).toEqual(['日本語 (Japanese)']);
    found[0].click();
    expect($('conversation-language').value).toBe('ja');
    expect(changed).toHaveBeenCalledTimes(1);
    expect($('header-language-name').textContent).toBe('日本語');
  });

  test('the theme menu marks the theme in use', () => {
    $('theme-dark').setAttribute('aria-pressed', 'true');
    $('header-theme').click();
    expect(Array.from(box().querySelectorAll('.dropdown-item')).map((i) => i.getAttribute('aria-checked'))).toEqual(['false', 'false', 'true']);
  });

  test('the speech settings are the ones of the settings, there again when the panel closes', () => {
    const [auto, voice] = [$('auto-speech-form'), $('voice-panel-body')];
    const homes = [auto, voice].map((el) => [el.parentElement, Array.from(el.parentElement.children).indexOf(el)]);
    $('speech-settings').click();
    expect(box().contains(auto) && box().contains(voice)).toBe(true);
    expect(document.querySelectorAll('#tts-provider')).toHaveLength(1);
    $('speech-settings').click();
    expect(box()).toBeNull();
    expect([auto, voice].map((el) => [el.parentElement, Array.from(el.parentElement.children).indexOf(el)])).toEqual(homes);
    expect(document.activeElement).toBe($('speech-settings'));
  });

  test('no id is in the view twice', () => {
    const ids = Array.from(VIEW.matchAll(/\sid="([^"]+)"/g), (m) => m[1]);
    expect(ids.filter((id, i) => ids.indexOf(id) !== i)).toEqual([]);
  });
});

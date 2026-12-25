/**
 * @jest-environment jsdom
 */
// The small menu of a row or a band: one at a time, moved through with the
// arrows; Esc and Tab close it and give the focus back to its button, as a
// scroll or a resize does when the focus was in it; a click outside keeps
// the focus where it went; a button that is gone gives the focus to where
// the menu was told to.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js/monadic', f);

describe('RowMenu', () => {
  let RowMenu;
  let button;
  let ran;

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = '<button id="more">⋯</button><input id="elsewhere">';
    button = document.getElementById('more');
    ran = [];
    RowMenu = require(js('row-menu.js'));
  });

  afterEach(() => RowMenu.close());

  const open = (opts) => RowMenu.open(button, [
    { label: 'First', action: () => ran.push('first') },
    { label: 'Off', disabled: true },
    'divider',
    { label: 'Last', action: () => ran.push('last') }
  ], opts);
  const box = () => document.querySelector('.row-menu');
  const press = (key) => document.activeElement.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }));

  it('opens on the body as a menu, with the focus on its first item, and says so on its button', () => {
    open();
    expect(box().parentNode).toBe(document.body);
    expect(box().getAttribute('role')).toBe('menu');
    expect(document.activeElement.textContent).toBe('First');
    expect(button.getAttribute('aria-expanded')).toBe('true');
  });

  it('moves over the items it can run with the arrows, and runs one', () => {
    open();
    press('ArrowDown');
    expect(document.activeElement.textContent).toBe('Last');
    press('ArrowDown');
    expect(document.activeElement.textContent).toBe('First');
    document.activeElement.click();
    expect(ran).toEqual(['first']);
    expect(box()).toBeNull();
    expect(document.activeElement).toBe(button);
  });

  it('says what it is the menu of, marks the chosen of a set and starts there', () => {
    RowMenu.open(button, [{ label: 'One', checked: false }, { label: 'Two', checked: true }]);
    expect(box().getAttribute('aria-label')).toBe('⋯');
    const radios = Array.from(box().querySelectorAll('[role="menuitemradio"]'));
    expect(radios.map((r) => r.getAttribute('aria-checked'))).toEqual(['false', 'true']);
    expect(document.activeElement).toBe(radios[1]);
  });

  it('shows names and notes as text, not as markup', () => {
    RowMenu.open(button, [{ label: '<b>One</b>' }, { label: '<b>Two</b>', note: '<i>note</i>' }]);
    expect(box().querySelector('b, i')).toBeNull();
    expect(box().textContent).toContain('<b>One</b>');
    expect(box().textContent).toContain('<i>note</i>');
  });

  it('shows a note under the label', () => {
    RowMenu.open(button, [{ label: 'Reset', note: 'The app stays.', danger: true }]);
    expect(box().querySelector('.row-menu-label').textContent).toBe('Reset');
    expect(box().querySelector('.row-menu-note').textContent).toBe('The app stays.');
  });

  describe('with a search', () => {
    const search = (coarse) => {
      window.matchMedia = () => ({ matches: coarse });
      RowMenu.open(button, [
        { label: 'Français (French)', words: ['Französisch'], checked: false, action: () => ran.push('fr') },
        { label: 'עברית (Hebrew)', words: ['ヘブライ語'], checked: false, action: () => ran.push('he') },
        { label: 'Türkçe (Turkish)', checked: true, action: () => ran.push('tr') }
      ], { search: { label: 'Search languages', none: 'No language found' } });
    };
    const field = () => box().querySelector('input');
    const type = (text) => { field().value = text; field().dispatchEvent(new Event('input')); };
    const shown = () => Array.from(box().querySelectorAll('[role="option"]:not([hidden])')).map((o) => o.textContent);

    afterEach(() => { delete window.matchMedia; });

    it('is a field over a list of choices, with the focus in the field', () => {
      search(false);
      expect(document.activeElement).toBe(field());
      expect(field().getAttribute('aria-label')).toBe('Search languages');
      expect(box().querySelector('[role="listbox"] [aria-selected="true"]').textContent).toBe('Türkçe (Turkish)');
    });

    it('starts at the chosen one on a touch screen, so that no keyboard comes up', () => {
      search(true);
      expect(document.activeElement.textContent).toBe('Türkçe (Turkish)');
    });

    it.each([
      ['francais', ['Français (French)']], ['HEB', ['עברית (Hebrew)']], ['franzo', ['Français (French)']],
      ['ヘブ', ['עברית (Hebrew)']], ['フラ', []]
    ])('finds by any name of a language, without its accents: %s', (typed, found) => {
      search(false);
      type(typed);
      expect(shown()).toEqual(found);
      expect(box().querySelector('[role="status"]').textContent).toBe(found.length ? '' : 'No language found');
    });

    it('goes from the field to the chosen one, or to the first found', () => {
      search(false);
      press('ArrowDown');
      expect(document.activeElement.textContent).toBe('Türkçe (Turkish)');
      field().focus();
      type('fr');
      press('ArrowDown');
      expect(document.activeElement.textContent).toBe('Français (French)');
    });

    it('chooses the first found on Enter, nothing while the field is empty or a conversion goes on', () => {
      search(false);
      press('Enter');
      type('heb');
      field().dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, isComposing: true }));
      field().dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, isComposing: true }));
      expect(ran).toEqual([]);
      expect(box()).not.toBeNull();
      press('Enter');
      expect(ran).toEqual(['he']);
      expect(document.activeElement).toBe(button);
    });
  });

  it.each(['Escape', 'Tab'])('closes on %s and gives the focus back to its button', (key) => {
    open();
    press(key);
    expect(box()).toBeNull();
    expect(document.activeElement).toBe(button);
    expect(button.getAttribute('aria-expanded')).toBe('false');
  });

  it('gives the focus back when a scroll closes it with the focus in it', () => {
    open();
    document.dispatchEvent(new Event('scroll'));
    expect(box()).toBeNull();
    expect(document.activeElement).toBe(button);
  });

  it('keeps the focus where a click outside put it', () => {
    open();
    const other = document.getElementById('elsewhere');
    other.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    other.focus();
    expect(box()).toBeNull();
    expect(document.activeElement).toBe(other);
  });

  it('gives the focus to where it was told when its button is gone', () => {
    const restore = jest.fn();
    open({ restore });
    button.remove();
    window.dispatchEvent(new Event('resize'));
    expect(restore).toHaveBeenCalled();
  });

  it('closes when its button is pressed again, and shows one menu at a time', () => {
    open();
    open();
    expect(box()).toBeNull();
    open();
    RowMenu.openPanel(document.getElementById('elsewhere'), document.createElement('form'));
    expect(document.querySelectorAll('.row-menu')).toHaveLength(1);
  });
});

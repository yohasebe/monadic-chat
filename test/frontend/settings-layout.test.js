/**
 * The layout of the system settings: which control stands in which row.
 */

const fs = require('fs');
const path = require('path');

const ROOT = path.join(__dirname, '../../docker/services/ruby');
const view = fs.readFileSync(path.join(ROOT, 'views/index.erb'), 'utf8');
const translations = fs.readFileSync(path.join(ROOT, 'public/js/i18n/translations.js'), 'utf8');

describe('system settings layout', () => {
  let page;

  beforeAll(() => {
    page = new DOMParser().parseFromString(view, 'text/html');
  });

  const row = (id) => page.getElementById(id).closest('.settings-grid');

  it('puts the behavior beside the app, not in the model row', () => {
    expect(row('behavior-container')).toBe(row('apps'));
    expect(page.getElementById('model_and_file').contains(page.getElementById('behavior'))).toBe(false);
  });

  it('lays each row out as a grid in which the app and the model take two cells', () => {
    ['apps', 'model', 'context-size'].forEach((id) => {
      expect(page.getElementById(id).closest('.settings-grid')).not.toBeNull();
    });
    ['apps', 'model'].forEach((id) => {
      expect(page.getElementById(id).closest('.settings-grid > *').classList.contains('settings-cell-wide')).toBe(true);
    });
    expect(page.querySelector('#config .settings-grid [class*="col-"]')).toBeNull();
  });

  it('keeps the two limits in a part that starts closed', () => {
    const part = page.getElementById('config-limits');
    expect(part.classList.contains('collapse')).toBe(true);
    expect(part.classList.contains('show')).toBe(false);
    expect(part.contains(page.getElementById('context-size'))).toBe(true);
    expect(part.contains(page.getElementById('max-tokens'))).toBe(true);
  });

  it('opens the limits from a button beside the prompt buttons', () => {
    const button = page.getElementById('config-limits-toggle');
    expect(button.hasAttribute('data-disclosure')).toBe(true);
    expect(button.getAttribute('aria-controls')).toBe('config-limits');
    expect(button.getAttribute('aria-expanded')).toBe('false');
    expect(button.parentElement).toBe(page.getElementById('prompt-toggle-assistant').parentElement);
  });

  it('keeps the additional system prompt closed under a button beside them', () => {
    const button = page.getElementById('own-instructions-toggle');
    expect(button.hasAttribute('data-disclosure')).toBe(true);
    expect(button.parentElement).toBe(page.getElementById('prompt-toggle-assistant').parentElement);
    const part = page.getElementById(button.getAttribute('aria-controls'));
    expect(part.contains(page.getElementById('own-instructions'))).toBe(true);
    expect(part.classList.contains('collapse')).toBe(true);
    expect(part.classList.contains('show')).toBe(false);
  });

  it('names the button in every language of the page', () => {
    const languages = (translations.match(/^\s*initialPromptAIUser:/gm) || []).length;
    expect(languages).toBeGreaterThan(1);
    expect((translations.match(/^\s*limits:/gm) || []).length).toBe(languages);
  });
});

/**
 * @jest-environment jsdom
 */

const fs = require('fs');
const path = require('path');
const JS = '../../docker/services/ruby/public/js/monadic/';

const spoken = { levels: [0, 9, 3], seconds: 2.6 };
let card;

beforeEach(() => {
  jest.resetModules();
  document.body.innerHTML = '<div id="discourse"><div class="card" id="m1"><div class="card-body">' +
    '<div class="card-text"><p>what was recognized</p></div></div></div></div>';
  window.$id = (id) => document.getElementById(id);
  require(JS + 'spoken-card');
  card = document.getElementById('m1');
});

afterEach(() => { delete window.SpokenCard; delete window.LiveConversation; delete window.messages; });

const rows = () => card.querySelectorAll('.spoken-row');

describe('the card of a spoken message', () => {
  test('shows a bar for each level and the length, and keeps the words in its text', () => {
    window.SpokenCard.draw(card, spoken);
    const heights = [...card.querySelectorAll('.spoken-bars > i')].map((bar) => parseFloat(bar.style.height));
    expect(heights).toHaveLength(3);
    expect(heights[0]).toBeLessThan(heights[2]);
    expect(heights[2]).toBeLessThan(heights[1]);
    expect(card.querySelector('.spoken-wave').textContent).toBe('3 s');
    expect(card.querySelector('.card-text').textContent).toBe('what was recognized');
    expect(card.classList.contains('spoken')).toBe(true);
    expect(card.classList.contains('spoken-open')).toBe(false);
  });

  test('shows and hides the words by its button', () => {
    window.SpokenCard.draw(card, spoken);
    const button = card.querySelector('.spoken-text-button');
    expect([button.textContent, button.getAttribute('aria-expanded')]).toEqual(['Show text', 'false']);
    button.click();
    expect([button.textContent, card.classList.contains('spoken-open')]).toEqual(['Hide text', true]);
    button.click();
    expect(card.classList.contains('spoken-open')).toBe(false);
  });

  test('says that it was spoken where no level is known', () => {
    window.SpokenCard.draw(card, { levels: [], seconds: 0 });
    expect(card.querySelector('.spoken-wave').textContent).toBe('Spoken');
  });

  test('is drawn once, again for more of it, and taken off with none', () => {
    window.SpokenCard.draw(card, spoken);
    window.SpokenCard.draw(card, { levels: [1], seconds: 1 });
    expect(rows()).toHaveLength(1);
    expect(card.querySelectorAll('.spoken-bars > i')).toHaveLength(1);
    window.SpokenCard.draw(card, null);
    expect(rows()).toHaveLength(0);
    expect(card.classList.contains('spoken')).toBe(false);
  });

  test('says that its text was removed once it is', () => {
    global.getTranslation = (_key, fallback) => fallback;
    const { markCardErased } = require(JS + 'card-renderer');
    window.SpokenCard.draw(card, spoken);
    (markCardErased || window.markCardErased)(card);
    expect(rows()).toHaveLength(0);
    expect(card.classList.contains('spoken')).toBe(false);
    expect(card.querySelector('.card-text').textContent).toBe('Text removed');
  });

  test('has its words hidden by the style until they are asked for or edited', () => {
    const css = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/public/css/monadic.css'), 'utf8');
    expect(css).toMatch(/\.card\.spoken:not\(\.spoken-open\) \.card-text:not\(:has\(textarea\)\) \{\s*display: none;/);
  });
});

describe('in a live conversation', () => {
  let LC;
  const app = { speech_to_speech: true, app_name: 'Practice', user_speech_display: 'waveform' };
  const zone = () => document.getElementById('lc-live-current').textContent;

  beforeEach(async () => {
    document.body.insertAdjacentHTML('beforeend', '<div id="user-panel"><div class="row"><textarea id="message"></textarea></div></div>' +
      '<select id="model"><option value="m" selected>m</option></select><input type="checkbox" id="initiate-from-assistant">');
    window.$on = (el, ev, fn) => el && el.addEventListener(ev, fn);
    window.$dispatch = (el, ev) => el && el.dispatchEvent(new Event(ev, { bubbles: true }));
    window.safeWsSend = () => true;
    window.broadcastParamsUpdate = () => true;
    window.messages = [];
    window.setAlert = () => {};
    require(JS + 'stt-gate');
    LC = require(JS + 'live-conversation');
    window.LiveConversation = LC;
    LC._setCaptureFactory(async () => ({ stop() {} }));
  });
  afterEach(() => { LC._reset(); delete window.safeWsSend; delete window.broadcastParamsUpdate; delete window.setAlert; });

  test('the words are not shown while they are recognized; the wave comes with the card', async () => {
    LC.setAppMode(app);
    await LC.startConversation();
    LC.onSttPartial({ content: 'half of' });
    expect(zone()).toContain('Spoken');
    LC.onStt({ content: 'half of it' });
    expect(zone()).not.toContain('half');
    LC.onUserSpoken(spoken);
    expect(zone()).toContain('3 s');
  });

  test('an app that does not ask for the wave shows the words', async () => {
    LC.setAppMode({ ...app, user_speech_display: undefined });
    await LC.startConversation();
    LC.onStt({ content: 'half of it' });
    expect(zone()).toContain('half of it');
  });

  test('more of the same message draws the wave again', () => {
    LC.setAppMode(app);
    LC.onCardText({ mid: 'm1', content: 'what was recognized, and more', spoken });
    expect(rows()).toHaveLength(1);
    expect(card.querySelector('.card-text').textContent).toBe('what was recognized, and more');
  });
});

describe('every way a card is made', () => {
  test('a chat opened again has the wave on its spoken messages only', () => {
    window.messages = [];
    const made = {};
    global.createCard = (role, _badge, html, _lang, mid) => {
      const el = document.createElement('div');
      el.className = 'card'; el.id = mid;
      el.innerHTML = `<div class="card-body"><div class="card-text">${html}</div></div>`;
      made[mid] = el;
      return el;
    };
    Object.assign(global, { setStats() {}, setAlert() {}, formatInfo: () => '', params: {}, mids: { clear() {}, add() {} },
      getTranslation: (_key, fallback) => fallback, formatSourceCode() {}, cleanupListCodeBlocks() {}, setCopyCodeButton() {} });
    window.markCardEdited = () => {};
    window.changeKeptMessages = (change) => change(window.messages);
    const renderer = require(JS + 'ws-message-renderer');
    renderer.handlePastMessages({ content: [
      { mid: 'a', role: 'user', text: 'said', spoken, active: true },
      { mid: 'b', role: 'user', text: 'typed', active: true }], turn_numbers: [1, 2] });
    expect(made.a.querySelector('.spoken-row')).not.toBeNull();
    expect(made.b.querySelector('.spoken-row')).toBeNull();

    document.getElementById('discourse').append(made.a);
    renderer.handleEditSuccess({ mid: 'a', content: 'ok', html: '<p>said</p>' });
    expect(made.a.querySelector('.spoken-row')).not.toBeNull();
    renderer.handleEditSuccess({ mid: 'a', content: 'ok', html: '<p>typed over</p>', edited_at: '2030-01-01T00:00:00Z' });
    expect(made.a.querySelector('.spoken-row')).toBeNull();
  });
});

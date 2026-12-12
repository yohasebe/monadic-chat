/**
 * @jest-environment jsdom
 */
// The question above the work screen's browser about a button the AI of a
// live conversation offered to press: the page sends the offer's id with
// the answer and nothing else, shows one question at a time, and takes it
// away when its time is over or the server says it is closed.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('the question about a button above the browser', () => {
  let WS;
  const listeners = [];
  const realAdd = document.addEventListener.bind(document);
  const realWindowAdd = window.addEventListener.bind(window);
  const id = (n) => 'bpl_' + String(n).repeat(32);

  beforeEach(() => {
    jest.resetModules();
    jest.useFakeTimers();
    document.addEventListener = (type, fn, options) => {
      listeners.push([document, type, fn, options]);
      realAdd(type, fn, options);
    };
    window.addEventListener = (type, fn, options) => {
      listeners.push([window, type, fn, options]);
      realWindowAdd(type, fn, options);
    };
    window.requestAnimationFrame = () => 0;
    window.cancelAnimationFrame = () => {};
    document.body.innerHTML =
      '<div id="menu"><div id="work-screen-pane" role="tabpanel">' +
        '<div id="workbench-view"><section class="workbench-section" data-item="i_b"><div class="workbench-body"></div></section></div>' +
      '</div></div><div id="main"></div>';
    window.Workbench = {
      shownBrowser: () => 1, locked: () => false, turnShown: () => null, takesImages: () => true,
      chooseBrowser: jest.fn(), onChanged: jest.fn(), registerMarks: jest.fn(), marksChanged: jest.fn()
    };
    window.safeWsSend = jest.fn();
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/saved-settings.js'));
    require(js('monadic/workbench-pointer.js'));
    require(js('monadic/layout-controller.js'));
    WS = require(js('monadic/work-screen.js'));
  });

  afterEach(() => {
    jest.useRealTimers();
    delete window.Workbench;
    delete window.WorkbenchPointer;
    listeners.splice(0).forEach(([target, type, fn, options]) => target.removeEventListener(type, fn, options));
    document.addEventListener = realAdd;
    window.addEventListener = realWindowAdd;
  });

  const open = () => document.querySelector('.workbench-body').appendChild(WS.view(1));
  const ask = () => document.querySelector('.work-screen-live-ask');
  const buttons = () => Array.from(ask().querySelectorAll('button'));
  const offer = (n, extra) => WS.onChatEvent(Object.assign({
    type: 'work_screen', event: 'press_offer', browser: 1, offer_id: id(n), text: 'English', host: 'example.jp', seconds: 60
  }, extra));
  const closed = (n, state) => WS.onChatEvent({ type: 'work_screen', event: 'press_closed', browser: 1, offer_id: id(n), state });

  test('names the site and the button as text, between the controls and the page', () => {
    open();
    expect(ask().hidden).toBe(true);
    offer(1, { text: '<b>Buy</b> "now"', host: 'shop.example.jp' });
    expect(ask().hidden).toBe(false);
    expect(ask().previousElementSibling.classList.contains('work-screen-live-dialog')).toBe(true);
    expect(ask().nextElementSibling.classList.contains('work-screen-live-frame')).toBe(true);
    expect(ask().querySelector('.work-screen-live-ask-host').textContent).toBe('shop.example.jp');
    expect(ask().querySelector('.work-screen-live-ask-text').textContent).toContain('<b>Buy</b> "now"');
    expect(ask().querySelector('b')).toBeNull();
    expect(buttons().map((b) => b.textContent)).toEqual(['Allow this', 'Set aside']);
    // Nothing is in focus for a key to press by accident.
    expect(ask().contains(document.activeElement)).toBe(false);
  });

  test('Allow sends the id once and waits for what became of it', () => {
    open();
    offer(1);
    buttons()[0].click();
    buttons()[0].click();
    expect(window.safeWsSend.mock.calls).toEqual([[{ message: 'BROWSER_PRESS_LIVE', offer_id: id(1), answer: 'allow' }]]);
    expect(buttons().every((b) => b.disabled)).toBe(true);
    jest.advanceTimersByTime(44000);
    expect(buttons().length).toBe(2);
    closed(1, 'pressed');
    expect(buttons().length).toBe(0);
    expect(ask().textContent).toBe('You let the AI press "English".');
    jest.advanceTimersByTime(4000);
    expect(ask().hidden).toBe(true);
  });

  test('an answer the server never spoke of is taken away in the end', () => {
    open();
    offer(1);
    buttons()[0].click();
    jest.advanceTimersByTime(45000);
    expect(ask().hidden).toBe(true);
    closed(1, 'pressed');
    expect(ask().hidden).toBe(true);
  });

  test('Set aside sends the id and says the button was not pressed', () => {
    open();
    offer(1);
    buttons()[1].click();
    expect(window.safeWsSend.mock.calls).toEqual([[{ message: 'BROWSER_PRESS_LIVE', offer_id: id(1), answer: 'skip' }]]);
    expect(ask().textContent).toBe('The AI did not press "English".');
  });

  test('goes away by itself when its time is over, sending nothing', () => {
    open();
    offer(1, { seconds: 60 });
    jest.advanceTimersByTime(59999);
    expect(buttons().length).toBe(2);
    jest.advanceTimersByTime(1);
    expect(buttons().length).toBe(0);
    expect(window.safeWsSend).not.toHaveBeenCalled();
  });

  test('a new question takes the place of the one before, whose end then changes nothing', () => {
    open();
    offer(1);
    offer(2, { text: 'Next' });
    expect(ask().textContent).toContain('"Next"');
    closed(1, 'expired');
    expect(buttons().length).toBe(2);
    closed(2, 'expired');
    expect(ask().textContent).toBe('The AI did not press "Next".');
  });

  test('a question that takes the place of one in focus, or its end, puts no button in focus', () => {
    open();
    offer(1);
    buttons()[0].focus();
    offer(2, { text: 'Next' });
    expect(ask().contains(document.activeElement)).toBe(false);
    buttons()[1].focus();
    closed(2, 'expired');
    expect(ask().contains(document.activeElement)).toBe(false);
  });

  test('a question that came before the browser was drawn is shown when it is', () => {
    offer(1);
    open();
    expect(ask().hidden).toBe(false);
    expect(buttons().length).toBe(2);
  });

  test('takes nothing that is not an offer', () => {
    open();
    offer(1, { offer_id: 7 });
    offer(1, { text: null });
    offer(1, { seconds: 0 });
    closed(3, 'pressed');
    expect(ask().hidden).toBe(true);
  });
});

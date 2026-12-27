/**
 * What the status bar shows, and in which order (status-bar.js).
 */

const tick = () => new Promise((resolve) => { setTimeout(resolve, 0); });
const $ = (id) => document.getElementById(id);
const shows = () => $('status-bar').dataset.shows;
// The heading and the text of each item in the panel.
const told = () => Array.from(document.querySelectorAll('.status-alarm-item')).map((el) => {
  const [heading, text] = el.querySelector('div').children;
  return [heading.textContent, text && text.textContent];
});

function page() {
  document.body.className = '';
  document.body.innerHTML = `
    <div id="main"></div>
    <footer id="status-bar">
      <div id="status-line">
        <div id="monadic-spinner" style="display: none"><span>Starting</span></div>
        <div id="status-message" data-i18n="ui.notStarted">Not started</div>
      </div>
      <button id="status-full" hidden></button>
      <button id="status-notices" hidden><span></span></button>
      <span id="status-elapsed"></span>
      <button id="cancel_query" style="display: none"></button>
      <button id="status-close" hidden></button>
    </footer>
    <div id="status-alarm" role="alert" hidden></div>
    <div id="status-detail" hidden><div id="status-detail-items"></div></div>
    <div id="status-live"></div>`;
}

let bar;

beforeEach(() => {
  jest.resetModules();
  require('../../docker/services/ruby/public/js/monadic/dom-helpers');
  global.getTranslation = (_key, fallback) => fallback;
  page();
  bar = require('../../docker/services/ruby/public/js/monadic/status-bar');
});

afterEach(() => { jest.useRealTimers(); });

function work(text) {
  $('monadic-spinner').style.display = '';
  $('cancel_query').style.setProperty('display', 'flex', 'important');
  if (text) document.querySelector('#monadic-spinner span').textContent = text;
}

function workEnds() {
  $('monadic-spinner').style.display = 'none';
  $('cancel_query').style.setProperty('display', 'none', 'important');
}

describe('the status bar', () => {
  it('keeps the first text of the page until something is said', () => {
    expect($('status-message').textContent).toBe('Not started');
    bar.say('Ready', 'success');
    expect($('status-message').textContent).toBe('Ready');
    expect($('status-message').hasAttribute('data-i18n')).toBe(false);
  });

  it('takes back a notice that no longer holds, and leaves the others', () => {
    bar.say('Ready', 'success');
    bar.say('Not while a reply runs', 'warning');
    bar.withdraw('Something else');
    expect($('status-message').textContent).toBe('Not while a reply runs');
    bar.say('Too large', 'warning');
    bar.withdraw('Not while a reply runs');
    expect($('status-message').textContent).toBe('Too large');
    bar.withdraw('Too large');
    expect($('status-message').textContent).toBe('Ready');
  });

  it('shows the work under way while a warning waits, then the warning', async () => {
    work('Making an image');
    await tick();
    bar.say('Not saved', 'warning');
    expect(shows()).toBe('spinner');
    expect($('cancel_query').style.display).toBe('flex');
    expect($('status-notices').hidden).toBe(false);
    expect($('status-notices').textContent).toBe('Notices: 1');

    workEnds();
    bar.say('Ready', 'success');
    await tick();
    expect(shows()).toBe('notice');
    expect($('status-message').textContent).toBe('Not saved');
    expect($('status-notices').hidden).toBe(true);
    expect($('status-close').hidden).toBe(false);

    $('status-close').click();
    expect($('status-message').textContent).toBe('Ready');
    expect($('status-close').hidden).toBe(true);
  });

  it('shows the last progress while the work can be cancelled and the spinner is hidden', async () => {
    work();
    bar.say('Responding', 'progress');
    $('monadic-spinner').style.display = 'none';
    await tick();
    expect(shows()).toBe('progress');
    expect($('status-message').textContent).toBe('Responding');
  });

  it('does not keep a progress or a result once another is said', () => {
    bar.say('Thinking', 'progress');
    bar.say('Ready', 'success');
    expect($('status-message').textContent).toBe('Ready');
    bar.say('Verifying', 'progress');
    expect($('status-message').textContent).toBe('Verifying');
  });

  it('tells a lost connection in the panel until it is back, and in the bar what goes on', async () => {
    work();
    bar.say('Not saved', 'warning');
    bar.say('Connection lost', 'offline');
    await tick();
    expect(shows()).toBe('connection');
    expect($('status-message').textContent.trim()).toBe('Connecting again');
    expect($('status-close').hidden).toBe(true);
    expect(told()).toEqual([['Connection lost', 'What you typed stays here. This notice goes away once the page is connected.']]);
    expect($('status-alarm').querySelector('button')).toBeNull();

    bar.online();
    expect(shows()).toBe('spinner');
    expect($('status-alarm').hidden).toBe(true);
    expect(told()).toEqual([]);
  });

  it('keeps each error until it is closed, newest first, below a lost connection', () => {
    bar.say('Responding', 'progress');
    bar.fail('First');
    bar.fail('Second');
    bar.fail('First');
    bar.say('Connection lost', 'offline');
    expect(told()).toEqual([['Connection lost', expect.any(String)], ['An error occurred', 'First'], ['An error occurred', 'Second']]);
    bar.online();
    expect($('status-message').textContent.trim()).toBe('Connected');
    $('status-alarm').querySelector('.btn-close').click();
    expect(told()).toEqual([['An error occurred', 'Second']]);
    bar.clearErrors();
    expect($('status-alarm').hidden).toBe(true);
  });

  it('an error given to setAlert reads as it was written', () => {
    require('../../docker/services/ruby/public/js/monadic/alert-manager');
    const words = `Can't reach "A" & <b>B</b>`;
    window.setAlert(words, 'error');
    expect(document.getElementById('status-alarm').textContent).toContain(words);
    expect(document.querySelector('#status-alarm b')).toBeNull();
  });

  it('shows an error as text', () => {
    bar.fail('<img src=x onerror="window.ran = 1"> failed');
    expect($('status-alarm').querySelector('img')).toBeNull();
    expect(told()[0][1]).toBe('<img src=x onerror="window.ran = 1"> failed');
  });

  it('adds a line to the error of a message while it is shown', () => {
    bar.fail('Other', 'u2');
    bar.fail('Provider error', 'u3');
    expect(bar.addToError('u3', 'More')).toBe(true);
    expect(told().map((e) => e[1])).toEqual(['Provider error\nMore', 'Other']);
    bar.clearErrors();
    expect(bar.addToError('u3', 'More')).toBe(false);
  });

  it('gives the panel its room, and keeps the end of the conversation in view', () => {
    const main = $('main');
    Object.defineProperties(main, { scrollHeight: { value: 1000 }, clientHeight: { value: 400 } });
    Object.defineProperty($('status-alarm'), 'offsetHeight', { value: 80 });
    const room = () => document.documentElement.style.getPropertyValue('--status-alarm-height');
    main.scrollTop = 600;
    bar.fail('First');
    expect(room()).toBe('80px');
    expect(main.scrollTop).toBe(1000);
    bar.clear();
    expect(room()).toBe('0px');
    main.scrollTop = 100;
    bar.fail('First');
    expect(main.scrollTop).toBe(100);
  });

  it('promises to keep the message box only while the page connects again by itself', () => {
    bar.say('Reload the page', 'stopped');
    expect(told()).toEqual([['Reload the page', undefined]]);
    expect($('status-message').textContent.trim()).toBe('Not connected');
  });

  it('takes the connection message away when a connection is proved', () => {
    const source = require('fs').readFileSync(require.resolve('../../docker/services/ruby/public/js/monadic/websocket.js'), 'utf8');
    const start = source.indexOf('ws.onProven = function () {');
    const end = source.indexOf('// Detect browser/device capabilities', start);
    expect(start).toBeGreaterThan(-1);
    expect(end).toBeGreaterThan(start);
    const ws = {};
    window.safeWsSend = jest.fn();
    // eslint-disable-next-line no-new-func
    new Function('ws', 'forgetForSession', 'setAlert', 'isForegroundTab', 'savedSetting', `${source.slice(start, end)}};`)(ws, () => {}, bar.say, () => true, () => null);

    bar.say('Connection lost', 'offline');
    ws.onProven();
    expect(window.safeWsSend).toHaveBeenCalled();
    expect(shows()).not.toBe('connection');
    expect($('status-alarm').hidden).toBe(true);
  });

  it('opens the notices that wait, newest first, and closes one at a time', async () => {
    work();
    await tick();
    bar.say('First', 'warning');
    bar.say('Second', 'danger');
    bar.say('First', 'warning');
    expect($('status-notices').textContent).toBe('Notices: 2');
    $('status-notices').click();
    const items = () => Array.from(document.querySelectorAll('.status-detail-item')).map((el) => el.textContent);
    expect($('status-detail').hidden).toBe(false);
    expect(items()).toEqual(['First', 'Second']);

    document.querySelector('.status-detail-item .btn-close').click();
    expect(items()).toEqual(['Second']);
    document.querySelector('.status-detail-item .btn-close').click();
    expect($('status-detail').hidden).toBe(true);
    expect($('status-notices').hidden).toBe(true);
  });

  it('closes the panel with Escape and gives the focus back to its button', async () => {
    work();
    await tick();
    bar.say('Not saved', 'warning');
    $('status-notices').click();
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', cancelable: true }));
    expect($('status-detail').hidden).toBe(true);
    expect(document.activeElement).toBe($('status-notices'));
    expect($('status-notices').textContent).toBe('Notices: 1');
  });

  it('leaves an Escape that something else has taken', () => {
    bar.say('Not saved', 'warning');
    bar.say('Not sent', 'warning');
    $('status-notices').click();
    expect($('status-detail').hidden).toBe(false);
    const taken = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
    taken.preventDefault();
    document.dispatchEvent(taken);
    expect($('status-detail').hidden).toBe(false);
  });

  it('keeps what it shows as it is when the same is said again', () => {
    bar.say("<i class='fas fa-sync fa-spin'></i> Connecting", 'progress');
    const icon = $('status-message').querySelector('i');
    bar.say("<i class='fas fa-sync fa-spin'></i> Connecting", 'progress');
    expect($('status-message').querySelector('i')).toBe(icon);
  });

  it('counts the time of the work over its steps, and starts again with the next', () => {
    jest.useFakeTimers();
    work();
    bar.render();
    jest.advanceTimersByTime(61000);
    bar.say('Next step', 'progress');
    expect($('status-elapsed').textContent).toBe('1:01');
    workEnds();
    bar.render();
    expect($('status-elapsed').textContent).toBe('');
    work();
    bar.render();
    expect($('status-elapsed').textContent).toBe('0:00');
    workEnds();
    bar.render();
  });

  it('tells a screen reader the text once it stands still, without the time', () => {
    jest.useFakeTimers();
    bar.say('<i class="fas"></i> One', 'info');
    bar.say('<i class="fas"></i> Two', 'info');
    expect($('status-live').textContent).toBe('');
    jest.advanceTimersByTime(500);
    expect($('status-live').textContent).toBe('Two');
  });

  it('forgets messages and notices when cleared, not the connection', () => {
    bar.say('Not saved', 'warning');
    bar.say('Ready', 'success');
    bar.clear();
    expect($('status-message').textContent).toBe('');
    bar.say('Stopped', 'stopped');
    bar.clear();
    expect(told()).toEqual([['Stopped', undefined]]);
  });
});

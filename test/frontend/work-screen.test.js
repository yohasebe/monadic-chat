/**
 * @jest-environment jsdom
 */
// The chat's browser in its item on the desk: the page holds a socket only
// while the item can be seen, draws only frames of the stream it shows, and
// says when each is drawn. The user operates it in place: pointer positions
// as fractions of the image as drawn, keys and committed text through a
// hidden field, pasted text from the paste only; a reply, Esc or the item
// going out of sight ends the operation. Out of sight, the socket is kept
// for a while; Back and Forward and the loading spinner sit in the item's
// toolbar.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

class FakeSocket {
  constructor(url) {
    this.url = url;
    this.sent = [];
    this.readyState = 0;
    this.closed = false;
    FakeSocket.all.push(this);
  }
  open() {
    this.readyState = 1;
    this.onopen && this.onopen();
  }
  send(text) { this.sent.push(JSON.parse(text)); }
  close() {
    this.closed = true;
    this.readyState = 3;
    this.onclose && this.onclose();
  }
  receive(message) { this.onmessage({ data: JSON.stringify(message) }); }
  of(type) { return this.sent.filter((m) => m.type === type); }
}
FakeSocket.OPEN = 1;
FakeSocket.all = [];

// Decoding finishes when the test says so.
class FakeImage {
  constructor() {
    this.src = '';
    FakeImage.pending.push(this);
    this.done = new Promise((resolve) => { this.finish = resolve; });
  }
  decode() { return this.done; }
}
FakeImage.pending = [];

const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

// The fields of each message the server takes (lib/monadic/work_screen/stream.rb FIELDS).
const FIELDS = {
  mouse: ['stream', 'n', 'action', 'x', 'y', 'clicks', 'modifiers', 'buttons'],
  wheel: ['stream', 'n', 'x', 'y', 'dx', 'dy', 'modifiers'],
  key: ['stream', 'n', 'action', 'key', 'modifiers'],
  text: ['stream', 'n', 'text'],
  history: ['stream', 'n', 'direction'],
  'operation-end': ['stream'],
  'dialog-answer': ['stream', 'id', 'accept', 'text']
};

describe('WorkScreen', () => {
  let LC;
  let WS;
  let asked;
  // The browser on the desk (its instance), or null; whether a reply runs;
  // the earlier turn shown in place of the desk.
  let deskBrowser;
  let replying;
  let turnShown;
  let frames;
  // What each loading of the module listens to on the document and the
  // window, taken off after the test (they outlive the module).
  const listeners = [];
  const realAdd = document.addEventListener.bind(document);
  const realWindowAdd = window.addEventListener.bind(window);

  beforeEach(() => {
    jest.resetModules();
    document.addEventListener = (type, fn, options) => {
      listeners.push([document, type, fn, options]);
      realAdd(type, fn, options);
    };
    window.addEventListener = (type, fn, options) => {
      listeners.push([window, type, fn, options]);
      realWindowAdd(type, fn, options);
    };
    FakeSocket.all = [];
    FakeImage.pending = [];
    frames = [];
    global.WebSocket = FakeSocket;
    global.Image = FakeImage;
    window.requestAnimationFrame = (fn) => frames.push(fn);
    window.cancelAnimationFrame = () => {};
    Object.defineProperty(window, 'innerWidth', { configurable: true, writable: true, value: 1280 });
    Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => 'visible' });
    document.cookie = 'menu-hidden-preference=false; path=/';
    document.body.innerHTML =
      '<div id="menu">' +
        '<div id="side-pane-tabs" role="tablist">' +
          '<button role="tab" aria-controls="settings-pane" data-pane="settings">Menu</button>' +
          '<button role="tab" aria-controls="work-screen-pane" data-pane="work">Work screen</button>' +
        '</div>' +
        '<div id="settings-pane" role="tabpanel"></div>' +
        '<div id="work-screen-pane" role="tabpanel" hidden>' +
          '<button type="button" id="workbench-browser"><i class="fa-solid fa-globe" aria-hidden="true"></i><span>URL</span></button>' +
          '<div id="workbench-view"><section class="workbench-section" data-item="i_b"><div class="workbench-body"></div></section></div>' +
        '</div>' +
      '</div>' +
      '<div id="main"></div>';
    delete window.BackgroundReply;
    delete window.monadicSocketBase;
    asked = 0;
    deskBrowser = 1;
    replying = false;
    turnShown = null;
    window.Workbench = {
      shownBrowser: () => deskBrowser,
      locked: () => replying,
      turnShown: () => turnShown,
      chooseBrowser: jest.fn(),
      onChanged: jest.fn()
    };
    window.safeWsSend = jest.fn((message) => { if (message.message === 'WORK_SCREEN_TOKEN') asked += 1; });
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/saved-settings.js'));
    LC = require(js('monadic/layout-controller.js'));
    WS = require(js('monadic/work-screen.js'));
    // The workbench puts the browser's view in its item.
    document.querySelector('.workbench-body').appendChild(WS.view(1));
    LC.apply();
  });

  afterEach(() => {
    jest.useRealTimers();
    delete window.Workbench;
    listeners.splice(0).forEach(([target, type, fn, options]) => target.removeEventListener(type, fn, options));
    document.addEventListener = realAdd;
    window.addEventListener = realWindowAdd;
  });

  const root = () => document.querySelector('.workbench-section[data-item] .work-screen-live');
  const image = () => root().querySelector('img.work-screen-image');
  const note = () => root().querySelector('.work-screen-live-empty');
  const keys = () => root().querySelector('input.work-screen-keys');
  const status = () => root().querySelector('.work-screen-live-status');
  const spinner = () => root().querySelector('.work-screen-live-loading');
  const urlButton = () => document.getElementById('workbench-browser');
  const navButton = (direction) => root().querySelector('.work-screen-live-nav[data-direction="' + direction + '"]');
  // Milliseconds the socket is kept out of sight (work-screen.js GRACE_MS).
  const GRACE_MS = 30000;
  // From here on the test moves the clock (after anything awaited on it).
  const clock = () => jest.useFakeTimers();
  const inputs = (socket) => socket.sent.filter((m) => FIELDS[m.type] && m.type !== 'operation-end' && m.type !== 'dialog-answer');

  // The Work screen tab selected, a pass given, the socket open and live.
  function watching(streamNo = 1) {
    LC.setPane('work');
    WS.onPass('a'.repeat(32));
    const socket = FakeSocket.all[FakeSocket.all.length - 1];
    socket.open();
    socket.receive({ type: 'state', state: 'live', browser: 1, stream: streamNo });
    return socket;
  }

  // A frame drawn, the image 800 x 600 shown in a box at (100, 50) of
  // width x height (the image drawn whole and centred in it).
  async function drawn(socket, { n = 4, streamNo = 1, width = 400, height = 300 } = {}) {
    socket.receive({ type: 'frame', browser: 1, stream: streamNo, n: n, data: 'QUJD' });
    FakeImage.pending[FakeImage.pending.length - 1].finish();
    await flush();
    sized(width, height);
  }

  function sized(width, height) {
    const img = image();
    Object.defineProperty(img, 'naturalWidth', { configurable: true, value: 800 });
    Object.defineProperty(img, 'naturalHeight', { configurable: true, value: 600 });
    Object.defineProperty(img, 'clientWidth', { configurable: true, value: width });
    Object.defineProperty(img, 'clientHeight', { configurable: true, value: height });
    Object.defineProperty(img, 'clientLeft', { configurable: true, value: 0 });
    Object.defineProperty(img, 'clientTop', { configurable: true, value: 0 });
    img.getBoundingClientRect = () => ({ left: 100, top: 50, width: width, height: height, right: 100 + width, bottom: 50 + height });
  }

  function pointer(type, x, y, extra = {}) {
    const event = new MouseEvent(type, Object.assign({ bubbles: true, cancelable: true, clientX: x, clientY: y, button: 0, detail: 1 }, extra));
    Object.defineProperty(event, 'pointerId', { value: 7 });
    image().dispatchEvent(event);
    return event;
  }

  function key(type, init) {
    const event = new KeyboardEvent(type, Object.assign({ bubbles: true, cancelable: true }, init));
    keys().dispatchEvent(event);
    return event;
  }

  function typed(type, init) {
    const event = new Event(type, { bubbles: true, cancelable: true });
    Object.keys(init).forEach((k) => Object.defineProperty(event, k, { value: init[k] }));
    keys().dispatchEvent(event);
    return event;
  }

  describe('the socket', () => {
    test('asks for nothing while the Menu tab is selected', () => {
      expect(asked).toBe(0);
      expect(FakeSocket.all).toHaveLength(0);
    });

    test('on the Work screen tab, opens the socket with a pass and subscribes to the desk\'s browser', () => {
      LC.setPane('work');
      expect(asked).toBe(1);
      WS.onPass('b'.repeat(32));
      const socket = FakeSocket.all[0];
      expect(socket.url).toBe('ws://localhost:4567/work-screen');
      socket.open();
      expect(socket.sent).toEqual([{ type: 'auth', token: 'b'.repeat(32) }, { type: 'subscribe', browser: 1 }]);
    });

    test('uses the chat socket\'s host and port', () => {
      window.monadicSocketBase = () => 'ws://192.168.0.5:4567';
      LC.setPane('work');
      WS.onPass('c'.repeat(32));
      expect(FakeSocket.all[0].url).toBe('ws://192.168.0.5:4567/work-screen');
    });

    test('streams while another item is chosen: the browser on the desk is watched, not the one chosen', () => {
      const socket = watching();
      WS.refresh();
      expect(socket.closed).toBe(false);
    });

    test('closes the socket once the item has been folded for a while, and subscribes afresh once it is open again', async () => {
      const socket = watching();
      await drawn(socket);
      clock();
      const section = document.querySelector('.workbench-section');
      section.classList.add('is-folded');
      WS.refresh();
      jest.advanceTimersByTime(GRACE_MS - 1);
      expect(socket.closed).toBe(false);
      jest.advanceTimersByTime(1);
      expect(socket.closed).toBe(true);
      // The picture drawn last stays, dimmed.
      expect(image().hidden).toBe(false);
      expect(root().classList.contains('is-stale')).toBe(true);
      section.classList.remove('is-folded');
      WS.refresh();
      expect(asked).toBe(2);
      WS.onPass('d'.repeat(32));
      const again = FakeSocket.all[1];
      again.open();
      expect(again.of('subscribe')).toEqual([{ type: 'subscribe', browser: 1 }]);
      again.receive({ type: 'state', state: 'live', browser: 1, stream: 2 });
      expect(image().hidden).toBe(false);
      // Nothing is sent on the picture kept: only on the first frame drawn.
      sized(400, 300);
      pointer('pointerdown', 300, 200);
      expect(inputs(again)).toHaveLength(0);
      navButton('back').click();
      expect(inputs(again)).toHaveLength(0);
    });

    test('keeps the socket and the stream when the item is opened again within the while', async () => {
      const socket = watching();
      await drawn(socket);
      socket.receive({ type: 'history', stream: 1, back: true, forward: false });
      clock();
      const section = document.querySelector('.workbench-section');
      section.classList.add('is-folded');
      WS.refresh();
      jest.advanceTimersByTime(GRACE_MS - 1000);
      section.classList.remove('is-folded');
      WS.refresh();
      jest.advanceTimersByTime(GRACE_MS * 2);
      expect(socket.closed).toBe(false);
      expect(asked).toBe(1);
      expect(socket.of('subscribe')).toHaveLength(1);
      expect(image().hidden).toBe(false);
      expect(root().classList.contains('is-stale')).toBe(false);
      pointer('pointerdown', 300, 200);
      expect(socket.of('mouse')).toHaveLength(1);
      expect(navButton('back').disabled).toBe(false);
    });

    test('takes no input while folded, though the socket is kept', async () => {
      const socket = watching();
      await drawn(socket);
      clock();
      document.querySelector('.workbench-section').classList.add('is-folded');
      WS.refresh();
      pointer('pointerdown', 300, 200);
      key('keydown', { key: 'Enter', code: 'Enter' });
      expect(inputs(socket)).toHaveLength(0);
      expect(socket.closed).toBe(false);
    });

    test('closes the socket while an earlier turn is shown in place of the desk', () => {
      const socket = watching();
      clock();
      turnShown = 'm-1';
      WS.refresh();
      jest.advanceTimersByTime(GRACE_MS);
      expect(socket.closed).toBe(true);
    });

    test('closes the socket when the browser leaves the desk', () => {
      const socket = watching();
      clock();
      deskBrowser = null;
      WS.refresh();
      jest.advanceTimersByTime(GRACE_MS);
      expect(socket.closed).toBe(true);
    });

    test('leaves bringing the browser forward to the workbench when it opens, and tells it when a stream ends', () => {
      const select = jest.fn();
      window.Workbench.select = select;
      WS.onChatEvent({ event: 'browser_opened' });
      expect(select).not.toHaveBeenCalled();
      const socket = watching();
      socket.receive({ type: 'state', state: 'ended', reason: 'closed' });
      expect(window.Workbench.onChanged).toHaveBeenCalled();
    });

    test('tells the workbench when the browser opened while the work screen was full', () => {
      window.Workbench.onBrowserFull = jest.fn();
      WS.onChatEvent({ type: 'work_screen', event: 'browser_opened', browser: 1, workbench: 'full' });
      expect(window.Workbench.onBrowserFull).toHaveBeenCalled();
    });

    test('draws a frame once decoded and then says it is drawn', async () => {
      const socket = watching();
      socket.receive({ type: 'frame', browser: 1, stream: 1, n: 4, data: 'QUJD' });
      expect(socket.of('frame-consumed')).toHaveLength(0);
      FakeImage.pending[0].finish();
      await flush();
      expect(image().src).toBe('data:image/jpeg;base64,QUJD');
      expect(image().hidden).toBe(false);
      expect(note().hidden).toBe(true);
      expect(socket.of('frame-consumed')).toEqual([{ type: 'frame-consumed', stream: 1, n: 4 }]);
    });

    test('marks for a moment where the AI pressed, over the drawn picture', async () => {
      const socket = watching();
      await drawn(socket);
      clock();
      const frame = image().parentNode;
      frame.getBoundingClientRect = () => ({ left: 100, top: 50, width: 400, height: 300, right: 500, bottom: 350 });
      WS.onChatEvent({ type: 'work_screen', event: 'agent_press', browser: 1, x: 0.5, y: 0.25 });
      const mark = frame.querySelector('.work-screen-agent-press');
      expect(mark.style.left).toBe('200px');
      expect(mark.style.top).toBe('75px');
      jest.advanceTimersByTime(1200);
      expect(frame.querySelector('.work-screen-agent-press')).toBeNull();
      WS.onChatEvent({ type: 'work_screen', event: 'agent_press', browser: 1, x: 2, y: 0.25 });
      WS.onChatEvent({ type: 'work_screen', event: 'agent_press', browser: 9, x: 0.5, y: 0.5 });
      expect(frame.querySelector('.work-screen-agent-press')).toBeNull();
    });

    test('does not draw a frame of another stream', () => {
      const socket = watching(2);
      socket.receive({ type: 'frame', browser: 1, stream: 1, n: 1, data: 'QUJD' });
      expect(FakeImage.pending).toHaveLength(0);
    });

    test('does not draw a frame still decoding when the stream ended', async () => {
      const socket = watching();
      socket.receive({ type: 'frame', browser: 1, stream: 1, n: 1, data: 'QUJD' });
      socket.receive({ type: 'state', state: 'ended', reason: 'browser_closed', browser: 1, stream: 1 });
      FakeImage.pending[0].finish();
      await flush();
      expect(image().hidden).toBe(true);
      expect(image().getAttribute('src')).toBeNull();
      expect(socket.of('frame-consumed')).toHaveLength(0);
    });

    test('does not draw a frame that comes after its stream ended', () => {
      const socket = watching();
      socket.receive({ type: 'state', state: 'waiting', reason: 'no_window', browser: 1, stream: 1 });
      socket.receive({ type: 'frame', browser: 1, stream: 1, n: 1, data: 'QUJD' });
      expect(FakeImage.pending).toHaveLength(0);
    });

    test('closes the socket a while after the pane is left, keeping the picture dimmed', async () => {
      const socket = watching();
      await drawn(socket);
      clock();
      LC.setPane('settings');
      expect(socket.closed).toBe(false);
      jest.advanceTimersByTime(GRACE_MS);
      expect(socket.closed).toBe(true);
      expect(image().hidden).toBe(false);
      expect(root().classList.contains('is-stale')).toBe(true);
    });

    test('closes the socket a while after the window is hidden', () => {
      const socket = watching();
      clock();
      Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => 'hidden' });
      document.dispatchEvent(new Event('visibilitychange'));
      jest.advanceTimersByTime(GRACE_MS);
      expect(socket.closed).toBe(true);
    });

    test('clears the picture when the stream ends', async () => {
      const socket = watching();
      await drawn(socket);
      socket.receive({ type: 'state', state: 'ended', reason: 'browser_closed', browser: 1, stream: 1 });
      expect(image().hidden).toBe(true);
    });

    test('opens again with a new pass when the chat socket reconnected', () => {
      const socket = watching();
      expect(asked).toBe(1);
      socket.receive({ type: 'state', state: 'ended', reason: 'connection' });
      expect(socket.closed).toBe(true);
      expect(asked).toBe(2);
    });

    test('subscribes again after a Reset or a move to another chat', () => {
      const socket = watching();
      socket.receive({ type: 'state', state: 'ended', reason: 'replaced', browser: 1, stream: 1 });
      expect(socket.of('subscribe')).toHaveLength(2);
      expect(socket.closed).toBe(false);
    });

    test('does not switch the pane itself when the chat\'s browser opens', () => {
      WS.onChatEvent({ type: 'work_screen', event: 'browser_opened', browser: 1 });
      expect(LC.selectedPane()).toBe('settings');
      expect(asked).toBe(0);
    });

    test('subscribes to another browser once it is on the desk, and takes no state or frame of the one before', () => {
      const socket = watching();
      document.querySelector('.workbench-body').replaceChildren(WS.view(2));
      deskBrowser = 2;
      WS.refresh();
      expect(socket.of('subscribe')).toEqual([{ type: 'subscribe', browser: 1 }, { type: 'subscribe', browser: 2 }]);
      socket.receive({ type: 'state', state: 'live', browser: 1, stream: 3 });
      socket.receive({ type: 'frame', browser: 1, stream: 3, n: 1, data: 'QUJD' });
      expect(FakeImage.pending).toHaveLength(0);
      socket.receive({ type: 'state', state: 'live', browser: 2, stream: 4 });
      socket.receive({ type: 'frame', browser: 2, stream: 4, n: 3, data: 'QUJD' });
      expect(FakeImage.pending).toHaveLength(1);
    });

    test('says it is unavailable, and asks no more, where the server has no work screen', () => {
      const socket = watching();
      socket.receive({ type: 'state', state: 'ended', reason: 'unavailable' });
      expect(note().getAttribute('data-i18n')).toBe('ui.sidePane.workScreenUnavailable');
      LC.setPane('settings');
      LC.setPane('work');
      expect(asked).toBe(1);
    });

    test('keeps one view for a browser while it is on the desk', () => {
      expect(WS.view(1)).toBe(root());
    });
  });

  describe('where the pointer is', () => {
    test('measures the image as drawn: whole, centred, the rest of the box left empty', () => {
      // A 4:3 image in a box twice as wide as it needs.
      const area = WS.drawnArea({ left: 0, top: 0, width: 800, height: 300 }, { width: 800, height: 600 });
      expect(area).toEqual({ left: 200, top: 0, width: 400, height: 300 });
      expect(WS.ratioIn(area, 400, 150, false)).toEqual({ x: 0.5, y: 0.5 });
      expect(WS.ratioIn(area, 100, 150, false)).toBeNull();
      expect(WS.ratioIn(area, 700, 150, false)).toBeNull();
      // A drag past the edge is held to it.
      expect(WS.ratioIn(area, 700, 400, true)).toEqual({ x: 1, y: 1 });
      expect(WS.drawnArea({ left: 0, top: 0, width: 0, height: 0 }, { width: 800, height: 600 })).toBeNull();
    });

    test('sends a press as fractions of the image with the frame drawn, and the corners as 0 and 1', async () => {
      const socket = watching();
      await drawn(socket, { n: 9 });
      pointer('pointerdown', 100, 50);
      pointer('pointerup', 100, 50);
      pointer('pointerdown', 500, 350);
      pointer('pointerup', 500, 350);
      pointer('pointerdown', 300, 200);
      const sent = socket.of('mouse');
      expect(sent[0]).toEqual({ type: 'mouse', action: 'down', x: 0, y: 0, clicks: 1, modifiers: 0, buttons: 1, stream: 1, n: 9 });
      expect(sent[1]).toMatchObject({ action: 'up', buttons: 0 });
      expect(sent[2]).toMatchObject({ action: 'down', x: 1, y: 1 });
      expect(sent[4]).toMatchObject({ action: 'down', x: 0.5, y: 0.5 });
      sent.forEach((m) => expect(Object.keys(m).sort()).toEqual(['type'].concat(FIELDS.mouse).sort()));
    });

    test('sends nothing for a press in the empty part of the box', async () => {
      const socket = watching();
      // A box of 600 x 300: the image is 400 wide, 100 empty on each side.
      await drawn(socket, { width: 600, height: 300 });
      pointer('pointerdown', 150, 200);
      expect(socket.of('mouse')).toHaveLength(0);
      pointer('pointerdown', 400, 200);
      expect(socket.of('mouse')[0]).toMatchObject({ action: 'down', x: 0.5, y: 0.5 });
    });

    test('sends the newest move of a drag once a frame, and the release where it ended', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 100, 50);
      pointer('pointermove', 200, 50);
      pointer('pointermove', 300, 125);
      expect(frames).toHaveLength(1);
      frames.shift()();
      pointer('pointerup', 900, 125);
      const sent = socket.of('mouse');
      expect(sent.map((m) => m.action)).toEqual(['down', 'move', 'up']);
      expect(sent[1]).toMatchObject({ x: 0.5, y: 0.25, clicks: 1 });
      expect(sent[2]).toMatchObject({ x: 1, y: 0.25 });
    });

    test('a double click says so; a right click is not sent', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200, { detail: 2 });
      pointer('pointerup', 300, 200, { detail: 2 });
      pointer('pointerdown', 300, 200, { button: 2 });
      expect(socket.of('mouse').map((m) => [m.action, m.clicks])).toEqual([['down', 2], ['up', 2]]);
    });

    test('lets a drag go when the window changes its size, and measures the image again for the next press', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      sized(800, 600);
      window.dispatchEvent(new Event('resize'));
      expect(socket.of('mouse').map((m) => m.action)).toEqual(['down', 'up']);
      expect(socket.of('mouse')[1]).toMatchObject({ x: 0.5, y: 0.5 });
      pointer('pointerdown', 300, 200);
      expect(socket.of('mouse')[2]).toMatchObject({ action: 'down', x: 0.25, y: 0.25 });
    });

    test('lets a drag go when the pointer is cancelled', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      pointer('pointercancel', 300, 200);
      expect(socket.of('mouse').map((m) => m.action)).toEqual(['down', 'up']);
    });

    test('turns the wheel in pixels only while the browser is operated', async () => {
      const socket = watching();
      await drawn(socket);
      const wheel = (init) => {
        const event = new WheelEvent('wheel', Object.assign({ bubbles: true, cancelable: true, clientX: 300, clientY: 200 }, init));
        image().dispatchEvent(event);
        return event;
      };
      // Not operated yet: the desk scrolls.
      expect(wheel({ deltaY: 100 }).defaultPrevented).toBe(false);
      pointer('pointerdown', 300, 200);
      pointer('pointerup', 300, 200);
      expect(wheel({ deltaY: 100 }).defaultPrevented).toBe(true);
      wheel({ deltaY: 3, deltaMode: 1 });
      frames.forEach((fn) => fn());
      expect(socket.of('wheel')).toEqual([{ type: 'wheel', x: 0.5, y: 0.5, dx: 0, dy: 148, modifiers: 0, stream: 1, n: 4 }]);
    });
  });

  describe('operating', () => {
    test('the first press makes the browser the item chosen, and puts the keys in the item\'s field', async () => {
      const socket = watching();
      await drawn(socket);
      // What the browser shows may go to the AI: said by the item and the chip, not under the toolbar.
      expect(root().querySelector('.work-screen-live-hint')).toBeNull();
      expect(root().getAttribute('aria-description')).toContain('can be sent to the AI');
      pointer('pointerdown', 300, 200);
      expect(window.Workbench.chooseBrowser).toHaveBeenCalledWith(1);
      expect(document.activeElement).toBe(keys());
      expect(root().classList.contains('is-operating')).toBe(true);
      expect(root().querySelector('.work-screen-live-end').hidden).toBe(false);
    });

    test('sends nothing while a reply runs, and says why', async () => {
      const socket = watching();
      await drawn(socket);
      replying = true;
      pointer('pointerdown', 300, 200);
      key('keydown', { key: 'Enter', code: 'Enter' });
      expect(inputs(socket)).toHaveLength(0);
      expect(status().textContent).toContain('reply ends');
    });

    test('ends the operation when a reply begins, letting go of what is held', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      replying = true;
      WS.refresh();
      expect(socket.of('operation-end')).toEqual([{ type: 'operation-end', stream: 1 }]);
      expect(root().classList.contains('is-operating')).toBe(false);
      pointer('pointerup', 300, 200);
      expect(socket.of('mouse').map((m) => m.action)).toEqual(['down']);
    });

    test('ends the operation at once when the item is folded, and closes the socket after a while', async () => {
      const socket = watching();
      await drawn(socket);
      clock();
      pointer('pointerdown', 300, 200);
      document.querySelector('.workbench-section').classList.add('is-folded');
      WS.refresh();
      expect(socket.of('operation-end')).toHaveLength(1);
      expect(socket.closed).toBe(false);
      jest.advanceTimersByTime(GRACE_MS);
      expect(socket.closed).toBe(true);
    });

    test('Esc and Stop end the operation, and the focus goes back to the item', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      pointer('pointerup', 300, 200);
      key('keydown', { key: 'Escape', code: 'Escape' });
      expect(socket.of('operation-end')).toHaveLength(1);
      expect(document.activeElement).toBe(root());
      pointer('pointerdown', 300, 200);
      root().querySelector('.work-screen-live-end').click();
      expect(socket.of('operation-end')).toHaveLength(2);
    });

    test('sends the server\'s keys down and up, and keeps them from the page\'s shortcuts', async () => {
      const socket = watching();
      await drawn(socket);
      const page = jest.fn();
      document.body.addEventListener('keydown', page);
      keys().focus();
      const down = key('keydown', { key: 'Enter', code: 'Enter' });
      key('keyup', { key: 'Enter', code: 'Enter' });
      key('keydown', { key: 'Tab', code: 'Tab', shiftKey: true });
      expect(down.defaultPrevented).toBe(true);
      expect(page).not.toHaveBeenCalled();
      expect(socket.of('key')).toEqual([
        { type: 'key', action: 'down', key: 'Enter', modifiers: 0, stream: 1, n: 4 },
        { type: 'key', action: 'up', key: 'Enter', modifiers: 0, stream: 1, n: 4 },
        { type: 'key', action: 'down', key: 'Tab', modifiers: 8, stream: 1, n: 4 }
      ]);
      document.body.removeEventListener('keydown', page);
    });

    test('sends Command or Ctrl with A, Z and Y as the edit shortcuts, with Ctrl', async () => {
      const socket = watching();
      await drawn(socket);
      key('keydown', { key: 'a', code: 'KeyA', metaKey: true });
      key('keydown', { key: 'z', code: 'KeyZ', ctrlKey: true });
      key('keydown', { key: 'z', code: 'KeyZ', metaKey: true, shiftKey: true });
      key('keydown', { key: 'y', code: 'KeyY', ctrlKey: true });
      // A letter alone is typed, as text.
      key('keydown', { key: 'b', code: 'KeyB' });
      expect(socket.of('key').map((m) => [m.key, m.modifiers])).toEqual([['a', 2], ['z', 2], ['y', 2], ['y', 2]]);
    });

    test('sends typed text, and text composed by an input method only once it is committed, once', async () => {
      const socket = watching();
      await drawn(socket);
      typed('input', { inputType: 'insertText', data: 'a', isComposing: false });
      typed('compositionstart', { data: '' });
      key('keydown', { key: 'Process', code: 'KeyN', keyCode: 229, isComposing: true });
      // Enter and Esc while composing are the input method's.
      key('keydown', { key: 'Enter', code: 'Enter', isComposing: true });
      key('keydown', { key: 'Escape', code: 'Escape', isComposing: true });
      typed('input', { inputType: 'insertCompositionText', data: 'にほんご', isComposing: true });
      expect(socket.of('text')).toEqual([{ type: 'text', text: 'a', stream: 1, n: 4 }]);
      expect(socket.of('key')).toHaveLength(0);
      expect(socket.of('operation-end')).toHaveLength(0);
      typed('compositionend', { data: '日本語' });
      typed('input', { inputType: 'insertText', data: '日本語', isComposing: false });
      expect(socket.of('text').map((m) => m.text)).toEqual(['a', '日本語']);
      expect(keys().value).toBe('');
    });

    test('pastes the text of the paste itself, never reading the clipboard', async () => {
      const socket = watching();
      await drawn(socket);
      const readText = jest.fn(() => Promise.resolve('other'));
      const read = jest.fn(() => Promise.resolve([]));
      Object.defineProperty(navigator, 'clipboard', { configurable: true, value: { readText, read } });
      const event = typed('paste', { clipboardData: { getData: (type) => (type === 'text/plain' ? 'line one\r\nline two' : '') } });
      expect(event.defaultPrevented).toBe(true);
      expect(socket.of('text')).toEqual([{ type: 'text', text: 'line one\nline two', stream: 1, n: 4 }]);
      expect(readText).not.toHaveBeenCalled();
      expect(read).not.toHaveBeenCalled();
      delete navigator.clipboard;
    });

    test('says so, and sends nothing, for text too long to type at once', async () => {
      const socket = watching();
      await drawn(socket);
      typed('paste', { clipboardData: { getData: () => 'x'.repeat(2001) } });
      expect(socket.of('text')).toHaveLength(0);
      expect(status().textContent).toContain('too long');
    });

    test('shows the server\'s refusals and notices in the item', async () => {
      const socket = watching();
      await drawn(socket);
      socket.receive({ type: 'operation', state: 'refused', reason: 'busy', stream: 1 });
      expect(status().textContent).toContain('AI is using the browser');
      socket.receive({ type: 'notice', reason: 'new_window', stream: 1 });
      expect(status().textContent).toContain('new window');
      socket.receive({ type: 'notice', reason: 'download_denied', stream: 1 });
      expect(status().textContent).toContain('Downloads');
      socket.receive({ type: 'notice', reason: 'file_chooser', stream: 1 });
      expect(status().textContent).toContain('file');
      // Of an older stream: not shown.
      socket.receive({ type: 'notice', reason: 'blocked', stream: 0 });
      expect(status().textContent).not.toContain('blank page');
    });

    test('an operation the server ended is ended here, and why is said unless the user ended it', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      socket.receive({ type: 'operation', state: 'active', stream: 1 });
      socket.receive({ type: 'operation', state: 'ended', reason: 'replying', stream: 1 });
      expect(root().classList.contains('is-operating')).toBe(false);
      expect(status().textContent).toContain('reply ends');
      expect(socket.of('operation-end')).toHaveLength(0);
    });

    test('the end of an operation the user ended does not end the next one started meanwhile', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      pointer('pointerup', 300, 200);
      key('keydown', { key: 'Escape', code: 'Escape' });
      pointer('pointerdown', 300, 200);
      socket.receive({ type: 'operation', state: 'ended', reason: 'user', stream: 1 });
      expect(root().classList.contains('is-operating')).toBe(true);
      pointer('pointerup', 300, 200);
      expect(socket.of('mouse').map((m) => m.action)).toEqual(['down', 'up', 'down', 'up']);
      // No notice: the status says the browser is operated.
      expect(status().textContent).toBe('Operating (Esc to stop)');
    });

    const dialog = () => root().querySelector('.work-screen-live-dialog');
    const dialogInput = () => dialog().querySelector('.work-screen-live-dialog-input');
    const dialogButtons = () => [...dialog().querySelectorAll('.work-screen-live-dialog-buttons button')];
    const shownButtons = () => dialogButtons().filter((b) => !b.hidden).map((b) => b.textContent);

    test('shows a dialog\'s kind and text as text, answers Cancel on request, and sends nothing while it is open', async () => {
      const socket = watching();
      await drawn(socket);
      socket.receive({ type: 'dialog', state: 'open', id: 7, kind: 'confirm', text: '<b>Leave?</b>', stream: 1 });
      expect(dialog().hidden).toBe(false);
      expect(dialog().querySelector('.work-screen-live-dialog-text').textContent).toBe('<b>Leave?</b>');
      // Not an alert: the alert styles take the frame off the field and the buttons.
      expect(dialog().className).not.toMatch(/alert/);
      // Its box is the one of the question the app asks there.
      const css = require('fs').readFileSync(path.join(__dirname, '../../docker/services/ruby/public/css/monadic.css'), 'utf8');
      const box = css.match(/\.work-screen-live-dialog,\s*\.work-screen-live-ask \{([^}]*)\}/);
      expect(box && box[1]).toMatch(/display: flex;[^}]*border: 1px solid[^}]*background:/);
      expect(dialog().querySelector('b')).toBeNull();
      pointer('pointerdown', 300, 200);
      expect(socket.of('mouse')).toHaveLength(0);
      dialogButtons()[1].click();
      expect(socket.of('dialog-answer')).toEqual([{ type: 'dialog-answer', stream: 1, id: 7, accept: false, text: '' }]);
      socket.receive({ type: 'dialog', state: 'closed', stream: 1 });
      expect(dialog().hidden).toBe(true);
    });

    test('shows who opened the dialog apart from its text, and answers only a dialog the server numbered', async () => {
      const socket = watching();
      await drawn(socket);
      const origin = () => dialog().querySelector('.work-screen-live-dialog-origin');
      socket.receive({ type: 'dialog', state: 'open', id: 3, kind: 'prompt', text: 'Password?', origin: '<b>example.com</b>', stream: 1 });
      expect(origin().hidden).toBe(false);
      expect(origin().textContent).toBe('<b>example.com</b>');
      expect(origin().querySelector('b')).toBeNull();
      dialogButtons()[1].click();
      socket.receive({ type: 'dialog', state: 'closed', stream: 1 });
      socket.receive({ type: 'dialog', state: 'open', kind: 'confirm', text: 'Sure?', stream: 1 });
      expect(origin().hidden).toBe(true);
      dialogButtons()[0].click();
      expect(socket.of('dialog-answer').map((m) => m.id)).toEqual([3]);
    });

    test('offers the answers each kind of dialog takes', async () => {
      const socket = watching();
      await drawn(socket);
      const kinds = {};
      ['alert', 'confirm', 'prompt', 'beforeunload'].forEach((kind) => {
        socket.receive({ type: 'dialog', state: 'open', id: 7, kind: kind, text: 'Q', stream: 1 });
        kinds[kind] = { buttons: shownButtons(), input: !dialogInput().hidden };
        socket.receive({ type: 'dialog', state: 'closed', stream: 1 });
      });
      expect(kinds).toEqual({
        alert: { buttons: ['OK'], input: false },
        confirm: { buttons: ['OK', 'Cancel'], input: false },
        prompt: { buttons: ['OK', 'Cancel'], input: true },
        beforeunload: { buttons: ['Leave', 'Stay'], input: false }
      });
    });

    test('answers a prompt with the text typed, by OK or Enter, and keeps the operation', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      pointer('pointerup', 300, 200);
      socket.receive({ type: 'dialog', state: 'open', id: 7, kind: 'prompt', text: 'Name?', stream: 1 });
      dialogInput().focus();
      dialogInput().value = 'Ada';
      dialogButtons()[0].focus();
      dialogButtons()[0].click();
      dialogInput().focus();
      dialogInput().dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
      expect(socket.of('dialog-answer')).toEqual([
        { type: 'dialog-answer', stream: 1, id: 7, accept: true, text: 'Ada' },
        { type: 'dialog-answer', stream: 1, id: 7, accept: true, text: 'Ada' }
      ]);
      expect(socket.of('operation-end')).toHaveLength(0);
      expect(document.activeElement).toBe(keys());
    });

    test('sends no text with OK on a confirm, or with Cancel on a prompt', async () => {
      const socket = watching();
      await drawn(socket);
      socket.receive({ type: 'dialog', state: 'open', id: 7, kind: 'prompt', text: 'Name?', stream: 1 });
      dialogInput().value = 'Ada';
      dialogInput().dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
      socket.receive({ type: 'dialog', state: 'closed', stream: 1 });
      socket.receive({ type: 'dialog', state: 'open', id: 7, kind: 'confirm', text: 'Sure?', stream: 1 });
      dialogButtons()[0].click();
      expect(socket.of('dialog-answer').map((m) => [m.accept, m.text])).toEqual([[false, ''], [true, '']]);
    });

    test('ends the operation when the focus leaves the dialog for the rest of the page', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      pointer('pointerup', 300, 200);
      socket.receive({ type: 'dialog', state: 'open', id: 7, kind: 'prompt', text: 'Name?', stream: 1 });
      dialogInput().focus();
      expect(socket.of('operation-end')).toHaveLength(0);
      const outside = document.createElement('button');
      document.body.appendChild(outside);
      outside.focus();
      expect(socket.of('operation-end')).toEqual([{ type: 'operation-end', stream: 1 }]);
      outside.remove();
    });
  });
  describe('the toolbar', () => {
    test('Back and Forward follow what the server says, and are off while a reply runs or nothing is drawn', async () => {
      const socket = watching();
      expect(navButton('back').disabled).toBe(true);
      socket.receive({ type: 'history', stream: 1, back: true, forward: false });
      // No frame drawn yet.
      expect(navButton('back').disabled).toBe(true);
      await drawn(socket);
      expect(navButton('back').disabled).toBe(false);
      expect(navButton('forward').disabled).toBe(true);
      socket.receive({ type: 'history', stream: 9, back: false, forward: true });
      expect(navButton('forward').disabled).toBe(true);
      replying = true;
      WS.refresh();
      expect(navButton('back').disabled).toBe(true);
      replying = false;
      WS.refresh();
      expect(navButton('back').disabled).toBe(false);
      socket.receive({ type: 'state', state: 'ended', reason: 'browser_closed', browser: 1, stream: 1 });
      expect(navButton('back').disabled).toBe(true);
    });

    test('a step is sent on the frame drawn and starts the operation as a click does, never as pointer input', async () => {
      const socket = watching();
      await drawn(socket, { n: 6 });
      socket.receive({ type: 'history', stream: 1, back: true, forward: true });
      navButton('back').click();
      expect(socket.of('history')).toEqual([{ type: 'history', direction: 'back', stream: 1, n: 6 }]);
      expect(window.Workbench.chooseBrowser).toHaveBeenCalledWith(1);
      expect(root().classList.contains('is-operating')).toBe(true);
      expect(socket.of('mouse')).toHaveLength(0);
      replying = true;
      navButton('forward').click();
      expect(socket.of('history')).toHaveLength(1);
    });

    test('the toolbar is left out of choosing the item by touch', () => {
      const bar = root().querySelector('.work-screen-live-bar');
      expect(bar.getAttribute('role')).toBe('toolbar');
      expect(navButton('back').getAttribute('aria-label')).toBe('Back');
      expect(navButton('forward').getAttribute('aria-label')).toBe('Forward');
    });

    test('the spinner shows while the main frame loads, and goes when it stops, the stream ends or after a while', async () => {
      const socket = watching();
      await drawn(socket);
      expect(spinner().hidden).toBe(true);
      expect(spinner().getAttribute('role')).toBe('status');
      expect(spinner().textContent).toBe('Loading the page…');
      socket.receive({ type: 'loading', stream: 1, loading: true });
      expect(spinner().hidden).toBe(false);
      socket.receive({ type: 'loading', stream: 1, loading: false });
      expect(spinner().hidden).toBe(true);
      socket.receive({ type: 'loading', stream: 7, loading: true });
      expect(spinner().hidden).toBe(true);
      socket.receive({ type: 'loading', stream: 1, loading: true });
      socket.receive({ type: 'state', state: 'ended', reason: 'browser_closed', browser: 1, stream: 1 });
      expect(spinner().hidden).toBe(true);
      const again = watching(2);
      await drawn(again, { streamNo: 2 });
      clock();
      again.receive({ type: 'loading', stream: 2, loading: true });
      jest.advanceTimersByTime(20000);
      expect(spinner().hidden).toBe(true);
    });

    test('the spinner shows while the stream waits for its first frame', async () => {
      const socket = watching();
      expect(spinner().hidden).toBe(false);
      await drawn(socket);
      expect(spinner().hidden).toBe(true);
    });

    test('the spinner shows as soon as an address is opened in the browser drawn, and goes if it did not open there', async () => {
      const socket = watching();
      await drawn(socket);
      const field = root().querySelector('.work-screen-live-address');
      field.value = 'https://example.com/';
      field.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
      expect(spinner().hidden).toBe(false);
      expect(urlButton().disabled).toBe(false);
      WS.onOpenUrlDone();
      expect(spinner().hidden).toBe(true);
    });
  });

  describe('an application the browser runs', () => {
    const path = 'conversations/c/auto_forge/Timer/index.html';
    const bar = () => root().querySelector('.work-screen-live-app');
    const button = (action) => bar().querySelector(`[data-app="${action}"]`);
    const field = () => root().querySelector('.work-screen-live-address');
    const asks = () => window.safeWsSend.mock.calls.map(([message]) => message).filter((m) => m.message === 'WORKBENCH_APP');
    const running = (shown, name = 'Timer', at = path) => ({ name: name, path: at, shown: shown });
    // The browser shows something else: a stream of its own, told of first.
    const live = (socket, stream, app) => {
      socket.receive({ type: 'state', state: 'live', browser: 1, stream: stream, shown: 10 + stream, app: app });
    };
    const address = (socket, stream, url) => socket.receive({ type: 'address', stream: stream, url: url });
    const image = () => root().querySelector('.work-screen-image');

    test('has its name and its buttons where the address is, and gives the address back with the page', async () => {
      const socket = watching();
      await drawn(socket);
      expect(bar().hidden).toBe(true);
      live(socket, 2, running(true));
      expect(bar().hidden).toBe(false);
      expect(bar().textContent).toContain('Timer');
      expect(bar().textContent).toContain('No network');
      expect([field().hidden, navButton('back').hidden, button('front').hidden, button('close').hidden]).toEqual([true, true, true, false]);

      live(socket, 3, running(false));
      address(socket, 3, 'https://example.com/');
      expect([field().hidden, button('front').hidden, button('close').hidden]).toEqual([false, false, true]);
      expect(button('front').getAttribute('aria-label')).toContain('Timer');
      expect(field().value).toBe('https://example.com/');
      live(socket, 4, undefined);
      expect(bar().hidden).toBe(true);
    });

    test('leaves the room to its name while it is operated: the status is read out, Stop says it, and a notice is shown', async () => {
      const socket = watching();
      await drawn(socket);
      live(socket, 2, running(true));
      await drawn(socket, { n: 20, streamNo: 2 });
      const end = root().querySelector('.work-screen-live-end');
      pointer('pointerdown', 300, 200);
      expect([status().textContent, end.title]).toEqual(['Operating (Esc to stop)', 'Operating (Esc to stop)']);
      expect(status().classList.contains('is-read-out')).toBe(true);
      pointer('pointerup', 300, 200);
      replying = true;
      pointer('pointerdown', 300, 200);
      expect(status().textContent).toContain('reply ends');
      expect(status().classList.contains('is-read-out')).toBe(false);
    });

    test('is never named over a picture of the page, nor the page over one of it, though its address comes late or not at all', async () => {
      const socket = watching();
      await drawn(socket);
      expect(image().hidden).toBe(false);
      live(socket, 2, running(true));
      expect([bar().classList.contains('is-shown'), image().hidden]).toEqual([true, true]);
      image().hidden = false;
      live(socket, 3, running(false));
      expect([bar().classList.contains('is-shown'), image().hidden]).toEqual([false, true]);
      // Loaded again: the same one, whose picture waits as it was.
      live(socket, 4, running(true));
      image().hidden = false;
      live(socket, 5, running(true));
      expect(image().hidden).toBe(false);
    });

    test('says that there is a newer version of the one shown, and loads it when asked', async () => {
      const socket = watching();
      await drawn(socket);
      const band = () => root().querySelector('.work-screen-live-newer');
      const newer = (stream, on) => socket.receive({ type: 'newer', stream: stream, newer: on });
      live(socket, 2, running(true));
      expect(band().hidden).toBe(true);
      newer(1, true);
      expect(band().hidden).toBe(true);
      newer(2, true);
      expect(band().hidden).toBe(false);
      expect(band().textContent).toContain('There is a new version');
      newer(2, false);
      expect(band().hidden).toBe(true);

      newer(2, true);
      band().querySelector('button').click();
      expect(asks()).toEqual([{ message: 'WORKBENCH_APP', action: 'reload', path: path, shown: 12, request: expect.any(Number) }]);
      expect(band().querySelector('button').disabled).toBe(true);
      live(socket, 3, running(true));
      expect(band().hidden).toBe(true);
      WS.onAppDone(asks()[0].request);

      newer(3, true);
      replying = true;
      WS.refresh();
      expect(band().querySelector('button').disabled).toBe(true);
      live(socket, 4, running(false));
      expect(band().hidden).toBe(true);
    });

    test('is asked about one request at a time, on what is shown, and not while a reply runs', async () => {
      const socket = watching();
      await drawn(socket);
      live(socket, 2, running(true));
      button('reload').click();
      expect(spinner().hidden).toBe(false);
      expect(button('close').disabled).toBe(true);
      button('close').click();
      const first = asks()[0].request;
      expect(asks()).toEqual([{ message: 'WORKBENCH_APP', action: 'reload', path: path, shown: 12, request: first }]);

      expect(WS.onAppDone(first - 1)).toBe(false);
      expect(button('close').disabled).toBe(true);
      expect(WS.onAppDone(first)).toBe(true);
      expect(button('close').disabled).toBe(false);
      expect(WS.onAppDone(first)).toBe(false);

      button('page').click();
      WS.onAppDone(first + 1);
      live(socket, 3, running(false));
      button('front').click();
      expect(asks().slice(1).map((m) => [m.action, m.shown])).toEqual([['page', 12], ['front', 13]]);
      WS.onAppDone(first + 2);
      expect(button('front').disabled).toBe(false);
      replying = true;
      WS.refresh();
      expect(button('front').disabled).toBe(true);
    });

    test('leaves the address to be typed when there is no page behind it', async () => {
      const socket = watching();
      await drawn(socket);
      live(socket, 2, running(true));
      button('page').click();
      live(socket, 3, running(false));
      address(socket, 3, '');
      expect(document.activeElement).toBe(field());
    });
  });

  describe('an address opened before the browser is drawn', () => {
    // The Browser button with no browser on the desk: the server is asked
    // to open the page kept.
    const reopen = () => {
      const desk = deskBrowser;
      deskBrowser = null;
      WS.openBrowser();
      deskBrowser = desk;
    };

    const card = () => document.querySelector('.work-screen-new-browser');
    const cardNote = () => card().querySelector('.work-screen-live-empty').textContent;
    const cardSpinner = () => card().querySelector('.work-screen-live-loading');

    test('the browser\'s item shows at once at the top of the desk, waiting, until the first frame is drawn (a moment at the least)', async () => {
      reopen();
      expect(card().hidden).toBe(false);
      expect(cardSpinner().hidden).toBe(false);
      expect(cardNote()).toBe('Opening the page in the browser…');
      expect(card().querySelector('.work-screen-new-frame').getAttribute('role')).toBe('status');
      // The Browser button stays as it is; pressed again, the item waiting is the one.
      expect(urlButton().disabled).toBe(false);
      expect(urlButton().querySelector('i').className).toBe('fa-solid fa-globe');
      window.safeWsSend.mockClear();
      WS.openBrowser();
      expect(window.safeWsSend).not.toHaveBeenCalled();
      expect(document.activeElement).toBe(card().querySelector('.work-screen-live-address'));
      // The browser comes on the desk: its own item takes the place.
      const socket = watching();
      expect(card().hidden).toBe(true);
      await drawn(socket);
      await new Promise((resolve) => setTimeout(resolve, 350));
      expect(card().hidden).toBe(true);
    });

    test('is made as a browser item, and the desk is not empty while it is there', () => {
      const view = document.getElementById('workbench-view');
      view.insertAdjacentHTML('afterbegin',
        '<div class="workbench-place-body" data-place="desk"><div class="workbench-place-none">Drop a file here</div></div>');
      const desk = view.querySelector('.workbench-place-body');
      deskBrowser = null;
      WS.onNoKeptPage();
      expect(desk.firstChild).toBe(card());
      expect(desk.querySelector(':scope > .work-screen-new-browser:not([hidden])')).toBe(card());
      // Its head as a browser item's: its name first (nothing to fold yet), "You", ×.
      const bar = card().querySelector(':scope > .workbench-section-bar');
      expect(Array.from(bar.children).map((n) => n.className)).toEqual(['workbench-section-head',
        'workbench-item-tag is-current is-by-user', 'workbench-section-moves']);
      expect(bar.querySelector('.workbench-fold')).toBeNull();
      expect(bar.querySelector('.workbench-section-head').textContent).toBe('Browser');
      expect(bar.querySelector('.workbench-item-tag').textContent).toBe('You');
      expect(bar.querySelector('.workbench-item-away').className).toBe('btn btn-sm btn-icon sfp-row-menu workbench-item-away');
      expect(card().classList.contains('is-focus')).toBe(true);
      // Its toolbar: Back and Forward (off), the address bar, the spinner's place.
      const tools = card().querySelector('.work-screen-live-bar');
      const navs = tools.querySelectorAll('.work-screen-live-nav');
      expect(Array.from(navs).map((b) => [b.dataset.direction, b.disabled])).toEqual([['back', true], ['forward', true]]);
      const field = tools.querySelector('.work-screen-live-address');
      expect(field.value).toBe('');
      expect(field.placeholder).toBe('Type an address');
      expect(tools.querySelector('.work-screen-live-loading').hidden).toBe(true);
      // The page's frame, saying what to do.
      const frame = card().querySelector('.work-screen-live-frame');
      expect(frame.classList.contains('workbench-sizable')).toBe(true);
      expect(frame.querySelector('.work-screen-live-empty').textContent).toBe('Type an address and press Enter to open it.');
      card().querySelector('.workbench-item-away').click();
      expect(card().hidden).toBe(true);
      expect(desk.querySelector(':scope > .work-screen-new-browser:not([hidden])')).toBeNull();
      deskBrowser = 1;
    });

    test('leaves nothing on the desk that hides its note once the item is gone', () => {
      const view = document.getElementById('workbench-view');
      view.insertAdjacentHTML('afterbegin',
        '<div class="workbench-place-body" data-place="desk"><div class="workbench-place-none">Drop a file here</div></div>');
      const desk = view.querySelector('.workbench-place-body');
      deskBrowser = null;
      WS.onNoKeptPage();
      // The desk is drawn again without it, and then it is closed.
      const item = card();
      item.remove();
      item.querySelector('.workbench-item-away').click();
      expect(item.hidden).toBe(true);
      expect(desk.className).toBe('workbench-place-body');
      expect(desk.querySelector('.work-screen-new-browser')).toBeNull();
      deskBrowser = 1;
    });

    test('hides the note of an empty desk only while the item is on it, in the Browser tab', () => {
      const css = require('fs').readFileSync(require('path').join(__dirname,
        '../../docker/services/ruby/public/css/monadic.css'), 'utf8');
      expect(css).toContain('.workbench-place-body:has(> .work-screen-new-browser:not([hidden]):not(.is-away)) > .workbench-place-none');
      // Another tab in front: the item waits away, and the desk keeps its note.
      window.Workbench.shownArea = () => 'files';
      deskBrowser = null;
      WS.onNoKeptPage();
      expect(card().classList.contains('is-away')).toBe(true);
      window.Workbench.shownArea = () => 'browser';
      WS.refresh();
      expect(card().classList.contains('is-away')).toBe(false);
      expect(css).not.toMatch(/has-new-browser/);
    });

    test('never offers an address from before: not from an earlier opening, nor from another chat', () => {
      const field = () => card().querySelector('.work-screen-live-address');
      const press = (value) => {
        field().value = value;
        field().dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
      };
      let chat = 'c_x';
      window.Workbench.chatId = () => chat;
      WS.refresh();
      deskBrowser = null;
      WS.onNoKeptPage();
      press('other.example');
      // What the user typed stays while it opens, and when it failed.
      expect(field().value).toBe('https://other.example');
      WS.onOpenUrlDone('The page could not be opened in the work screen.');
      expect(field().value).toBe('https://other.example');
      // The Browser button again: the item waits with no address in it.
      WS.openBrowser();
      expect(card().hidden).toBe(false);
      expect(field().value).toBe('');
      // Another chat: the item that waited goes, with nothing of it kept.
      press('third.example');
      chat = 'c_y';
      WS.refresh();
      expect(card().hidden).toBe(true);
      expect(field().value).toBe('');
      deskBrowser = 1;
    });

    test('says there why the page did not open, or that it took too long, ready for another address', () => {
      clock();
      reopen();
      jest.advanceTimersByTime(400);
      WS.onOpenUrlDone('The page could not be opened in the work screen.');
      expect(card().hidden).toBe(false);
      expect(cardSpinner().hidden).toBe(true);
      expect(cardNote()).toBe('The page could not be opened in the work screen.');
      expect(document.activeElement).toBe(card().querySelector('.work-screen-live-address'));
      reopen();
      expect(cardSpinner().hidden).toBe(false);
      jest.advanceTimersByTime(60000);
      expect(cardSpinner().hidden).toBe(true);
      expect(cardNote()).toBe('The page could not be opened in the work screen.');
      // A PDF put as a file: the wait ends with nothing to say.
      reopen();
      WS.onOpenUrlDone(null);
      jest.advanceTimersByTime(400);
      expect(card().hidden).toBe(true);
    });
  });

  describe('the scrollbar', () => {
    const bar = () => root().querySelector('.work-screen-scrollbar');
    const thumb = () => root().querySelector('.work-screen-scrollbar-thumb');
    const frameOf = () => root().querySelector('.work-screen-live-frame');
    function on(target, type, y, extra = {}) {
      const event = new MouseEvent(type, Object.assign({ bubbles: true, cancelable: true, clientX: 495, clientY: y, button: 0 }, extra));
      Object.defineProperty(event, 'pointerId', { value: 9 });
      target.dispatchEvent(event);
    }
    // A page of 3000 px with a viewport of 500, scrolled to top; the image
    // drawn 400 x 300 at (100, 50), the pointer over it.
    async function scrolling(top = 0) {
      const socket = watching();
      await drawn(socket);
      socket.receive({ type: 'scroll', stream: 1, top: top, height: 3000, view: 500 });
      frameOf().dispatchEvent(new MouseEvent('pointerenter'));
      return socket;
    }

    test('measures the thumb from the page\'s numbers', () => {
      expect(WS.thumbOf({ height: 3000, view: 500 }, 0, 300)).toEqual({ size: 50, at: 0 });
      expect(WS.thumbOf({ height: 3000, view: 500 }, 2500, 300)).toEqual({ size: 50, at: 250 });
      expect(WS.thumbOf({ height: 100000, view: 500 }, 0, 300).size).toBe(24);
    });

    test('shows over the image\'s right edge while the pointer is there and the page scrolls, and hides otherwise', async () => {
      const socket = await scrolling(1250);
      expect(bar().hidden).toBe(false);
      // Inside the image's right edge, clear of the frame's corner.
      expect(bar().style.left).toBe('490px');
      expect(bar().style.top).toBe('50px');
      expect(bar().style.height).toBe('284px');
      const size = 284 * 500 / 3000;
      expect(parseFloat(thumb().style.height)).toBeCloseTo(size, 5);
      expect(parseFloat(thumb().style.top)).toBeCloseTo((284 - size) / 2, 5);
      frameOf().dispatchEvent(new MouseEvent('pointerleave'));
      expect(bar().hidden).toBe(true);
      frameOf().dispatchEvent(new MouseEvent('pointerenter'));
      socket.receive({ type: 'scroll', stream: 1, top: 0, height: 500, view: 500 });
      expect(bar().hidden).toBe(true);
      socket.receive({ type: 'scroll', stream: 1, top: 0, height: 3000, view: 500 });
      expect(bar().hidden).toBe(false);
      socket.receive({ type: 'scroll', stream: 1, top: 'x', height: 0, view: 500 });
      expect(bar().hidden).toBe(false);
      socket.receive({ type: 'state', state: 'ended', reason: 'browser_closed', browser: 1, stream: 1 });
      expect(bar().hidden).toBe(true);
    });

    test('dragging the thumb scrolls the page by wheel inputs on the frame drawn, and starts the operation', async () => {
      const socket = await scrolling(0);
      const free = 284 - 284 * 500 / 3000;
      on(thumb(), 'pointerdown', 100);
      expect(socket.of('wheel')).toHaveLength(0);
      on(thumb(), 'pointermove', 100 + free / 10);
      frames.shift()();
      on(thumb(), 'pointermove', 100 + free / 5);
      on(thumb(), 'pointerup', 100 + free / 5);
      expect(socket.of('wheel')).toEqual([
        { type: 'wheel', x: 0.995, y: 0.5, dx: 0, dy: 250, modifiers: 0, stream: 1, n: 4 },
        { type: 'wheel', x: 0.995, y: 0.5, dx: 0, dy: 250, modifiers: 0, stream: 1, n: 4 }
      ]);
      expect(root().classList.contains('is-operating')).toBe(true);
      expect(window.Workbench.chooseBrowser).toHaveBeenCalledWith(1);
      expect(socket.of('mouse')).toHaveLength(0);
    });

    test('a press on the track scrolls a page\'s worth toward it', async () => {
      const socket = await scrolling(1250);
      thumb().getBoundingClientRect = () => ({ top: 168, bottom: 215, left: 490, right: 500, width: 10, height: 47 });
      on(bar(), 'pointerdown', 300);
      on(bar(), 'pointerdown', 60);
      expect(socket.of('wheel').map((m) => m.dy)).toEqual([450, -450]);
    });

    test('sends nothing while a reply runs, and hides', async () => {
      const socket = await scrolling(0);
      replying = true;
      WS.refresh();
      expect(bar().hidden).toBe(true);
      on(thumb(), 'pointerdown', 100);
      on(thumb(), 'pointermove', 140);
      frames.forEach((fn) => fn());
      on(thumb(), 'pointerup', 140);
      on(bar(), 'pointerdown', 300);
      expect(socket.of('wheel')).toHaveLength(0);
    });
  });

  describe('composing text with an input method', () => {
    test('the field goes where the browser was pressed, shows the text while it is composed, and hides again', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      pointer('pointerup', 300, 200);
      expect(keys().style.left).toBe('300px');
      expect(keys().style.top).toBe('200px');
      expect(keys().classList.contains('is-composing')).toBe(false);
      keys().dispatchEvent(new Event('compositionstart'));
      expect(keys().classList.contains('is-composing')).toBe(true);
      keys().value = 'にほん';
      keys().dispatchEvent(new Event('compositionupdate'));
      expect(keys().style.width).toBe('80px');
      expect(inputs(socket).filter((m) => m.type === 'text')).toHaveLength(0);
      typed('compositionend', { data: '日本' });
      expect(keys().classList.contains('is-composing')).toBe(false);
      expect(keys().style.width).toBe('');
      expect(keys().value).toBe('');
      expect(socket.of('text').map((m) => m.text)).toEqual(['日本']);
    });

    test('a composition left by the operation ending hides the field', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      keys().dispatchEvent(new Event('compositionstart'));
      keys().dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, isComposing: true }));
      expect(keys().classList.contains('is-composing')).toBe(true);
      replying = true;
      WS.refresh();
      expect(keys().classList.contains('is-composing')).toBe(false);
    });
  });
  describe('hovering, the pointer\'s shape and what says the browser can be operated', () => {
    const chip = () => root().querySelector('.work-screen-live-chip');
    const frameOf = () => root().querySelector('.work-screen-live-frame');
    const hovers = (socket) => socket.of('mouse').filter((m) => m.action === 'move' && m.buttons === 0);
    async function operatingNow() {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      pointer('pointerup', 300, 200);
      return socket;
    }

    test('sends moves with no button only while operated, the newest once a frame', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointermove', 150, 100);
      expect(frames).toHaveLength(0);
      pointer('pointerdown', 300, 200);
      pointer('pointerup', 300, 200);
      pointer('pointermove', 150, 100);
      pointer('pointermove', 200, 125);
      expect(frames).toHaveLength(1);
      frames.shift()();
      expect(hovers(socket)).toEqual([{ type: 'mouse', action: 'move', x: 0.25, y: 0.25, clicks: 1, modifiers: 0, buttons: 0,
        stream: 1, n: 4 }]);
      // Esc ends it: hovering sends nothing more.
      key('keydown', { key: 'Escape' });
      pointer('pointermove', 150, 100);
      frames.forEach((fn) => fn());
      expect(hovers(socket)).toHaveLength(1);
    });

    test('sends no hover while folded with the socket kept, or while a reply runs', async () => {
      const socket = await operatingNow();
      replying = true;
      WS.refresh();
      pointer('pointermove', 150, 100);
      frames.forEach((fn) => fn());
      replying = false;
      clock();
      document.querySelector('.workbench-section').classList.add('is-folded');
      WS.refresh();
      pointer('pointermove', 150, 100);
      frames.forEach((fn) => fn());
      expect(hovers(socket)).toHaveLength(0);
      expect(socket.closed).toBe(false);
    });

    test('takes the pointer\'s shape the server read while operated, and lets it go when the operation ends', async () => {
      const socket = await operatingNow();
      socket.receive({ type: 'cursor', stream: 1, cursor: 'pointer' });
      expect(image().style.cursor).toBe('pointer');
      socket.receive({ type: 'cursor', stream: 1, cursor: 'url(x), auto' });
      expect(image().style.cursor).toBe('pointer');
      socket.receive({ type: 'cursor', stream: 9, cursor: 'text' });
      expect(image().style.cursor).toBe('pointer');
      key('keydown', { key: 'Escape' });
      expect(image().style.cursor).toBe('');
      socket.receive({ type: 'cursor', stream: 1, cursor: 'text' });
      expect(image().style.cursor).toBe('');
    });

    test('says a click operates it over the picture while not operated, and that it is operated while it is', async () => {
      const socket = watching();
      expect(chip().textContent).toBe('Click to operate');
      frameOf().dispatchEvent(new MouseEvent('pointerenter'));
      expect(chip().hidden).toBe(true);
      await drawn(socket);
      expect(chip().hidden).toBe(false);
      expect(frameOf().title).toContain('can be sent to the AI');
      frameOf().dispatchEvent(new MouseEvent('pointerleave'));
      expect(frameOf().hasAttribute('title')).toBe(false);
      expect(chip().hidden).toBe(true);
      frameOf().dispatchEvent(new MouseEvent('pointerenter'));
      pointer('pointerdown', 300, 200);
      expect(chip().hidden).toBe(true);
      expect(status().textContent).toBe('Operating (Esc to stop)');
      key('keydown', { key: 'Escape' });
      expect(chip().hidden).toBe(false);
      expect(status().textContent).toBe('');
      replying = true;
      WS.refresh();
      expect(chip().hidden).toBe(true);
    });

    test('Back and Forward are small square buttons named for what they do', () => {
      ['back', 'forward'].forEach((direction) => {
        expect(navButton(direction).classList.contains('btn-icon')).toBe(true);
        expect(navButton(direction).textContent).toBe('');
        expect(navButton(direction).title).toBe(direction === 'back' ? 'Back' : 'Forward');
      });
    });
  });
  describe('the address bar and the Browser button', () => {
    const address = () => root().querySelector('.work-screen-live-address');
    const sentToChat = (name) => window.safeWsSend.mock.calls.map((c) => c[0]).filter((m) => m.message === name);
    const enter = (field, value) => {
      field.value = value;
      field.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
    };

    test('shows the address the server says, not over what the user is typing', async () => {
      const socket = watching();
      await drawn(socket);
      socket.receive({ type: 'address', stream: 1, url: 'https://example.com/a?q=1' });
      expect(address().value).toBe('https://example.com/a?q=1');
      socket.receive({ type: 'address', stream: 9, url: 'https://other.example/' });
      expect(address().value).toBe('https://example.com/a?q=1');
      address().focus();
      address().value = 'https://typ';
      socket.receive({ type: 'address', stream: 1, url: 'https://example.com/b' });
      expect(address().value).toBe('https://typ');
      address().dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
      expect(address().value).toBe('https://example.com/b');
    });

    test('Enter opens a web address by the path any address takes, and refuses anything else here', async () => {
      const socket = watching();
      await drawn(socket);
      enter(address(), 'javascript:alert(1)');
      enter(address(), 'nodot');
      expect(sentToChat('WORKBENCH_OPEN_URL')).toHaveLength(0);
      expect(status().textContent).toBe('Type a web address, such as example.com.');
      enter(address(), ' https://example.com/x ');
      expect(sentToChat('WORKBENCH_OPEN_URL')).toEqual([{ message: 'WORKBENCH_OPEN_URL', url: 'https://example.com/x' }]);
      expect(spinner().hidden).toBe(false);
      // Nothing typed goes to the browser itself.
      expect(inputs(socket)).toHaveLength(0);
    });

    test('puts https:// before an address typed without a scheme, keeps http(s) as typed, and refuses the rest', async () => {
      const socket = watching();
      await drawn(socket);
      const opened = (typed) => {
        window.safeWsSend.mockClear();
        enter(address(), typed);
        const sent = sentToChat('WORKBENCH_OPEN_URL');
        return sent.length ? sent[0].url : null;
      };
      expect(opened('yohasebe.com')).toBe('https://yohasebe.com');
      expect(opened('example.com/path?q=1')).toBe('https://example.com/path?q=1');
      expect(opened('sub.example.co.jp:8443/a#b')).toBe('https://sub.example.co.jp:8443/a#b');
      expect(opened('localhost:3000/app')).toBe('https://localhost:3000/app');
      expect(opened('localhost')).toBe('https://localhost');
      expect(opened('127.0.0.1')).toBe('https://127.0.0.1');
      expect(opened('http://example.com/')).toBe('http://example.com/');
      ['', '   ', 'nodot', 'two words.com', 'ftp://example.com/', 'file:///etc/passwd', 'javascript:alert(1)',
        'mailto:a@example.com', 'data:text/html,x', 'HTTPS://Example.com/', 'example..com', '.com', `${'a'.repeat(2000)}.com`].forEach((typed) => {
        expect(opened(typed)).toBeNull();
      });
    });

    test('is off while a reply runs', async () => {
      const socket = watching();
      await drawn(socket);
      replying = true;
      WS.refresh();
      expect(address().disabled).toBe(true);
      enter(address(), 'https://example.com/');
      expect(sentToChat('WORKBENCH_OPEN_URL')).toHaveLength(0);
    });

    test('the Browser button chooses the browser on the desk, its address bar ready', () => {
      watching();
      WS.openBrowser();
      expect(window.Workbench.chooseBrowser).toHaveBeenCalledWith(1);
      expect(document.activeElement).toBe(address());
      expect(sentToChat('WORKBENCH_BROWSER')).toHaveLength(0);
    });

    test('with no browser, asks the server to open the page kept; with none kept, shows an empty address bar until one opens', () => {
      deskBrowser = null;
      WS.openBrowser();
      expect(sentToChat('WORKBENCH_BROWSER')).toEqual([{ message: 'WORKBENCH_BROWSER' }]);
      expect(urlButton().disabled).toBe(false);
      WS.onNoKeptPage();
      expect(document.querySelector('.work-screen-new-browser .work-screen-live-loading').hidden).toBe(true);
      const bar = document.querySelector('.work-screen-new-browser');
      expect(bar.hidden).toBe(false);
      // An item as the browser's: its name and ×, the address bar in the
      // toolbar, and what to do in place of the page.
      expect(bar.classList.contains('workbench-section')).toBe(true);
      expect(bar.querySelector('.workbench-section-head').textContent).toBe('Browser');
      expect(bar.querySelector('.workbench-item-away').getAttribute('aria-label')).toBe('Close the browser');
      expect(bar.querySelector('.work-screen-live-empty').textContent).toBe('Type an address and press Enter to open it.');
      const field = bar.querySelector('.work-screen-live-bar .work-screen-live-address');
      expect(document.activeElement).toBe(field);
      expect(field.value).toBe('');
      enter(field, 'nodot');
      expect(bar.querySelector('.work-screen-live-status').textContent).toBe('Type a web address, such as example.com.');
      enter(field, 'example.com');
      expect(sentToChat('WORKBENCH_OPEN_URL')).toEqual([{ message: 'WORKBENCH_OPEN_URL', url: 'https://example.com' }]);
      deskBrowser = 1;
      WS.refresh();
      expect(bar.hidden).toBe(true);
    });
  });
});

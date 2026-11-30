/**
 * @jest-environment jsdom
 */
// The chat's browser in its item on the desk: the page holds a socket only
// while the item can be seen, draws only frames of the stream it shows, and
// says when each is drawn. The user operates it in place: pointer positions
// as fractions of the image as drawn, keys and committed text through a
// hidden field, pasted text from the paste only; a reply, Esc or the item
// going out of sight ends the operation.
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
  mouse: ['stream', 'n', 'action', 'x', 'y', 'clicks', 'modifiers'],
  wheel: ['stream', 'n', 'x', 'y', 'dx', 'dy', 'modifiers'],
  key: ['stream', 'n', 'action', 'key', 'modifiers'],
  text: ['stream', 'n', 'text'],
  'operation-end': ['stream'],
  'dialog-close': ['stream']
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
    require(js('monadic/cookie-utils.js'));
    LC = require(js('monadic/layout-controller.js'));
    WS = require(js('monadic/work-screen.js'));
    // The workbench puts the browser's view in its item.
    document.querySelector('.workbench-body').appendChild(WS.view(1));
    LC.apply();
  });

  afterEach(() => {
    delete window.Workbench;
    listeners.splice(0).forEach(([target, type, fn, options]) => target.removeEventListener(type, fn, options));
    document.addEventListener = realAdd;
    window.addEventListener = realWindowAdd;
  });

  const root = () => document.querySelector('.work-screen-live');
  const image = () => root().querySelector('img.work-screen-image');
  const note = () => root().querySelector('.work-screen-live-empty');
  const keys = () => root().querySelector('input.work-screen-keys');
  const status = () => root().querySelector('.work-screen-live-status');
  const inputs = (socket) => socket.sent.filter((m) => FIELDS[m.type] && m.type !== 'operation-end' && m.type !== 'dialog-close');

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

    test('closes the socket while the item is folded, and subscribes afresh once it is open again', async () => {
      const socket = watching();
      await drawn(socket);
      const section = document.querySelector('.workbench-section');
      section.classList.add('is-folded');
      WS.refresh();
      expect(socket.closed).toBe(true);
      expect(image().hidden).toBe(true);
      section.classList.remove('is-folded');
      WS.refresh();
      expect(asked).toBe(2);
      WS.onPass('d'.repeat(32));
      const again = FakeSocket.all[1];
      again.open();
      expect(again.of('subscribe')).toEqual([{ type: 'subscribe', browser: 1 }]);
      again.receive({ type: 'state', state: 'live', browser: 1, stream: 2 });
      // Nothing is sent before the first frame is drawn.
      sized(400, 300);
      pointer('pointerdown', 300, 200);
      expect(inputs(again)).toHaveLength(0);
    });

    test('closes the socket while an earlier turn is shown in place of the desk', () => {
      const socket = watching();
      turnShown = 'm-1';
      WS.refresh();
      expect(socket.closed).toBe(true);
    });

    test('closes the socket when the browser leaves the desk', () => {
      const socket = watching();
      deskBrowser = null;
      WS.refresh();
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

    test('clears the image and closes the socket when the pane is left', async () => {
      const socket = watching();
      await drawn(socket);
      LC.setPane('settings');
      expect(socket.closed).toBe(true);
      expect(image().hidden).toBe(true);
    });

    test('closes the socket when the window is hidden', () => {
      const socket = watching();
      Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => 'hidden' });
      document.dispatchEvent(new Event('visibilitychange'));
      expect(socket.closed).toBe(true);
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
      expect(sent[0]).toEqual({ type: 'mouse', action: 'down', x: 0, y: 0, clicks: 1, modifiers: 0, stream: 1, n: 9 });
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
      expect(root().querySelector('.work-screen-live-hint').hidden).toBe(false);
      pointer('pointerdown', 300, 200);
      expect(window.Workbench.chooseBrowser).toHaveBeenCalledWith(1);
      expect(document.activeElement).toBe(keys());
      expect(root().classList.contains('is-operating')).toBe(true);
      expect(root().querySelector('.work-screen-live-end').hidden).toBe(false);
      // Said once: what the browser shows may go to the AI.
      expect(root().querySelector('.work-screen-live-hint').hidden).toBe(true);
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

    test('ends the operation and closes the socket when the item is folded', async () => {
      const socket = watching();
      await drawn(socket);
      pointer('pointerdown', 300, 200);
      document.querySelector('.workbench-section').classList.add('is-folded');
      WS.refresh();
      expect(socket.of('operation-end')).toHaveLength(1);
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
      expect(status().textContent).toBe('');
    });

    test('shows a dialog\'s kind and text as text, closes it on request, and sends nothing while it is open', async () => {
      const socket = watching();
      await drawn(socket);
      socket.receive({ type: 'dialog', state: 'open', kind: 'confirm', text: '<b>Leave?</b>', stream: 1 });
      const dialog = root().querySelector('.work-screen-live-dialog');
      expect(dialog.hidden).toBe(false);
      expect(dialog.querySelector('.work-screen-live-dialog-text').textContent).toBe('<b>Leave?</b>');
      expect(dialog.querySelector('b')).toBeNull();
      pointer('pointerdown', 300, 200);
      expect(socket.of('mouse')).toHaveLength(0);
      dialog.querySelector('button').click();
      expect(socket.of('dialog-close')).toEqual([{ type: 'dialog-close', stream: 1 }]);
      socket.receive({ type: 'dialog', state: 'closed', stream: 1 });
      expect(dialog.hidden).toBe(true);
    });
  });
});

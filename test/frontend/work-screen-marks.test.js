/**
 * @jest-environment jsdom
 */
// Marking the chat's browser on the work screen: Point freezes the frame
// drawn (the server holds its own copy), marks are rectangles drawn over the
// image, and only their numbers go with the next message. Point is shown but
// disabled before a frame is drawn, while the page loads and while a reply
// runs.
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

describe('marking the browser on the work screen', () => {
  let LC;
  let WS;
  let replying;
  let takesImages;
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
    global.WebSocket = FakeSocket;
    global.Image = FakeImage;
    window.requestAnimationFrame = () => 0;
    window.cancelAnimationFrame = () => {};
    Object.defineProperty(window, 'innerWidth', { configurable: true, writable: true, value: 1280 });
    Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => 'visible' });
    try { window.localStorage.clear(); } catch (_) { /* none */ }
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
    replying = false;
    takesImages = true;
    window.Workbench = {
      shownBrowser: () => 1,
      locked: () => replying,
      turnShown: () => null,
      takesImages: () => takesImages,
      chooseBrowser: jest.fn(),
      onChanged: jest.fn(),
      registerMarks: jest.fn(),
      marksChanged: jest.fn()
    };
    window.safeWsSend = jest.fn();
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/saved-settings.js'));
    require(js('monadic/workbench-pointer.js'));
    LC = require(js('monadic/layout-controller.js'));
    WS = require(js('monadic/work-screen.js'));
    document.querySelector('.workbench-body').appendChild(WS.view(1));
    LC.apply();
  });

  afterEach(() => {
    delete window.Workbench;
    delete window.WorkbenchPointer;
    listeners.splice(0).forEach(([target, type, fn, options]) => target.removeEventListener(type, fn, options));
    document.addEventListener = realAdd;
    window.addEventListener = realWindowAdd;
  });

  const root = () => document.querySelector('.work-screen-live');
  const image = () => root().querySelector('img.work-screen-image');
  const point = () => root().querySelector('.workbench-pointer-point');
  const backToLive = () => root().querySelector('.work-screen-live-resume');
  const surface = () => root().querySelector('.work-screen-mark-surface');
  const layer = () => root().querySelector('.workbench-pointer-layer');
  const marksShown = () => root().querySelectorAll('.workbench-pointer[data-mark]:not([data-mark="draft"])');

  // The number of the newest freeze the page asked for.
  const asked = (socket) => (socket.of('freeze').pop() || {}).ask;

  function watching(streamNo = 1, more = {}) {
    LC.setPane('work');
    WS.onPass('a'.repeat(32));
    const socket = FakeSocket.all[FakeSocket.all.length - 1];
    socket.open();
    socket.receive({ type: 'state', state: 'live', browser: 1, stream: streamNo, ...more });
    return socket;
  }

  // A frame drawn: the image 800 x 600 shown 400 x 300 at (100, 50).
  async function drawn(socket, { n = 4, streamNo = 1, browser = 1 } = {}) {
    socket.receive({ type: 'frame', browser: browser, stream: streamNo, n: n, data: 'QUJD' });
    FakeImage.pending[FakeImage.pending.length - 1].finish();
    await flush();
    const img = image();
    Object.defineProperty(img, 'naturalWidth', { configurable: true, value: 800 });
    Object.defineProperty(img, 'naturalHeight', { configurable: true, value: 600 });
    Object.defineProperty(img, 'clientWidth', { configurable: true, value: 400 });
    Object.defineProperty(img, 'clientHeight', { configurable: true, value: 300 });
    img.getBoundingClientRect = () => ({ left: 100, top: 50, width: 400, height: 300, right: 500, bottom: 350 });
  }

  // A drag over the marks' layer from (x1, y1) to (x2, y2), fractions of it.
  function drag(x1, y1, x2, y2) {
    const l = layer();
    l.getBoundingClientRect = () => ({ left: 0, top: 0, width: 100, height: 100, right: 100, bottom: 100 });
    l.setPointerCapture = () => {};
    const fire = (type, x, y) => {
      const event = new MouseEvent(type, { bubbles: true, cancelable: true, clientX: x * 100, clientY: y * 100, button: 0 });
      Object.defineProperty(event, 'pointerId', { value: 3 });
      l.dispatchEvent(event);
    };
    fire('pointerdown', x1, y1);
    fire('pointermove', x2, y2);
    fire('pointerup', x2, y2);
  }

  async function frozenWithMark(socket) {
    await drawn(socket);
    point().click();
    socket.receive({ type: 'freeze', state: 'frozen', stream: 1, n: 4, ask: asked(socket) });
    drag(0.1, 0.2, 0.4, 0.6);
  }

  describe('when Point can be used', () => {
    test('is shown but disabled before a first frame is drawn, and usable once one is', async () => {
      const socket = watching();
      expect(point()).not.toBeNull();
      expect(point().closest('.workbench-pointer-controls').hidden).toBe(false);
      expect(point().disabled).toBe(true);
      expect(point().title).toBe('Marks can be made once the browser shows the page.');
      await drawn(socket);
      expect(point().disabled).toBe(false);
    });

    test('is disabled while the page loads', async () => {
      const socket = watching();
      await drawn(socket);
      socket.receive({ type: 'loading', stream: 1, loading: true });
      expect(point().disabled).toBe(true);
      expect(point().title).toBe('Marks can be made once the page has loaded.');
      socket.receive({ type: 'loading', stream: 1, loading: false });
      expect(point().disabled).toBe(false);
    });

    test('is disabled while a reply runs', async () => {
      const socket = watching();
      await drawn(socket);
      replying = true;
      WS.refresh();
      expect(point().disabled).toBe(true);
      expect(point().title).toBe('The work screen can be changed when the reply ends.');
      expect(socket.of('freeze')).toEqual([]);
    });

    test('is disabled, with why, while the browser shows a page on a local or private network', async () => {
      const socket = watching();
      await drawn(socket);
      socket.receive({ type: 'local', stream: 1, local: true });
      expect(point().disabled).toBe(true);
      expect(point().title).toBe('Pages on a local or private network are not sent to the AI, so they cannot be marked.');
      socket.receive({ type: 'local', stream: 1, local: false });
      expect(point().disabled).toBe(false);
    });

    test('goes back to live when the frozen page turns out to be on a local or private network', async () => {
      const socket = watching();
      await drawn(socket);
      point().click();
      socket.receive({ type: 'local', stream: 1, local: true });
      expect(root().classList.contains('is-frozen')).toBe(false);
      expect(socket.of('resume')).toEqual([{ type: 'resume', stream: 1 }]);
    });

    test('offers rectangles and ellipses, and an ellipse goes as one', async () => {
      await drawn(watching());
      expect(Array.from(root().querySelectorAll('.workbench-pointer-look-shape')).map((b) => b.dataset.shape)).toEqual(['rect', 'ellipse']);
      const socket = FakeSocket.all[FakeSocket.all.length - 1];
      root().querySelector('.workbench-pointer-look-shape[data-shape="ellipse"]').click();
      point().click();
      socket.receive({ type: 'freeze', state: 'frozen', stream: 1, n: 4, ask: asked(socket) });
      drag(0.1, 0.2, 0.4, 0.6);
      expect(WS.marksNow().data.marks[0].shape).toBe('ellipse');
    });
  });

  describe('the components of an application under the marks', () => {
    const APP = { app: { shown: true, name: 'Timer' } };
    const names = () => Array.from(root().querySelectorAll('.work-screen-mark-name')).map((n) => Array.from(n.lastElementChild.children).map((c) => c.textContent));
    const frozenWith = (socket, ask, still = 'U1RJTEw=') =>
      socket.receive({ type: 'freeze', state: 'frozen', stream: 1, n: 4, ask: ask, still: still, components: true });
    const decoded = () => { FakeImage.pending[FakeImage.pending.length - 1].finish(); return flush(); };

    async function frozenApp(socket) {
      await drawn(socket);
      point().click();
      frozenWith(socket, asked(socket));
      await decoded();
    }
    const told = (n, ...marks) => ({ type: 'components', stream: 1, ask: asked(FakeSocket.all[FakeSocket.all.length - 1]), n: n, digest: 'd'.repeat(32), marks: marks });
    const START = { items: [{ kind: 'button', text: 'Start', disabled: false }], more: 0 };

    test('are asked for once the still is drawn, listed in full below the picture, and named with the message', async () => {
      const socket = watching(1, APP);
      await frozenApp(socket);
      expect(image().src).toContain('U1RJTEw=');
      drag(0.1, 0.2, 0.4, 0.6);
      const question = socket.of('components').pop();
      expect(question).toMatchObject({ ask: asked(socket), marks: [expect.anything()] });
      expect(WS.marksNow().data).not.toHaveProperty('components');
      const long = 'x'.repeat(80);
      socket.receive(told(question.n, { items: [{ kind: 'button', text: '<b>Start</b>', disabled: true }, { kind: 'text', text: long, disabled: false }], more: 3 }));
      expect(names()).toEqual([['Button "<b>Start</b>" (disabled)', `Text "${long}"`, 'and 3 more']]);
      expect(root().querySelector('.workbench-sizable').contains(root().querySelector('.work-screen-mark-names'))).toBe(false);
      expect(WS.marksNow().data).toMatchObject({ components: 'd'.repeat(32), marks: question.marks });
    });

    test('of several marks are listed with the numbers of the marks, those with none left out', async () => {
      const socket = watching(1, APP);
      await frozenApp(socket);
      drag(0.1, 0.1, 0.2, 0.2);
      point().click();
      drag(0.3, 0.3, 0.4, 0.4);
      point().click();
      drag(0.6, 0.6, 0.8, 0.8);
      socket.receive(told(socket.of('components').pop().n, START, { items: [], more: 0 }, START));
      expect(Array.from(root().querySelectorAll('.work-screen-mark-number')).map((n) => n.textContent)).toEqual(['1', '3']);
    });

    test('of an answer to marks that changed since are neither shown nor sent', async () => {
      const socket = watching(1, APP);
      await frozenApp(socket);
      drag(0.1, 0.2, 0.4, 0.6);
      const first = socket.of('components').pop();
      socket.receive(told(first.n, START));
      root().querySelector('.workbench-pointer-look-shape[data-shape="ellipse"]').click();
      expect(names()).toEqual([]);
      socket.receive(told(first.n, START));
      expect(names()).toEqual([]);
      expect(WS.marksNow().data).not.toHaveProperty('components');
    });

    test('lie on the still of the newest freeze only, when the same frame is frozen again', async () => {
      const socket = watching(1, APP);
      await drawn(socket);
      point().click();
      const first = asked(socket);
      expect(surface().hidden).toBe(true);
      backToLive().click();
      point().click();
      expect(asked(socket)).not.toBe(first);
      const pending = FakeImage.pending.length;
      frozenWith(socket, first, 'T0xE');
      expect(FakeImage.pending.length).toBe(pending);
      socket.receive({ type: 'freeze', state: 'refused', reason: 'no_frame', stream: 1, ask: first });
      expect(backToLive().hidden).toBe(false);
      frozenWith(socket, asked(socket), 'TkVX');
      expect(surface().hidden).toBe(true);
      await decoded();
      expect(surface().hidden).toBe(false);
      expect(image().src).toContain('TkVX');
    });

    test('are not drawn when a reply begins, or the user goes back to live, while the still is decoded', async () => {
      const socket = watching(1, APP);
      await drawn(socket);
      for (const end of [() => backToLive().click(), () => { replying = true; WS.refresh(); }]) {
        point().click();
        frozenWith(socket, asked(socket));
        end();
        await decoded();
        expect(surface().hidden).toBe(true);
        expect(image().src).not.toContain('U1RJTEw=');
      }
    });

    test('stay while the list below the picture is read, and go once both are out of sight', async () => {
      const seen = [];
      global.IntersectionObserver = class {
        constructor(told) { this.told = told; seen.push(this); }
        observe(node) { this.nodes = (this.nodes || []).concat(node); }
      };
      try {
        const body = document.querySelector('.workbench-body');
        window.Workbench.shownBrowser = () => 2;
        body.replaceChildren(WS.view(2));
        const observer = seen[seen.length - 1];
        const frame = root().querySelector('.work-screen-live-frame');
        const list = root().querySelector('.work-screen-mark-names');
        expect(observer.nodes).toEqual([frame, list]);
        const sight = (...entries) => observer.told(entries.map(([target, isIntersecting]) => ({ target, isIntersecting })));
        sight([frame, true], [list, false]);
        LC.setPane('work');
        WS.onPass('a'.repeat(32));
        const socket = FakeSocket.all[FakeSocket.all.length - 1];
        socket.open();
        socket.receive({ type: 'state', state: 'live', browser: 2, stream: 1, ...APP });
        await drawn(socket, { browser: 2 });
        point().click();
        frozenWith(socket, asked(socket));
        await decoded();
        drag(0.1, 0.2, 0.4, 0.6);
        socket.receive(told(socket.of('components').pop().n, START));
        jest.useFakeTimers();
        sight([list, true]);
        sight([frame, false]);
        jest.advanceTimersByTime(60000);
        expect(WS.marksNow().data).toHaveProperty('components');
        sight([list, false]);
        jest.advanceTimersByTime(60000);
        expect(WS.marksNow()).toBeNull();
      } finally {
        jest.useRealTimers();
        delete global.IntersectionObserver;
      }
    });

    test('are not asked for on a page that is no application', async () => {
      const socket = watching();
      await frozenWithMark(socket);
      expect(socket.of('components')).toEqual([]);
      expect(WS.marksNow().data).not.toHaveProperty('components');
    });
  });

  describe('freezing', () => {
    test('Point freezes the frame drawn: the server is told its stream and number only', async () => {
      const socket = watching();
      await drawn(socket);
      point().click();
      expect(socket.of('freeze')).toEqual([{ type: 'freeze', stream: 1, n: 4, ask: expect.any(Number) }]);
      expect(root().classList.contains('is-frozen')).toBe(true);
      expect(surface().hidden).toBe(false);
      expect(backToLive().hidden).toBe(false);
    });

    test('draws no frame while frozen, and only acknowledges one on its way', async () => {
      const socket = watching();
      await drawn(socket);
      point().click();
      const pending = FakeImage.pending.length;
      socket.receive({ type: 'frame', browser: 1, stream: 1, n: 5, data: 'REVG' });
      expect(FakeImage.pending.length).toBe(pending);
      expect(socket.of('frame-consumed').pop()).toEqual({ type: 'frame-consumed', stream: 1, n: 5 });
    });

    test('acknowledges a frame that finished decoding after Point froze the view, without drawing it', async () => {
      const socket = watching();
      await drawn(socket);
      socket.receive({ type: 'frame', browser: 1, stream: 1, n: 5, data: 'REVG' });
      const decoding = FakeImage.pending[FakeImage.pending.length - 1];
      point().click();
      decoding.finish();
      await flush();
      expect(socket.of('frame-consumed').pop()).toEqual({ type: 'frame-consumed', stream: 1, n: 5 });
      expect(image().src).toBe('data:image/jpeg;base64,QUJD');
      expect(image().hidden).toBe(false);
    });

    test('takes no input on the frozen frame', async () => {
      const socket = watching();
      await drawn(socket);
      point().click();
      const event = new MouseEvent('pointerdown', { bubbles: true, cancelable: true, clientX: 200, clientY: 100, button: 0 });
      Object.defineProperty(event, 'pointerId', { value: 7 });
      image().dispatchEvent(event);
      expect(socket.of('mouse')).toEqual([]);
    });

    test('Back to live tells the server and drops the marks', async () => {
      const socket = watching();
      await frozenWithMark(socket);
      expect(marksShown().length).toBe(1);
      backToLive().click();
      expect(socket.of('resume')).toEqual([{ type: 'resume', stream: 1 }]);
      expect(marksShown().length).toBe(0);
      expect(root().classList.contains('is-frozen')).toBe(false);
      expect(WS.marksNow()).toBeNull();
    });

    test('Point ended with no mark goes back to live', async () => {
      const socket = watching();
      await drawn(socket);
      point().click();
      point().click();
      expect(socket.of('resume')).toEqual([{ type: 'resume', stream: 1 }]);
      expect(root().classList.contains('is-frozen')).toBe(false);
    });

    test('a refusal or a frame let go by the server goes back to live', async () => {
      const socket = watching();
      await drawn(socket);
      point().click();
      socket.receive({ type: 'freeze', state: 'refused', reason: 'no_frame', stream: 1, ask: asked(socket) });
      expect(root().classList.contains('is-frozen')).toBe(false);
      await frozenWithMark(socket);
      socket.receive({ type: 'freeze', state: 'resumed', stream: 1, ask: asked(socket) });
      expect(marksShown().length).toBe(0);
      expect(WS.marksNow()).toBeNull();
    });

    test('a reply that begins goes back to live', async () => {
      const socket = watching();
      await frozenWithMark(socket);
      replying = true;
      WS.refresh();
      expect(root().classList.contains('is-frozen')).toBe(false);
      expect(WS.marksNow()).toBeNull();
    });
  });

  describe('holding the Browser tab while marks are not yet sent', () => {
    const pending = () => {
      const call = window.Workbench.registerMarks.mock.calls.find(([area]) => area === 'browser');
      return call[1]();
    };

    test('tells the tabs it holds the Browser tab while a mark is drawn, and no longer once the marks go', async () => {
      const socket = watching();
      expect(pending()).toBe(false);
      await drawn(socket);
      point().click();
      expect(root().classList.contains('is-frozen')).toBe(true);
      expect(pending()).toBe(false);
      point().click();
      await frozenWithMark(socket);
      expect(pending()).toBe(true);
      backToLive().click();
      expect(pending()).toBe(false);
      expect(window.Workbench.marksChanged).toHaveBeenCalled();
    });

    test('lets go of the tab once the marks are sent', async () => {
      const socket = watching();
      await frozenWithMark(socket);
      window.Workbench.marksChanged.mockClear();
      WS.marksNow().sent();
      expect(pending()).toBe(false);
      expect(window.Workbench.marksChanged).toHaveBeenCalled();
    });

    test('holds nothing for a model that takes no images', async () => {
      const socket = watching();
      await frozenWithMark(socket);
      takesImages = false;
      expect(pending()).toBe(false);
    });
  });

  describe('what goes with the message', () => {
    test('nothing before the server holds the frame', async () => {
      const socket = watching();
      await drawn(socket);
      point().click();
      drag(0.1, 0.2, 0.4, 0.6);
      expect(WS.marksNow()).toBeNull();
    });

    test('the frame by its number and the marks as numbers only: never a picture, never text', async () => {
      const socket = watching();
      await frozenWithMark(socket);
      const going = WS.marksNow();
      expect(Object.keys(going.data).sort()).toEqual(['ask', 'browser', 'marks', 'n', 'stream']);
      expect(going.data).toMatchObject({ browser: 1, stream: 1, n: 4, ask: asked(socket) });
      expect(going.data.marks).toHaveLength(1);
      const m = going.data.marks[0];
      expect(Object.keys(m).sort()).toEqual(['color', 'h', 'shape', 'w', 'x', 'y']);
      expect(m.x).toBeCloseTo(0.1);
      expect(m.y).toBeCloseTo(0.2);
      expect(m.w).toBeCloseTo(0.3);
      expect(m.h).toBeCloseTo(0.4);
      ['x', 'y', 'w', 'h'].forEach((k) => expect(typeof m[k]).toBe('number'));
      expect(JSON.stringify(going.data)).not.toMatch(/QUJD|data:image/);
    });

    test('once sent, the view goes back to live without telling the server again', async () => {
      const socket = watching();
      await frozenWithMark(socket);
      WS.marksNow().sent();
      expect(root().classList.contains('is-frozen')).toBe(false);
      expect(socket.of('resume')).toEqual([]);
      socket.receive({ type: 'frame', browser: 1, stream: 1, n: 5, data: 'REVG' });
      FakeImage.pending[FakeImage.pending.length - 1].finish();
      await flush();
      expect(socket.of('frame-consumed').pop()).toEqual({ type: 'frame-consumed', stream: 1, n: 5 });
    });

    test('nothing for a model that takes no images', async () => {
      const socket = watching();
      await frozenWithMark(socket);
      takesImages = false;
      expect(WS.marksNow()).toBeNull();
    });
  });
});

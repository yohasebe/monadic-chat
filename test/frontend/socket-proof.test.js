/**
 * The chat socket proves itself before the page uses it (MonadicWs.prove):
 * a pass asked for over HTTP, sent first, and the server's word awaited.
 */
const path = require('path');

const SOURCE = path.join(__dirname, '../../docker/services/ruby/public/js/monadic/monadic-ws.js');
const PASS = 'ab'.repeat(32);

function load() {
  delete window.MonadicWs;
  delete window.safeWsSend;
  jest.isolateModules(() => { require(SOURCE); });
  return window.MonadicWs;
}

function socket() {
  return {
    readyState: 1,
    sent: [],
    seen: [],
    proven: 0,
    monadicProven: false,
    send(text) { this.sent.push(JSON.parse(text)); },
    close: jest.fn(function () { this.readyState = 3; }),
    onmessage(event) { this.seen.push(event.data); },
    onProven() { this.proven += 1; }
  };
}

const answering = (status, body = '') => jest.fn(async () => ({ ok: status === 200, status, text: async () => body }));
const says = (ws, message) => ws.onmessage({ data: typeof message === 'string' ? message : JSON.stringify(message) });

describe('proving the chat socket', () => {
  beforeAll(() => {
    if (typeof global.WebSocket === 'undefined') global.WebSocket = { CONNECTING: 0, OPEN: 1, CLOSING: 2, CLOSED: 3 };
  });

  afterEach(() => { delete global.fetch; delete window.ws; });

  test('asks for a pass over HTTP and sends it first, alone', async () => {
    const ws = socket();
    global.fetch = answering(200, `${PASS}\n`);
    await load().prove(ws);

    expect(global.fetch).toHaveBeenCalledWith('/socket/pass', expect.objectContaining({ method: 'POST', cache: 'no-store' }));
    expect(ws.sent).toEqual([{ message: 'AUTH', pass: PASS }]);
  });

  test('is not proved, and the page is not started, until the server says so', async () => {
    const ws = socket();
    global.fetch = answering(200, PASS);
    const MonadicWs = load();
    await MonadicWs.prove(ws);

    expect([ws.monadicProven, ws.proven]).toEqual([false, 0]);
    says(ws, { type: 'apps', content: {} });
    says(ws, 'not json');
    says(ws, { type: 'proved' });
    expect([ws.monadicProven, ws.proven, ws.seen]).toEqual([false, 0, []]);

    says(ws, { type: 'proven' });
    expect([ws.monadicProven, ws.proven]).toEqual([true, 1]);
  });

  test('hands messages to the page from then on, and starts it once', async () => {
    const ws = socket();
    global.fetch = answering(200, PASS);
    await load().prove(ws);
    says(ws, { type: 'proven' });
    says(ws, { type: 'apps' });
    says(ws, { type: 'proven' });

    expect(ws.proven).toBe(1);
    expect(ws.seen).toEqual([JSON.stringify({ type: 'apps' }), JSON.stringify({ type: 'proven' })]);
  });

  test('holds what is sent meanwhile as for a connection still opening', async () => {
    const ws = socket();
    global.fetch = answering(200, PASS);
    const MonadicWs = load();
    window.ws = ws;
    await MonadicWs.prove(ws);
    const before = window.safeWsSend({ message: 'CHECK_TOKEN' }, { silentDrop: true });

    expect(before.sent).toBe(false);
    expect(ws.sent.map((message) => message.message)).toEqual(['AUTH']);

    says(ws, { type: 'proven' });
    expect(window.safeWsSend({ message: 'PING' }).sent).toBe(true);
  });

  test.each([401, 403])('is not let in when the server answers the pass with %i: the socket closes and none is opened again', async (status) => {
    const ws = socket();
    global.fetch = answering(status);
    const MonadicWs = load();
    await MonadicWs.prove(ws);

    expect(ws.sent).toEqual([]);
    expect(ws.close).toHaveBeenCalled();
    expect(MonadicWs.notLetIn()).toBe(true);
  });

  test('does not open a connection for something sent after it was not let in', async () => {
    const ws = socket();
    global.fetch = answering(401);
    const MonadicWs = load();
    await MonadicWs.prove(ws);
    window.ws = ws;
    window._wsIsConnecting = false;
    window.connect_websocket = jest.fn(() => socket());
    window.safeWsSend({ message: 'PING' }, { silentDrop: true });

    expect(window.connect_websocket).not.toHaveBeenCalled();
    expect(window.ws).toBe(ws);
  });

  test('opens a connection for something sent on a lost one while it is let in', async () => {
    const ws = socket();
    ws.readyState = 3;
    load();
    window.ws = ws;
    window._wsIsConnecting = false;
    window.connect_websocket = jest.fn(() => socket());
    window.safeWsSend({ message: 'PING' }, { silentDrop: true });

    expect(window.connect_websocket).toHaveBeenCalledTimes(1);
  });

  test.each([
    ['the server is away', jest.fn(async () => { throw new TypeError('failed'); })],
    ['the server fails', answering(500)],
    ['the answer is empty', answering(200, '')]
  ])('closes the socket to try again when %s, and is still let in', async (_name, fetch) => {
    const ws = socket();
    global.fetch = fetch;
    const MonadicWs = load();
    await MonadicWs.prove(ws);

    expect(ws.sent).toEqual([]);
    expect(ws.close).toHaveBeenCalled();
    expect(MonadicWs.notLetIn()).toBe(false);
  });

  test('sends nothing on a socket that closed while the pass was asked for', async () => {
    const ws = socket();
    global.fetch = jest.fn(async () => { ws.readyState = 3; return { ok: true, status: 200, text: async () => PASS }; });
    await load().prove(ws);

    expect(ws.sent).toEqual([]);
    expect(ws.close).not.toHaveBeenCalled();
  });

  test('keeps the page from messages while the pass is asked for, even from the word of the server', async () => {
    const ws = socket();
    let answer;
    global.fetch = jest.fn(() => new Promise((resolve) => { answer = resolve; }));
    const proving = load().prove(ws);
    says(ws, { type: 'apps' });
    says(ws, { type: 'proven' });

    expect([ws.seen, ws.proven, ws.monadicProven]).toEqual([[], 0, false]);

    answer({ ok: true, status: 200, text: async () => PASS });
    await proving;
    expect(ws.proven).toBe(0);
    says(ws, { type: 'proven' });
    expect(ws.proven).toBe(1);
  });

  test('is not let in when the refusal comes after the connection closed', async () => {
    const ws = socket();
    global.fetch = jest.fn(async () => { ws.readyState = 3; return { ok: false, status: 401, text: async () => '' }; });
    const MonadicWs = load();
    await MonadicWs.prove(ws);

    expect(MonadicWs.notLetIn()).toBe(true);
    expect(ws.sent).toEqual([]);
  });

  test('stops asking for a pass when the connection closes', async () => {
    const ws = socket();
    const listeners = {};
    ws.addEventListener = (name, fn) => { listeners[name] = fn; };
    ws.removeEventListener = (name) => { delete listeners[name]; };
    let aborted = false;
    global.fetch = jest.fn((_url, options) => new Promise((_resolve, reject) => {
      options.signal.addEventListener('abort', () => { aborted = true; reject(new Error('aborted')); });
    }));
    const proving = load().prove(ws);
    ws.readyState = 3;
    listeners.close();
    await proving;

    expect(aborted).toBe(true);
    expect(listeners).toEqual({});
    expect(ws.sent).toEqual([]);
  });

  test('closes a connection the server says nothing to after the pass, and leaves a proved one', async () => {
    jest.useFakeTimers();
    try {
      const silent = socket();
      const proved = socket();
      global.fetch = answering(200, PASS);
      const MonadicWs = load();
      await MonadicWs.prove(silent);
      await MonadicWs.prove(proved);
      says(proved, { type: 'proven' });
      jest.advanceTimersByTime(5000);

      expect(silent.close).toHaveBeenCalled();
      expect(proved.close).not.toHaveBeenCalled();
      expect(MonadicWs.notLetIn()).toBe(false);
    } finally {
      jest.useRealTimers();
    }
  });

  test('is usable only open and proved', async () => {
    const MonadicWs = load();

    expect(MonadicWs.usable({ readyState: 1, monadicProven: true })).toBe(true);
    expect(MonadicWs.usable({ readyState: 1, monadicProven: false })).toBe(false);
    expect(MonadicWs.usable({ readyState: 3, monadicProven: true })).toBe(false);
    expect(MonadicWs.usable(null)).toBe(false);
  });

  test('gives up asking for a pass after its limit', async () => {
    jest.useFakeTimers();
    try {
      const ws = socket();
      global.fetch = jest.fn((_url, options) => new Promise((_resolve, reject) => {
        options.signal.addEventListener('abort', () => reject(new Error('aborted')));
      }));
      const MonadicWs = load();
      const proving = MonadicWs.prove(ws);
      jest.advanceTimersByTime(8000);
      await proving;

      expect(ws.close).toHaveBeenCalled();
      expect(MonadicWs.notLetIn()).toBe(false);
    } finally {
      jest.useRealTimers();
    }
  });
});

describe('trying to connect again', () => {
  const HANDLER = path.join(path.dirname(SOURCE), 'ws-reconnect-handler.js');

  beforeEach(() => {
    jest.useFakeTimers();
    window.MonadicWs = { notLetIn: () => false, usable: (ws) => ws.readyState === 1 && ws.monadicProven !== false };
    window.WsAudioConstants = { maxReconnectAttempts: 5, baseReconnectDelay: 1000, slowReconnectDelay: 12000 };
    global.setAlert = jest.fn();
    global.getTranslation = (_key, fallback) => fallback;
    global.stoppedOnPurpose = () => false;
    global.forgetForSession = () => {};
    window.silentReconnectMode = false;
    window._wsReconnectionTimer = null;
    window.connect_websocket = jest.fn(() => ({ readyState: 3 }));
    jest.isolateModules(() => { require(HANDLER); });
  });

  afterEach(() => {
    jest.useRealTimers();
    ['setAlert', 'getTranslation', 'stoppedOnPurpose', 'forgetForSession'].forEach((name) => { delete global[name]; });
  });

  test('counts the tries across the connections it makes, waits longer each time, and after the quick tries goes on at one pace', () => {
    let lost = { readyState: 3 };
    const waits = [];
    for (let i = 0; i < 8; i++) {
      const before = window.connect_websocket.mock.calls.length;
      window.reconnect_websocket(lost);
      let waited = 0;
      while (window.connect_websocket.mock.calls.length === before && waited < 20000) { jest.advanceTimersByTime(100); waited += 100; }
      waits.push(window.connect_websocket.mock.calls.length === before ? null : waited);
      lost = window.ws;
    }

    expect(waits[0]).toBe(0);
    expect(waits.slice(1, 5).every((wait, i, all) => wait > 0 && (i === 0 || wait > all[i - 1]))).toBe(true);
    expect(waits.slice(5)).toEqual([12000, 12000, 12000]);
    expect(window.connect_websocket).toHaveBeenCalledTimes(8);
  });

  test('runs the callback of an open connection only once it is proved', () => {
    const ws = { readyState: 1, monadicProven: false };
    window.ws = ws;
    const callback = jest.fn();
    window.reconnect_websocket(ws, callback);

    expect(callback).not.toHaveBeenCalled();
    ws.monadicProven = true;
    jest.advanceTimersByTime(1000);
    expect(callback).toHaveBeenCalledTimes(1);
    expect(window.connect_websocket).not.toHaveBeenCalled();
  });
});

describe('a page that is not let in', () => {
  const read = (file) => require('fs').readFileSync(path.join(__dirname, '../../docker/services/ruby/public/js/monadic', file), 'utf8');

  test('opens no connection again, by any of the ways one is opened', () => {
    window.MonadicWs = { notLetIn: () => true };
    window.connect_websocket = jest.fn();
    jest.isolateModules(() => { require(path.join(path.dirname(SOURCE), 'ws-reconnect-handler.js')); });
    window.reconnect_websocket({ readyState: 3 }, jest.fn());

    expect(window.connect_websocket).not.toHaveBeenCalled();
    expect(read('ws-visibility-handler.js')).toMatch(/function handleVisibilityChange\(\) \{\s*\/\/[^\n]*\n\s*if \(window\.MonadicWs && typeof window\.MonadicWs\.notLetIn === 'function' && window\.MonadicWs\.notLetIn\(\)\) return;/);
  });
});

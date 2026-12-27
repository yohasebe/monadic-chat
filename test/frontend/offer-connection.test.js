/**
 * @jest-environment jsdom
 */
// How monadic.js hands over a message: the page's connection is window.ws,
// which every reconnection replaces.
const fs = require('fs');
const path = require('path');

const source = fs.readFileSync(path.resolve(__dirname, '../../docker/services/ruby/public/js/monadic.js'), 'utf8');
const start = source.indexOf('      if (!accepted) {\n        reconnect_websocket(');
const end = source.indexOf("'warning');\n      }\n", start) + "'warning');\n      }\n".length;
const handOver = source.slice(start, end);

function run({ accepted, state }) {
  const calls = { sent: [], reconnected: [], alerts: [], draftBack: 0 };
  window.ws = state === null ? null : { readyState: state };
  // eslint-disable-next-line no-new-func
  new Function('accepted', 'ws', 'sendNow', 'reconnect_websocket', 'restoreAfterUnsentMessage', 'draftBack', 'setAlert', 'WebSocket', handOver)(
    accepted, null, (socket) => calls.sent.push(socket), (socket) => calls.reconnected.push(socket),
    () => {}, () => { calls.draftBack += 1; }, (text, kind) => calls.alerts.push(kind), { OPEN: 1 });
  return calls;
}

describe('a message after the page connected again', () => {
  afterEach(() => { delete window.ws; });

  test('the part under test is found', () => {
    expect(start).toBeGreaterThan(-1);
    expect(end).toBeGreaterThan(start);
  });

  test('agreeing to an offer is sent on the present connection', () => {
    const calls = run({ accepted: { id: 'o1' }, state: 1 });
    expect(calls.sent).toEqual([window.ws]);
    expect(calls.alerts).toEqual([]);
  });

  test('agreeing to an offer is not sent, and is said so, while no connection is open', () => {
    [3, null].forEach((state) => {
      const calls = run({ accepted: { id: 'o1' }, state });
      expect(calls.sent).toEqual([]);
      expect(calls.reconnected).toEqual([]);
      expect(calls.draftBack).toBe(1);
      expect(calls.alerts).toEqual(['warning']);
    });
  });

  test('any other message goes to the present connection', () => {
    expect(run({ accepted: null, state: 1 }).reconnected).toEqual([window.ws]);
    expect(source).not.toMatch(/reconnect_websocket\(ws\b/);
  });
});

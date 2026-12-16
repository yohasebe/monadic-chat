// The worker that carries a browser's credential, run on stand-ins for the
// browser's self, fetch, indexedDB and Request.
const fs = require('fs');
const path = require('path');
const { URL } = require('url');
const { TextEncoder, TextDecoder } = require('util');

class Headers {
  constructor(from = {}) {
    this.held = new Map();
    const pairs = from instanceof Headers ? [...from.held] : Object.entries(from);
    pairs.forEach(([name, value]) => this.set(name, value));
  }

  get(name) { return this.held.has(name.toLowerCase()) ? this.held.get(name.toLowerCase()) : null; }
  set(name, value) { this.held.set(name.toLowerCase(), String(value)); }
  delete(name) { this.held.delete(name.toLowerCase()); }
}

class Response {
  constructor(body = '', init = {}) {
    this.body = body;
    this.status = init.status || 200;
    this.headers = new Headers(init.headers || {});
    this.type = 'default';
  }

  async text() { return String(this.body); }

  static error() {
    const response = new Response('', { status: 0 });
    response.type = 'error';
    return response;
  }
}

const SOURCE = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/public/sw.js'), 'utf8');
const ORIGIN = 'http://localhost:4567';
const CREDENTIAL = 'c1'.repeat(32);

class FakeRequest {
  constructor(input, init = {}) {
    const from = input instanceof FakeRequest ? input : { url: String(input) };
    const given = { method: 'GET', mode: 'cors', credentials: 'same-origin', cache: 'default', redirect: 'follow',
      keepalive: false, body: null, signal: null, referrer: 'about:client', referrerPolicy: '', ...from, ...init };
    Object.assign(this, given);
    this.headers = new Headers(given.headers || {});
    this.madeFrom = input instanceof FakeRequest ? input : null;
    this.bodyRead = false;
  }

  async arrayBuffer() {
    this.bodyRead = true;
    return new TextEncoder().encode(String(this.body)).buffer;
  }
}

// As much of IndexedDB as the worker uses: one store of one database.
function fakeIndexedDB(held) {
  const later = (work) => setTimeout(work, 0);
  return {
    open() {
      const opening = {};
      later(() => {
        const db = {
          close() {},
          transaction() {
            const tx = {};
            let pending = 0;
            const done = () => { pending -= 1; if (pending === 0) later(() => tx.oncomplete && tx.oncomplete()); };
            const ask = (work) => {
              const request = {};
              pending += 1;
              later(() => { request.result = work(); if (request.onsuccess) request.onsuccess(); done(); });
              return request;
            };
            tx.objectStore = () => ({
              get: (key) => ask(() => held.get(key)),
              put: (value, key) => ask(() => { held.set(key, value); }),
              delete: (key) => ask(() => { held.delete(key); })
            });
            return tx;
          }
        };
        opening.result = db;
        opening.onsuccess();
      });
      return opening;
    }
  };
}

function worker({ credential = CREDENTIAL, answer } = {}) {
  const held = new Map(credential ? [['credential', credential]] : []);
  const sent = [];
  const listeners = {};
  const self = {
    location: { origin: ORIGIN },
    addEventListener: (name, fn) => { listeners[name] = fn; },
    skipWaiting() {},
    clients: { claim() {} }
  };
  const fetch = async (request) => {
    sent.push(request);
    return answer ? answer(request, held) : new Response('served', { status: 200 });
  };
  // eslint-disable-next-line no-new-func
  new Function('self', 'fetch', 'indexedDB', 'Request', 'Response', 'Headers', 'URL', SOURCE)(
    self, fetch, fakeIndexedDB(held), FakeRequest, Response, Headers, URL
  );
  const ask = async (url, init = {}) => {
    const request = new FakeRequest(url.startsWith('http') ? url : ORIGIN + url, init);
    let answered = null;
    listeners.fetch({ request, respondWith: (promise) => { answered = promise; } });
    return { request, taken: answered !== null, response: answered ? await answered : null };
  };
  return { ask, sent, held };
}

describe('the worker that carries the credential', () => {
  test('adds the credential to a request of its own origin', async () => {
    const { ask, sent } = worker();
    const { response } = await ask('/api/environment');

    expect(response.status).toBe(200);
    expect(sent).toHaveLength(1);
    expect(sent[0].headers.get('authorization')).toBe(`Bearer ${CREDENTIAL}`);
    expect(new URL(sent[0].url).origin).toBe(ORIGIN);
    expect(sent[0].cache).toBe('no-store');
  });

  test.each([
    'https://cdn.jsdelivr.net/npm/some@1/lib.js',
    'http://localhost:8889/api/status',
    'http://127.0.0.1:4567/api/environment',
    'https://localhost:4567/',
    'http://localhost.example.com:4567/'
  ])('leaves a request to %s alone: it is not answered here and gets no credential', async (url) => {
    const { ask, sent } = worker();
    const { taken } = await ask(url, { mode: 'no-cors' });

    expect(taken).toBe(false);
    expect(sent).toHaveLength(0);
  });

  test.each(['/enter', '/sw.js', '/enter/exchange'])('leaves %s, which the server answers without a credential, alone', async (place) => {
    const { ask, sent } = worker();

    expect((await ask(place)).taken).toBe(false);
    expect(sent).toHaveLength(0);
  });

  const READER = 'e5'.repeat(32);

  test.each([`/data/~${READER}/chart.png`, `/data/~${READER}/report%20one.html`, `/data/~${READER}/`, `/data/~${READER}/a/b.html`])(
    'leaves %s, a file read by the reader in its address, alone', async (place) => {
      const { ask, sent } = worker();

      expect((await ask(place, { mode: 'navigate', destination: 'document' })).taken).toBe(false);
      expect((await ask(place, { mode: 'no-cors' })).taken).toBe(false);
      expect(sent).toHaveLength(0);
    }
  );

  test.each([
    '/data/~notes.txt', `/data/~${READER}`, `/data/~${READER.slice(2)}/a`,
    `/data/~${READER.toUpperCase()}/a`, `/api/~${READER}/a`, `/x/data/~${READER}/a`
  ])('carries the credential to %s, which is not such an address', async (place) => {
    const { ask, sent } = worker();
    await ask(place);

    expect(sent[0].headers.get('authorization')).toBe(`Bearer ${CREDENTIAL}`);
  });

  test('says which request opens a page, and lets nothing else say it', async () => {
    const { ask, sent } = worker();
    await ask('/data/report.html', { mode: 'navigate', destination: 'document' });
    await ask('/data/report.html', { mode: 'navigate', destination: 'iframe' });
    await ask('/data/report.html', { mode: 'navigate', destination: 'document', method: 'POST', body: 'a=1' });
    await ask('/data/report.html', { mode: 'no-cors', destination: 'image', headers: { 'Monadic-Opening': 'document' } });
    await ask('/data/report.html', { mode: 'cors', headers: { 'monadic-opening': 'document' } });

    expect(sent.map((request) => request.headers.get('monadic-opening'))).toEqual(['document', null, null, null, null]);
    expect(sent[0].redirect).toBe('manual');
  });

  test.each(['/enter/', '/enter/ticket', '/socket/pass', '/sw.js.map', '/data/enter'])('carries the credential to %s', async (place) => {
    const { ask, sent } = worker();
    await ask(place);

    expect(sent[0].headers.get('authorization')).toBe(`Bearer ${CREDENTIAL}`);
  });

  test.each([['nothing', null], ['something that is no text', 7], ['an empty text', '']])(
    'passes nothing on while it holds %s', async (_name, credential) => {
      const { ask, sent, held } = worker({ credential: null });
      if (credential !== null) held.set('credential', credential);
      const page = await ask('/', { mode: 'navigate' });
      const script = await ask('/js/monadic.bundle.min.js', { mode: 'no-cors' });

      expect(sent).toHaveLength(0);
      expect([page.response.status, script.response.status]).toEqual([401, 401]);
      expect(await page.response.text()).toContain('Open in External Browser');
      expect(await script.response.text()).toBe('');
      expect(page.response.headers.get('cache-control')).toBe('no-store');
    }
  );

  test('sends what the page fetches itself as it is, without reading its body', async () => {
    const { ask, sent } = worker();
    const signal = { aborted: false };
    const { request } = await ask('/attachments', { method: 'POST', mode: 'cors', body: 'a large file', redirect: 'error', keepalive: true, signal });

    expect(sent[0].madeFrom).toBe(request);
    expect(request.bodyRead).toBe(false);
    expect([sent[0].method, sent[0].redirect, sent[0].keepalive, sent[0].signal, sent[0].body]).toEqual(['POST', 'error', true, signal, 'a large file']);
    expect(sent[0].headers.get('authorization')).toBe(`Bearer ${CREDENTIAL}`);
  });

  test('makes what the markup asks for again as a request of this origin only', async () => {
    const { ask, sent } = worker();
    await ask('/data/video.mp4', { mode: 'no-cors', headers: { Range: 'bytes=100-' } });

    expect(sent[0].madeFrom).toBeNull();
    expect([sent[0].mode, sent[0].credentials, sent[0].redirect]).toEqual(['same-origin', 'same-origin', 'follow']);
    expect(sent[0].headers.get('range')).toBe('bytes=100-');
    expect(sent[0].headers.get('authorization')).toBe(`Bearer ${CREDENTIAL}`);
  });

  test('opens a page without following a redirect itself, and sends a form with its body', async () => {
    const { ask, sent } = worker();
    await ask('/', { mode: 'navigate' });
    await ask('/form', { mode: 'navigate', method: 'POST', body: 'a=1' });

    expect([sent[0].mode, sent[0].redirect]).toEqual(['same-origin', 'manual']);
    expect([sent[1].mode, sent[1].method]).toEqual(['same-origin', 'POST']);
    expect(new TextDecoder().decode(sent[1].body)).toBe('a=1');
  });

  const refusedByTheGate = () => new Response('', { status: 401, headers: { 'www-authenticate': 'Bearer' } });

  test('drops a credential the server no longer takes, and says how to come back', async () => {
    const { ask, sent, held } = worker({ answer: refusedByTheGate });
    const { response } = await ask('/', { mode: 'navigate' });

    expect(sent).toHaveLength(1);
    expect(held.has('credential')).toBe(false);
    expect(response.status).toBe(401);
    expect(await response.text()).toContain('Open in External Browser');
  });

  test('keeps a newer credential when a request sent with the one before is refused', async () => {
    const newer = 'd2'.repeat(32);
    const { ask, held } = worker({ answer: (_request, store) => { store.set('credential', newer); return refusedByTheGate(); } });
    await ask('/api/environment');

    expect(held.get('credential')).toBe(newer);
  });

  test('passes on a 401 of the app itself and keeps the credential', async () => {
    const { ask, held } = worker({ answer: () => new Response('no key', { status: 401 }) });
    const { response } = await ask('/api/environment');

    expect([response.status, await response.text()]).toEqual([401, 'no key']);
    expect(held.get('credential')).toBe(CREDENTIAL);
  });

  test('answers with a network error, not with what it holds, when the request fails', async () => {
    const { ask } = worker({ answer: () => { throw new TypeError(`failed with Bearer ${CREDENTIAL}`); } });
    const { response } = await ask('/api/environment');

    expect(response.type).toBe('error');
  });
});

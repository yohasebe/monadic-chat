// Monadic Chat in a browser outside the app.
//
// The server answers only requests that carry a credential (see
// lib/monadic/utils/browser_access.rb). This worker adds the one this
// browser was given to every request of its own origin: pages, scripts,
// styles, images, media, fetches. A request made by the page's markup
// cannot carry a header as it is, so each is made again as a request of
// this origin only. Without a credential nothing is passed on.
//
// One file, no imports, nothing cached.

const DB = 'monadic-access';
const STORE = 'held';
const KEY = 'credential';
// Answered by the server without a credential: the entry page, this file,
// and the exchange of a ticket.
const OPEN = ['/enter', '/sw.js', '/enter/exchange'];
// So is a file of the shared folder read by the reader in its address
// (what a page of the shared folder asks for beside itself), and whatever
// else begins like such an address: the server ends it there.
const READ = /^\/data\/~[0-9a-f]{64}\//;
// Said of the request made in place of a page that is opened, and by
// nothing else: a page of the shared folder is then sent to such an address.
const OPENING = 'Monadic-Opening';

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

function held(mode, work) {
  return new Promise((resolve) => {
    const opening = indexedDB.open(DB, 1);
    opening.onupgradeneeded = () => opening.result.createObjectStore(STORE);
    opening.onerror = () => resolve(null);
    opening.onsuccess = () => {
      const db = opening.result;
      try {
        const tx = db.transaction(STORE, mode);
        const request = work(tx.objectStore(STORE));
        tx.oncomplete = () => { db.close(); resolve(request ? request.result : null); };
        tx.onabort = tx.onerror = () => { db.close(); resolve(null); };
      } catch (_) {
        db.close();
        resolve(null);
      }
    };
  });
}

const credential = () => held('readonly', (store) => store.get(KEY));

// The server no longer knows the credential (the app was started again).
// It is dropped only if it is still the one that was refused: a newer one,
// from entering again meanwhile, stays.
function drop(refused) {
  return held('readwrite', (store) => {
    const reading = store.get(KEY);
    reading.onsuccess = () => { if (reading.result === refused) store.delete(KEY); };
    return null;
  });
}

function refusal(request) {
  const headers = { 'cache-control': 'no-store', 'content-type': 'text/plain; charset=utf-8' };
  if (request.mode !== 'navigate') return new Response('', { status: 401, headers });
  return new Response(
    'Open Monadic Chat in this browser from the Monadic Chat app again (Open in External Browser).',
    { status: 401, headers }
  );
}

// What the page fetches itself (mode same-origin or cors) is sent as it is,
// with the header added: its body is not read here, and its own redirect,
// keepalive and signal stay. What the page's markup asks for (no-cors) and
// a page that is opened (navigate) cannot take the header as they are, so
// each is made again as a request of this origin only.
function outgoing(request, url, headers) {
  if (request.mode === 'same-origin' || request.mode === 'cors') {
    return new Request(request, { headers, cache: 'no-store' });
  }
  return new Request(url.href, {
    method: request.method,
    headers,
    mode: 'same-origin',
    credentials: 'same-origin',
    cache: 'no-store',
    redirect: request.mode === 'navigate' ? 'manual' : 'follow',
    referrer: request.referrer,
    referrerPolicy: request.referrerPolicy,
    signal: request.signal
  });
}

async function carry(request, url) {
  const value = await credential();
  if (typeof value !== 'string' || !value) return refusal(request);

  const headers = new Headers(request.headers);
  headers.set('Authorization', 'Bearer ' + value);
  headers.delete(OPENING);
  if (request.mode === 'navigate' && request.method === 'GET' && request.destination === 'document') {
    headers.set(OPENING, 'document');
  }
  let sending = outgoing(request, url, headers);
  // A form sent by the page's markup: its body goes along.
  if (sending.body === null && request.body !== null) {
    sending = new Request(sending, { body: await request.arrayBuffer() });
  }

  const response = await fetch(sending);
  // The gate's own refusal (it names the scheme): the credential is not
  // good any more. Another 401 is the app's answer and is passed on.
  if (response.status !== 401 || response.headers.get('www-authenticate') !== 'Bearer') return response;
  await drop(value);
  return refusal(request);
}

self.addEventListener('fetch', (event) => {
  const url = new URL(event.request.url);
  if (url.origin !== self.location.origin || OPEN.includes(url.pathname) || READ.test(url.pathname)) return;
  event.respondWith(carry(event.request, url).catch(() => Response.error()));
});

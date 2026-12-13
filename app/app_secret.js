'use strict';

// The value every request to the app's server must carry. The server takes
// requests from this app only: the app makes the value when it starts, hands
// it to the Ruby container (monadic.sh deliver-app-secret), and adds it to
// its own requests and to those of its window. It stays in memory, and never
// goes into a file on the host, a command line, an environment, a log or the
// page.

const crypto = require('crypto');
const { URL } = require('url');

const HOSTS = ['localhost', '127.0.0.1'];
const PORT = '4567';
// What the window's session is asked to report; each URL is checked again.
const HTTP_URL_PATTERNS = HOSTS.map((host) => `http://${host}:${PORT}/*`);
const URL_PATTERNS = HOSTS.flatMap((host) => [`http://${host}:${PORT}/*`, `ws://${host}:${PORT}/*`]);

let value = null;

function current() {
  if (!value) value = crypto.randomBytes(32).toString('hex');
  return value;
}

// Whether a URL is the app's server: scheme, host and port must all match.
// A page on another port of this computer is not the server.
function isServerUrl(raw) {
  try {
    const url = new URL(raw);
    return (url.protocol === 'http:' || url.protocol === 'ws:')
      && HOSTS.includes(url.hostname) && url.port === PORT
      && url.username === '' && url.password === '';
  } catch (_) {
    return false;
  }
}

// Headers of a request to the server, with the value in place of any
// Authorization already there, however it is spelled.
function withSecret(headers = {}) {
  const others = Object.fromEntries(Object.entries(headers).filter(([name]) => name.toLowerCase() !== 'authorization'));
  return { ...others, Authorization: `Bearer ${current()}` };
}

// Options of a fetch this app sends to the server itself. A redirect is an
// error: the value goes to the server's own address and nowhere else.
function request(options = {}) {
  return { ...options, headers: withSecret(options.headers), redirect: 'error' };
}

// Adds the value to the requests a session sends to the server, and to no
// other request. Call once, before the session loads anything. A session
// keeps one onBeforeSendHeaders listener: another one registered on it
// later would replace this one, and the window's requests would be refused.
function attachTo(session) {
  session.webRequest.onBeforeSendHeaders({ urls: URL_PATTERNS }, (details, callback) => {
    const requestHeaders = isServerUrl(details.url) ? withSecret(details.requestHeaders) : details.requestHeaders;
    callback({ requestHeaders });
  });
}

module.exports = { current, isServerUrl, withSecret, request, attachTo, URL_PATTERNS, HTTP_URL_PATTERNS };

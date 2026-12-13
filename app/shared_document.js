'use strict';

// A document the server sandboxes is one from the shared folder that can run
// scripts: a page or a picture written by a tool or by code a model wrote.
// The window's session adds the app's secret to every request to the server,
// whichever document sends it, so such a document is not shown in the app's
// window at all: the window is given nothing in its place, and a page opens in
// the system browser, where it has nothing of the app's.
//
// The server decides which documents these are (the sandbox directive it
// sends with them); nothing is told from the address here. It sends the
// directive with every answer for such a file, a 304 included, and with the
// files of the shared-folder panel too: none of those is a document of this
// window either.

// Whether the server sent a Content-Security-Policy with a sandbox directive.
function sandboxedByServer(responseHeaders = {}) {
  return Object.entries(responseHeaders || {})
    .filter(([name]) => name.toLowerCase() === 'content-security-policy')
    .flatMap(([, values]) => [].concat(values))
    .flatMap((policy) => String(policy).split(/[;,]/))
    .some((directive) => directive.trim().split(/\s+/)[0].toLowerCase() === 'sandbox');
}

// Whether a response is such a document about to be shown in the window, as
// a frame or embedded (details of onHeadersReceived, with the server's own
// headers).
function keptOut(details) {
  return ['mainFrame', 'subFrame', 'object'].includes(details.resourceType) && sandboxedByServer(details.responseHeaders);
}

// What the window is given in place of such a document: a response with
// nothing to show, so the frame stays on what it shows. A cancelled load
// would put an error page there, and the app's page would be gone.
const NOTHING = Object.freeze({ statusLine: 'HTTP/1.1 204 No Content', responseHeaders: {} });

module.exports = { sandboxedByServer, keptOut, NOTHING };

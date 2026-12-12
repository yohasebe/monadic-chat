'use strict';

// Opens the Web UI in the system browser. The server answers a browser only
// after it was let in: the app asks the server for a ticket (with the app's
// secret) and opens the entry page with the ticket after the #, where no
// server and no Referer sees it. The ticket is good once, for a minute.
//
// The address is handed to the system and to nothing else: it is not
// logged, and no command is started with it as an argument.

const TICKET = /^[0-9a-f]{64}$/;
const SERVER = 'http://localhost:4567';

async function entryUrl({ fetch, request }) {
  const response = await fetch(`${SERVER}/enter/ticket`, request({ method: 'POST' }));
  if (!response.ok) throw new Error('the server gave no ticket');
  const ticket = (await response.text()).trim();
  if (!TICKET.test(ticket)) throw new Error('the server gave no ticket');
  return `${SERVER}/enter#${ticket}`;
}

// Resolves to whether the browser was asked to open.
async function open({ fetch, request, openExternal, log = console.error }) {
  try {
    await openExternal(await entryUrl({ fetch, request }));
    return true;
  } catch (_) {
    log('The Web UI could not be opened in the browser');
    return false;
  }
}

module.exports = { open, entryUrl };

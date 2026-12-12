const fs = require('fs');
const path = require('path');
const { open, entryUrl } = require('../../app/browser_entry');
const { URL } = require('url');

const TICKET = 'ab'.repeat(32);
const request = (options) => ({ ...options, headers: { Authorization: 'Bearer of-the-test' }, redirect: 'error' });
const answering = (status, body) => jest.fn(async () => ({ ok: status === 200, status, text: async () => body }));

describe('opening the Web UI in the system browser', () => {
  test('asks the server for a ticket as the app, by POST, following no redirect', async () => {
    const fetch = answering(200, `${TICKET}\n`);
    await entryUrl({ fetch, request });

    expect(fetch).toHaveBeenCalledWith('http://localhost:4567/enter/ticket',
      { method: 'POST', headers: { Authorization: 'Bearer of-the-test' }, redirect: 'error' });
  });

  test('puts the ticket after the #, where no server sees it', async () => {
    const url = new URL(await entryUrl({ fetch: answering(200, TICKET), request }));

    expect(url.origin + url.pathname + url.search).toBe('http://localhost:4567/enter');
    expect(url.hash).toBe(`#${TICKET}`);
  });

  test.each([
    ['a refusal', 403, ''],
    ['nothing', 200, ''],
    ['a page', 200, '<html>'],
    ['a ticket with more after it', 200, `${TICKET}&next=//elsewhere`],
    ['a short ticket', 200, TICKET.slice(1)]
  ])('opens nothing when the server answers with %s', async (_name, status, body) => {
    const openExternal = jest.fn();
    const log = jest.fn();

    expect(await open({ fetch: answering(status, body), request, openExternal, log })).toBe(false);
    expect(openExternal).not.toHaveBeenCalled();
  });

  test('hands the address to the system and writes it nowhere', async () => {
    const openExternal = jest.fn(async () => {});
    const log = jest.fn();
    const consoleLog = jest.spyOn(console, 'log').mockImplementation(() => {});
    try {
      expect(await open({ fetch: answering(200, TICKET), request, openExternal, log })).toBe(true);
      expect(openExternal).toHaveBeenCalledWith(`http://localhost:4567/enter#${TICKET}`);
      expect(JSON.stringify([log.mock.calls, consoleLog.mock.calls])).not.toContain(TICKET);
    } finally {
      consoleLog.mockRestore();
    }
  });

  test('says so, without the address, when the system could not open it', async () => {
    const log = jest.fn();
    const openExternal = jest.fn(async () => { throw new Error(`could not open http://localhost:4567/enter#${TICKET}`); });

    expect(await open({ fetch: answering(200, TICKET), request, openExternal, log })).toBe(false);
    expect(JSON.stringify(log.mock.calls)).not.toContain(TICKET);
  });
});

describe('the app', () => {
  const main = fs.readFileSync(path.join(__dirname, '../../app/main.js'), 'utf8');

  test('opens the Web UI in the system browser only through the entry with a ticket', () => {
    expect(main).not.toMatch(/openExternal\(\s*['"`]http:\/\/(localhost|127\.0\.0\.1):4567/);
    expect(main).not.toContain('openBrowser(url)');
    expect(main).not.toMatch(/openBrowser\(\s*['"`]http:\/\/(localhost|127\.0\.0\.1):4567/);
    expect(main).not.toMatch(/browserUrl/);
  });
});

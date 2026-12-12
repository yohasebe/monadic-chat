const fs = require('fs');
const path = require('path');
const appSecret = require('../../app/app_secret');

// A session that records the listener and lets a test send a request through it.
function session() {
  const kept = {};
  return {
    kept,
    webRequest: {
      onBeforeSendHeaders(filter, listener) {
        kept.filter = filter;
        kept.listener = listener;
      }
    },
    send(url, requestHeaders = {}) {
      let answer;
      kept.listener({ url, requestHeaders }, (given) => { answer = given; });
      return answer.requestHeaders;
    }
  };
}

describe('the secret the app\'s requests carry', () => {
  test('is long, random text that stays the same while the app runs', () => {
    expect(appSecret.current()).toMatch(/^[0-9a-f]{64}$/);
    expect(appSecret.current()).toBe(appSecret.current());
  });

  test('takes only the server\'s own scheme, host and port as the server', () => {
    const yes = ['http://localhost:4567/', 'http://127.0.0.1:4567/api/models?x=1', 'ws://localhost:4567/', 'ws://127.0.0.1:4567/work-screen/stream'];
    const no = [
      'http://localhost:8889/', 'http://localhost/', 'http://localhost:45670/', 'https://localhost:4567/',
      'http://localhost.example.com:4567/', 'http://example.com:4567/', 'http://user@localhost:4567/',
      'http://localhost:4567@example.com/', 'http://[::1]:4567/', 'file:///localhost:4567', 'not a url', ''
    ];
    expect(yes.filter((url) => !appSecret.isServerUrl(url))).toEqual([]);
    expect(no.filter((url) => appSecret.isServerUrl(url))).toEqual([]);
  });

  test('is added to the headers of the app\'s own requests', () => {
    expect(appSecret.withSecret({ Accept: 'application/json' })).toEqual({
      Accept: 'application/json',
      Authorization: `Bearer ${appSecret.current()}`
    });
  });

  test('takes the place of an Authorization already there, however it is spelled', () => {
    expect(appSecret.withSecret({ authorization: 'Bearer other', AUTHORIZATION: 'x', Accept: '*/*' })).toEqual({
      Accept: '*/*',
      Authorization: `Bearer ${appSecret.current()}`
    });
  });

  test('goes in a fetch that takes a redirect as an error', () => {
    expect(appSecret.request({ signal: 'kept', headers: { Accept: '*/*' } })).toEqual({
      signal: 'kept',
      headers: { Accept: '*/*', Authorization: `Bearer ${appSecret.current()}` },
      redirect: 'error'
    });
  });

  test('is the only onBeforeSendHeaders listener the app registers', () => {
    const dir = path.join(__dirname, '..', '..', 'app');
    const users = fs.readdirSync(dir)
      .filter((name) => name.endsWith('.js'))
      .filter((name) => /\.onBeforeSendHeaders\(/.test(fs.readFileSync(path.join(dir, name), 'utf8')));
    const attached = fs.readFileSync(path.join(dir, 'main.js'), 'utf8').match(/appSecret\.attachTo\(/g) || [];

    expect(users).toEqual(['app_secret.js']);
    expect(attached).toHaveLength(1);
  });

  describe('in the window\'s session', () => {
    const made = session();
    appSecret.attachTo(made);

    test('goes with requests to the server, pages and sockets alike', () => {
      expect(made.send('http://localhost:4567/js/monadic.js').Authorization).toBe(`Bearer ${appSecret.current()}`);
      expect(made.send('ws://localhost:4567/?tab_id=t').Authorization).toBe(`Bearer ${appSecret.current()}`);
    });

    test('replaces what the page wrote there', () => {
      expect(made.send('http://localhost:4567/', { Authorization: 'Bearer of-the-page' }).Authorization).toBe(`Bearer ${appSecret.current()}`);
    });

    test('goes with no other request, even one the filter let through', () => {
      const sent = made.send('http://localhost:8889/lab', { Accept: '*/*' });
      expect(sent).toEqual({ Accept: '*/*' });
      expect(made.send('https://example.com/')).toEqual({});
    });

    test('is asked about the server\'s addresses only', () => {
      expect(made.kept.filter.urls).toEqual(appSecret.URL_PATTERNS);
      expect(made.kept.filter.urls.every((pattern) => /^(http|ws):\/\/(localhost|127\.0\.0\.1):4567\/\*$/.test(pattern))).toBe(true);
    });
  });
});

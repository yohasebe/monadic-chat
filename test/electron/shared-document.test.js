const fs = require('fs');
const path = require('path');
const { sandboxedByServer, keptOut, NOTHING } = require('../../app/shared_document');
const appSecret = require('../../app/app_secret');

const root = path.join(__dirname, '..', '..');
const MAIN = fs.readFileSync(path.join(root, 'app', 'main.js'), 'utf8');
const ROUTES = fs.readFileSync(path.join(root, 'docker', 'services', 'ruby', 'lib', 'monadic', 'routes', 'static_routes.rb'), 'utf8');

// What the server sends with a document of the shared folder that can run
// scripts, read from the server's own code.
const SERVER_POLICY = ROUTES.match(/^SHARED_SANDBOX_POLICY = "([^"]+)"$/m)[1];

describe('a document the server sandboxes', () => {
  test('is known by the policy the server sends with it, however the header is spelled', () => {
    expect(SERVER_POLICY).toMatch(/^sandbox\b/);
    expect(sandboxedByServer({ 'content-security-policy': [SERVER_POLICY] })).toBe(true);
    expect(sandboxedByServer({ 'Content-Security-Policy': [SERVER_POLICY] })).toBe(true);
    expect(sandboxedByServer({ 'CONTENT-SECURITY-POLICY': SERVER_POLICY })).toBe(true);
    expect(sandboxedByServer({ 'content-security-policy': ["default-src 'self'; SandBox allow-scripts"] })).toBe(true);
    expect(sandboxedByServer({ 'content-security-policy': ["default-src 'self'", 'sandbox'] })).toBe(true);
    expect(sandboxedByServer({ 'content-security-policy': ["default-src 'self', sandbox allow-forms"] })).toBe(true);
  });

  test('is not taken for one by other policies, other headers, or none', () => {
    const others = [
      {},
      undefined,
      { 'content-type': ['text/html'] },
      { 'content-security-policy': ["default-src 'self'; script-src 'self'"] },
      { 'content-security-policy': ['frame-src https://sandbox.example.com'] },
      { 'content-security-policy': ["default-src 'none'; report-uri /sandbox"] },
      { 'content-security-policy-report-only': ['sandbox'] },
      { 'x-policy': ['sandbox'] }
    ];
    expect(others.filter((headers) => sandboxedByServer(headers))).toEqual([]);
  });

  test('is kept out of the window as a document of any frame, and not as anything else', () => {
    const responseHeaders = { 'content-security-policy': [SERVER_POLICY] };
    expect(keptOut({ resourceType: 'mainFrame', responseHeaders })).toBe(true);
    expect(keptOut({ resourceType: 'subFrame', responseHeaders })).toBe(true);
    expect(keptOut({ resourceType: 'object', responseHeaders })).toBe(true);
    expect(keptOut({ resourceType: 'image', responseHeaders })).toBe(false);
    expect(keptOut({ resourceType: 'xhr', responseHeaders })).toBe(false);
    expect(keptOut({ resourceType: 'mainFrame', responseHeaders: { 'content-security-policy': ["default-src 'self'"] } })).toBe(false);
    expect(keptOut({ resourceType: 'mainFrame', responseHeaders: undefined })).toBe(false);
  });

  test('is replaced by a response with no content and none of the server\'s headers, not by a cancelled load', () => {
    expect(NOTHING).toEqual({ statusLine: 'HTTP/1.1 204 No Content', responseHeaders: {} });
    expect(Object.isFrozen(NOTHING)).toBe(true);
    expect(MAIN).not.toMatch(/callback\(\{ cancel: true \}\)/);
  });

  test('is asked of the server\'s own headers in the window\'s session, before the app adds its policy', () => {
    const listener = MAIN.match(/customSession\.webRequest\.onHeadersReceived\(\n[\s\S]*?\n  \);\n/)[0];
    const kept = listener.indexOf('if (sharedDocument.keptOut(details)) {');
    expect(kept).toBeGreaterThan(-1);
    expect(kept).toBeLessThan(listener.indexOf('withAppPolicy('));
    // The window gets nothing to show; a page (not a frame inside one) opens outside.
    expect(listener.slice(kept)).toMatch(
      /^if \(sharedDocument\.keptOut\(details\)\) \{\n\s*callback\(sharedDocument\.NOTHING\);\n\s*if \(details\.resourceType === 'mainFrame' && appSecret\.isServerUrl\(details\.url\)\) \{\n\s*shell\.openExternal\(details\.url\)\.catch\(\(\) => console\.error\('[^'$`+]*'\)\);\n\s*\}\n\s*return;\n\s*\}/
    );
    // The hook covers the addresses the secret is added for.
    expect(listener).toContain('{ urls: appSecret.HTTP_URL_PATTERNS }');
    expect(appSecret.HTTP_URL_PATTERNS).toEqual(appSecret.URL_PATTERNS.filter((pattern) => pattern.startsWith('http:')));
    expect(appSecret.HTTP_URL_PATTERNS).toEqual(['http://localhost:4567/*', 'http://127.0.0.1:4567/*']);
    // One listener on the session: a second would replace it.
    expect(MAIN.match(/\.webRequest\.onHeadersReceived\(/g)).toHaveLength(1);
  });

  test('leaves the page it was asked from at work: the page cleans up when it goes, not when asked to leave', () => {
    const page = ['docker/services/ruby/public/js/monadic/websocket.js', 'docker/services/ruby/public/js/monadic.js', 'app/webview-preload.js']
      .map((file) => fs.readFileSync(path.join(root, file), 'utf8'));
    expect(page.map((source) => (source.match(/addEventListener\(['"]beforeunload['"]/g) || []).length)).toEqual([0, 0, 0]);
    expect(page[0]).toMatch(/window\.addEventListener\('pagehide', function\(\) \{\n\s*stopPing\(\);[\s\S]*?closeCurrentWebSocket\(\);\n\}\);/);
  });

  test('leaves the app knowing its page: the page counts as gone when another document took its place, not when it starts to leave', () => {
    expect(MAIN).toMatch(/webviewWindow\.webContents\.on\('did-navigate', \(\) => backgroundReplyController\.pageNavigating\(\)\);/);
    expect(MAIN.match(/backgroundReplyController\.pageNavigating\(\)/g)).toHaveLength(1);
    expect(MAIN).not.toMatch(/webviewWindow\.webContents\.on\('did-start-navigation'/);
  });

  test('is every active type the server serves from the shared folder, and the published files too', () => {
    expect(ROUTES).toMatch(/^SHARED_FILE_HEADERS = lambda do \|type\|\n\s*SHARED_ACTIVE_TYPES\.include\?\(type\) \? \{ "content-security-policy" => SHARED_SANDBOX_POLICY, "cache-control" => "no-store" \} : \{\}\n\s*end/m);
    expect(ROUTES.match(/extra_headers: SHARED_FILE_HEADERS\)/g)).toHaveLength(2);
  });
});

// The start window's and the settings window's pages in a real browser: they
// open under their policy, which runs the app's script files and no script
// put into the page. Driven by support/app-pages-browser.mjs in a child
// process; a run that does not finish is a failure.
const path = require('path');
const { spawnSync } = require('child_process');

describe("the app windows' own pages in a browser", () => {
  let r;

  beforeAll(() => {
    const run = spawnSync(process.execPath, [path.join(__dirname, 'support/app-pages-browser.mjs')], { encoding: 'utf8', timeout: 90000 });
    const line = (run.stdout || '').split('\n').find((l) => l.startsWith('RESULT '));
    if (run.error || run.signal || run.status !== 0 || !line) {
      throw new Error(`the browser run did not end well (${run.error || run.signal || run.status}): ${(run.stderr || '').slice(-2000)}`);
    }
    r = JSON.parse(line.slice('RESULT '.length));
  }, 120000);

  test.each(['index.html', 'settings.html'])('%s opens with nothing of its own refused', (name) => {
    expect(r[name].errors).toEqual([]);
    expect(r[name].atLoad).toEqual([]);
    expect(r[name].sheets).toBeGreaterThan(0);
  });

  test.each(['index.html', 'settings.html'])('%s does not run a script put into it', (name) => {
    expect(r[name].ranWithoutPolicy).toBe(true);
    expect(r[name].ran).toBe(false);
    expect(r[name].refused).toEqual(['script-src-attr inline']);
  });

  test("a click on the server's address copies it", () => {
    expect(r.address.shown).toMatch(/^✓ /);
    expect(r.address.after).toBe('http://192.0.2.1:4567');
    expect(r.address.copied).toEqual(['http://192.0.2.1:4567', 'http://192.0.2.1:4567']);
  });
});

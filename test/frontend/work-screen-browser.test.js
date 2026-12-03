// The work screen in a real browser, with the real stylesheets and the
// scripts that run it: the keyboard on its tabs. Driven by
// support/work-screen-browser.mjs in a child process; a run that does not
// finish is a failure.
const path = require('path');
const { spawnSync } = require('child_process');

describe('The work screen in a browser', () => {
  let r;

  beforeAll(() => {
    const run = spawnSync(process.execPath, [path.join(__dirname, 'support/work-screen-browser.mjs')], {
      encoding: 'utf8', timeout: 90000
    });
    if (run.error || run.signal || run.status !== 0) {
      throw new Error(`the browser run did not end well (${run.error || run.signal || run.status}): ${(run.stderr || '').slice(-2000)}`);
    }
    const line = (run.stdout || '').split('\n').find((l) => l.startsWith('RESULT '));
    if (!line) throw new Error(`the browser run gave no result: ${(run.stderr || '').slice(-2000)}`);
    r = JSON.parse(line.slice('RESULT '.length));
  }, 120000);

  test('the arrow keys, Home and End move between the tabs, and the focus stays on them while the Browser tab opens its browser', () => {
    expect(r.keys.clicked).toEqual({ focus: 'workbench-tab-files', front: 'files' });
    expect(r.keys.right).toEqual({ focus: 'workbench-tab-whiteboard', front: 'whiteboard' });
    expect(r.keys.address).toBe(true);
    expect(r.keys.browser).toEqual({ focus: 'workbench-tab-browser', front: 'browser' });
    expect(r.keys.left).toEqual({ focus: 'workbench-tab-whiteboard', front: 'whiteboard' });
    expect(r.keys.end).toEqual({ focus: 'workbench-tab-browser', front: 'browser' });
    expect(r.keys.home).toEqual({ focus: 'workbench-tab-files', front: 'files' });
  });
});

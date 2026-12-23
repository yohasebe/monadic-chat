// A PDF in the work screen, in a real browser with the pinned pdf.js: one
// PDF is shown and let go, and the next is drawn (also when the first is let
// go while it loads). The browser is driven by support/workbench-pdf-browser.mjs
// in a child process. pdf.js is fetched into public/vendor when the image is
// built; without it this test does not run (and says so). With it, a run
// that does not finish is a failure.
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const VENDOR = path.join(__dirname, '../../docker/services/ruby/public/vendor/pdfjs');
const hasPdfjs = fs.existsSync(path.join(VENDOR, 'pdf.min.mjs')) && fs.existsSync(path.join(VENDOR, 'pdf.worker.min.mjs'));

(hasPdfjs ? describe : describe.skip)('WorkbenchPdf with the pinned pdf.js in a browser', () => {
  let result;

  beforeAll(() => {
    const run = spawnSync(process.execPath, [path.join(__dirname, 'support/workbench-pdf-browser.mjs')], {
      encoding: 'utf8', timeout: 90000
    });
    // The run counts only when the child itself ended well (its browser and
    // server closed too), not on its result line alone.
    if (run.error || run.signal || run.status !== 0) {
      throw new Error(`the browser run did not end well (${run.error || run.signal || run.status}): ${(run.stderr || '').slice(-2000)}`);
    }
    const line = (run.stdout || '').split('\n').find((l) => l.startsWith('RESULT '));
    if (!line) throw new Error(`the browser run gave no result: ${(run.stderr || '').slice(-2000)}`);
    result = JSON.parse(line.slice('RESULT '.length));
  }, 120000);

  test('draws the next PDF after the one before was drawn and let go', () => {
    const r = result.afterDrawn;
    expect(r.failed).toBeUndefined();
    expect(r.errors).toEqual([]);
    expect(r.rejections).toEqual([]);
    expect(r.shown).toMatchObject({ status: 'ready', page: 1, pages: 3 });
    expect(r.canvas[0]).toBeGreaterThan(0);
    expect(r.text).toContain('Page 1 of 3');
  });

  test('draws the next PDF when the one before is let go while it loads', () => {
    const r = result.whileLoading;
    expect(r.failed).toBeUndefined();
    expect(r.errors).toEqual([]);
    expect(r.rejections).toEqual([]);
    expect(r.shown).toMatchObject({ status: 'ready', page: 1, pages: 4 });
    expect(r.text).toContain('Page 1 of 4');
  });

  test('shows the page whole without scrolling inside, and zoomed, in a view of that size moved with the hand', () => {
    const { failed, whole, zoomed, dragged, handOff, back } = result.zoom;
    expect(failed).toBeUndefined();
    expect(whole).toMatchObject({ boxScrolls: false, hand: false, on: false });
    expect(whole.view[1]).toBe(whole.sheet[1]);
    expect(zoomed).toMatchObject({ boxScrolls: false, hand: true, on: true, bars: 'hidden' });
    expect(Math.abs(zoomed.view[1] - whole.view[1])).toBeLessThanOrEqual(1);
    expect(zoomed.sheet[0]).toBeGreaterThan(zoomed.view[0]);
    // What was in the middle stays in the middle.
    expect(Math.abs(zoomed.at[0] - (zoomed.sheet[0] - zoomed.view[0]) / 2)).toBeLessThanOrEqual(2);
    expect(Math.abs(zoomed.at[1] - (zoomed.sheet[1] - zoomed.view[1]) / 2)).toBeLessThanOrEqual(2);
    expect(dragged.at[0] - zoomed.at[0]).toBeCloseTo(40, 0);
    expect(dragged.at[1] - zoomed.at[1]).toBeCloseTo(30, 0);
    expect(dragged.selected).toBe('');
    expect(handOff).toMatchObject({ on: false, hand: true, at: dragged.at });
    expect(back).toMatchObject({ hand: false, on: false, view: whole.view, sheet: whole.sheet });
  });
});

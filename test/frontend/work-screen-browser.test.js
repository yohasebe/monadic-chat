// The work screen in a real browser, with the real stylesheets and the
// scripts that run it: the keyboard on its tabs, the documents
// shown on its desk. Driven by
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
    expect(r.keys.end).toEqual({ focus: 'workbench-tab-terminal', front: 'terminal' });
    expect(r.keys.home).toEqual({ focus: 'workbench-tab-files', front: 'files' });
  });

  test('the address ends where the page below it ends, until there is a message beside it', () => {
    expect(Math.abs(r.keys.addressEnds.empty)).toBeLessThanOrEqual(0.5);
    expect(r.keys.addressEnds.told).toBeGreaterThan(20);
  });

  test('a text typed on a whiteboard has a box as large as its letters, drawn where it was typed', () => {
    const { typed, larger, lines, drawn } = r.text;
    [typed, larger, lines].forEach((box) => expect(box.scrolls).toBe(false));
    expect(typed.height).toBeLessThan(typed.size * 1.25 + 10);
    expect(larger.size).toBeCloseTo(typed.size * 72 / 40, 1);
    [typed, larger].forEach((box) => expect(box.width - box.letters).toBeGreaterThan(box.size / 2));
    expect(larger.width).toBeGreaterThan(typed.width * 1.7);
    expect(larger.height).toBeLessThan(larger.size * 1.25 + 10);
    expect(lines.height).toBeGreaterThan(larger.height + larger.size);
    expect(Math.abs(drawn.left - (larger.left + 5))).toBeLessThan(3);
    expect(Math.abs(drawn.width - larger.letters)).toBeLessThan(8);
  });

  test('the arrow keys move the caret of a text typed on a whiteboard, with Easy submit on', () => {
    expect(r.text.typed.caret).toBe(10);
    expect(r.text.left).toBe(8);
    expect(r.text.right).toBe(9);
    expect(r.text.larger.caret).toBe(9);
    expect(r.text.voiced).toBe(0);
  });

  test('a text and a drawn document scroll only with their place, to their end, and are found where they were read to', () => {
    [r.documents.text, r.documents.markdown].forEach((shown) => {
      expect(shown).toMatchObject({ inside: 0, placeScrolls: true, endShown: true });
      expect(shown.below).toBeGreaterThanOrEqual(10);
    });
    const { back, markdown: { at, stood } } = r.documents;
    // (the whole is shown when it is not)
    expect({ at, stood, back, found: Math.abs(back.at - at) <= 1 }).toEqual({ at, stood, back, found: true });
  });

  test('a tall drawing is shown whole in the middle of its box', () => {
    const { box, frame, img, window: height } = r.documents.drawing;
    expect(img.height).toBeLessThanOrEqual(height * 0.7 + 1);
    expect(img.height / img.width).toBeCloseTo(4, 1);
    expect(Math.abs(frame.width - img.width)).toBeLessThanOrEqual(1);
    expect(Math.abs((frame.left - box.left) - (box.right - frame.right))).toBeLessThanOrEqual(1);
  });
});

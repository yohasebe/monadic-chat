/**
 * @jest-environment jsdom
 */
// A whiteboard on the work screen: shapes drawn with the tools, kept as the
// file keeps them, undone and redone, and painted for the AI's look.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

beforeAll(() => {
  require(js('monadic/workbench-pointer.js'));
  require(js('monadic/workbench-whiteboard.js'));
});

describe('WorkbenchWhiteboard', () => {
  let box;
  let changes;
  let board;

  // The board on screen: 800 × 500 from the top left of the window.
  function show(data) {
    box = document.createElement('div');
    document.body.appendChild(box);
    changes = [];
    board = window.WorkbenchWhiteboard.show(box, data, { onChange: (d) => changes.push(d) });
    box.querySelector('svg').getBoundingClientRect = () => ({ left: 0, top: 0, width: 800, height: 500 });
    return board;
  }

  afterEach(() => {
    if (box) box.remove();
    box = null;
    window.localStorage.clear();
  });

  const svgEl = () => box.querySelector('svg');
  function pointer(type, x, y) {
    const e = new MouseEvent(type, { clientX: x, clientY: y, button: 0, bubbles: true });
    svgEl().dispatchEvent(e);
  }
  function tool(name) { box.querySelector(`[data-tool="${name}"]`).click(); }

  test('draws the shapes it is given, and gives them back as they are kept', () => {
    show({ shapes: [{ id: 'a', type: 'rect', x: 10, y: 20, w: 100, h: 50, color: 'red', stroke: 4 },
      { id: 'b', type: 'text', x: 5, y: 5, text: 'Plan\nB', size: 32, color: 'blue' }] });
    expect(box.querySelectorAll('.workbench-whiteboard-shape')).toHaveLength(2);
    expect(box.querySelector('text').textContent).toBe('PlanB');
    expect(board.data().shapes.map((s) => s.id)).toEqual(['a', 'b']);
    expect(board.data()).toMatchObject({ version: 1, width: 1600, height: 1000 });
  });

  test('shows a board kept as it was with its view only: no tools, and nothing drawn by a drag', () => {
    box = document.createElement('div');
    document.body.appendChild(box);
    changes = [];
    board = window.WorkbenchWhiteboard.show(box, { shapes: [{ id: 'a', type: 'rect', x: 10, y: 20, w: 100, h: 50 }] },
      { onChange: (d) => changes.push(d), frozen: true });
    box.querySelector('svg').getBoundingClientRect = () => ({ left: 0, top: 0, width: 800, height: 500 });
    expect(box.querySelector('[data-tool]')).toBeNull();
    expect(box.querySelector('.workbench-whiteboard-zoom-in')).not.toBeNull();
    expect(box.querySelector('.workbench-whiteboard-frozen-note').textContent).toBe('Kept as it was when it left Now.');
    pointer('pointerdown', 100, 50);
    pointer('pointermove', 120, 60);
    pointer('pointerup', 120, 60);
    expect(changes).toEqual([]);
    expect(board.data().shapes.map((s) => s.id)).toEqual(['a']);
  });

  describe('drawn over an image', () => {
    const earlier = [{ id: 'e1', type: 'rect', x: 10, y: 10, w: 100, h: 50, color: 'red' }];

    function showOver() {
      box = document.createElement('div');
      document.body.appendChild(box);
      changes = [];
      const frame = window.WorkbenchWhiteboard.overlayFrame(300, 400);
      board = window.WorkbenchWhiteboard.show(box, { shapes: [] },
        { onChange: (d) => changes.push(d), overlay: Object.assign({ earlier }, frame) });
      box.querySelector('svg').getBoundingClientRect = () => ({ left: 0, top: 0, width: 600, height: 800 });
      return frame;
    }

    test("takes the image's proportions, its longer side the board's, on a clear sheet with no zoom or grid", () => {
      expect(window.WorkbenchWhiteboard.overlayFrame(300, 400)).toEqual({ width: 1200, height: 1600 });
      expect(window.WorkbenchWhiteboard.overlayFrame(800, 600)).toEqual({ width: 1600, height: 1200 });
      showOver();
      expect(box.querySelector('svg').getAttribute('viewBox')).toBe('0 0 1200 1600');
      expect(box.querySelector('.workbench-whiteboard-sheet').classList.contains('is-overlay')).toBe(true);
      expect(box.querySelector('.workbench-whiteboard-zoom-in')).toBeNull();
      expect(box.querySelector('[data-tool="pen"]')).not.toBeNull();
    });

    test("draws earlier turns' shapes lighter and never chosen, and gives back only this turn's", () => {
      showOver();
      const layer = box.querySelector('.workbench-whiteboard-earlier');
      expect(layer.getAttribute('opacity')).toBe(String(window.WorkbenchWhiteboard.EARLIER_ALPHA));
      expect(layer.getAttribute('pointer-events')).toBe('none');
      expect(layer.querySelectorAll('[data-id="e1"]')).toHaveLength(1);
      pointer('pointerdown', 100, 100);
      pointer('pointermove', 150, 120);
      pointer('pointerup', 150, 120);
      expect(changes.at(-1).shapes.map((sh) => sh.type)).toEqual(['pen']);
      expect(board.data().shapes.some((sh) => sh.id === 'e1')).toBe(false);
    });

    test('paints shapes alone, with nothing under them, lighter when asked', () => {
      const calls = [];
      const context = new Proxy({}, {
        get: (_t, name) => (name === 'globalAlpha' ? calls.alpha : (...args) => { calls.push([name, ...args]); }),
        set: (_t, name, value) => { if (name === 'globalAlpha') calls.alpha = value; calls.push([`set:${String(name)}`, value]); return true; }
      });
      window.WorkbenchWhiteboard.paintShapes({ width: 1200, height: 1600, shapes: [{ id: 'p', type: 'pen', points: [[0, 0], [10, 10]] }] },
        context, 300, 400, 0.45);
      expect(calls.some((c) => c[0] === 'fillRect')).toBe(false);
      expect(calls.filter((c) => c[0] === 'set:globalAlpha').map((c) => c[1])).toContain(0.45);
    });
  });

  test('draws a pen stroke on the board in its own units, and tells the change', () => {
    show(null);
    pointer('pointerdown', 100, 50);
    pointer('pointermove', 110, 50);
    pointer('pointermove', 120, 60);
    pointer('pointerup', 120, 60);
    expect(changes).toHaveLength(1);
    const [stroke] = changes[0].shapes;
    expect(stroke).toMatchObject({ type: 'pen', by: 'user', color: 'black', stroke: 6, fill: 'none' });
    // 800 px on screen is 1600 on the board.
    expect(stroke.points).toEqual([[200, 100], [220, 100], [240, 120]]);
  });

  test('draws an arrow and a rectangle by dragging, and nothing for a click', () => {
    show(null);
    tool('arrow');
    pointer('pointerdown', 0, 0);
    pointer('pointermove', 50, 25);
    pointer('pointerup', 50, 25);
    tool('rect');
    pointer('pointerdown', 100, 100);
    pointer('pointermove', 50, 50);
    pointer('pointerup', 50, 50);
    pointer('pointerdown', 300, 300);
    pointer('pointerup', 300, 300);
    const shapes = board.data().shapes;
    expect(shapes.map((s) => s.type)).toEqual(['arrow', 'rect']);
    expect(shapes[0]).toMatchObject({ x1: 0, y1: 0, x2: 100, y2: 50 });
    expect(shapes[1]).toMatchObject({ x: 100, y: 100, w: 100, h: 100 });
  });

  test('takes a text typed where the user clicked, Enter keeping it and Esc letting it go', async () => {
    show(null);
    tool('text');
    pointer('pointerdown', 200, 100);
    let input = box.querySelector('.workbench-whiteboard-input');
    input.value = 'Idea';
    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
    expect(board.data().shapes[0]).toMatchObject({ type: 'text', text: 'Idea', x: 400, y: 200 });
    pointer('pointerdown', 10, 10);
    input = box.querySelector('.workbench-whiteboard-input');
    input.value = 'gone';
    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    expect(board.data().shapes).toHaveLength(1);
    expect(box.querySelector('.workbench-whiteboard-input')).toBeNull();
  });

  test('draws a marker and a filled pen stroke in the color chosen, smoothed', () => {
    show(null);
    box.querySelector('.workbench-whiteboard-color[data-color="peach"]').click();
    box.querySelector('.workbench-whiteboard-stroke[data-stroke="24"]').click();
    box.querySelector('.workbench-whiteboard-fill[data-fill="solid"]').click();
    pointer('pointerdown', 100, 100);
    pointer('pointermove', 150, 100);
    pointer('pointermove', 150, 150);
    pointer('pointerup', 150, 150);
    tool('marker');
    pointer('pointerdown', 10, 10);
    pointer('pointermove', 60, 10);
    pointer('pointerup', 60, 10);
    const [pen, marker] = board.data().shapes;
    expect(pen).toMatchObject({ type: 'pen', color: 'peach', stroke: 24, fill: 'solid' });
    expect(marker).toMatchObject({ type: 'marker', color: 'peach', stroke: 24 });
    expect(marker).not.toHaveProperty('fill');
    const [penEl, markerEl] = box.querySelectorAll('.workbench-whiteboard-shape');
    expect(penEl.getAttribute('d')).toMatch(/^M200 200 Q300 200 300 250 L300 300 Z$/);
    expect(penEl.getAttribute('fill')).toBe('#f2c29b');
    expect(penEl.getAttribute('fill-opacity')).toBe('1');
    expect(markerEl.getAttribute('stroke-width')).toBe('72');
    expect(markerEl.getAttribute('opacity')).toBe('0.35');
  });

  test('opens the colors, sizes and fills from buttons showing what is chosen, one at a time', () => {
    show(null);
    const button = (name) => box.querySelector(`.workbench-whiteboard-${name}`);
    const menu = (name) => box.querySelector(`.workbench-whiteboard-${name}-menu`);
    expect(menu('colors').hidden).toBe(true);
    button('colors').click();
    expect(menu('colors').hidden).toBe(false);
    expect(button('colors').getAttribute('aria-expanded')).toBe('true');
    button('strokes').click();
    expect(menu('colors').hidden).toBe(true);
    expect(menu('strokes').hidden).toBe(false);
    menu('strokes').querySelector('[data-stroke="12"]').click();
    expect(menu('strokes').hidden).toBe(true);
    expect(button('strokes').querySelector('.workbench-whiteboard-stroke-dot').style.width).toBe('10px');
    button('colors').click();
    menu('colors').querySelector('[data-color="teal"]').click();
    expect(menu('colors').hidden).toBe(true);
    expect(button('colors').querySelector('.workbench-whiteboard-color-face').getAttribute('style')).toContain('#2a9d8f');
    button('fills').click();
    menu('fills').dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    expect(menu('fills').hidden).toBe(true);
    button('fills').click();
    document.body.dispatchEvent(new MouseEvent('pointerdown', { bubbles: true }));
    expect(menu('fills').hidden).toBe(true);
  });

  test('shows a grid the ends of shapes and texts keep to, and remembers it', () => {
    show(null);
    const grid = box.querySelector('.workbench-whiteboard-grid');
    const lines = box.querySelector('.workbench-whiteboard-gridlines');
    expect(lines.style.display).toBe('none');
    grid.click();
    expect(lines.style.display).toBe('');
    expect(grid.getAttribute('aria-pressed')).toBe('true');
    tool('rect');
    pointer('pointerdown', 21, 19);
    pointer('pointermove', 50, 49);
    pointer('pointerup', 50, 49);
    // Near is 8 px on screen, 16 on this board. 42, 38 is near the line at
    // 40 and taken to it; 100, 98 is not near one (18 from 80 and 120) and
    // stays.
    expect(board.data().shapes[0]).toMatchObject({ x: 40, y: 40, w: 60, h: 58 });
    tool('line');
    svgEl().dispatchEvent(new MouseEvent('pointerdown', { clientX: 21, clientY: 19, button: 0, altKey: true, bubbles: true }));
    svgEl().dispatchEvent(new MouseEvent('pointermove', { clientX: 60, clientY: 60, button: 0, altKey: true, bubbles: true }));
    svgEl().dispatchEvent(new MouseEvent('pointerup', { clientX: 60, clientY: 60, button: 0, altKey: true, bubbles: true }));
    // With Alt held, nothing is drawn to the grid.
    expect(board.data().shapes[1]).toMatchObject({ x1: 42, y1: 38, x2: 120, y2: 120 });
    board.data().shapes.pop();
    tool('pen');
    pointer('pointerdown', 11, 9);
    pointer('pointermove', 52, 48);
    pointer('pointerup', 52, 48);
    expect(board.data().shapes[2].points[0]).toEqual([22, 18]);
    box.remove();
    show(null);
    expect(box.querySelector('.workbench-whiteboard-gridlines').style.display).toBe('');
  });

  describe('the select tool', () => {
    // A press, a drag and a let-go at the places given (on the element
    // pressed, else on the board).
    function drag(from, to, target) {
      (target || svgEl()).dispatchEvent(new MouseEvent('pointerdown', { clientX: from[0], clientY: from[1], button: 0, bubbles: true }));
      pointer('pointermove', to[0], to[1]);
      pointer('pointerup', to[0], to[1]);
    }
    const rect = { id: 'r', type: 'rect', x: 100, y: 100, w: 200, h: 100, color: 'black', stroke: 6, fill: 'none' };

    test('chooses a shape by its stroke or by its box, and moves it as one change', () => {
      show({ shapes: [rect, { id: 'l', type: 'line', x1: 1000, y1: 500, x2: 1200, y2: 500, stroke: 6 }] });
      tool('select');
      // Inside the rectangle (not on its stroke): chosen by its box.
      drag([100, 75], [125, 100]);
      expect(board.data().shapes[0]).toMatchObject({ x: 150, y: 150, w: 200, h: 100 });
      expect(box.querySelectorAll('.workbench-whiteboard-handle')).toHaveLength(8);
      expect(changes).toHaveLength(1);
      box.querySelector('.workbench-whiteboard-undo').click();
      expect(board.data().shapes[0]).toMatchObject({ x: 100, y: 100 });
      drag([550, 250], [550, 300], box.querySelector('[data-id="l"]'));
      expect(board.data().shapes[1]).toMatchObject({ x1: 1000, y1: 600, x2: 1200, y2: 600 });
    });

    test('resizes the chosen shape by a handle, its stroke and points scaled with it', () => {
      show({ shapes: [rect, { id: 'p', type: 'pen', points: [[400, 400], [600, 500]], stroke: 6 }] });
      tool('select');
      drag([100, 75], [100, 75]);
      // The right handle: the right side 100 further (50 on screen).
      drag([0, 0], [50, 0], box.querySelector('.workbench-whiteboard-handle[data-handle="e"]'));
      expect(board.data().shapes[0]).toMatchObject({ x: 100, y: 100, w: 300, h: 100 });
      drag([250, 225], [250, 225]);
      drag([0, 0], [-50, -25], box.querySelector('.workbench-whiteboard-handle[data-handle="nw"]'));
      expect(board.data().shapes[1].points).toEqual([[300, 350], [600, 500]]);
    });

    test('draws a path by its outline, its line and its inside, and moves and resizes it whole', () => {
      const wing = { id: 'w', type: 'path', color: 'none', fill_color: 'orange', stroke: 6,
        outline: [['M', 400, 400], ['C', 450, 350, 550, 350, 600, 400], ['Q', 620, 450, 600, 500], ['L', 400, 500], ['Z']] };
      show({ shapes: [wing, { id: 'o', type: 'path', color: 'navy', outline: [['M', 0, 0], ['L', 10, 10]] }] });
      const el = box.querySelector('[data-id="w"]');
      expect(el.getAttribute('d')).toBe('M400 400 C450 350 550 350 600 400 Q620 450 600 500 L400 500 Z');
      expect(el.getAttribute('fill')).toBe(window.WorkbenchWhiteboard.COLORS.orange);
      expect(el.getAttribute('stroke')).toBe('none');
      const line = box.querySelector('[data-id="o"]');
      expect(line.getAttribute('fill')).toBe('none');
      expect(line.getAttribute('stroke')).toBe(window.WorkbenchWhiteboard.COLORS.navy);

      tool('select');
      // 50 right and 25 down on screen: 100 and 50 on the board.
      drag([250, 225], [300, 250], el);
      expect(board.data().shapes[0].outline).toEqual(
        [['M', 500, 450], ['C', 550, 400, 650, 400, 700, 450], ['Q', 720, 500, 700, 550], ['L', 500, 550], ['Z']]);
      // Its box is 500–720 by 400–550: the right side 220 further doubles its width.
      drag([0, 0], [110, 0], box.querySelector('.workbench-whiteboard-handle[data-handle="e"]'));
      expect(board.data().shapes[0].outline).toEqual(
        [['M', 500, 450], ['C', 600, 400, 800, 400, 900, 450], ['Q', 940, 500, 900, 550], ['L', 500, 550], ['Z']]);
      expect(board.data().shapes[0]).toMatchObject({ color: 'none', fill_color: 'orange' });
    });

    test('paints a path with its curves, filled inside and without a line when it has none', () => {
      const calls = [];
      const context = new Proxy({}, {
        get: (_t, name) => (...args) => { calls.push([name, ...args]); },
        set: (_t, name, value) => { calls.push([`set:${String(name)}`, value]); return true; }
      });
      window.WorkbenchWhiteboard.paintShapes({ width: 1600, height: 1000, shapes: [{ id: 'w', type: 'path', color: 'none',
        fill_color: 'orange', outline: [['M', 0, 0], ['C', 1, 2, 3, 4, 5, 6], ['Q', 7, 8, 9, 10], ['L', 0, 10], ['Z']] }] },
        context, 1600, 1000);
      expect(calls).toContainEqual(['bezierCurveTo', 1, 2, 3, 4, 5, 6]);
      expect(calls).toContainEqual(['quadraticCurveTo', 7, 8, 9, 10]);
      expect(calls).toContainEqual(['closePath']);
      expect(calls).toContainEqual(['set:fillStyle', window.WorkbenchWhiteboard.COLORS.orange]);
      expect(calls.some((c) => c[0] === 'fill')).toBe(true);
      expect(calls.some((c) => c[0] === 'stroke')).toBe(false);
    });

    test('keeps a moved shape on the board, and draws its edges to the grid when near', () => {
      show({ shapes: [rect] });
      box.querySelector('.workbench-whiteboard-grid').click();
      tool('select');
      drag([100, 75], [-500, 82.5]);
      expect(board.data().shapes[0]).toMatchObject({ x: 0, y: 120 });
      // Moved down by 18: the top (138) is near no line, the bottom (238) is
      // 2 from 240, so the shape goes where its bottom is on that line.
      tool('select');
      drag([100, 85], [100, 94]);
      expect(board.data().shapes[0].y).toBe(140);
    });

    test('restyles, nudges and deletes the chosen shape, and lets it go with Esc', () => {
      show({ shapes: [rect, { id: 't', type: 'text', x: 600, y: 600, text: 'Hi', size: 20 }] });
      tool('select');
      drag([100, 75], [100, 75]);
      box.querySelector('.workbench-whiteboard-color[data-color="navy"]').click();
      box.querySelector('.workbench-whiteboard-fill[data-fill="light"]').click();
      expect(board.data().shapes[0]).toMatchObject({ color: 'navy', fill: 'light' });
      const key = (k, extra) => svgEl().dispatchEvent(new KeyboardEvent('keydown', Object.assign({ key: k, bubbles: true }, extra)));
      key('ArrowRight', { shiftKey: true });
      expect(board.data().shapes[0].x).toBe(110);
      key('Delete');
      expect(board.data().shapes.map((s) => s.id)).toEqual(['t']);
      drag([305, 305], [305, 305]);
      // A text is moved and restyled, not resized.
      expect(box.querySelectorAll('.workbench-whiteboard-handle')).toHaveLength(0);
      box.querySelector('.workbench-whiteboard-stroke[data-stroke="24"]').click();
      expect(board.data().shapes[0]).toMatchObject({ size: 20 });
      expect(box.querySelector('.workbench-whiteboard-sizes').textContent).toBe('20');
      box.querySelector('.workbench-whiteboard-size[data-size="72"]').click();
      expect(board.data().shapes[0]).toMatchObject({ size: 72 });
      key('Escape');
      expect(box.querySelector('.workbench-whiteboard-selection')).toBeNull();
      tool('pen');
      expect(box.querySelector('.workbench-whiteboard-selection')).toBeNull();
    });
  });

  describe('several chosen shapes', () => {
    const rect = { id: 'r', type: 'rect', x: 100, y: 100, w: 200, h: 100, color: 'black', stroke: 6, fill: 'none', by: 'ai' };
    const other = Object.assign({}, rect, { id: 'q', x: 600 });
    const joined = { id: 'j', type: 'arrow', x1: 0, y1: 0, x2: 1, y2: 1, from: 'r', to: 'q', stroke: 6 };
    const text = { id: 't', type: 'text', x: 1200, y: 800, text: 'Hi', size: 20 };
    const wing = { id: 'w', type: 'path', color: 'navy', fill_color: 'orange', stroke: 6, by: 'ai',
      outline: [['M', 800, 400], ['L', 1000, 400], ['L', 1000, 500], ['Z']] };
    // A press and a let-go at x, y on the screen (half the board's).
    const press = (x, y, extra) => {
      svgEl().dispatchEvent(new MouseEvent('pointerdown', Object.assign({ clientX: x, clientY: y, button: 0, bubbles: true }, extra)));
      pointer('pointerup', x, y);
    };
    const drag = (from, to, extra) => {
      svgEl().dispatchEvent(new MouseEvent('pointerdown', Object.assign({ clientX: from[0], clientY: from[1], button: 0, bubbles: true }, extra)));
      pointer('pointermove', to[0], to[1]);
      pointer('pointerup', to[0], to[1]);
    };
    const key = (k, extra) => svgEl().dispatchEvent(new KeyboardEvent('keydown', Object.assign({ key: k, bubbles: true }, extra)));
    const boxes = () => box.querySelectorAll('.workbench-whiteboard-selection').length;
    const handles = () => box.querySelectorAll('.workbench-whiteboard-handle').length;
    const button = (name) => box.querySelector(`.workbench-whiteboard-${name}`);
    const ids = () => board.data().shapes.map((s) => s.id);
    const byId = (id) => board.data().shapes.find((s) => s.id === id);

    test('are added and taken out with Shift, each with a box, and only one alone has handles', () => {
      show({ shapes: [rect, other, text] });
      tool('select');
      press(100, 75);
      expect(boxes()).toBe(1);
      expect(handles()).toBeGreaterThan(0);
      press(350, 75, { shiftKey: true });
      expect(boxes()).toBe(2);
      expect(handles()).toBe(0);
      press(350, 75, { shiftKey: true });
      expect(boxes()).toBe(1);
      expect(handles()).toBeGreaterThan(0);
      // Without Shift, another shape is chosen in place of the others.
      press(350, 75, { shiftKey: true });
      press(605, 405);
      expect(boxes()).toBe(1);
      expect(changes).toHaveLength(0);
    });

    test('are chosen by a box drawn on the board, wholly inside it, and added to with Shift', () => {
      show({ shapes: [rect, other, joined, text] });
      tool('select');
      // Over half of the first rectangle only: nothing is chosen.
      drag([25, 25], [100, 150]);
      expect(boxes()).toBe(0);
      drag([25, 25], [410, 150]);
      expect(boxes()).toBe(3);
      expect(box.querySelector('.workbench-whiteboard-area')).toBeNull();
      // Half inside: not chosen. With Shift, added to those chosen.
      drag([500, 300], [800, 500], { shiftKey: true });
      expect(boxes()).toBe(4);
      // A press on nothing lets them go.
      press(20, 480);
      expect(boxes()).toBe(0);
      // Every shape, with Ctrl or Cmd and A, also from the tool's button,
      // and not the page's text.
      // The desktop app selects the page's text from the document: the key
      // does not reach it.
      const pageSelectsAll = jest.fn();
      document.addEventListener('keydown', pageSelectsAll);
      const all = new KeyboardEvent('keydown', { key: 'a', metaKey: true, bubbles: true, cancelable: true });
      box.querySelector('[data-tool="select"]').dispatchEvent(all);
      document.removeEventListener('keydown', pageSelectsAll);
      expect(all.defaultPrevented).toBe(true);
      expect(pageSelectsAll).not.toHaveBeenCalled();
      expect(boxes()).toBe(4);
      expect(document.activeElement).toBe(svgEl());
      expect(changes).toHaveLength(0);
      // Not while a text is typed, nor with another tool.
      press(20, 480);
      const field = document.createElement('textarea');
      box.appendChild(field);
      field.dispatchEvent(new KeyboardEvent('keydown', { key: 'a', ctrlKey: true, bubbles: true }));
      expect(boxes()).toBe(0);
      tool('pen');
      key('a', { ctrlKey: true });
      tool('select');
      expect(boxes()).toBe(0);
    });

    test('move together as one change, a line joining them following them', () => {
      show({ shapes: [rect, other, joined, text] });
      tool('select');
      press(100, 75);
      press(350, 75, { shiftKey: true });
      drag([100, 75], [150, 75]);
      expect(byId('r')).toMatchObject({ x: 200, y: 100 });
      expect(byId('q')).toMatchObject({ x: 700, y: 100 });
      expect(byId('j')).toMatchObject({ from: 'r', to: 'q' });
      expect(byId('t')).toMatchObject({ x: 1200, y: 800 });
      expect(changes).toHaveLength(1);
      // As far as the board goes, the shapes keeping their places among them.
      key('ArrowRight', { shiftKey: true });
      expect([byId('r').x, byId('q').x]).toEqual([210, 710]);
      drag([105, 75], [2000, 75]);
      expect([byId('r').x, byId('q').x]).toEqual([900, 1400]);
      box.querySelector('.workbench-whiteboard-undo').click();
      expect([byId('r').x, byId('q').x]).toEqual([210, 710]);
    });

    test('let a joined line go only when none of the shapes it joins moves with it', () => {
      show({ shapes: [rect, other, joined, text] });
      tool('select');
      key('a', { ctrlKey: true });
      press(100, 75, { shiftKey: true });
      press(605, 405, { shiftKey: true });
      // The line and the shape it ends at: it stays joined.
      key('ArrowDown', { shiftKey: true });
      expect(byId('j')).toMatchObject({ from: 'r', to: 'q' });
      expect(byId('q').y).toBe(110);
      press(350, 80, { shiftKey: true });
      // The line alone: let go, and moved.
      key('ArrowDown');
      expect(byId('j').from).toBeUndefined();
      expect(byId('j').to).toBeUndefined();
    });

    test('are copied, restyled, reordered and taken off together, each as one change', () => {
      show({ shapes: [rect, wing, other, joined] });
      tool('select');
      press(100, 75);
      press(350, 75, { shiftKey: true });
      press(225, 75, { shiftKey: true });
      expect(boxes()).toBe(3);
      button('copy').click();
      expect(changes).toHaveLength(1);
      const copies = board.data().shapes.slice(4);
      expect(copies.map((c) => c.type)).toEqual(['rect', 'rect', 'arrow']);
      expect(copies[0]).toMatchObject({ x: 120, y: 120, by: 'user' });
      // The copied line joins the copies.
      expect(copies[2]).toMatchObject({ from: copies[0].id, to: copies[1].id });
      // The copies are the chosen ones.
      key('Delete');
      expect(ids()).toEqual(['r', 'w', 'q', 'j']);

      press(100, 75);
      press(450, 225, { shiftKey: true });
      expect(button('insides').disabled).toBe(false);
      box.querySelector('.workbench-whiteboard-color[data-color="red"]').click();
      expect([byId('r').color, byId('w').color]).toEqual(['red', 'red']);
      box.querySelector('.workbench-whiteboard-inside[data-inside="teal"]').click();
      expect(byId('w').fill_color).toBe('teal');
      expect(byId('r').fill_color).toBeUndefined();

      button('front').click();
      expect(ids()).toEqual(['q', 'j', 'r', 'w']);
      expect(button('front').disabled).toBe(true);
      key('[');
      expect(ids()).toEqual(['r', 'w', 'q', 'j']);
      const before = changes.length;
      button('remove').click();
      expect(ids()).toEqual(['q', 'j']);
      expect(changes).toHaveLength(before + 1);
    });
  });

  describe('what is done to the chosen shape', () => {
    const rect = { id: 'r', type: 'rect', x: 100, y: 100, w: 200, h: 100, color: 'black', stroke: 6, fill: 'none', by: 'ai' };
    const wing = { id: 'w', type: 'path', color: 'navy', fill_color: 'orange', stroke: 6, by: 'ai',
      outline: [['M', 800, 400], ['L', 1000, 400], ['L', 1000, 500], ['Z']] };
    const press = (x, y) => {
      svgEl().dispatchEvent(new MouseEvent('pointerdown', { clientX: x, clientY: y, button: 0, bubbles: true }));
      pointer('pointerup', x, y);
    };
    const button = (name) => box.querySelector(`.workbench-whiteboard-${name}`);
    const key = (k, extra) => svgEl().dispatchEvent(new KeyboardEvent('keydown', Object.assign({ key: k, bubbles: true }, extra)));
    const ids = () => board.data().shapes.map((s) => s.id);

    test('has its buttons off until a shape is chosen, and the color inside for a path only', () => {
      show({ shapes: [rect, wing] });
      ['copy', 'front', 'back', 'remove'].forEach((name) => expect(button(name).disabled).toBe(true));
      expect(button('insides').disabled).toBe(true);
      tool('select');
      press(100, 75);
      expect(button('copy').disabled).toBe(false);
      expect(button('remove').disabled).toBe(false);
      // The first of two: it can go up, not down.
      expect(button('front').disabled).toBe(false);
      expect(button('back').disabled).toBe(true);
      expect(button('insides').disabled).toBe(true);
      press(450, 225);
      expect(button('insides').disabled).toBe(false);
      expect(button('front').disabled).toBe(true);
      tool('pen');
      expect(button('copy').disabled).toBe(true);
    });

    test('copies it a step down and right, over the others, as the user\'s and chosen in its place', () => {
      show({ shapes: [rect, wing] });
      tool('select');
      press(100, 75);
      button('copy').click();
      const shapes = board.data().shapes;
      expect(shapes).toHaveLength(3);
      expect(shapes[2]).toMatchObject({ type: 'rect', x: 120, y: 120, w: 200, h: 100, by: 'user' });
      expect(shapes[2].id).not.toBe('r');
      expect(shapes[0]).toMatchObject({ id: 'r', x: 100, y: 100, by: 'ai' });
      expect(changes).toHaveLength(1);
      // The copy is the chosen one: Delete takes it, not the first.
      key('Delete');
      expect(ids()).toEqual(['r', 'w']);
      // A path's copy has an outline of its own.
      press(450, 225);
      key('d', { ctrlKey: true });
      const copy = board.data().shapes[2];
      expect(copy.outline).toEqual([['M', 820, 420], ['L', 1020, 420], ['L', 1020, 520], ['Z']]);
      expect(board.data().shapes[1].outline).toEqual(wing.outline);
      expect(copy).toMatchObject({ color: 'navy', fill_color: 'orange' });
    });

    test('copies a line that joins shapes as a line of its own, joined to nothing', () => {
      show({ shapes: [rect, Object.assign({}, rect, { id: 'q', x: 600 }),
        { id: 'j', type: 'arrow', x1: 0, y1: 0, x2: 1, y2: 1, from: 'r', to: 'q', stroke: 6 }] });
      tool('select');
      press(225, 75);
      expect(box.querySelector('.workbench-whiteboard-selection')).not.toBeNull();
      button('copy').click();
      const copy = board.data().shapes[3];
      expect(copy.type).toBe('arrow');
      expect(copy.from).toBeUndefined();
      expect(copy.to).toBeUndefined();
      expect(board.data().shapes[2]).toMatchObject({ from: 'r', to: 'q' });
    });

    test('puts it over or under the others, by the buttons and by ] and [, each undone as one change', () => {
      show({ shapes: [rect, wing, { id: 't', type: 'text', x: 600, y: 600, text: 'Hi', size: 20 }] });
      tool('select');
      press(100, 75);
      button('front').click();
      expect(ids()).toEqual(['w', 't', 'r']);
      expect(button('front').disabled).toBe(true);
      // Already there: nothing changes and nothing is told.
      key(']');
      expect(changes).toHaveLength(1);
      key('[');
      expect(ids()).toEqual(['r', 'w', 't']);
      button('front').click();
      button('back').click();
      expect(ids()).toEqual(['r', 'w', 't']);
      box.querySelector('.workbench-whiteboard-undo').click();
      expect(ids()).toEqual(['w', 't', 'r']);
    });

    test('takes it off with its button', () => {
      show({ shapes: [rect, wing] });
      tool('select');
      press(100, 75);
      button('remove').click();
      expect(ids()).toEqual(['w']);
      expect(button('remove').disabled).toBe(true);
    });

    test('colors a path inside, or leaves it empty unless it has no line', () => {
      show({ shapes: [wing, { id: 'n', type: 'path', color: 'none', fill_color: 'red', outline: [['M', 0, 0], ['L', 40, 0], ['L', 40, 40], ['Z']] }] });
      tool('select');
      press(450, 225);
      const inside = (name) => box.querySelector(`.workbench-whiteboard-inside[data-inside="${name}"]`);
      expect(inside('orange').classList.contains('active')).toBe(true);
      inside('teal').click();
      expect(board.data().shapes[0]).toMatchObject({ color: 'navy', fill_color: 'teal' });
      inside('teal').click();
      expect(changes).toHaveLength(1);
      inside('none').click();
      expect(board.data().shapes[0].fill_color).toBeUndefined();
      expect(box.querySelector('[data-id="w"]').getAttribute('fill')).toBe('none');
      expect(inside('none').classList.contains('active')).toBe(true);
      // A path without a line keeps its inside: it would not be seen.
      press(10, 10);
      expect(board.data().shapes[1].id).toBe('n');
      inside('none').click();
      expect(board.data().shapes[1].fill_color).toBe('red');
      expect(changes).toHaveLength(2);
    });
  });

  // The points a drawn line goes through: its ends and its (rounded) turns.
  const pointsOf = (path) => path.getAttribute('d').match(/[MLQ][^MLQ]*/g).map((step) => [step[0], step.slice(1).trim().split(/\s+/).map(Number)])
    .filter(([command], i, all) => command !== 'L' || i === all.length - 1).map(([, n]) => n.slice(0, 2));

  describe('the routes and text sizes the server computes too', () => {
    const cases = JSON.parse(require('fs').readFileSync(path.join(__dirname, '../fixtures/whiteboard_route_cases.json'), 'utf8'));

    test.each(cases.routes.map((c) => [c.name, c]))('routes %s as the shared cases say', (_name, c) => {
      expect(window.WorkbenchWhiteboard.route(c.a, c.b, c.obstacles, { flow: c.flow, round: c.round, label: c.label })).toEqual(c.route);
    });

    test('sizes texts as the shared cases say', () => {
      cases.texts.forEach((c) => expect(window.WorkbenchWhiteboard.textSize(c.text, c.size)).toEqual(c.box));
    });
  });

  describe('lines that join shapes', () => {
    const two = (route, extra = {}) => [
      { id: 'a', type: 'rect', x: 100, y: 100, w: 160, h: 60 },
      { id: 'b', type: 'rect', x: 400, y: 300, w: 160, h: 60 },
      Object.assign({ id: 'j', type: 'arrow', x1: 0, y1: 0, x2: 0, y2: 0, from: 'a', to: 'b', route: route, stroke: 6 }, extra)
    ];
    const points = (id) => pointsOf(box.querySelector(`[data-id="${id}"] path`));

    test('the texts of two lines from one shape are each written by the shape their line leads to', () => {
      const to = (id, y) => [{ id: id, type: 'rect', x: 600, y: y, w: 160, h: 60 },
        { id: `to-${id}`, type: 'arrow', x1: 0, y1: 0, x2: 0, y2: 0, from: 'a', to: id, route: 'elbow', text: 'maybe', size: 40, stroke: 3 }];
      show({ shapes: [{ id: 'a', type: 'rect', x: 100, y: 200, w: 160, h: 60 }, ...to('up', 100), ...to('low', 300)] });
      const at = (id) => box.querySelector(`[data-id="${id}"] tspan`);
      expect([at('to-up'), at('to-low')].map((e) => Number(e.getAttribute('y')))).toEqual([130, 330]);
      expect(points('to-up')[1][0]).toBe(280);
    });

    test('a light fill is lighter in a dark color', () => {
      const fill = (color) => {
        show({ shapes: [{ id: 'a', type: 'rect', x: 100, y: 100, w: 160, h: 60, color: color, fill: 'light' }] });
        return Number(box.querySelector('[data-id="a"]').getAttribute('fill-opacity'));
      };
      expect(fill('navy')).toBeLessThan(fill('yellow'));
    });

    test('of two between the same shapes, the one that leads back goes round them', () => {
      show({ shapes: two('elbow').concat({ id: 'k', type: 'arrow', x1: 0, y1: 0, x2: 0, y2: 0, from: 'b', to: 'a', route: 'elbow', stroke: 3 }) });
      expect(points('j')).toEqual([[260, 130], [330, 130], [330, 330], [400, 330]]);
      expect(points('k')).toEqual([[480, 360], [480, 390], [180, 390], [180, 160]]);
    });

    test('goes with right angles round to the other shape when its route is elbow, and follows it', () => {
      show({ shapes: two('elbow') });
      expect(points('j')).toEqual([[260, 130], [330, 130], [330, 330], [400, 330]]);
      tool('select');
      box.querySelector('[data-id="b"]').dispatchEvent(new MouseEvent('pointerdown', { clientX: 240, clientY: 165, button: 0, bubbles: true }));
      pointer('pointermove', 290, 165);
      pointer('pointerup', 290, 165);
      expect(points('j')[3]).toEqual([500, 330]);
    });

    test('keeps a short arrow pointing the right way, with a head shorter than it', () => {
      show({ shapes: [{ id: 'a', type: 'rect', x: 100, y: 100, w: 160, h: 60 }, { id: 'b', type: 'rect', x: 270, y: 100, w: 160, h: 60 },
        { id: 'j', type: 'arrow', x1: 0, y1: 0, x2: 0, y2: 0, from: 'a', to: 'b', stroke: 6 }] });
      const [start, end] = points('j');
      expect(end[0]).toBeGreaterThan(start[0]);
      const head = box.querySelector('[data-id="j"] polygon').getAttribute('points').split(' ').map((p) => p.split(',').map(Number));
      // At most 0.4 of the arrow, but never under 6: still shorter than it.
      const headLength = Math.abs(head[0][0] - head[1][0]);
      expect(headLength).toBeLessThanOrEqual(Math.max(6, 0.4 * (end[0] - start[0])) + 0.1);
      expect(headLength).toBeLessThan(end[0] - start[0]);
    });

    test('writes a line\'s text on a box near its middle', () => {
      show({ shapes: two('elbow', { text: 'yes' }) });
      const group = box.querySelector('[data-id="j"]');
      expect(group.querySelector('text').textContent).toBe('yes');
      // The last step is the level one, at y 330, between x 280 and 400.
      expect(group.querySelector('tspan').getAttribute('x')).toBe('340');
      expect(group.querySelector('tspan').getAttribute('y')).toBe('330');
      expect(group.querySelector('rect').getAttribute('fill')).toBe('#ffffff');
    });
  });

  describe('boxes with a text, and arrows joining them', () => {
    const boxes = [
      { id: 'a', type: 'rect', x: 100, y: 100, w: 200, h: 100, text: 'Order', size: 20, color: 'blue', stroke: 6 },
      { id: 'b', type: 'ellipse', x: 600, y: 100, w: 200, h: 100, text: 'Ship\nit', size: 20, color: 'red', stroke: 6,
        fill: 'solid' },
      { id: 'j', type: 'arrow', x1: 200, y1: 150, x2: 700, y2: 150, from: 'a', to: 'b', stroke: 6 }
    ];

    test('writes a shape\'s text in its middle, light on a dark solid fill', () => {
      show({ shapes: boxes });
      const [a, b] = box.querySelectorAll('.workbench-whiteboard-shape');
      const text = a.querySelector('text');
      expect(text.getAttribute('text-anchor')).toBe('middle');
      expect(text.querySelector('tspan').getAttribute('x')).toBe('200');
      expect(text.querySelector('tspan').getAttribute('y')).toBe('150');
      expect(text.getAttribute('fill')).toBe('#2f6fd0');
      expect([...b.querySelectorAll('tspan')].map((t) => t.getAttribute('y'))).toEqual(['137.5', '162.5']);
      expect(b.querySelector('text').getAttribute('fill')).toBe('#ffffff');
    });

    test('draws a joining arrow between the edges of its shapes, and keeps it there as they move', () => {
      show({ shapes: boxes });
      // The ends of the joining line, as drawn.
      const ends = () => {
        const points = pointsOf(box.querySelector('[data-id="j"] path'));
        return { x1: points[0][0], y1: points[0][1], x2: points[points.length - 1][0], y2: points[points.length - 1][1] };
      };
      // From the rectangle's right edge (300) and the ellipse's left (600),
      // each 3 + 6 away.
      expect([ends().x1, ends().x2]).toEqual([309, 591]);
      tool('select');
      const rect = box.querySelector('[data-id="a"]');
      rect.dispatchEvent(new MouseEvent('pointerdown', { clientX: 100, clientY: 75, button: 0, bubbles: true }));
      pointer('pointermove', 100, 175);
      pointer('pointerup', 100, 175);
      expect(board.data().shapes[0]).toMatchObject({ y: 300 });
      expect(ends().y1).toBeGreaterThan(150);
      expect(board.data().shapes[2]).toMatchObject({ from: 'a', to: 'b' });
    });

    test('lets an arrow moved by itself go of the shapes it joined', () => {
      show({ shapes: boxes });
      tool('select');
      const arrow = box.querySelector('[data-id="j"] path');
      arrow.dispatchEvent(new MouseEvent('pointerdown', { clientX: 225, clientY: 75, button: 0, bubbles: true }));
      pointer('pointermove', 225, 100);
      pointer('pointerup', 225, 100);
      const moved = board.data().shapes[2];
      expect(moved).not.toHaveProperty('from');
      expect(moved).toMatchObject({ x1: 309, y1: 200, x2: 591, y2: 200 });
    });

    test('a text is typed in the size chosen, which the picker changes while it is typed', () => {
      show(null);
      tool('text');
      ['pointerdown', 'pointerup'].forEach((type) => box.querySelector('.workbench-whiteboard-canvas')
        .dispatchEvent(new MouseEvent(type, { clientX: 100, clientY: 100, button: 0, bubbles: true })));
      const input = box.querySelector('.workbench-whiteboard-input');
      expect(input).not.toBeNull();
      const before = parseFloat(input.style.fontSize);
      const press = new MouseEvent('mousedown', { bubbles: true, cancelable: true });
      box.querySelector('.workbench-whiteboard-sizes').dispatchEvent(press);
      expect(press.defaultPrevented).toBe(true);
      box.querySelector('.workbench-whiteboard-size[data-size="96"]').click();
      expect(parseFloat(input.style.fontSize)).toBeCloseTo(before * 96 / 40);
      expect(box.querySelector('.workbench-whiteboard-sizes').textContent).toBe('96');
      input.value = 'Plan';
      input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
      expect(board.data().shapes[0]).toMatchObject({ type: 'text', text: 'Plan', size: 96 });
    });

    test('a text keeps the size it was saved with, and is hidden on the board while it is written again', () => {
      [20, 24, 32, 40, 48, 72, 96].forEach((size) => {
        show({ shapes: [{ id: 't', type: 'text', x: 100, y: 100, text: 'Plan', size }] });
        tool('select');
        const drawn = () => box.querySelector('[data-id="t"]');
        drawn().dispatchEvent(new MouseEvent('dblclick', { clientX: 60, clientY: 60, bubbles: true }));
        const input = box.querySelector('.workbench-whiteboard-input');
        expect(box.querySelector('.workbench-whiteboard-sizes').textContent).toBe(String(size));
        expect(drawn().classList.contains('is-typed')).toBe(true);
        input.value = 'Plans';
        input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
        expect(board.data().shapes[0]).toMatchObject({ text: 'Plans', size });
        expect(drawn().classList.contains('is-typed')).toBe(false);
      });
    });

    test('writes a box\'s text again on a double click, and takes it off when left empty', () => {
      show({ shapes: boxes });
      tool('select');
      const twice = () => box.querySelector('[data-id="a"]')
        .dispatchEvent(new MouseEvent('dblclick', { clientX: 100, clientY: 75, bubbles: true }));
      twice();
      let input = box.querySelector('.workbench-whiteboard-input');
      expect(input.value).toBe('Order');
      input.value = 'Order\nreceived';
      input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
      expect(board.data().shapes[0]).toMatchObject({ text: 'Order\nreceived', size: 20 });
      twice();
      input = box.querySelector('.workbench-whiteboard-input');
      input.value = '';
      input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
      expect(board.data().shapes[0]).not.toHaveProperty('text');
    });

    test('paints the boxes\' texts in their middles, and the arrow at the edges', () => {
      show({ shapes: boxes });
      const calls = [];
      const context = new Proxy({}, {
        get: (_, name) => (typeof name === 'string' && !['fillStyle', 'strokeStyle', 'lineWidth', 'font', 'textBaseline',
          'textAlign', 'lineCap', 'lineJoin', 'globalAlpha'].includes(name) ? (...args) => calls.push([name, ...args]) : undefined),
        set: () => true
      });
      board.paint(context, 1600, 1000);
      expect(calls).toContainEqual(['fillText', 'Order', 200, 150]);
      expect(calls).toContainEqual(['fillText', 'it', 700, 162.5]);
      expect(calls).toContainEqual(['moveTo', 309, 150]);
    });
  });

  test('zooms the view only: the board, its shapes and where a press lands on them stay', () => {
    show({ shapes: [{ id: 'a', type: 'rect', x: 100, y: 100, w: 200, h: 100 }] });
    const sheet = box.querySelector('.workbench-whiteboard-sheet');
    const level = box.querySelector('.workbench-whiteboard-zoom-level');
    const zoomIn = box.querySelector('.workbench-whiteboard-zoom-in');
    expect(level.textContent).toBe('100%');
    expect(box.querySelector('.workbench-whiteboard-zoom-out').disabled).toBe(true);
    zoomIn.click();
    zoomIn.click();
    expect(level.textContent).toBe('150%');
    expect(svgEl().style.width).toBe('150%');
    expect(sheet.dataset.zoomed).toBe('true');
    // Shown 1.5 times as large: a press at 300, 150 on screen is at 400, 200
    // on the board.
    svgEl().getBoundingClientRect = () => ({ left: 0, top: 0, width: 1200, height: 750 });
    pointer('pointerdown', 300, 150);
    pointer('pointermove', 330, 150);
    pointer('pointerup', 330, 150);
    expect(board.data().shapes[1].points[0]).toEqual([400, 200]);
    sheet.dispatchEvent(new WheelEvent('wheel', { deltaY: -500, ctrlKey: true, bubbles: true, cancelable: true }));
    expect(level.textContent).toBe('300%');
    expect(zoomIn.disabled).toBe(true);
    level.click();
    expect(level.textContent).toBe('100%');
    expect(sheet.dataset.zoomed).toBe('false');
    expect(board.data().shapes[0]).toMatchObject({ x: 100, y: 100, w: 200, h: 100 });
  });

  // The shared setup's Blob is a stand-in and jsdom has no TextEncoder:
  // Node's own are used where a file is made.
  function withNodeBlob(run) {
    const blob = global.Blob;
    const encoder = global.TextEncoder;
    global.Blob = require('buffer').Blob;
    global.TextEncoder = require('util').TextEncoder;
    return Promise.resolve().then(run).finally(() => {
      global.Blob = blob;
      global.TextEncoder = encoder;
    });
  }

  test('writes the board out as an SVG named after it', () => withNodeBlob(async () => {
    const stand = global.XMLSerializer;
    global.XMLSerializer = function Serializer() { this.serializeToString = (node) => node.outerHTML; };
    const saved = [];
    try {
      box = document.createElement('div');
      document.body.appendChild(box);
      window.WorkbenchWhiteboard.show(box, { shapes: [{ id: 'a', type: 'text', x: 5, y: 5, text: 'Plan', size: 20 }] },
        { name: 'whiteboard-2.wb.json', save: (blob, name) => saved.push([blob, name]) }).exportAs('svg');
    } finally {
      global.XMLSerializer = stand;
    }
    expect(saved).toHaveLength(1);
    const [blob, name] = saved[0];
    expect(name).toBe('whiteboard-2.svg');
    expect(blob.type).toBe('image/svg+xml');
    const text = await blob.text();
    expect(text.startsWith('<?xml version="1.0" encoding="UTF-8"?>')).toBe(true);
    expect(text).toContain('Plan');
  }));

  test('makes a PDF of one page holding the picture, every offset where it says', () => withNodeBlob(async () => {
    // The shared setup's Uint8Array is a stand-in: Node's Buffer is one.
    const jpeg = require('buffer').Buffer.from([0xff, 0xd8, 1, 2, 3, 0xff, 0xd9]);
    // Read with Node's Buffer: the Blob's bytes are Node's, not the page's.
    const bytes = require('buffer').Buffer.from(await window.WorkbenchWhiteboard.pdfOf(jpeg, 3200, 2000).arrayBuffer());
    const text = bytes.toString('latin1');
    expect(text.startsWith('%PDF-1.4')).toBe(true);
    expect(text).toContain('/MediaBox [0 0 800 500]');
    expect(text).toContain('/Width 3200 /Height 2000');
    expect(text).toContain(`/Length ${jpeg.length}`);
    const xref = Number(text.match(/startxref\n(\d+)/)[1]);
    expect(text.slice(xref, xref + 4)).toBe('xref');
    const offsets = [...text.slice(xref).matchAll(/^(\d{10}) 00000 n $/gm)].map((m) => Number(m[1]));
    expect(offsets).toHaveLength(5);
    offsets.forEach((offset, i) => expect(text.slice(offset, offset + 8)).toBe(`${i + 1} 0 obj\n`));
    const start = text.indexOf('stream\n') + 7;
    expect([...bytes.subarray(start, start + jpeg.length)]).toEqual([...jpeg]);
  }));

  test('undoes and redoes, and clears the board as one change', () => {
    show({ shapes: [{ id: 'a', type: 'line', x1: 0, y1: 0, x2: 10, y2: 10 }] });
    box.querySelector('.workbench-whiteboard-clear').click();
    expect(board.data().shapes).toHaveLength(0);
    box.querySelector('.workbench-whiteboard-undo').click();
    expect(board.data().shapes).toHaveLength(1);
    box.querySelector('.workbench-whiteboard-redo').click();
    expect(board.data().shapes).toHaveLength(0);
    expect(changes).toHaveLength(3);
  });

  test('erases the shape under the pointer', () => {
    show({ shapes: [{ id: 'a', type: 'rect', x: 0, y: 0, w: 100, h: 100 }, { id: 'b', type: 'rect', x: 500, y: 500, w: 10, h: 10 }] });
    tool('eraser');
    const target = box.querySelector('[data-id="a"]');
    document.elementFromPoint = () => target;
    pointer('pointerdown', 5, 5);
    pointer('pointerup', 5, 5);
    expect(board.data().shapes.map((s) => s.id)).toEqual(['b']);
    delete document.elementFromPoint;
  });

  test('paints the board on a canvas, white under its shapes', () => {
    show({ shapes: [{ id: 'a', type: 'text', x: 5, y: 5, text: 'Hi\nthere', size: 20 },
      { id: 'b', type: 'arrow', x1: 0, y1: 0, x2: 100, y2: 0 }] });
    const calls = [];
    const context = new Proxy({}, {
      get: (_, name) => (typeof name === 'string' && !['fillStyle', 'strokeStyle', 'lineWidth', 'font', 'textBaseline',
        'lineCap', 'lineJoin', 'globalAlpha'].includes(name) ? (...args) => calls.push([name, ...args]) : undefined),
      set: () => true
    });
    board.paint(context, 800, 500);
    expect(calls[0]).toEqual(['save']);
    expect(calls).toContainEqual(['fillRect', 0, 0, 800, 500]);
    expect(calls).toContainEqual(['scale', 0.5, 0.5]);
    expect(calls.filter((c) => c[0] === 'fillText').map((c) => c[1])).toEqual(['Hi', 'there']);
    expect(calls.filter((c) => c[0] === 'closePath')).toHaveLength(1);
  });

  test('gives the board as an SVG to show, its texts as text and nothing that runs', () => {
    // The shared setup's stand-in serializes nothing: the element's markup
    // stands in for it here.
    const stand = global.XMLSerializer;
    global.XMLSerializer = function Serializer() { this.serializeToString = (node) => node.outerHTML; };
    let text;
    try {
      text = window.WorkbenchWhiteboard.svgText({ shapes: [{ id: 'a', type: 'text', x: 5, y: 5, text: '<script>x</script>' },
        { id: 'b', type: 'ellipse', x: 0, y: 0, w: 10, h: 10 }] });
    } finally {
      global.XMLSerializer = stand;
    }
    const doc = new DOMParser().parseFromString(text, 'image/svg+xml');
    expect(doc.documentElement.getAttribute('viewBox')).toBe('0 0 1600 1000');
    expect(doc.querySelector('script')).toBeNull();
    expect(doc.querySelector('text').textContent).toBe('<script>x</script>');
    expect(doc.querySelectorAll('ellipse')).toHaveLength(1);
  });

  test('loads another board in place, letting go of what could be undone', () => {
    show({ shapes: [] });
    tool('rect');
    pointer('pointerdown', 0, 0);
    pointer('pointermove', 50, 50);
    pointer('pointerup', 50, 50);
    board.load({ shapes: [{ id: 'z', type: 'line', x1: 0, y1: 0, x2: 1, y2: 1 }] });
    expect(board.data().shapes.map((s) => s.id)).toEqual(['z']);
    expect(box.querySelector('.workbench-whiteboard-undo').disabled).toBe(true);
  });
});

// A board drawn on a picture: the sheet the server gave it, the picture
// under its shapes once it is had, and nothing painted or written out
// without it.
describe('WorkbenchWhiteboard on a picture', () => {
  const tall = { version: 2, width: 1200, height: 1600, shapes: [],
    background: { sha256: 'a'.repeat(64), content_type: 'image/png', pixel_width: 300, pixel_height: 400, orientation: 1 } };
  const flush = async () => { for (let i = 0; i < 5; i += 1) await new Promise((r) => setTimeout(r, 0)); };
  let box;
  let drawn;
  let closed;

  beforeEach(() => {
    drawn = [];
    closed = 0;
    jest.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => ({
      drawImage: (...args) => drawn.push(args)
    }));
    HTMLCanvasElement.prototype.toBlob = function toBlob(done, type) { done(new Blob(['x'], { type: type })); };
    jest.spyOn(HTMLCanvasElement.prototype, 'toDataURL').mockImplementation(() => 'data:image/png;base64,UElD');
    global.URL.createObjectURL = jest.fn(() => 'blob:picture');
    global.URL.revokeObjectURL = jest.fn();
  });

  afterEach(() => {
    if (box) box.remove();
    box = null;
    jest.restoreAllMocks();
    delete HTMLCanvasElement.prototype.toBlob;
    delete global.createImageBitmap;
  });

  // Decodes a picture of width × height pixels.
  function decodes(width, height) {
    global.createImageBitmap = jest.fn(async () => ({ width: width, height: height, close: () => { closed += 1; } }));
  }

  function show(data, loadPicture) {
    box = document.createElement('div');
    document.body.appendChild(box);
    const board = window.WorkbenchWhiteboard.show(box, data, { loadPicture: loadPicture, name: 'whiteboard-1.wb.json',
      save: (blob, name) => box.saved.push([blob, name]) });
    box.saved = [];
    box.querySelector('svg').getBoundingClientRect = () => ({ left: 0, top: 0, width: 600, height: 800 });
    return board;
  }

  const note = () => box.querySelector('.workbench-whiteboard-picture-note');

  test('takes the sheet the server gave it, and saves as a board on a picture', () => {
    decodes(300, 400);
    const board = show(tall, () => Promise.resolve(new Blob(['p'], { type: 'image/png' })));
    expect(box.querySelector('svg').getAttribute('viewBox')).toBe('0 0 1200 1600');
    expect(box.querySelector('.workbench-whiteboard-sheet').style.getPropertyValue('--wb-aspect')).toBe('1200 / 1600');
    expect(board.size()).toEqual({ width: 1200, height: 1600 });
    box.querySelector('[data-tool="rect"]').click();
    const svgEl = box.querySelector('svg');
    [['pointerdown', 0, 0], ['pointermove', 300, 400], ['pointerup', 300, 400]].forEach(([type, x, y]) => {
      svgEl.dispatchEvent(new MouseEvent(type, { clientX: x, clientY: y, button: 0, bubbles: true }));
    });
    const data = board.data();
    expect(data).toMatchObject({ version: 2, width: 1200, height: 1600 });
    expect(data.background).toBeUndefined();
    expect(data.shapes[0]).toMatchObject({ type: 'rect', x: 0, y: 0, w: 600, h: 800 });
  });

  test('draws the picture under the shapes once it is had, turned as it says, and paints it with them', async () => {
    decodes(300, 400);
    const board = show(tall, () => Promise.resolve(new Blob(['p'], { type: 'image/png' })));
    expect(board.pictureReady()).toBe(false);
    expect(note().hidden).toBe(false);
    await flush();
    expect(global.createImageBitmap).toHaveBeenCalledWith(expect.anything(), { imageOrientation: 'from-image' });
    expect(closed).toBe(1);
    expect(board.pictureReady()).toBe(true);
    expect(note().hidden).toBe(true);
    const image = box.querySelector('.workbench-whiteboard-picture image');
    expect(image.getAttribute('href')).toBe('blob:picture');
    expect([image.getAttribute('width'), image.getAttribute('height')]).toEqual(['1200', '1600']);
    const svgEl = box.querySelector('svg');
    expect(svgEl.firstChild.getAttribute('class')).toBe('workbench-whiteboard-picture');
    const calls = [];
    const context = new Proxy({}, {
      get: (_, name) => (typeof name === 'string' && !['fillStyle', 'strokeStyle', 'lineWidth', 'font', 'textBaseline',
        'lineCap', 'lineJoin', 'globalAlpha'].includes(name) ? (...args) => calls.push([name, ...args]) : undefined),
      set: () => true
    });
    expect(board.paint(context, 600, 800)).toBe(true);
    expect(calls).toContainEqual(['scale', 0.5, 0.5]);
    expect(calls.find((c) => c[0] === 'drawImage').slice(2)).toEqual([0, 0, 1200, 1600]);
  });

  test('paints and writes out nothing when the picture cannot be had, or has other proportions', async () => {
    for (const [width, height, load] of [[300, 400, () => Promise.reject(new Error('410'))],
      [400, 300, () => Promise.resolve(new Blob(['p'], { type: 'image/png' }))]]) {
      decodes(width, height);
      const board = show(tall, load);
      await flush();
      expect(board.pictureReady()).toBe(false);
      expect(note().hidden).toBe(false);
      expect(note().textContent).toContain('could not be shown');
      expect(board.paint({ save: () => { throw new Error('painted'); } }, 600, 800)).toBe(false);
      board.exportAs('png');
      expect(box.saved).toHaveLength(0);
      box.remove();
    }
  });

  test('asks for the picture again after it could not be had', async () => {
    decodes(300, 400);
    let tries = 0;
    const board = show(tall, () => { tries += 1; return tries === 1 ? Promise.reject(new Error('expired'))
      : Promise.resolve(new Blob(['p'], { type: 'image/png' })); });
    await flush();
    expect(board.pictureReady()).toBe(false);
    board.retryPicture();
    await flush();
    expect(board.pictureReady()).toBe(true);
    expect(tries).toBe(2);
  });

  test('needs no picture for a plain board', () => {
    const load = jest.fn();
    const board = show({ shapes: [] }, load);
    expect(board.pictureReady()).toBe(true);
    expect(load).not.toHaveBeenCalled();
    expect(note().hidden).toBe(true);
  });

  test('writes the SVG out with the picture in it, and shows one without the picture on gray', async () => {
    const stand = global.XMLSerializer;
    global.XMLSerializer = function Serializer() { this.serializeToString = (node) => node.outerHTML; };
    try {
      const shown = new DOMParser().parseFromString(window.WorkbenchWhiteboard.svgText(tall), 'image/svg+xml');
      expect(shown.documentElement.getAttribute('viewBox')).toBe('0 0 1200 1600');
      expect(shown.querySelector('image')).toBeNull();
      expect(shown.querySelector('rect').getAttribute('fill')).toBe('#e9edf1');
      const kept = new DOMParser().parseFromString(window.WorkbenchWhiteboard.svgText(tall, 'data:image/png;base64,UElD'),
        'image/svg+xml');
      expect(kept.querySelector('image').getAttribute('href')).toBe('data:image/png;base64,UElD');
    } finally {
      global.XMLSerializer = stand;
    }
  });
});

/**
 * @jest-environment jsdom
 */
// An earlier turn's work screen, shown from its card: a banner saying which
// turn it is and that the AI sees the present one, the items of that desk
// tagged, a line for those that changed or are gone, an image still the same
// shown with the marks it had then, and Into Now for what can be brought.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('WorkbenchTurn', () => {
  let box;

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = '<div id="box"></div>';
    box = document.getElementById('box');
    require(js('monadic/workbench-turn.js'));
  });

  const data = {
    status: 'ok', by: 'agent', put_away: 2,
    items: [
      { id: 'i_a', kind: 'file', preview: 'image', name: 'plan.png', place: 'current', by: 'agent', now: 'same',
        marks: [{ id: 'm_aaaaaa', rev: 1, shape: 'ellipse', rect: { x: 0.1, y: 0.2, w: 0.3, h: 0.4 } }] },
      { id: 'i_b', kind: 'file', preview: 'text', name: 'notes.txt', place: 'latest', by: 'user', now: 'changed' },
      { id: 'i_c', kind: 'file', preview: 'pdf', name: 'gone.pdf', place: 'previous', by: 'user', now: 'gone' }
    ],
    assets: { i_a: '/workbench/asset/a' }
  };

  test('shows read-only terminal output and omissions without desk items', () => {
    require(js('monadic/workbench-terminal.js'));
    const terminal = { omitted: 2, runs: [{ input: 'echo', output_lines: ['<b>plain</b>'] }] };
    window.WorkbenchTurn.show(box, { terminal }, { area: 'terminal' });
    expect(box.textContent).toContain('Older runs omitted: 2');
    expect(box.textContent).toContain('<b>plain</b>');
    expect(box.querySelector('b')).toBeNull();
    expect(window.WorkbenchTerminal.held()).toBeNull();
    window.WorkbenchTurn.show(box, { terminal: { omitted: 3, runs: [] } }, { area: 'terminal' });
    expect(box.textContent).toContain('Older runs omitted: 3');
  });

  test('says which turn it is, and goes back', () => {
    const back = jest.fn();
    window.WorkbenchTurn.show(box, data, { turn: '3', back });
    expect(box.querySelector('.workbench-turn-title').textContent.trim()).toBe("The work screen at T3 (the AI's reply)");
    expect(box.querySelector('.workbench-turn-banner').textContent).not.toContain('bring it into Now');
    box.querySelector('.workbench-turn-back').click();
    expect(back).toHaveBeenCalled();
  });

  test('lists the items in their order, tagged, with a line for one changed or gone, and how many were put away', () => {
    window.WorkbenchTurn.show(box, data, { turn: '3' });
    const items = Array.from(box.querySelectorAll('.workbench-turn-item'));
    expect(items.map((n) => n.dataset.item)).toEqual(['i_a', 'i_b', 'i_c']);
    expect(items.map((n) => n.querySelector('.workbench-item-tag').textContent)).toEqual(['AI', 'You', 'You']);
    expect(items[1].querySelector('.workbench-turn-state').textContent).toContain('Changed since this turn');
    expect(items[2].querySelector('.workbench-turn-state').textContent).toBe('No longer on the work screen.');
    expect(box.querySelector('.workbench-turn-away').textContent).toBe('2 put away then');
  });

  test('lists a picture sent with the message that can no longer be read, as sent, without an image', () => {
    const items = [
      { id: 'sent_p1', kind: 'image', area: 'browser', place: 'current', by: 'user', sent: true, preview: 'image', now: 'same' },
      { id: 'sent_p2', kind: 'image', area: 'browser', place: 'current', by: 'user', sent: true, now: 'gone' }
    ];
    window.WorkbenchTurn.show(box, { status: 'ok', by: 'agent', items: items, assets: { sent_p1: 'data:image/png;base64,AA==' } }, {});
    const lost = box.querySelector('.workbench-turn-item[data-item="sent_p2"]');
    expect(lost.querySelector('.workbench-turn-name').textContent.trim()).toBe('The picture sent with the message');
    expect(lost.querySelector('.workbench-turn-state').textContent).toBe('This picture can no longer be read.');
    expect(lost.querySelector('img')).toBeNull();
    expect(box.querySelector('.workbench-turn-item[data-item="sent_p1"] img')).not.toBeNull();
  });

  test('lists a record with a place under Latest (previous) last, each place newest first', () => {
    const items = [
      { id: 'i_c1', kind: 'file', preview: 'text', name: 'c1.txt', place: 'previous', by: 'user', now: 'same' },
      { id: 'i_a1', kind: 'file', preview: 'text', name: 'a1.txt', place: 'current', by: 'user', now: 'same' },
      { id: 'i_b1', kind: 'file', preview: 'text', name: 'b1.txt', place: 'latest', by: 'agent', now: 'same' },
      { id: 'i_a2', kind: 'file', preview: 'text', name: 'a2.txt', place: 'current', by: 'user', now: 'same' },
      { id: 'i_b2', kind: 'file', preview: 'text', name: 'b2.txt', place: 'latest', by: 'agent', now: 'same' }
    ];
    window.WorkbenchTurn.show(box, { status: 'ok', by: 'user', items: items, assets: {} }, {});
    expect(Array.from(box.querySelectorAll('.workbench-turn-item')).map((n) => n.dataset.item))
      .toEqual(['i_a2', 'i_a1', 'i_b2', 'i_b1', 'i_c1']);
  });

  test('shows an image still the same with the marks it had then, lighter, and nothing for others', () => {
    window.WorkbenchTurn.show(box, data, {});
    const img = box.querySelector('.workbench-turn-item[data-item="i_a"] img');
    expect(img.getAttribute('src')).toBe('/workbench/asset/a');
    const mark = box.querySelector('.workbench-turn-item[data-item="i_a"] .workbench-mark-earlier');
    expect(mark.classList.contains('is-ellipse')).toBe(true);
    expect([mark.style.left, mark.style.top, mark.style.width, mark.style.height]).toEqual(['10%', '20%', '30%', '40%']);
    expect(box.querySelector('.workbench-turn-item[data-item="i_b"] img')).toBeNull();
  });

  test('paints what an image had drawn on it then over the image', () => {
    require(js('monadic/workbench-whiteboard.js'));
    const painted = [];
    const getContext = jest.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => new Proxy({}, {
      get: (_t, name) => (...args) => { painted.push(String(name)); return { width: 10 }; }, set: () => true
    }));
    try {
      const drawnData = Object.assign({}, data, { items: [Object.assign({}, data.items[0],
        { drawing: { digests: ['d'.repeat(64)], shapes: [{ id: 's1', type: 'rect', x: 10, y: 10, w: 100, h: 50 }] } })] });
      window.WorkbenchTurn.show(box, drawnData, {});
      const img = box.querySelector('.workbench-turn-item img');
      Object.defineProperty(img, 'naturalWidth', { value: 300 });
      Object.defineProperty(img, 'naturalHeight', { value: 400 });
      img.dispatchEvent(new Event('load'));
      const canvas = box.querySelector('.workbench-turn-drawing');
      expect([canvas.width, canvas.height]).toEqual([300, 400]);
      expect(painted).toContain('rect');
    } finally {
      getContext.mockRestore();
      delete window.WorkbenchWhiteboard;
    }
  });

  test('shows the open whiteboard of a turn as the image of its copy, labelled by the turn, no board where the turn sent none, and the board drawn from its file where no image was given', async () => {
    window.WorkbenchRender = { draw: jest.fn(() => ({ done: Promise.resolve(), dispose: jest.fn() })) };
    try {
      window.WorkbenchTurn.show(box, { status: 'ok', by: 'user', items: [
        { id: 'i_wb', kind: 'file', render: 'whiteboard', preview: 'image', name: 'whiteboard-1.wb.json', place: 'current',
          by: 'user', now: 'same' }
      ], assets: { i_wb: '/workbench/asset/copy' }, renders: {} }, {});
      const parts = box.querySelectorAll('.workbench-turn-item');
      expect(parts).toHaveLength(1);
      expect(parts[0].querySelector('img').getAttribute('src')).toBe('/workbench/asset/copy');
      expect(box.querySelector('.workbench-rendered')).toBeNull();

      window.WorkbenchTurn.show(box, { status: 'ok', by: 'user', items: [], assets: {}, renders: {} }, {});
      expect(box.querySelector('.workbench-turn-item')).toBeNull();

      // A board with no picture given is drawn from its file, still at
      // that version, and labelled by the turn, not by its file.
      global.fetch = jest.fn(() => Promise.resolve({ ok: true, text: () => Promise.resolve('{"shapes":[]}') }));
      window.WorkbenchTurn.show(box, { status: 'ok', by: 'agent', items: [
        { id: 'i_wb', kind: 'file', render: 'whiteboard', preview: 'text', name: 'whiteboard-1.wb.json', place: 'current',
          by: 'user', now: 'same' }
      ], assets: {}, renders: { i_wb: '/workbench/asset/board' } }, { turn: '3' });
      const listed = box.querySelectorAll('.workbench-turn-item');
      expect(listed).toHaveLength(1);
      expect(listed[0].querySelector('.workbench-turn-name').textContent.trim()).toBe('The whiteboard at T3');
      expect(listed[0].querySelector('.workbench-rendered')).not.toBeNull();
      await new Promise((resolve) => setTimeout(resolve, 0));
      expect(global.fetch).toHaveBeenCalledWith('/workbench/asset/board', expect.anything());
      expect(window.WorkbenchRender.draw).toHaveBeenCalledWith(expect.anything(), 'whiteboard', '{"shapes":[]}', expect.anything());
    } finally {
      delete window.WorkbenchRender;
      delete global.fetch;
    }
  });

  test('shows the open browser of a turn as the picture the turn left of it, with its address', () => {
    window.WorkbenchTurn.show(box, { status: 'ok', by: 'agent', items: [
      { id: 'i_br', kind: 'browser', name: 'Search', url: 'https://example.com/search', place: 'current', by: 'user',
        now: 'same', preview: 'image' }
    ], assets: { i_br: '/workbench/asset/picture' } }, {});
    const parts = box.querySelectorAll('.workbench-turn-item');
    expect(parts).toHaveLength(1);
    expect(parts[0].querySelector('.workbench-turn-name').textContent).toContain('The browser (open then)');
    expect(parts[0].textContent).toContain('https://example.com/search');
    expect(parts[0].querySelector('img').getAttribute('src')).toBe('/workbench/asset/picture');
    expect(box.querySelector('iframe, canvas, video')).toBeNull();
  });

  test('offers no way to bring an item into Now from the turn (the drawer is the way)', () => {
    window.WorkbenchTurn.show(box, data, {});
    expect(box.querySelector('.workbench-turn-bring')).toBeNull();
  });

  test('shows open what is still as it was: a drawing drawn, a text, a video to play', async () => {
    const drawn = [];
    window.WorkbenchRender = { draw: (into, kind, text) => { drawn.push([kind, text]); into.textContent = `drawn ${kind}`; return { done: Promise.resolve(), dispose: jest.fn() }; } };
    global.fetch = jest.fn((url) => Promise.resolve({ ok: true, text: () => Promise.resolve(url.endsWith('svg') ? '<svg/>' : 'line one') }));
    try {
      window.WorkbenchTurn.show(box, {
        status: 'ok', by: 'agent',
        items: [
          { id: 'i_s', kind: 'file', preview: 'text', render: 'svg', name: 'a.svg', by: 'agent', now: 'same' },
          { id: 'i_t', kind: 'file', preview: 'text', name: 'notes.txt', by: 'user', now: 'same' },
          { id: 'i_v', kind: 'file', preview: 'video', name: 'clip.mp4', by: 'user', now: 'same' },
          { id: 'i_g', kind: 'file', preview: 'text', render: 'svg', name: 'gone.svg', by: 'user', now: 'gone' }
        ],
        assets: { i_t: '/workbench/asset/t', i_v: '/workbench/asset/v', i_s: '/workbench/asset/s' },
        renders: { i_s: '/workbench/render/svg', i_g: '/workbench/render/g' }
      }, {});
      await new Promise((r) => setTimeout(r, 0));
      const part = (id) => box.querySelector(`.workbench-turn-item[data-item="${id}"]`);
      expect(drawn).toEqual([['svg', '<svg/>']]);
      expect(part('i_s').querySelector('.workbench-rendered').textContent).toBe('drawn svg');
      expect(part('i_t').querySelector('pre').textContent).toBe('line one');
      expect(part('i_v').querySelector('.workbench-sizable > video').getAttribute('src')).toBe('/workbench/asset/v');
      expect(part('i_g').querySelector('.workbench-rendered')).toBeNull();
    } finally {
      delete window.WorkbenchRender;
      delete global.fetch;
    }
  });

  test('says when the turn was not recorded, or held nothing', () => {
    window.WorkbenchTurn.show(box, { status: 'none', by: 'user' }, {});
    expect(box.querySelector('.workbench-turn-none').textContent).toBe('The work screen of this turn was not recorded.');
    window.WorkbenchTurn.show(box, { status: 'ok', by: 'user', items: [] }, {});
    expect(box.querySelector('.workbench-turn-none').textContent).toBe('Nothing was on the desk.');
  });
  test('shows the browser open then and the pages a turn kept by their address, with no live view', () => {
    window.WorkbenchTurn.show(box, { status: 'ok', by: 'user', items: [
      { id: 'i_br', kind: 'browser', name: 'Search', url: 'https://example.com/search', place: 'current', by: 'user', now: 'changed' },
      { id: 'i_pg', kind: 'page', name: 'Docs', url: 'https://example.com/docs', status: 'link', place: 'latest', by: 'agent', now: 'same' }
    ] }, {});
    const parts = box.querySelectorAll('.workbench-turn-item');
    expect(parts[0].querySelector('.workbench-turn-name').textContent).toContain('The browser (open then)');
    expect(parts[0].textContent).toContain('https://example.com/search');
    expect(parts[0].textContent).toContain('Search');
    expect(parts[1].textContent).toContain('https://example.com/docs');
    expect(box.querySelector('iframe, canvas, video')).toBeNull();
  });

  test('opens a PDF still the same, says how many marks it had, and lets it go with the view', async () => {
    const bytes = new ArrayBuffer(4);
    const handle = { dispose: jest.fn() };
    window.WorkbenchPdf = { show: jest.fn(() => handle) };
    global.fetch = jest.fn(() => Promise.resolve({ ok: true, arrayBuffer: () => Promise.resolve(bytes) }));
    const pdf = { id: 'i_p', kind: 'file', preview: 'pdf', name: 'paper.pdf', place: 'current', by: 'user', now: 'same', marks: [{ id: 'm_a' }] };
    window.WorkbenchTurn.show(box, { status: 'ok', by: 'user', items: [pdf], assets: { i_p: '/workbench/asset/p' } }, {});
    await new Promise((r) => setTimeout(r, 0));
    expect(global.fetch.mock.calls[0][0]).toBe('/workbench/asset/p');
    expect(window.WorkbenchPdf.show).toHaveBeenCalledWith(box.querySelector('.workbench-pdf'), bytes);
    expect(box.querySelector('.workbench-turn-state').textContent).toBe('1 marks then');
    window.WorkbenchTurn.forget();
    expect(handle.dispose).toHaveBeenCalled();
    delete window.WorkbenchPdf;
  });

  test('does not open a PDF that arrives after another turn is shown', async () => {
    window.WorkbenchPdf = { show: jest.fn(() => ({ dispose: () => {} })) };
    let arrive;
    global.fetch = jest.fn(() => new Promise((resolve) => { arrive = resolve; }));
    const pdf = { id: 'i_p', kind: 'file', preview: 'pdf', name: 'paper.pdf', place: 'current', by: 'user', now: 'same' };
    window.WorkbenchTurn.show(box, { status: 'ok', by: 'user', items: [pdf], assets: { i_p: '/workbench/asset/p' } }, {});
    window.WorkbenchTurn.show(box, { status: 'ok', by: 'user', items: [], assets: {} }, {});
    arrive({ ok: true, arrayBuffer: () => Promise.resolve(new ArrayBuffer(4)) });
    await new Promise((r) => setTimeout(r, 0));
    expect(window.WorkbenchPdf.show).not.toHaveBeenCalled();
    delete window.WorkbenchPdf;
  });
});

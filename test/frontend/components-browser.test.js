const { execFileSync } = require('child_process');
const path = require('path');

// What components.js reads of an application's page, in a real browser.
const LIMITS = { read: 300, elements: 5000, characters: 4000, text: 80 };

function read(html, limits = LIMITS) {
  const driver = path.join(__dirname, 'support', 'components-browser.mjs');
  return JSON.parse(execFileSync(process.execPath, [driver], { input: JSON.stringify({ html, limits }), timeout: 30000 }).toString());
}
const said = (html) => read(html).components.map((c) => [c.kind, c.text.replace(/\s+/g, ' ').trim()]);

describe('the components of an application in view', () => {
  test('are its controls, headings and texts, with what they say', () => {
    const { view, components } = read(`<body style="margin:0"><h1>Study Timer</h1><p>Work, <b>then</b> rest</p>
      <button style="position:absolute;left:80px;top:300px;width:160px;height:60px"><svg width="10" height="10"></svg><span style="pointer-events:none">Start</span></button>
      <button disabled>Pause</button><input type="submit" value="Send"><a href="#x">Help</a>
      <canvas width="50" height="50"></canvas></body>`);
    expect(view).toEqual({ w: 800, h: 600, x: 0, y: 0, scale: 1 });
    expect(components.map((c) => [c.kind, c.text.trim(), c.disabled])).toEqual([
      ['heading', 'Study Timer', false], ['text', 'Work, then rest', false], ['button', 'Start', false],
      ['button', 'Pause', true], ['button', 'Send', false], ['link', 'Help', false], ['canvas', '', false]
    ]);
    expect(components[2]).toMatchObject({ x: 80, y: 300, w: 160, h: 60 });
    // A heading is as wide as its words, not as its line.
    expect(components[0].w).toBeLessThan(400);
  });

  test('leave out what was typed or chosen', () => {
    const got = said(`<label>Name <input value="typed-1"></label><label>Mail <input placeholder="you@example"></label>
      <textarea>typed-2</textarea><label>City <select><option>chosen-1</option><option selected>chosen-2</option></select></label>
      <h2>Notes <span contenteditable>typed-3</span></h2><div contenteditable>typed-4</div>
      <label><input type="checkbox" checked> Agree</label><button>Go <span contenteditable>typed-5</span></button>
      <input type="password" value="typed-6">`);
    expect(JSON.stringify(got)).not.toMatch(/typed|chosen/);
    expect(got).toEqual(expect.arrayContaining([['input', 'Name'], ['input', 'Mail you@example'], ['select', 'City'],
      ['heading', 'Notes'], ['checkbox', 'Agree'], ['button', 'Go']]));
  });

  test('leave out what was typed into a control or a label that is editable', () => {
    const got = said(`<button contenteditable>typed-1</button><div role="button" contenteditable>typed-2</div>
      <div role="checkbox" contenteditable>typed-3</div><details><summary contenteditable>typed-4</summary></details>
      <label for="a" contenteditable>typed-5</label><input id="a">`);
    expect(JSON.stringify(got)).not.toMatch(/typed/);
    expect(got.length).toBeGreaterThan(4);
  });

  test('leave out what was typed into a field that has the role of a control', () => {
    const got = said(`<input type="text" role="button" value="typed-1"><input role="checkbox" value="typed-2">
      <textarea role="button">typed-3</textarea><select role="button"><option>chosen-1</option></select>`);
    expect(got).toEqual([['input', ''], ['input', ''], ['input', ''], ['select', '']]);
  });

  test('are told block by block: a text beside a heading does not take it in', () => {
    const { components } = read(`<body style="margin:0"><div>Timer <h2>Settings</h2><p>Duration <b>25</b></p><button>Go</button></div></body>`);
    expect(components.map((c) => [c.kind, c.text.replace(/\s+/g, ' ').trim()]))
      .toEqual([['text', 'Timer'], ['heading', 'Settings'], ['text', 'Duration 25'], ['button', 'Go']]);
    expect(components[0].h).toBeLessThan(40);
  });

  test('leave out a transparent text in any form of colour, and one covered but for its middle', () => {
    const got = said(`<p>A<span style="color:color(srgb 0 0 0 / 0)">hidden-1</span><span style="color:oklch(0.5 0.1 100 / 0)">hidden-2</span></p>
      <p style="color:oklch(0.5 0.1 100 / 0.9)">B</p>
      <div style="position:absolute;top:200px;left:0;font:20px monospace">hiddenokokokokokokok</div>
      <div style="position:absolute;top:200px;left:0;width:73px;height:40px;background:#fff"></div>`);
    expect(JSON.stringify(got)).not.toMatch(/hidden/);
    expect(got.map((c) => c[1])).toEqual(expect.arrayContaining(['A', 'B', expect.stringMatching(/^(ok)+$/)]));
  });

  test('leave out what cannot be seen', () => {
    const got = said(`<div style="opacity:0"><button>hidden-1</button></div>
      <button>A<span style="color:transparent">hidden-2</span></button>
      <button>B<span style="font-size:0">hidden-3</span></button>
      <button>C<span style="position:absolute;left:-9999px">hidden-4</span></button>
      <button aria-label="hidden-5" title="hidden-6">D<span style="display:none">hidden-7</span></button>
      <p style="visibility:hidden">hidden-8</p><p style="margin-top:3000px">hidden-9</p>
      <div style="position:absolute;top:200px;left:0"><button style="width:90px;height:30px">hidden-10</button></div>
      <div style="position:absolute;top:200px;left:0;width:200px;height:60px;background:#fff"></div>
      <div style="position:absolute;top:300px;left:0;height:20px;overflow:hidden;line-height:20px;width:200px">E<br>hidden-11</div>
      <div style="filter:opacity(0)">hidden-12</div><img alt="hidden-13" width="20" height="20">`);
    expect(JSON.stringify(got)).not.toMatch(/hidden/);
    expect(got.map((c) => c[1])).toEqual(expect.arrayContaining(['A', 'B', 'C', 'D', 'E']));
  });

  test('say only the part of a cut line that is in view', () => {
    const [[kind, text]] = said(`<div style="width:100px;white-space:nowrap;overflow:hidden;font:20px monospace">${'seen'}${'x'.repeat(60)}END</div>`);
    expect(kind).toBe('text');
    expect(text).toMatch(/^seenx+$/);
    expect(text.length).toBeLessThan(12);
  });

  test('are read to a limit, also of a large page', () => {
    const many = '<button>b</button>'.repeat(400);
    expect(read(many, { ...LIMITS, read: 5 }).components).toHaveLength(5);
    const started = Date.now();
    read(`<div>${'<p>とても長い文章がここに続きます。</p>'.repeat(3000)}</div>`);
    expect(Date.now() - started).toBeLessThan(15000);
  });
});

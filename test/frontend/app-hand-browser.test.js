const { execFileSync } = require('child_process');
const path = require('path');

// What app_hand.js finds, does and tells on an application's page, in a
// real browser. each: [html, ...calls]; the answers to the calls of each.
function runAll(...each) {
  const driver = path.join(__dirname, 'support', 'app-hand-browser.mjs');
  const asked = each.map(([html, ...calls]) => ({ html: `<!DOCTYPE html><body style="margin:0">${html}`, calls }));
  return JSON.parse(execFileSync(process.execPath, [driver], { input: JSON.stringify(asked), timeout: 30000 }).toString());
}
const run = (...one) => runAll(one)[0];
const parts = (html) => run(html, ['list'])[0].parts;

describe('the parts of an application', () => {
  test('are known by their labels, their words and their id, and by what they are for', () => {
    const got = parts(`<label>Item <input id="item" placeholder="Milk"></label><label for="k">Kind</label><select id="k"><option>Food</option></select>
      <span id="s1">Paper</span> <span id="s2">size</span><input type="range" aria-labelledby="s1 s2"><button title="Add a row"><img alt="Plus"></button>
      <input type="submit" value="Send"><a href="#x">Help</a><label><input type="checkbox"> Paid</label><details><summary>More</summary></details>
      <div role="tab" tabindex="0">Second</div><div contenteditable aria-label="Note">typed</div><input type="file" aria-label="Photo"><input type="hidden" value="h">`);
    expect(got.map(({ names, kind, does }) => [names, kind, does])).toEqual([
      [['Item', 'Milk'], 'text field', 'fill'], [['Kind'], 'select', 'choose'], [['Paper size'], 'range field', 'set'],
      [['Plus', 'Add a row'], 'button', 'press'], [['Send'], 'button', 'press'], [['Help'], 'link', 'press'], [['Paid'], 'checkbox', 'press'],
      [['More'], 'button', 'press'], [['Second'], 'tab', 'press'], [['Note'], 'text field', 'fill'], [['Photo'], 'file field', '']
    ]);
  });

  test('are also those only styled as one, once each, and not those out of sight', () => {
    expect(parts(`<style>.card{cursor:pointer}</style><div class="card"><b>Card A</b></div><button style="display:none">Hidden</button>
      <button style="visibility:hidden">Unseen</button><p>Text</p><input type="checkbox" id="d" style="display:none"><label for="d">Dark</label>`)
      .map((part) => part.names[0])).toEqual(['Card A', 'Dark']);
  });

  test('of one name are told apart by the row they are in', () => {
    const got = parts('<ul><li>Milk <button>Delete</button></li><li>Bread <button disabled>Delete</button></li></ul>');
    expect(got.map(({ shown, near, disabled }) => [shown, near, disabled])).toEqual([['Delete', 'Milk', false], ['Delete', 'Bread', true]]);
  });

  test('are found and read past what the page has replaced', () => {
    const [, , taken, state] = run(`<select aria-label="S"><option>a</option><option>b</option></select>
      <script>document.querySelectorAll = () => []; Object.defineProperty(HTMLSelectElement.prototype, 'selectedOptions', { get: () => [] });</script>`,
    ['list'], ['mark', 0], ['choose', 0, 'B'], ['state', 0]);
    expect([taken, state]).toEqual([{ found: 1 }, { value: 'b' }]);
  });

  test('of an id are listed however many others there are, and say when they are transparent or secret', () => {
    const [{ parts: got, more }] = run(`<button style="opacity:0">Faint</button><input type="password" aria-label="PIN">
      <script>for (let i = 0; i < 600; i++) document.body.append(Object.assign(document.createElement('button'), { textContent: 'b', id: 'i' + i }));</script>`, ['list', '#i590']);
    expect([more, got[got.length - 1].id, got.length]).toEqual([true, 'i590', 501]);
    expect(got.slice(0, 3).map(({ transparent, secret }) => [transparent, secret])).toEqual([[true, false], [false, true], [false, false]]);
  });
});

describe('the place to press', () => {
  const spots = (...each) => runAll(...each.map(([html, ...before]) => [html, ['list'], ...before, ['spot', 0]])).map((answers) => answers.pop());

  test('is on the part, scrolled to, where it shows and no other part is', () => {
    const [low, wide, row] = spots(
      ['<div style="height:3000px"></div><button style="width:100px;height:40px">Low</button>'],
      ['<button style="width:200px;height:40px">Wide</button><div style="position:absolute;left:0;top:0;width:150px;height:40px"></div>'],
      ['<div role="button" style="width:300px;height:40px">Row <button style="position:absolute;left:100px;top:5px;width:100px">x</button></div>']);
    expect(low.x).toBe(50);
    expect(low.y).toBeGreaterThan(0);
    expect(low.y).toBeLessThan(600);
    expect(wide.x).toBeGreaterThan(150);
    expect(row.x < 100 || row.x > 200).toBe(true);
  });

  test('is none when it is gone, another, disabled, read only or covered', () => {
    expect(spots(
      ['<button id="b">Save</button>', ['page', 'b.remove()']],
      ['<button id="b">Save</button>', ['page', 'b.textContent = "Delete all"']],
      ['<button id="b">Save</button>', ['page', 'b.id = "remove"']],
      ['<button disabled>Save</button>'],
      ['<input aria-label="N" readonly>'],
      ['<button>Save</button><div style="position:fixed;inset:0" aria-label="Menu"></div>']
    )).toEqual([{ problem: 'gone' }, { problem: 'changed' }, { problem: 'changed' }, { problem: 'disabled' }, { problem: 'read_only' }, { problem: 'covered', by: 'Menu' }]);
  });
});

describe('a place looked at again', () => {
  test('is still one while the part is there, uncovered and the same', () => {
    const at = (html, before) => run(html, ['list'], ['page', before], ['at', 0, 20, 10])[2];
    const button = '<button id="b" style="width:100px;height:40px">Save</button>';
    expect(at(button, '0')).toEqual({});
    expect(at(button, 'b.hidden = true')).toEqual({ problem: 'gone' });
    expect(at(button, 'b.style.marginLeft = "300px"')).toMatchObject({ problem: 'covered' });
    expect(at(button, 'b.disabled = true')).toEqual({ problem: 'disabled' });
  });
});

describe('what is typed next', () => {
  const selected = (field, then = '0') => run(field, ['list'], ['selectAll', 0], ['page', then], ['selected', 0]).pop();

  test('takes the place of all the part has, or is not typed', () => {
    const text = '<input id="i" value="old" autofocus>';
    const note = '<div id="i" contenteditable tabindex="0" autofocus><b>one</b> two</div>';
    const focused = 'i.focus()';
    expect([selected(text, `${focused}; i.select()`), selected(note, `${focused}; getSelection().selectAllChildren(i)`)]).toEqual([true, true]);
    expect([selected(text, `${focused}; i.setSelectionRange(0, 0)`), selected(note, `${focused}; getSelection().collapse(i, 0)`)]).toEqual([false, false]);
    expect([selected('<input type="number" id="i" value="7">', focused), selected(text, 'i.blur()')]).toEqual([true, false]);
  });
});

describe('what was typed', () => {
  const typed = (field, set) => run(field, ['list'], ['selectAll', 0], ['page', set], ['typed', 0, '1200'])[3];

  test('is the same, written another way, refused, or in a field that is gone', () => {
    const field = '<input id="i" value="7">';
    expect(typed(field, 'i.value = "1200"')).toEqual({ same: true });
    expect(typed(field, 'i.value = "1,200"')).toEqual({ refused: false, has: '1,200' });
    expect(typed(field, '0')).toEqual({ refused: true, has: '7' });
    expect(typed(field, 'i.value = ""')).toEqual({ refused: true, has: '' });
    expect(typed(field, 'i.remove()')).toEqual({ gone: true });
  });

  test('is kept unless the field is back at what it had, or empty', () => {
    const kept = (then, text = '1200') => run('<input id="i" value="7">', ['list'], ['selectAll', 0], ['page', `i.value = "${text}"`], ['typed', 0, text], ['page', then], ['kept', 0]).pop();
    expect([kept('0'), kept('i.value = "1,200"'), kept('0', '')]).toEqual([true, true, true]);
    expect([kept('i.value = "7"'), kept('i.value = ""'), kept('i.remove()')]).toEqual([false, false, null]);
  });

  test('is not told of a password field, also once the page shows it', () => {
    const shown = run('<input type="password" id="i" value="old-1"><button>b</button>', ['list'], ['selectAll', 0], ['page', 'void (i.type = "text")'],
      ['typed', 0, 'new'], ['state', 0], ['mark', 1], ['page', 'void (i.value = "other-1")'], ['changed', 1, 300]);
    expect(JSON.stringify(shown)).not.toMatch(/old-1|other-1/);
    const field = '<input type="password" id="i" value="old-1">';
    expect(typed(field, '0')).toEqual({ refused: true });
    expect(typed(field, 'i.value = "other-1"')).toEqual({ refused: false });
  });
});

describe('what a part is given', () => {
  test('is told to the page as the user giving it is', () => {
    const got = run(`<input type="date" id="d"><select id="s"><option>Food</option><option>Rent</option></select><p id="out"></p>
      <script>for (const el of [d, s]) for (const kind of ['input', 'change']) el.addEventListener(kind, () => { out.textContent += kind + ' ' + el.value + '; '; });</script>`,
    ['list'], ['put', 0, '2027-01-31'], ['choose', 1, ' rent '], ['page', 'out.textContent']);
    expect(got.slice(1)).toEqual([true, { found: 1 }, 'input 2027-01-31; change 2027-01-31; input Rent; change Rent; ']);
  });

  test('is kept or not, once the page had its say', () => {
    const kept = (field, give) => run(field, ['list'], give, ['kept', 0])[2];
    const [select, back] = ['', ' onchange="this.selectedIndex = 0"'].map((does) => `<select${does}><option>a</option><option>b</option></select>`);
    expect([kept(select, ['choose', 0, 'b']), kept(back, ['choose', 0, 'b'])]).toEqual([true, false]);
    expect([kept('<input type="range" max="10">', ['put', 0, '9']), kept('<input type="range" max="10">', ['put', 0, '11'])]).toEqual([true, false]);
    expect(kept('<input type="color">', ['put', 0, '#FF0000'])).toBe(true);
    expect(kept('<input type="date" onchange="this.remove()">', ['put', 0, '2027-01-31'])).toBe(null);
  });

  test('is nothing when it is read only', () => {
    expect(run('<input type="date" readonly>', ['list'], ['spot', 0])[1]).toEqual({ problem: 'read_only' });
  });

  test('is no choice that is not there, not open, or there twice', () => {
    const [closed, twice] = runAll(['<select><option>a</option><option disabled>b</option></select>', ['list'], ['choose', 0, 'b']],
      ['<select><option>a</option><option>A</option></select>', ['list'], ['choose', 0, 'a']]);
    expect([closed[1], twice[1]]).toEqual([{ found: 0, options: ['a'] }, { found: 2, options: ['a', 'A'] }]);
  });
});

describe('what changed', () => {
  test('is the lines that came and went, and what other fields hold', () => {
    const got = run('<p id="t">Total 0</p><p>Same</p><label>Item <input id="i" value="milk"></label><label>Code <input type="password" id="p"></label>',
      ['mark', null], ['page', 't.textContent = "Total 3"; i.value = ""; p.value = "secret"'], ['changed', null, 300], ['mark', null], ['changed', null, 300]);
    expect(got[2]).toMatchObject({ appeared: ['Total 3', 'Item: '], gone: ['Total 0', 'Item: milk'], whole: true });
    expect(got[4]).toMatchObject({ appeared: [], gone: [], whole: true });
    expect(got[4].sign).toBe(got[2].sign);
  });

  test('may be the order only', () => {
    const got = run('<ul id="u"><li>A</li><li>B</li></ul>', ['mark', null], ['page', 'void u.append(u.firstElementChild)'], ['changed', null, 300]);
    expect(got[2]).toMatchObject({ appeared: [], gone: [], moved: true, partial: false });
  });

  test('is told of the first part of a very long page only', () => {
    const got = run('<p id="t"></p>', ['page', 't.textContent = "x".repeat(200001)'], ['mark', null], ['changed', null, 300]);
    expect(got[2]).toMatchObject({ moved: false, partial: true });
  });

  test('of a part is cut when it is long', () => {
    expect(run(`<select><option>${'x'.repeat(1000)}</option></select>`, ['list'], ['state', 0])[1].value).toBe(`${'x'.repeat(200)}…`);
  });

  test('is cut to the characters there are, and says so', () => {
    const [, , got] = run('<p id="t"></p>', ['mark', null], ['page', 't.innerText = Array.from({ length: 50 }, (_, i) => `line ${i} ${"x".repeat(20)}`).join("\\n")'], ['changed', null, 90]);
    expect(got.whole).toBe(false);
    expect([...got.appeared, ...got.gone].join('').length).toBeLessThanOrEqual(90);
  });

  test('of a part is its state, without what a password field holds', () => {
    const got = run('<input type="checkbox" checked><input type="password" value="secret"><input type="email" value="x"><button aria-expanded="true">M</button>',
      ['list'], ['state', 0], ['state', 1], ['state', 2], ['state', 3]);
    expect(got.slice(1)).toEqual([{ checked: true }, { characters: 6 }, { value: 'x', invalid: expect.any(String) }, { expanded: 'true' }]);
  });
});

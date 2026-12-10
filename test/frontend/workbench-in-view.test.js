/**
 * @jest-environment jsdom
 */
// The page tells the server which files of the desk the user has in view
// in the files tab, the one most in view first, when that changes. Nothing
// is selected by it.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('The files in view in the files tab', () => {
  let sent;

  const file = (id, name, letter) => ({ id: id, kind: 'file', preview: 'text', actor: 'user', name: name, path: name,
                                        sha256: letter.repeat(64), version: letter.repeat(64), status: 'ok', place: 'current' });
  const FIRST = file('i_a', 'first.txt', 'a');
  const SECOND = file('i_b', 'second.txt', 'b');

  let revision = 0;
  function view(items, selected, extra) {
    revision += 1;
    window.Workbench.onView(Object.assign({
      board: { board_id: 'b1', chat_id: 'c_1', revision: revision, items: items },
      approvals: Object.fromEntries(items.map((i) => [i.id, `tok-${i.id}`])),
      assets: Object.fromEntries(items.map((i) => [i.id, `/workbench/asset/${i.id}`])),
      selected: selected
    }, extra || {}));
  }

  const section = (id) => Array.from(document.querySelectorAll('.workbench-section')).find((n) => n.dataset.item === id);
  const rect = (top, bottom) => () => ({ top: top, bottom: bottom, height: bottom - top, left: 0, right: 100, width: 100 });
  // The frame shows 0..400; each file is placed by its top and bottom.
  function place(tops) {
    Object.entries(tops).forEach(([id, [top, bottom]]) => {
      const node = section(id);
      node.getBoundingClientRect = rect(top, bottom);
      node.parentElement.getBoundingClientRect = rect(0, 400);
    });
  }
  const scroll = () => section('i_a').parentElement.dispatchEvent(new Event('scroll'));
  const views = () => sent.filter((x) => x.payload.message === 'WORKBENCH_IN_VIEW').map((x) => x.payload.items);
  const selects = () => sent.filter((x) => x.payload.message === 'WORKBENCH_SELECT').length;
  const settle = () => new Promise((r) => setTimeout(r, 320));

  beforeEach(async () => {
    jest.resetModules();
    document.body.innerHTML = `
      <div id="work-screen-pane">
        <button id="workbench-put"></button><input type="file" id="workbench-put-input" hidden>
        <div id="workbench-tabs" role="tablist">
          <button id="workbench-tab-files" role="tab"></button><button id="workbench-tab-whiteboard" role="tab"></button>
          <button id="workbench-tab-browser" role="tab"></button>
        </div>
        <div id="workbench-status"></div>
        <div id="workbench-view" hidden></div>
      </div>
      <div id="discourse"></div>
      <textarea id="message"></textarea>`;
    sent = [];
    revision = 0;
    window.LayoutController = { isMenuHidden: () => false, setMenuHidden: jest.fn(), selectedPane: () => 'work', setPane: jest.fn() };
    window.WorkScreen = { refresh: jest.fn() };
    window.safeWsSend = (payload, opts) => sent.push({ payload, opts });
    window.SessionState = { getMessages: () => [] };
    window.WorkbenchPdf = { show: jest.fn(() => ({ dispose: jest.fn() })) };
    window.setAlert = jest.fn();
    global.fetch = jest.fn(() => new Promise(() => {}));
    delete window.electronAPI;
    delete global.webUIi18n;
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/workbench-places.js'));
    require(js('monadic/workbench.js'));
    view([FIRST, SECOND], 'i_b');
    await settle();
  });

  test('nothing is told while no file is in view', () => {
    expect(views()).toEqual([]);
  });

  test('the files in view are told, the one most in view first, and only when they change', async () => {
    place({ i_b: [0, 300], i_a: [300, 600] });
    scroll();
    await settle();
    expect(views()).toEqual([['i_b', 'i_a']]);

    scroll();
    await settle();
    expect(views()).toHaveLength(1);

    // An edge of the upper file left at the top is not in view.
    place({ i_b: [-210, 90], i_a: [90, 390] });
    scroll();
    await settle();
    expect(views().pop()).toEqual(['i_a']);
  });

  test('moving the view selects nothing', async () => {
    const before = selects();
    place({ i_b: [-290, 10], i_a: [10, 310] });
    scroll();
    await settle();
    expect(views().pop()).toEqual(['i_a']);
    expect(selects()).toBe(before);
  });

  test('a new connection is told again what is in view', async () => {
    place({ i_b: [0, 300], i_a: [300, 600] });
    scroll();
    await settle();
    view([FIRST, SECOND], 'i_b', { initial: true });
    place({ i_b: [0, 300], i_a: [300, 600] });
    await settle();
    expect(views()).toEqual([['i_b', 'i_a'], ['i_b', 'i_a']]);
  });
});

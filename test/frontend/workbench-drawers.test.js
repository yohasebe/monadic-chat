/**
 * @jest-environment jsdom
 */
// The whiteboard's states and the browser's pages, listed under what was put
// away: the page asks for them while something of the whiteboard or the
// browser is put away, a state restores the open whiteboard, and a page
// opens again by its item (the server keeps its address).
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('Workbench drawers', () => {
  let sent;

  const board = {
    id: 'i_board', kind: 'file', actor: 'user', render: 'whiteboard', place: 'current', area: 'whiteboard',
    name: 'whiteboard-1.wb.json', sha256: 'b'.repeat(64), version: 'b'.repeat(64), status: 'ok'
  };
  const state = {
    id: 'i_state', kind: 'file', actor: 'user', render: 'whiteboard', place: 'stash', area: 'whiteboard', turn_copy: true,
    frozen: true, name: 'whiteboard-1-t1.wb.json', sha256: 'c'.repeat(64), version: 'c'.repeat(64), status: 'ok'
  };
  const file = {
    id: 'i_file', kind: 'file', actor: 'user', preview: 'text', place: 'stash', area: 'files', name: 'notes.txt',
    sha256: 'd'.repeat(64), version: 'd'.repeat(64), status: 'ok'
  };

  function view(items, extra = {}) {
    window.Workbench.onView({
      board: Object.assign({ board_id: 'b1', chat_id: 'c_1', revision: 1, items: items }, extra),
      approvals: Object.fromEntries(items.map((i) => [i.id, `tok-${i.id}`])), assets: {}, selected: null
    });
  }

  const asked = () => sent.filter((s) => s.message === 'WORKBENCH_DRAWER').map((s) => s.area);
  const rows = () => Array.from(document.querySelectorAll('.workbench-place-stash .workbench-drawer-row'));

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = `
      <div id="discourse"></div>
      <div id="workbench-status"></div>
      <div id="workbench-view" hidden></div>
      <div id="workbench-turn" hidden></div>
      <textarea id="message"></textarea>
      <span id="side-tab-work-new" hidden></span>`;
    sent = [];
    window.LayoutController = { isMenuHidden: () => false, setMenuHidden: jest.fn(), selectedPane: () => 'work', setPane: jest.fn() };
    window.WorkScreen = { refresh: jest.fn() };
    window.safeWsSend = (payload) => sent.push(payload);
    window.SessionState = { getMessages: () => [] };
    window.setAlert = jest.fn();
    delete global.webUIi18n;
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/workbench-places.js'));
    require(js('monadic/workbench.js'));
  });

  test('asks for the drawers once per revision, and only while a state or a page is put away', () => {
    view([board, file]);
    expect(asked()).toEqual([]);
    view([board, file, state], { revision: 2 });
    view([board, file, state], { revision: 2 });
    expect(asked()).toEqual(['whiteboard', 'browser']);
    view([board, file, state], { revision: 3 });
    expect(asked()).toEqual(['whiteboard', 'browser', 'whiteboard', 'browser']);
  });

  test('stay listed when the work screen is drawn again, as when an address is opened in the browser', () => {
    const page = { id: 'i_page', kind: 'page', place: 'stash', area: 'browser', turn_copy: true, status: 'link', version: 'page:link' };
    const browser = { id: 'i_browser', kind: 'browser', place: 'current', area: 'browser', instance: 1, status: 'ok', version: 'browser:1' };
    view([browser, page]);
    window.Workbench.onDrawer({ area: 'browser', status: 'ok', entries: [{ id: 'i_page', title: 'Docs', revisit: true }] });
    const drawer = () => document.querySelector('.workbench-place-stash');
    expect(rows()).toHaveLength(1);
    expect(drawer().classList.contains('is-empty')).toBe(false);
    // The browser chosen again for the page opened in it: the work screen
    // is drawn again, and the drawer with it.
    window.Workbench.select('i_browser');
    window.Workbench.select(null);
    expect(rows()).toHaveLength(1);
    expect(drawer().classList.contains('is-empty')).toBe(false);
  });

  test('restores the open whiteboard to a state by both ids and versions', () => {
    view([board, state]);
    window.Workbench.onDrawer({ type: 'workbench_drawer', area: 'whiteboard', status: 'ok',
      entries: [{ id: 'i_state', name: 'whiteboard-1-t1.wb.json', state_version: 'c'.repeat(64) },
        { id: 'i_old', name: 'whiteboard-1-t0.png' }] });
    expect(rows().map((row) => row.textContent)).toEqual(['WhiteboardRestore']);
    rows()[0].querySelector('button').click();
    expect(sent.filter((s) => s.message === 'WORKBENCH_WHITEBOARD_RESTORE')).toEqual([{
      message: 'WORKBENCH_WHITEBOARD_RESTORE', item_id: 'i_board', version: 'b'.repeat(64), state_id: 'i_state',
      state_version: 'c'.repeat(64)
    }]);
    window.Workbench.onWhiteboardRestore({ status: 'refused', reason: 'state_changed' });
    expect(window.setAlert).toHaveBeenCalledWith('The whiteboard was not restored.', 'warning');
  });

  test('names each state by the turn that left it, its file in its tip, with a quiet button; found by name', () => {
    document.getElementById('discourse').innerHTML = '<div class="card" id="m_5" data-turn="5"></div>';
    view([board, state, file]);
    window.Workbench.onDrawer({ area: 'whiteboard', status: 'ok', entries: [
      { id: 'i_state', name: 'whiteboard-1-t2.png', state_version: 'c'.repeat(64), mid: 'm_5' },
      { id: 'i_gone', name: 'whiteboard-1-t1.png', state_version: 'e'.repeat(64), mid: 'm_deleted' }
    ] });
    window.Workbench.onDrawer({ area: 'browser', status: 'ok', entries: [{ id: 'i_page', title: 'Docs', url: 'https://example.com/docs', revisit: true }] });
    const name = (row) => row.querySelector('.workbench-stash-name').textContent;
    expect(rows().map(name)).toEqual(['Whiteboard, T5', 'Whiteboard', 'Docs']);
    expect(rows()[0].querySelector('.workbench-stash-open').title).toBe('whiteboard-1-t2.png');
    expect(rows()[2].querySelector('.workbench-stash-open').title).toBe('https://example.com/docs');
    expect(Array.from(rows()[0].querySelector('button').classList)).toEqual(expect.arrayContaining(['btn-sm', 'btn-secondary', 'btn-outline']));
    // In the drawer's list with what was put away: counted, and found by name.
    const drawer = document.querySelector('.workbench-place-stash');
    expect(drawer.querySelector('.workbench-place-count').textContent).toBe('4');
    const filter = drawer.querySelector('.workbench-stash-filter');
    filter.value = 't5';
    filter.dispatchEvent(new Event('input'));
    expect(rows().filter((row) => !row.hidden).map(name)).toEqual(['Whiteboard, T5']);
  });

  test('restores nothing without an open whiteboard, or while a reply runs', () => {
    view([state]);
    window.Workbench.onDrawer({ area: 'whiteboard', status: 'ok', entries: [{ id: 'i_state', name: 's', state_version: 'c'.repeat(64) }] });
    rows()[0].querySelector('button').click();
    expect(sent.some((s) => s.message === 'WORKBENCH_WHITEBOARD_RESTORE')).toBe(false);
    expect(window.setAlert).toHaveBeenCalledWith('Open the whiteboard to restore a state to it.', 'warning');

    view([board, state], { revision: 2, replying: true });
    window.Workbench.onDrawer({ area: 'whiteboard', status: 'ok', entries: [{ id: 'i_state', name: 's', state_version: 'c'.repeat(64) }] });
    expect(rows()[0].querySelector('button').disabled).toBe(true);
  });

  test('opens a page again by its item, and offers no button for a page kept without an address', () => {
    const page = { id: 'i_page', kind: 'page', place: 'stash', area: 'browser', turn_copy: true, status: 'link', version: 'page:link' };
    view([page]);
    window.Workbench.onDrawer({ area: 'browser', status: 'ok', entries: [
      { id: 'i_page', title: 'Docs', url: 'https://example.com/docs', picture: false, revisit: true },
      { id: 'i_old', title: 'Old', picture: true, revisit: false }
    ] });
    expect(rows().map((row) => row.querySelector('button') !== null)).toEqual([true, false]);
    rows()[0].querySelector('button').click();
    expect(sent.filter((s) => s.message === 'WORKBENCH_BOOKMARK_OPEN')).toEqual([{ message: 'WORKBENCH_BOOKMARK_OPEN', item_id: 'i_page' }]);
  });
});

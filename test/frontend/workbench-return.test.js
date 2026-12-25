/**
 * @jest-environment jsdom
 */
// An item of an earlier turn's desk goes back to the present work screen as
// the server says (way_back): a file into Now, the whiteboard to the state
// the turn left (opened first when none is open), a page opened again by
// its item (the server keeps its address). Nothing put away is listed.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe("An earlier turn's item back on the present work screen", () => {
  let sent;
  let revision;

  const file = (extra = {}) => Object.assign({
    id: 'i_file', kind: 'file', actor: 'user', preview: 'text', place: 'stash', area: 'files', name: 'notes.txt',
    path: 'notes.txt', sha256: 'd'.repeat(64), version: 'd'.repeat(64), status: 'ok'
  }, extra);
  const board = (extra = {}) => Object.assign({
    id: 'i_board', kind: 'file', actor: 'user', preview: 'text', render: 'whiteboard', place: 'current', area: 'whiteboard',
    name: 'whiteboard-1.wb.json', path: 'whiteboard-1.wb.json', sha256: 'b'.repeat(64), version: 'b'.repeat(64), status: 'ok'
  }, extra);
  const STATE = 'c'.repeat(64);

  function view(items, extra = {}) {
    revision += 1;
    window.Workbench.onView({
      board: Object.assign({ board_id: 'b1', chat_id: 'c_1', revision, items }, extra),
      approvals: Object.fromEntries(items.map((i) => [i.id, `tok-${i.id}`])), assets: {}, selected: null
    });
  }

  // The turn of the card m_1, with one item that goes back as wayBack says.
  function turn(item, wayBack) {
    window.Workbench.showTurn('m_1', '2');
    const request = of('WORKBENCH_TURN_VIEW').pop().request;
    window.Workbench.onTurnView({ type: 'workbench_turn_view', mid: 'm_1', chat_id: 'c_1', request, status: 'ok', by: 'user', front: item.area,
      items: [Object.assign({ by: 'user', now: 'same' }, item, { place: 'current', way_back: wayBack })], assets: {}, renders: {} });
  }

  const of = (message) => sent.filter((s) => s.message === message);
  const button = () => document.querySelector('#workbench-turn .workbench-turn-bring');
  // The button pressed with no whiteboard open, and the whiteboard made for it.
  const MADE = board({ id: 'i_made', sha256: 'e'.repeat(64), version: 'e'.repeat(64) });
  function askWithNoneOpen() {
    view([]);
    turn(board(), { action: 'restore', item_id: 'i_state', version: STATE });
    button().click();
  }
  const opened = () => window.Workbench.onWhiteboard({ request: of('WORKBENCH_WHITEBOARD_NEW')[0].request, status: 'saved',
    item_id: 'i_made', version: 'e'.repeat(64) });
  const present = () => document.getElementById('workbench-turn').hidden && !document.getElementById('workbench-view').hidden;

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = `
      <div id="discourse"><div class="card" id="m_1"></div></div>
      <div id="workbench-status"></div>
      <div id="work-screen-pane"><div id="workbench-view" hidden></div><div id="workbench-turn" hidden></div></div>
      <textarea id="message"></textarea>
      <span id="side-tab-work-new" hidden></span>`;
    sent = [];
    revision = 0;
    window.LayoutController = { isMenuHidden: () => false, setMenuHidden: jest.fn(), selectedPane: () => 'work', setPane: jest.fn() };
    window.WorkScreen = { refresh: jest.fn() };
    window.safeWsSend = (payload) => sent.push(payload);
    window.SessionState = { getMessages: () => [] };
    window.setAlert = jest.fn();
    global.fetch = jest.fn(() => new Promise(() => {}));
    delete global.webUIi18n;
    ['dom-helpers', 'workbench-places', 'workbench-turn', 'workbench'].forEach((name) => require(js(`monadic/${name}.js`)));
  });
  afterEach(() => { delete global.fetch; });

  test('a file put away is brought into Now, and shown once it is there', () => {
    view([file()]);
    expect(document.querySelector('#workbench-view [data-item="i_file"]')).toBeNull();
    turn(file(), { action: 'bring', item_id: 'i_file' });
    expect(button().textContent.trim()).toBe('Return to the present work screen');
    expect(button().getAttribute('aria-label')).toBe('Return to the present work screen: notes.txt');
    button().click();
    expect(present()).toBe(true);
    expect(of('WORKBENCH_ACTION')).toEqual([expect.objectContaining({ item_id: 'i_file', action: 'bring', token: 'tok-i_file' })]);
    view([file({ place: 'current' })]);
    expect(document.querySelector('.workbench-section.is-focus').dataset.item).toBe('i_file');
  });

  test('one that could not be brought is not shown by itself later', () => {
    view([file()]);
    turn(file(), { action: 'bring', item_id: 'i_file' });
    button().click();
    window.Workbench.onResult({ status: 'refused', reason: 'now_full' });
    view([file({ place: 'current' })]);
    expect(document.querySelector('.workbench-section.is-focus')).toBeNull();
  });

  test('an item on the desk already, or no longer kept, has no button', () => {
    view([file({ place: 'latest' })]);
    turn(file(), undefined);
    expect(document.querySelector('#workbench-turn .workbench-turn-item')).not.toBeNull();
    expect(button()).toBeNull();
  });

  test('the open whiteboard is restored to the state the turn left, by both ids and versions', () => {
    view([board()]);
    turn(board(), { action: 'restore', item_id: 'i_state', version: STATE });
    expect(button().textContent.trim()).toBe('Return the whiteboard to this state');
    button().click();
    expect(present()).toBe(true);
    expect(of('WORKBENCH_WHITEBOARD_RESTORE')).toEqual([{ message: 'WORKBENCH_WHITEBOARD_RESTORE', item_id: 'i_board',
      version: 'b'.repeat(64), state_id: 'i_state', state_version: STATE }]);
    expect(of('WORKBENCH_WHITEBOARD_NEW')).toEqual([]);
  });

  test('with no whiteboard open, one is opened first, then restored once', () => {
    view([]);
    turn(board(), { action: 'restore', item_id: 'i_state', version: STATE });
    button().click();
    expect(of('WORKBENCH_WHITEBOARD_NEW')).toHaveLength(1);
    expect(of('WORKBENCH_WHITEBOARD_RESTORE')).toEqual([]);
    view([MADE]);
    opened();
    view([MADE]);
    expect(of('WORKBENCH_WHITEBOARD_RESTORE')).toEqual([expect.objectContaining({ item_id: 'i_made', version: 'e'.repeat(64),
      state_id: 'i_state', state_version: STATE })]);
  });

  test('the state is restored too when the answer comes before the whiteboard', () => {
    askWithNoneOpen();
    opened();
    view([MADE]);
    expect(of('WORKBENCH_WHITEBOARD_RESTORE')).toEqual([expect.objectContaining({ item_id: 'i_made' })]);
  });

  test('a reply that began meanwhile is told once, and nothing is restored when it ends', () => {
    askWithNoneOpen();
    opened();
    view([MADE], { replying: true });
    view([MADE], { replying: true });
    expect(window.setAlert).toHaveBeenCalledTimes(1);
    view([MADE]);
    expect(of('WORKBENCH_WHITEBOARD_RESTORE')).toEqual([]);
  });

  test('another whiteboard opened later is not restored to a state whose own was never answered', () => {
    askWithNoneOpen();
    view([board()]);
    expect(of('WORKBENCH_WHITEBOARD_RESTORE')).toEqual([]);
  });

  test('another whiteboard open when the answer comes is not restored', () => {
    askWithNoneOpen();
    opened();
    view([board()]);
    view([MADE]);
    expect(of('WORKBENCH_WHITEBOARD_RESTORE')).toEqual([]);
  });

  test('a state that waits goes with its chat', () => {
    askWithNoneOpen();
    opened();
    window.Workbench.onView({ board: { board_id: 'b2', chat_id: 'c_2', revision: 1, items: [MADE] },
      approvals: { i_made: 'tok' }, assets: {}, selected: null });
    expect(of('WORKBENCH_WHITEBOARD_RESTORE')).toEqual([]);
  });

  test('a whiteboard that could not be opened leaves nothing to restore', () => {
    view([]);
    turn(board(), { action: 'restore', item_id: 'i_state', version: STATE });
    button().click();
    window.Workbench.onWhiteboard({ request: of('WORKBENCH_WHITEBOARD_NEW')[0].request, status: 'refused', reason: 'now_full' });
    view([board()]);
    expect(of('WORKBENCH_WHITEBOARD_RESTORE')).toEqual([]);
  });

  test('a page opens again by its item, without its address', () => {
    view([]);
    turn({ id: 'i_browser', kind: 'browser', area: 'browser', name: 'Docs', url: 'https://example.com/docs' },
      { action: 'page', item_id: 'i_page' });
    expect(button().textContent.trim()).toBe('Open this page again');
    button().click();
    expect(present()).toBe(true);
    expect(of('WORKBENCH_BOOKMARK_OPEN')).toEqual([{ message: 'WORKBENCH_BOOKMARK_OPEN', item_id: 'i_page' }]);
  });

  test('what goes back is shown in its own tab', () => {
    const pane = document.getElementById('work-screen-pane');
    pane.insertAdjacentHTML('afterbegin', `<div id="workbench-tabs" role="tablist">${['files', 'whiteboard', 'browser'].map((area) =>
      `<button type="button" id="workbench-tab-${area}" role="tab"><span class="workbench-tab-mark" hidden></span></button>`).join('')}</div>`);
    view([file({ place: 'current' })]);
    document.getElementById('workbench-tab-files').click();
    turn({ id: 'i_browser', kind: 'browser', area: 'browser', name: 'Docs' }, { action: 'page', item_id: 'i_page' });
    button().click();
    expect(document.getElementById('workbench-tab-browser').getAttribute('aria-selected')).toBe('true');
    expect(of('WORKBENCH_BOOKMARK_OPEN')).toHaveLength(1);
  });

  test('nothing goes back while a reply runs: the user is told, and the turn stays shown', () => {
    view([file()], { replying: true });
    turn(file(), { action: 'bring', item_id: 'i_file' });
    button().click();
    expect(of('WORKBENCH_ACTION')).toEqual([]);
    expect(present()).toBe(false);
    expect(window.setAlert).toHaveBeenCalledWith(expect.stringContaining('when the reply ends'), 'warning');
  });
});

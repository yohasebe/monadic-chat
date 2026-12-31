/**
 * @jest-environment jsdom
 */
// The History tab of the side column, on the page's own markup: names are
// set as text, an open chat is neither continued nor removed from here,
// chats are narrowed and removed together, and the tab is there only while
// a history is kept.
const fs = require('fs');
const path = require('path');

const ROOT = path.join(__dirname, '../../docker/services/ruby');
const PAGE = fs.readFileSync(path.join(ROOT, 'views/index.erb'), 'utf8');
const TRANSLATIONS = fs.readFileSync(path.join(ROOT, 'public/js/i18n/translations.js'), 'utf8');

function cut(from, to) {
  const start = PAGE.indexOf(from);
  const end = PAGE.indexOf(to, start);
  if (start < 0 || end < 0) throw new Error('markup not found: ' + from);
  return PAGE.slice(start, end);
}

describe('chat history words', () => {
  it('are in every language with the same keys', () => {
    const blocks = TRANSLATIONS.split(/\n {2}(?=\w\w: \{\n {4}ui: \{)/).slice(1);
    expect(blocks.map((b) => b.slice(0, 2))).toEqual(['en', 'ja', 'zh', 'ko', 'es', 'fr', 'de']);
    const keysOf = (block) => {
      const body = block.match(/\n {6}historyPanel: \{\n([\s\S]*?)\n {6}\},/);
      expect(body).not.toBeNull();
      return body[1].split('\n').map((l) => l.trim().split(':')[0]);
    };
    const english = keysOf(blocks[0]);
    blocks.forEach((b) => expect(keysOf(b)).toEqual(english));
    // Every key the page and the script use is there.
    const used = new Set();
    (PAGE.match(/ui\.historyPanel\.(\w+)/g) || []).forEach((k) => used.add(k.split('.').pop()));
    const script = fs.readFileSync(path.join(ROOT, 'public/js/monadic/history-panel.js'), 'utf8');
    (script.match(/\bt\('(\w+)'/g) || []).forEach((k) => used.add(k.slice(3, -1)));
    used.forEach((k) => expect(english).toContain(k));
  });
});

describe('chat history replies', () => {
  it('are all passed to the History tab by the page\'s connection', () => {
    const script = fs.readFileSync(path.join(ROOT, 'public/js/monadic/history-panel.js'), 'utf8');
    const onMessage = script.slice(script.indexOf('function onMessage('), script.indexOf('function onLayout('));
    const handled = (onMessage.match(/case '(history_\w+)'/g) || []).map((c) => c.slice(6, -1));
    expect(handled.length).toBeGreaterThan(4);
    const ws = fs.readFileSync(path.join(ROOT, 'public/js/monadic/websocket.js'), 'utf8');
    const routed = ws.match(/((?:\s*case "history_\w+":)+)\s*\{\s*if \(window\.HistoryPanel\) window\.HistoryPanel\.onMessage\(data\)/);
    expect(routed).not.toBeNull();
    const types = (routed[1].match(/history_\w+/g) || []);
    handled.forEach((type) => expect(types).toContain(type));
  });
});

describe('History tab', () => {
  let sent;
  let pane;
  let narrow;

  function load() {
    jest.resetModules();
    require('../../docker/services/ruby/public/js/monadic/dom-helpers.js');
    require('../../docker/services/ruby/public/js/monadic/row-menu.js');
    require('../../docker/services/ruby/public/js/monadic/history-panel.js');
  }

  function list(items, extra) {
    window.HistoryPanel.onMessage(Object.assign({ type: 'history_list', enabled: true, query: '', offset: 0, items }, extra));
  }

  const item = (over) => Object.assign({
    chat_id: 'c_aaaaaaaaaaaaaaaa', title_user: null, heading_first: 'Plan a trip', heading_recent: 'The slides',
    app_name: 'ChatOpenAI', message_count: 4, last_activity_at: '2026-10-24T10:00:00Z', open: false
  }, over);
  const rows = () => Array.from(document.querySelectorAll('#history-list .history-row'));
  const show = () => { pane = 'history'; document.dispatchEvent(new Event('layoutchange')); };
  const leave = () => { pane = 'settings'; document.dispatchEvent(new Event('layoutchange')); };
  const menuItem = (label) => Array.from(document.querySelectorAll('.row-menu .dropdown-item')).find((b) => b.textContent.includes(label));
  const status = () => document.getElementById('history-status');

  beforeEach(() => {
    jest.useFakeTimers();
    document.body.innerHTML = '<div id="side-pane-tabs"><button id="side-tab-history" hidden></button></div>' +
      cut('<%# The kept chats', '<%# The border between the columns');
    pane = 'settings';
    narrow = false;
    window.LayoutController = {
      selectedPane: () => pane, isMenuHidden: () => false,
      setPane: jest.fn((p) => { pane = p; }), setMenuHidden: jest.fn(), showConversation: jest.fn()
    };
    window.UIConfig = { isTabletView: () => narrow };
    sent = [];
    window.safeWsSend = (payload) => { sent.push(payload); return { sent: true }; };
    window.awaitChat = jest.fn();
    window.endAwaitedChat = jest.fn();
    load();
  });

  afterEach(() => {
    if (window.RowMenu) window.RowMenu.close();
    jest.useRealTimers();
    delete window.HistoryPanel;
  });

  it('shows every chat on two lines: its name, then the app, the count and the time', () => {
    list([item(), item({ chat_id: 'c_bbbbbbbbbbbbbbbb', heading_recent: null })]);
    rows().forEach((row) => {
      const lines = Array.from(row.querySelectorAll('.sfp-text > span'));
      expect(lines.map((line) => line.className)).toEqual(['sfp-label', 'sfp-meta']);
      expect(lines[0].textContent).toBe('Plan a trip');
    });
  });

  it('shows the tab only while the server keeps a history, and leaves it when it stops', () => {
    list([], { enabled: false });
    expect(document.getElementById('side-tab-history').hidden).toBe(true);
    list([]);
    expect(document.getElementById('side-tab-history').hidden).toBe(false);
    show();
    list([], { enabled: false });
    expect(window.LayoutController.setPane).toHaveBeenCalledWith('settings');
  });

  it('asks for the chats when the tab comes into view', () => {
    show();
    expect(sent).toContainEqual({ message: 'HISTORY_LIST', query: '', app: '', unused_days: null, offset: 0 });
  });

  it('sets names and headings as text, and continues a chat with a click', () => {
    show();
    list([item({ title_user: '<img src=x onerror=alert(1)>' })]);
    const list_ = document.getElementById('history-list');
    expect(list_.querySelector('img')).toBeNull();
    expect(list_.textContent).toContain('<img src=x onerror=alert(1)>');
    rows()[0].querySelector('.history-name').click();
    expect(sent).toContainEqual({ message: 'HISTORY_RESUME', chat_id: 'c_aaaaaaaaaaaaaaaa' });
  });

  it('says a chat is being opened with the page\'s spinner, not in the list, until it is answered', () => {
    document.body.insertAdjacentHTML('beforeend', '<div id="monadic-spinner" style="display: none;"><span>Starting</span></div>');
    show();
    list([item()]);
    rows()[0].querySelector('.history-name').click();
    const spinner = document.getElementById('monadic-spinner');
    expect(spinner.style.display).toBe('');
    expect(spinner.textContent).toContain('Opening the chat');
    expect(spinner.querySelector('i.fa-pulse')).not.toBeNull();
    expect(status().hidden).toBe(true);
    window.HistoryPanel.onMessage({ type: 'history_resumed', chat_id: 'c_aaaaaaaaaaaaaaaa', success: true });
    expect(spinner.style.display).toBe('none');
    // A new connection: no answer comes, and the spinner goes.
    rows()[0].querySelector('.history-name').click();
    expect(spinner.style.display).toBe('');
    window.HistoryPanel.connectionOpened();
    expect(spinner.style.display).toBe('none');
  });

  it('neither continues nor removes a chat open in a tab', () => {
    show();
    list([item({ open: true })]);
    expect(rows()[0].querySelector('.history-name').disabled).toBe(true);
    rows()[0].querySelector('.sfp-row-menu').click();
    expect(menuItem('Continue').disabled).toBe(true);
    expect(menuItem('Remove').disabled).toBe(true);
  });

  it('tells the chat shown here from one open in another window', () => {
    show();
    list([item({ chat_id: 'c_here000000000000', open: true, here: true }),
      item({ chat_id: 'c_else000000000000', open: true, here: false })]);
    const badges = rows().map((r) => r.querySelector('.history-open-badge').textContent);
    expect(badges).toEqual(['Shown now', 'Open in another window']);
    // The chat shown now stands out in the list, in its tag's color.
    expect(rows().map((r) => r.classList.contains('history-here'))).toEqual([true, false]);
    expect(rows()[0].querySelector('.history-open-badge').classList.contains('mc-badge--blue')).toBe(true);
    expect(rows()[1].querySelector('.history-open-badge').classList.contains('mc-badge--grey')).toBe(true);
  });

  it('removes the chats selected by their boxes together, after asking, and never one that is open', () => {
    show();
    list([item({ chat_id: 'c_one0000000000000' }), item({ chat_id: 'c_two0000000000000' }),
      item({ chat_id: 'c_open000000000000', open: true })]);
    expect(rows()[2].querySelector('button.sfp-check')).toBeNull();

    document.getElementById('history-select-menu').click();
    menuItem('Select all shown').click();
    const band = document.getElementById('history-selection');
    expect(band.hidden).toBe(false);
    expect(document.getElementById('history-selection-text').textContent).toContain('2');

    document.getElementById('history-remove-selected').click();
    expect(sent.some((m) => m.message === 'HISTORY_DELETE')).toBe(false);
    document.getElementById('history-remove-selected').click();
    expect(sent).toContainEqual({ message: 'HISTORY_DELETE', chat_ids: ['c_one0000000000000', 'c_two0000000000000'] });

    window.HistoryPanel.onMessage({ type: 'history_deleted', chat_ids: ['c_one0000000000000'],
      failed: { c_two0000000000000: 'history_chat_open' }, success: false });
    expect(band.hidden).toBe(true);
    expect(status().textContent).toContain('1');
  });

  it('asks the desktop app to move the removed chats\' folders to the trash, and tells which stay', async () => {
    show();
    list([item()]);
    const trash = jest.fn().mockResolvedValue({ ok: false, results: [{ path: 'conversations/a', ok: true },
      { path: 'conversations/b', ok: false, error: 'not to be removed' }] });
    window.electronAPI = { trashSharedEntries: trash };
    window.HistoryPanel.onMessage({ type: 'history_deleted', chat_ids: ['c_one0000000000000'], failed: {}, success: true,
      folders: ['conversations/a', 'conversations/b'], root_id: 'r'.repeat(32) });
    for (let i = 0; i < 5; i += 1) await Promise.resolve();
    expect(trash).toHaveBeenCalledWith('r'.repeat(32), ['conversations/a', 'conversations/b']);
    expect(status().textContent).toContain('1 chat folders stay');
    delete window.electronAPI;
  });

  it('asks once, in the desktop app, before removing a chat with its folder', async () => {
    show();
    list([item()]);
    const trash = jest.fn().mockResolvedValue({ ok: false, results: [{ path: 'conversations/a', ok: true },
      { path: 'conversations/b', ok: false, error: 'not to be removed' }] });
    window.electronAPI = { trashSharedEntries: trash };
    rows()[0].querySelector('.sfp-row-menu').click();
    menuItem('Remove').click();
    // The page does not ask: it asks the server for the folders first.
    expect(rows()[0].querySelector('.btn-danger')).toBeNull();
    expect(sent).toContainEqual({ message: 'HISTORY_FOLDERS', chat_ids: ['c_aaaaaaaaaaaaaaaa'] });
    expect(sent.some((m) => m.message === 'HISTORY_DELETE')).toBe(false);

    window.HistoryPanel.onMessage({ type: 'history_folders', chat_ids: ['c_aaaaaaaaaaaaaaaa'], success: true,
      folders: ['conversations/a', 'conversations/b'], root_id: 'r'.repeat(32) });
    for (let i = 0; i < 5; i += 1) await Promise.resolve();
    expect(trash).toHaveBeenCalledWith('r'.repeat(32), ['conversations/a', 'conversations/b'], { chats: 1 });
    expect(sent).toContainEqual({ message: 'HISTORY_DELETE', chat_id: 'c_aaaaaaaaaaaaaaaa' });

    // The folder still there is told, not asked about again.
    window.HistoryPanel.onMessage({ type: 'history_deleted', chat_id: 'c_aaaaaaaaaaaaaaaa', success: true,
      folders: ['conversations/b'], root_id: 'r'.repeat(32) });
    for (let i = 0; i < 5; i += 1) await Promise.resolve();
    expect(trash).toHaveBeenCalledTimes(1);
    expect(status().textContent).toContain('1 chat folders stay');
    delete window.electronAPI;
  });

  it('removes nothing when the desktop app\'s question is turned down', async () => {
    show();
    list([item({ chat_id: 'c_one0000000000000' }), item({ chat_id: 'c_two0000000000000' })]);
    const trash = jest.fn().mockResolvedValue({ ok: false, cancelled: true, error: 'cancelled' });
    window.electronAPI = { trashSharedEntries: trash };
    document.getElementById('history-select-menu').click();
    menuItem('Select all shown').click();
    document.getElementById('history-remove-selected').click();
    expect(sent).toContainEqual({ message: 'HISTORY_FOLDERS', chat_ids: ['c_one0000000000000', 'c_two0000000000000'] });

    window.HistoryPanel.onMessage({ type: 'history_folders', chat_ids: ['c_one0000000000000', 'c_two0000000000000'],
      success: true, folders: ['conversations/a'], root_id: 'r'.repeat(32) });
    for (let i = 0; i < 5; i += 1) await Promise.resolve();
    expect(trash).toHaveBeenCalledWith('r'.repeat(32), ['conversations/a'], { chats: 2 });
    expect(sent.some((m) => m.message === 'HISTORY_DELETE')).toBe(false);
    // Nor does the page ask instead.
    expect(document.getElementById('history-selection-text').textContent).toBe('Selected: 2');
    delete window.electronAPI;
  });

  it('asks on the page, and removes nothing, when the desktop app could not ask', async () => {
    show();
    list([item()]);
    const trash = jest.fn().mockResolvedValue({ ok: false, error: 'invalid request' });
    window.electronAPI = { trashSharedEntries: trash };
    rows()[0].querySelector('.sfp-row-menu').click();
    menuItem('Remove').click();
    window.HistoryPanel.onMessage({ type: 'history_folders', chat_ids: ['c_aaaaaaaaaaaaaaaa'], success: true,
      folders: ['conversations/a'], root_id: 'r'.repeat(32) });
    for (let i = 0; i < 5; i += 1) await Promise.resolve();
    expect(trash).toHaveBeenCalledTimes(1);
    expect(sent.some((m) => m.message === 'HISTORY_DELETE')).toBe(false);
    expect(rows()[0].querySelector('.btn-danger')).not.toBeNull();
    delete window.electronAPI;
  });

  it('tells of chats not removed after their folders were moved', async () => {
    show();
    list([item({ chat_id: 'c_one0000000000000' }), item({ chat_id: 'c_two0000000000000' })]);
    window.electronAPI = { trashSharedEntries: jest.fn().mockResolvedValue({ ok: true, results: [{ path: 'conversations/a', ok: true }] }) };
    document.getElementById('history-select-menu').click();
    menuItem('Select all shown').click();
    document.getElementById('history-remove-selected').click();
    window.HistoryPanel.onMessage({ type: 'history_folders', chat_ids: ['c_one0000000000000', 'c_two0000000000000'],
      success: true, folders: ['conversations/a'], root_id: 'r'.repeat(32) });
    for (let i = 0; i < 5; i += 1) await Promise.resolve();
    window.HistoryPanel.onMessage({ type: 'history_deleted', chat_ids: ['c_two0000000000000'],
      failed: { c_one0000000000000: 'history_chat_open' }, success: false });
    expect(status().textContent).toContain('1 could not be removed; folders already moved stay in the Trash');
    // The list read again after the removal does not take the note away.
    list([item({ chat_id: 'c_one0000000000000' })]);
    expect(status().textContent).toContain('stay in the Trash');
    delete window.electronAPI;
  });

  it('asks on the page when the chats have no folder, or the answer is for other chats', async () => {
    show();
    list([item()]);
    const trash = jest.fn();
    window.electronAPI = { trashSharedEntries: trash };
    rows()[0].querySelector('.sfp-row-menu').click();
    menuItem('Remove').click();
    window.HistoryPanel.onMessage({ type: 'history_folders', chat_ids: ['c_other00000000000'], success: true, folders: ['x'],
      root_id: 'r'.repeat(32) });
    for (let i = 0; i < 5; i += 1) await Promise.resolve();
    expect(trash).not.toHaveBeenCalled();
    expect(rows()[0].querySelector('.btn-danger')).toBeNull();

    rows()[0].querySelector('.sfp-row-menu').click();
    menuItem('Remove').click();
    window.HistoryPanel.onMessage({ type: 'history_folders', chat_ids: ['c_aaaaaaaaaaaaaaaa'], success: true, folders: [] });
    for (let i = 0; i < 5; i += 1) await Promise.resolve();
    expect(trash).not.toHaveBeenCalled();
    rows()[0].querySelector('.btn-danger').click();
    expect(sent).toContainEqual({ message: 'HISTORY_DELETE', chat_id: 'c_aaaaaaaaaaaaaaaa' });
    delete window.electronAPI;
  });

  it('tells that the folders stay where no desktop app can move them', async () => {
    show();
    list([item()]);
    delete window.electronAPI;
    window.HistoryPanel.onMessage({ type: 'history_deleted', chat_id: 'c_one0000000000000', success: true,
      folders: ['conversations/a'], root_id: 'r'.repeat(32) });
    for (let i = 0; i < 5; i += 1) await Promise.resolve();
    expect(status().textContent).toContain('1 chat folders stay');
    // The list read again after the removal does not take the note away.
    list([item()]);
    expect(status().textContent).toContain('1 chat folders stay');
    list([item()]);
    expect(status().textContent).toBe('');
  });

  it('narrows the list by app and by how long a chat was not used, and forgets the selection', () => {
    show();
    list([item()], { apps: ['ChatOpenAI', 'ChatClaude'] });
    rows()[0].querySelector('button.sfp-check').click();
    document.getElementById('history-filter-toggle').click();
    const app = document.getElementById('history-filter-app');
    expect(Array.from(app.options).map((o) => o.value)).toEqual(['', 'ChatOpenAI', 'ChatClaude']);
    app.value = 'ChatClaude';
    app.dispatchEvent(new Event('change'));
    const unused = document.getElementById('history-filter-unused');
    unused.value = '90';
    unused.dispatchEvent(new Event('change'));

    expect(sent[sent.length - 1]).toEqual({ message: 'HISTORY_LIST', query: '', app: 'ChatClaude', unused_days: 90, offset: 0 });
    expect(document.getElementById('history-filtering').hidden).toBe(false);
    expect(document.getElementById('history-selection').hidden).toBe(true);
    // An answer to the list before the filters changed is not shown.
    list([item({ chat_id: 'c_stale00000000000' })]);
    expect(rows().map((r) => r.dataset.chat)).not.toContain('c_stale00000000000');

    document.getElementById('history-filtering-clear').click();
    expect(sent[sent.length - 1]).toEqual({ message: 'HISTORY_LIST', query: '', app: '', unused_days: null, offset: 0 });
    expect(document.getElementById('history-filtering').hidden).toBe(true);
  });

  it('removes a chat only after it is asked again', () => {
    show();
    list([item()]);
    rows()[0].querySelector('.sfp-row-menu').click();
    menuItem('Remove').click();
    expect(sent.some((m) => m.message === 'HISTORY_DELETE')).toBe(false);
    rows()[0].querySelector('.btn-danger').click();
    expect(sent).toContainEqual({ message: 'HISTORY_DELETE', chat_id: 'c_aaaaaaaaaaaaaaaa' });
  });

  it('names a chat with Enter, not while text is still being composed', () => {
    show();
    list([item()]);
    rows()[0].querySelector('.sfp-row-menu').click();
    menuItem('Name').click();
    jest.runOnlyPendingTimers();
    const input = document.querySelector('#history-list input');
    input.value = 'Trip';
    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', isComposing: true, bubbles: true }));
    expect(sent.some((m) => m.message === 'HISTORY_RENAME')).toBe(false);
    input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
    expect(sent).toContainEqual({ message: 'HISTORY_RENAME', chat_id: 'c_aaaaaaaaaaaaaaaa', title: 'Trip' });
  });

  it('continues one chat at a time: a second click waits for the first answer', () => {
    show();
    list([item(), item({ chat_id: 'c_bbbbbbbbbbbbbbbb' })]);
    rows()[0].querySelector('.history-name').click();
    rows()[1].querySelector('.history-name').click();
    expect(sent.filter((m) => m.message === 'HISTORY_RESUME')).toHaveLength(1);
    window.HistoryPanel.onMessage({ type: 'history_resumed', chat_id: 'c_aaaaaaaaaaaaaaaa', success: false, error: 'history_chat_open' });
    expect(status().hidden).toBe(false);
    rows()[1].querySelector('.history-name').click();
    expect(sent.filter((m) => m.message === 'HISTORY_RESUME').pop()).toEqual({ message: 'HISTORY_RESUME', chat_id: 'c_bbbbbbbbbbbbbbbb' });
  });

  it('keeps waiting for an answer however long it takes, and lets the next request go on a new connection', () => {
    show();
    list([item()]);
    rows()[0].querySelector('.history-name').click();
    jest.advanceTimersByTime(60000);
    rows()[0].querySelector('.history-name').click();
    expect(sent.filter((m) => m.message === 'HISTORY_RESUME')).toHaveLength(1);
    window.HistoryPanel.onMessage({ type: 'history_resumed', chat_id: 'c_aaaaaaaaaaaaaaaa', success: false, error: 'history_chat_open' });
    rows()[0].querySelector('.history-name').click();
    expect(sent.filter((m) => m.message === 'HISTORY_RESUME')).toHaveLength(2);
    // An answer lost with its connection: a new connection lets the next go.
    rows()[0].querySelector('.history-name').click();
    expect(sent.filter((m) => m.message === 'HISTORY_RESUME')).toHaveLength(2);
    window.HistoryPanel.connectionOpened();
    rows()[0].querySelector('.history-name').click();
    expect(sent.filter((m) => m.message === 'HISTORY_RESUME')).toHaveLength(3);
  });

  it.each([
    [{ success: true }, false],
    [{ success: false, error: 'history_chat_open' }, false],
    [{ success: false, error: 'history_failed' }, true]
  ])('tells whether a chat awaited may have come halfway (%j)', (answer, halfway) => {
    window.HistoryPanel.resume('c_aaaaaaaaaaaaaaaa');
    expect(window.awaitChat).toHaveBeenCalledTimes(1);
    window.HistoryPanel.onMessage({ type: 'history_resumed', chat_id: 'c_aaaaaaaaaaaaaaaa', ...answer });
    expect(window.endAwaitedChat.mock.calls).toEqual([[halfway]]);
  });

  it('lets the next request go after a failure, which may name no chat', () => {
    show();
    list([item()]);
    rows()[0].querySelector('.history-name').click();
    window.HistoryPanel.onMessage({ type: 'history_resumed', success: false, error: 'history_failed' });
    expect(status().textContent).toContain('did not work');
    rows()[0].querySelector('.history-name').click();
    expect(sent.filter((m) => m.message === 'HISTORY_RESUME')).toHaveLength(2);
  });

  it('tells the work screen which chat was continued, and nothing when it was not', () => {
    window.Workbench = { expectResumed: jest.fn() };
    show();
    window.HistoryPanel.onMessage({ type: 'history_resumed', chat_id: 'c_aaaaaaaaaaaaaaaa', success: false, error: 'history_chat_here' });
    expect(window.Workbench.expectResumed).not.toHaveBeenCalled();
    window.HistoryPanel.onMessage({ type: 'history_resumed', chat_id: 'c_aaaaaaaaaaaaaaaa', success: true });
    expect(window.Workbench.expectResumed).toHaveBeenCalledWith('c_aaaaaaaaaaaaaaaa');
    delete window.Workbench;
  });

  it('shows the conversation after a chat is continued, and not when it was not', () => {
    show();
    window.HistoryPanel.onMessage({ type: 'history_resumed', chat_id: 'c_aaaaaaaaaaaaaaaa', success: false, error: 'history_chat_here' });
    expect(window.LayoutController.showConversation).not.toHaveBeenCalled();
    window.HistoryPanel.onMessage({ type: 'history_resumed', chat_id: 'c_aaaaaaaaaaaaaaaa', success: true });
    expect(window.LayoutController.showConversation).toHaveBeenCalledTimes(1);
    expect(window.LayoutController.setMenuHidden).not.toHaveBeenCalled();
  });
});

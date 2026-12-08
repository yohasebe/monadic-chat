/**
 * @jest-environment jsdom
 */
// The work screen's three tabs: Files (newest on top), the chat's
// whiteboard and the chat's browser. The tab in front goes with a message
// (attention); the AI's work brings its tab forward once unless the user
// moved since sending; a file dropped brings the Files tab forward on this
// page only.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('Work screen tabs', () => {
  let sent;
  let revision;
  // The side tab in front (LayoutController).
  let pane;

  const OLD = { id: 'i_old', kind: 'file', preview: 'text', area: 'files', place: 'latest', by: 'user', name: 'old.txt',
                path: 'old.txt', sha256: 'a'.repeat(64), version: 'a'.repeat(64), status: 'ok' };
  const NEW = { id: 'i_new', kind: 'file', preview: 'text', area: 'files', place: 'current', by: 'agent', name: 'new.txt',
                path: 'new.txt', sha256: 'b'.repeat(64), version: 'b'.repeat(64), status: 'ok' };
  const BOARD = { id: 'i_wb', kind: 'file', preview: 'text', render: 'whiteboard', area: 'whiteboard', place: 'current',
                  by: 'user', name: 'whiteboard-1.wb.json', path: 'whiteboard-1.wb.json', sha256: 'c'.repeat(64),
                  version: 'c'.repeat(64), status: 'ok' };
  const STATE = Object.assign({}, BOARD, { id: 'i_state', place: 'stash', turn_copy: true, frozen: true,
                                            name: 'whiteboard-1-t1.wb.json' });

  function view(items, extra = {}) {
    revision += 1;
    window.Workbench.onView(Object.assign({
      board: { board_id: 'b1', chat_id: 'c_1', revision: revision, items: items },
      approvals: Object.fromEntries(items.map((i) => [i.id, `tok-${i.id}`])), assets: {}, selected: null
    }, extra));
  }

  const tab = (area) => document.getElementById(`workbench-tab-${area}`);
  const shown = () => Array.from(document.querySelectorAll('.workbench-place-body[data-place="desk"] > .workbench-section'))
    .map((node) => node.dataset.item);
  const inFront = () => ['files', 'whiteboard', 'browser'].find((area) => tab(area).getAttribute('aria-selected') === 'true');
  const selects = () => sent.filter((s) => s.message === 'WORKBENCH_SELECT');
  const status = () => document.getElementById('workbench-status').textContent;

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = `
      <div id="side-pane-tabs" role="tablist">
        <button type="button" id="side-tab-settings" role="tab" data-pane="settings">Menu</button>
        <button type="button" id="side-tab-work" role="tab" data-pane="work">Work screen<span id="side-tab-work-new" hidden></span></button>
      </div>
      <div id="work-screen-pane">
        <div class="workbench-head"><div class="workbench-put">
          <div id="workbench-tabs" role="tablist">
            <button type="button" id="workbench-tab-files" role="tab" aria-selected="true">Files<span class="workbench-tab-mark" hidden></span></button>
            <button type="button" id="workbench-tab-whiteboard" role="tab" tabindex="-1">Whiteboard<span class="workbench-tab-mark" hidden></span></button>
            <button type="button" id="workbench-tab-browser" role="tab" tabindex="-1">Browser<span class="workbench-tab-busy" hidden></span><span class="workbench-tab-mark" hidden></span></button>
          </div>
          <button type="button" id="workbench-put"></button><input type="file" id="workbench-put-input" hidden>
        </div></div>
        <div id="workbench-view" role="tabpanel" hidden></div>
        <div id="workbench-turn" hidden></div>
      </div>
      <div id="workbench-status"></div>
      <div id="discourse"></div>
      <textarea id="message"></textarea>`;
    sent = [];
    revision = 0;
    pane = 'work';
    window.LayoutController = { isMenuHidden: () => false, setMenuHidden: jest.fn(), selectedPane: () => pane,
                                setPane: jest.fn((name) => { pane = name; }) };
    // The side column's tabs, as layout-controller.js binds them.
    document.getElementById('side-pane-tabs').addEventListener('click', (e) => {
      const chosen = e.target.closest('[role="tab"]');
      if (chosen) window.LayoutController.setPane(chosen.dataset.pane);
    });
    window.WorkScreen = { refresh: jest.fn(), openBrowser: jest.fn() };
    window.safeWsSend = (payload) => sent.push(payload);
    window.SessionState = { getMessages: () => [] };
    window.setAlert = jest.fn();
    global.fetch = jest.fn(() => new Promise(() => {}));
    delete global.webUIi18n;
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/workbench-places.js'));
    require(js('monadic/workbench.js'));
  });

  test('are a tablist reached by Tab on the one in front, moved along by the arrow keys, Home and End', () => {
    view([OLD, NEW, BOARD]);
    expect(inFront()).toBe('files');
    expect([tab('files').tabIndex, tab('whiteboard').tabIndex, tab('browser').tabIndex]).toEqual([0, -1, -1]);
    expect(document.getElementById('workbench-view').getAttribute('aria-labelledby')).toBe('workbench-tab-files');
    tab('files').focus();
    tab('files').dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }));
    expect(inFront()).toBe('whiteboard');
    expect(document.activeElement).toBe(tab('whiteboard'));
    expect(document.getElementById('workbench-view').getAttribute('aria-labelledby')).toBe('workbench-tab-whiteboard');
    tab('whiteboard').dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true }));
    expect(inFront()).toBe('browser');
    tab('browser').dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }));
    expect(inFront()).toBe('files');
    tab('files').dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }));
    expect(inFront()).toBe('browser');
    tab('browser').dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true }));
    expect(inFront()).toBe('files');
  });

  test('keep the keys on the tabs while the Browser tab opens its browser (the address bar waits for a click)', () => {
    view([OLD, BOARD]);
    // The real browser item: its address bar would take the focus.
    delete window.WorkScreen;
    require(js('monadic/work-screen.js'));
    const press = (key) => document.activeElement.dispatchEvent(new KeyboardEvent('keydown', { key: key, bubbles: true, cancelable: true }));
    tab('files').focus();
    press('ArrowRight');
    press('ArrowRight');
    expect(inFront()).toBe('browser');
    expect(sent.filter((s) => s.message === 'WORKBENCH_BROWSER')).toHaveLength(1);
    // The server keeps no page: the item waits for an address.
    window.WorkScreen.onNoKeptPage();
    expect(document.querySelector('.work-screen-live-address')).not.toBeNull();
    expect(document.activeElement).toBe(tab('browser'));
    press('ArrowLeft');
    expect(inFront()).toBe('whiteboard');
    expect(document.activeElement).toBe(tab('whiteboard'));
    press('End');
    press('Home');
    expect(inFront()).toBe('files');
    expect(document.activeElement).toBe(tab('files'));
  });

  test('Files lists the files only, newest on top, tagged by who placed them and this turn', () => {
    view([OLD, BOARD, NEW]);
    expect(shown()).toEqual(['i_new', 'i_old']);
    const tag = (id) => document.querySelector(`.workbench-section[data-item="${id}"] .workbench-item-tag`).textContent;
    expect(tag('i_new')).toBe('AI · This turn');
    expect(tag('i_old')).toBe('You');
    expect(document.getElementById('workbench-put').hidden).toBe(false);
  });

  test('the Whiteboard tab shows the live whiteboard, selects it and tells the server the tab', () => {
    view([OLD, NEW, BOARD]);
    tab('whiteboard').click();
    expect(shown()).toEqual(['i_wb']);
    expect(selects().pop()).toMatchObject({ item_id: 'i_wb', area: 'whiteboard' });
    expect(document.getElementById('workbench-put').hidden).toBe(true);
    // Back in Files: what was opened there before is opened again.
    tab('files').click();
    expect(selects().pop()).toMatchObject({ area: 'files' });
  });

  test("an empty Whiteboard tab opens the chat's whiteboard the first time in a chat, and offers it after", () => {
    view([OLD]);
    tab('whiteboard').click();
    expect(sent.filter((s) => s.message === 'WORKBENCH_WHITEBOARD_NEW')).toHaveLength(1);
    tab('files').click();
    tab('whiteboard').click();
    expect(sent.filter((s) => s.message === 'WORKBENCH_WHITEBOARD_NEW')).toHaveLength(1);
    const open = document.querySelector('.workbench-place-body[data-place="desk"] > .workbench-place-press');
    expect(open.getAttribute('role')).toBe('button');
    expect(open.tabIndex).toBe(0);
    expect(open.querySelector('.workbench-place-action').textContent).toBe('Open the whiteboard');
    expect(open.classList.contains('workbench-place-drop')).toBe(false);
    open.click();
    expect(sent.filter((s) => s.message === 'WORKBENCH_WHITEBOARD_NEW')).toHaveLength(2);
    open.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
    expect(sent.filter((s) => s.message === 'WORKBENCH_WHITEBOARD_NEW')).toHaveLength(3);
  });

  test('each tab is named over its desk: Files always, the whiteboard by its item, an empty tab over its area', () => {
    const desk = () => document.querySelector('.workbench-place-desk');
    const named = () => desk().querySelector('.workbench-place-title').textContent.trim();
    view([NEW, BOARD]);
    expect(desk().classList.contains('has-title')).toBe(true);
    expect(named()).toBe('Files');
    tab('whiteboard').click();
    expect(desk().classList.contains('has-title')).toBe(false);
    expect(document.querySelector(`.workbench-section[data-item="${BOARD.id}"] .workbench-section-head`).textContent).toBe('Whiteboard');
    view([NEW]);
    expect(desk().classList.contains('has-title')).toBe(true);
    expect(named()).toBe('Whiteboard');
  });

  test("the whiteboard in its tab is neither dragged nor folded; a file in Files is", () => {
    view([NEW, BOARD]);
    const bar = (id) => document.querySelector(`.workbench-section[data-item="${id}"] > .workbench-section-bar`);
    expect(bar(NEW.id).querySelector('.workbench-grip')).not.toBeNull();
    expect(bar(NEW.id).querySelector('.workbench-fold')).not.toBeNull();
    tab('whiteboard').click();
    expect(bar(BOARD.id).querySelector('.workbench-grip')).toBeNull();
    expect(bar(BOARD.id).querySelector('.workbench-fold')).toBeNull();
    expect(document.querySelector(`.workbench-section[data-item="${BOARD.id}"]`).classList.contains('is-folded')).toBe(false);
  });

  test("an empty Browser tab's area opens the browser, and does nothing while a reply runs", () => {
    view([OLD]);
    tab('browser').click();
    expect(window.WorkScreen.openBrowser).toHaveBeenCalledTimes(1);
    const open = () => document.querySelector('.workbench-place-body[data-place="desk"] > .workbench-place-press');
    expect(open().getAttribute('aria-disabled')).toBe('false');
    open().click();
    expect(window.WorkScreen.openBrowser).toHaveBeenCalledTimes(2);
    revision += 1;
    window.Workbench.onView({ board: { board_id: 'b1', chat_id: 'c_1', revision: revision, items: [OLD], replying: true },
                              approvals: { [OLD.id]: `tok-${OLD.id}` }, assets: {}, selected: null });
    expect(open().getAttribute('aria-disabled')).toBe('true');
    open().click();
    open().dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
    expect(window.WorkScreen.openBrowser).toHaveBeenCalledTimes(2);
  });

  test('the Browser tab starts the browser once per chat, with a spinner while its services start', () => {
    view([OLD]);
    tab('browser').click();
    tab('files').click();
    tab('browser').click();
    expect(window.WorkScreen.openBrowser).toHaveBeenCalledTimes(1);
    window.Workbench.browserStarting(true);
    expect(tab('browser').querySelector('.workbench-tab-busy').hidden).toBe(false);
    expect(tab('browser').getAttribute('aria-busy')).toBe('true');
    window.Workbench.browserStarting(false);
    expect(tab('browser').querySelector('.workbench-tab-busy').hidden).toBe(true);
  });

  test('each tab shows its own drawer', () => {
    view([OLD, BOARD, STATE, Object.assign({}, NEW, { place: 'stash' })]);
    window.Workbench.onDrawer({ area: 'whiteboard', status: 'ok',
      entries: [{ id: 'i_state', name: 'whiteboard-1-t1.wb.json', state_version: 'c'.repeat(64) }] });
    window.Workbench.onDrawer({ area: 'browser', status: 'ok', entries: [{ id: 'i_page', title: 'Docs', revisit: true }] });
    const rows = () => Array.from(document.querySelectorAll('.workbench-stash-row')).map((row) => row.textContent);
    expect(rows()).toEqual(['new.txt']);
    tab('whiteboard').click();
    expect(rows()).toEqual(['WhiteboardRestore']);
    expect(document.querySelector('.workbench-place-stash .workbench-place-title').textContent.trim()).toBe('Whiteboard states');
    tab('browser').click();
    expect(rows()).toEqual(['DocsOpen']);
  });

  describe('attention', () => {
    test('is the Files tab with nothing opened, or with the file opened at its version and selection', () => {
      view([OLD, NEW]);
      expect(window.Workbench.attentionNow()).toEqual({ area: 'files', item_id: null });
      window.Workbench.select('i_old');
      const seq = selects().pop().seq;
      window.Workbench.onSelected({ type: 'workbench_selected', item_id: 'i_old', serial: 7, status: 'accepted', seq: seq });
      expect(window.Workbench.attentionNow()).toEqual({ area: 'files', item_id: 'i_old', version: 'a'.repeat(64), serial: 7 });
    });

    test('names no file in the Whiteboard tab, only the tab and its live whiteboard', () => {
      view([OLD, BOARD]);
      window.Workbench.select('i_old');
      tab('whiteboard').click();
      expect(window.Workbench.attentionNow()).toMatchObject({ area: 'whiteboard', item_id: 'i_wb' });
    });
  });

  describe("the AI's focus", () => {
    test('brings its tab forward once, never from a first view', () => {
      view([OLD, BOARD], { initial: true, focus: { area: 'whiteboard', serial: 1 } });
      expect(inFront()).toBe('files');
      window.Workbench.attentionNow();
      view([OLD, BOARD], { focus: { area: 'whiteboard', serial: 2 } });
      expect(inFront()).toBe('whiteboard');
      tab('files').click();
      window.Workbench.attentionNow();
      view([OLD, BOARD], { focus: { area: 'whiteboard', serial: 2 } });
      expect(inFront()).toBe('files');
    });

    test('tells the server the item shown, not the one its tab had opened before', () => {
      view([OLD, NEW, BOARD]);
      window.Workbench.select('i_new');
      tab('whiteboard').click();
      window.Workbench.attentionNow();
      view([OLD, NEW, BOARD], { selected: 'i_old', focus: { area: 'files', serial: 1 } });
      expect(inFront()).toBe('files');
      expect(selects().at(-1)).toMatchObject({ item_id: 'i_old', area: 'files' });
      // Told once: the item the tab had opened before is not sent first.
      expect(selects().filter((m) => m.area === 'files' && m.item_id === 'i_new').length).toBe(1);
    });

    test('shows the item in place of an attachment the page was showing', () => {
      view([OLD, NEW, BOARD]);
      tab('whiteboard').click();
      window.Workbench.showAttachment({ kind: 'image', key: 'k', name: 'a.png', data: 'data:image/png;base64,AAAA' });
      expect(window.Workbench.shownAttachment()).not.toBeNull();
      expect(inFront()).toBe('whiteboard');
      window.Workbench.attentionNow();
      view([OLD, NEW, BOARD], { selected: 'i_old', focus: { area: 'files', serial: 1 } });
      expect(inFront()).toBe('files');
      expect(window.Workbench.shownAttachment()).toBeNull();
      expect(selects().at(-1)).toMatchObject({ item_id: 'i_old', area: 'files' });
    });

    test('tells the server a whiteboard shown that is not the open one', () => {
      const KEPT = Object.assign({}, BOARD, { id: 'i_kept', frozen: true, name: 'whiteboard-1-t1.wb.json' });
      view([OLD, BOARD, KEPT]);
      window.Workbench.attentionNow();
      view([OLD, BOARD, KEPT], { selected: 'i_kept', focus: { area: 'whiteboard', serial: 1 } });
      expect(inFront()).toBe('whiteboard');
      expect(selects().at(-1)).toMatchObject({ item_id: 'i_kept', area: 'whiteboard' });
    });

    test('does not tell the server an item offered quietly', () => {
      view([OLD, NEW, BOARD]);
      window.Workbench.select('i_new');
      tab('whiteboard').click();
      window.Workbench.attentionNow();
      view([OLD, NEW, BOARD], { selected: 'i_old', focus: { area: 'files', serial: 1 }, selection_quiet: true });
      expect(selects().some((m) => m.item_id === 'i_old')).toBe(false);
    });

    test('does not tell the server the item offered while the user is writing', () => {
      view([OLD, NEW, BOARD]);
      window.Workbench.select('i_new');
      tab('whiteboard').click();
      window.Workbench.attentionNow();
      const box = document.createElement('textarea');
      document.body.appendChild(box);
      box.value = 'a draft';
      box.focus();
      view([OLD, NEW, BOARD], { selected: 'i_old', focus: { area: 'files', serial: 1 } });
      expect(selects().some((m) => m.item_id === 'i_old')).toBe(false);
      box.remove();
    });

    test('only marks the tab when the user moved to another tab or a turn since sending', () => {
      view([OLD, BOARD]);
      window.Workbench.attentionNow();
      tab('browser').click();
      view([OLD, BOARD], { focus: { area: 'whiteboard', serial: 1 } });
      expect(inFront()).toBe('browser');
      expect(tab('whiteboard').querySelector('.workbench-tab-mark').hidden).toBe(false);
      expect(status()).toBe('The AI worked in the Whiteboard tab.');
      // Sent again from there: the next focus brings its tab forward.
      window.Workbench.attentionNow();
      view([OLD, BOARD], { focus: { area: 'files', serial: 2 } });
      expect(inFront()).toBe('files');
    });

    test('in a voice turn, judges a move from the tab in front as the user began to speak', () => {
      view([OLD, BOARD]);
      // A tab chosen before speaking, with no message sent: not a move.
      tab('browser').click();
      view([OLD, BOARD], { focus: { area: 'whiteboard', serial: 1, voice: true, since: 'browser' } });
      expect(inFront()).toBe('whiteboard');
      // Moved to Files after beginning to speak: only marked.
      tab('files').click();
      view([OLD, BOARD], { focus: { area: 'browser', serial: 2, voice: true, since: 'whiteboard' } });
      expect(inFront()).toBe('files');
      expect(tab('browser').querySelector('.workbench-tab-mark').hidden).toBe(false);
    });

    test('turns the side column to the work screen when the user stayed on another side tab', () => {
      view([OLD, BOARD]);
      pane = 'settings';
      window.Workbench.attentionNow();
      view([OLD, BOARD], { focus: { area: 'whiteboard', serial: 1 } });
      expect(pane).toBe('work');
      expect(inFront()).toBe('whiteboard');
      // Its tab already in front: the work screen still comes forward.
      pane = 'settings';
      window.Workbench.attentionNow();
      view([OLD, BOARD], { focus: { area: 'whiteboard', serial: 2 } });
      expect(pane).toBe('work');
    });

    test('only marks when the user chose another side tab since sending', () => {
      view([OLD, BOARD]);
      window.Workbench.attentionNow();
      document.getElementById('side-tab-settings').click();
      expect(pane).toBe('settings');
      view([OLD, BOARD], { focus: { area: 'whiteboard', serial: 1 } });
      expect(pane).toBe('settings');
      expect(inFront()).toBe('files');
      expect(tab('whiteboard').querySelector('.workbench-tab-mark').hidden).toBe(false);
      expect(document.getElementById('side-tab-work-new').hidden).toBe(false);
      expect(status()).toBe('The AI worked in the Whiteboard tab.');
      // Choosing the work screen itself is not such a move.
      window.Workbench.attentionNow();
      document.getElementById('side-tab-work').click();
      view([OLD, BOARD], { focus: { area: 'whiteboard', serial: 2 } });
      expect(inFront()).toBe('whiteboard');
    });

    test('in a voice turn, counts the side tabs chosen since the user began to speak', () => {
      view([OLD, BOARD]);
      document.getElementById('side-tab-settings').click();
      window.Workbench.speechStarted();
      view([OLD, BOARD], { focus: { area: 'whiteboard', serial: 1, voice: true, since: 'files' } });
      expect(pane).toBe('work');
      expect(inFront()).toBe('whiteboard');
      window.Workbench.speechStarted();
      document.getElementById('side-tab-settings').click();
      view([OLD, BOARD], { focus: { area: 'browser', serial: 2, voice: true, since: 'whiteboard' } });
      expect(pane).toBe('settings');
      expect(inFront()).toBe('whiteboard');
    });

    test('never turns the side column in a first view, nor twice for one focus', () => {
      view([OLD, BOARD]);
      pane = 'settings';
      view([OLD, BOARD], { initial: true, focus: { area: 'whiteboard', serial: 1 } });
      expect(pane).toBe('settings');
      view([OLD, BOARD], { focus: { area: 'whiteboard', serial: 1 } });
      expect(pane).toBe('work');
      // The same serial again (a view drawn once more) brings nothing.
      pane = 'settings';
      view([OLD, BOARD], { focus: { area: 'whiteboard', serial: 1 } });
      expect(pane).toBe('settings');
    });

    test('does not take this tab for what the server selected in another', () => {
      view([OLD, BOARD]);
      view([OLD, BOARD], { selected: 'i_wb' });
      expect(inFront()).toBe('files');
    });
  });

  describe('marks not yet sent', () => {
    const HELD = 'There are marks on this tab. Send your message or remove the marks before moving to another tab.';
    const notice = () => document.getElementById('workbench-held');
    let held;

    // Marks waiting on the Whiteboard tab, as a tab's own marks register.
    function markWhiteboard() {
      held = true;
      window.Workbench.registerMarks('whiteboard', () => held);
    }

    test('keep their tab in front against a click and the keys, and say why, until they are taken away', () => {
      view([OLD, BOARD]);
      tab('whiteboard').click();
      markWhiteboard();
      expect(window.Workbench.pendingMarksArea()).toBe('whiteboard');
      tab('files').click();
      expect(inFront()).toBe('whiteboard');
      expect(notice().hidden).toBe(false);
      expect(notice().textContent).toBe(HELD);
      expect(notice().getAttribute('role')).toBe('status');
      tab('whiteboard').focus();
      tab('whiteboard').dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }));
      expect(inFront()).toBe('whiteboard');
      expect(document.activeElement).toBe(tab('whiteboard'));
      tab('whiteboard').dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true }));
      expect(inFront()).toBe('whiteboard');
      // A source whose marks change while some remain keeps the line.
      window.Workbench.marksChanged();
      expect(notice().hidden).toBe(false);
      // Taken away (or sent): the source says so and the line goes; the tabs move again.
      held = false;
      window.Workbench.marksChanged();
      expect(notice().hidden).toBe(true);
      tab('browser').click();
      expect(inFront()).toBe('browser');
      expect(notice().hidden).toBe(true);
    });

    test("keep the AI's work from bringing another tab forward: that tab is only marked and announced", () => {
      view([OLD, BOARD]);
      tab('whiteboard').click();
      window.Workbench.attentionNow();
      markWhiteboard();
      view([OLD, BOARD], { focus: { area: 'files', serial: 1 } });
      expect(inFront()).toBe('whiteboard');
      expect(tab('files').querySelector('.workbench-tab-mark').hidden).toBe(false);
      expect(status()).toBe('The AI worked in the Files tab.');
      expect(notice()).toBeNull();
      // Without marks, the next focus brings its tab forward.
      held = false;
      view([OLD, BOARD], { focus: { area: 'files', serial: 2 } });
      expect(inFront()).toBe('files');
    });

    test('keep an item of another tab from being chosen, and a dropped file from being put', () => {
      window.monadicFetch = { postJson: jest.fn(() => new Promise(() => {})) };
      view([OLD, BOARD]);
      tab('whiteboard').click();
      markWhiteboard();
      window.Workbench.select('i_old');
      expect(inFront()).toBe('whiteboard');
      expect(selects().some((s) => s.item_id === 'i_old')).toBe(false);
      const drop = new Event('drop', { bubbles: true, cancelable: true });
      drop.dataTransfer = { types: ['Files'], files: [new File(['x'], 'x.txt')] };
      document.getElementById('work-screen-pane').dispatchEvent(drop);
      expect(inFront()).toBe('whiteboard');
      expect(window.monadicFetch.postJson).not.toHaveBeenCalled();
      expect(notice().hidden).toBe(false);
    });

    test("do not keep an earlier turn's desk from being looked at, by its tabs, and back to now the tab is theirs", () => {
      require(js('monadic/workbench-turn.js'));
      view([OLD, BOARD]);
      tab('whiteboard').click();
      markWhiteboard();
      window.Workbench.showTurn('m_1', '2');
      const request = sent.filter((s) => s.message === 'WORKBENCH_TURN_VIEW').pop().request;
      window.Workbench.onTurnView({ type: 'workbench_turn_view', mid: 'm_1', chat_id: 'c_1', request: request, status: 'ok', by: 'user',
                                    front: 'files', items: [], assets: {}, renders: {} });
      expect(inFront()).toBe('files');
      tab('browser').click();
      expect(inFront()).toBe('browser');
      expect(notice()).toBeNull();
      window.Workbench.backToNow();
      expect(inFront()).toBe('whiteboard');
    });
  });

  describe('an empty Files tab', () => {
    const area = () => document.querySelector('.workbench-place-body[data-place="desk"] > .workbench-place-drop');

    test('is a drop area that opens the file picker by click, Enter or Space', () => {
      view([BOARD]);
      expect(area()).not.toBeNull();
      expect(area().getAttribute('role')).toBe('button');
      expect(area().tabIndex).toBe(0);
      expect(area().textContent).toBe('Drop files here, or click to choose');
      const input = document.getElementById('workbench-put-input');
      const picked = jest.spyOn(input, 'click').mockImplementation(() => {});
      area().click();
      area().dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
      area().dispatchEvent(new KeyboardEvent('keydown', { key: ' ', bubbles: true }));
      area().dispatchEvent(new KeyboardEvent('keydown', { key: 'a', bubbles: true }));
      expect(picked).toHaveBeenCalledTimes(3);
    });

    test('puts a file dropped on it', () => {
      window.monadicFetch = { postJson: jest.fn(() => new Promise(() => {})) };
      view([]);
      const drop = new Event('drop', { bubbles: true, cancelable: true });
      drop.dataTransfer = { types: ['Files'], files: [new File(['x'], 'x.txt')] };
      area().dispatchEvent(drop);
      expect(window.monadicFetch.postJson).toHaveBeenCalledTimes(1);
    });

    test('gives way to the list once it has files, and is not the other tabs\' note', () => {
      view([OLD]);
      expect(area()).toBeNull();
      expect(shown()).toEqual(['i_old']);
      view([BOARD]);
      tab('whiteboard').click();
      expect(area()).toBeNull();
    });
  });

  describe('a file put on the work screen', () => {
    test('dropped on another tab brings the Files tab forward', () => {
      window.monadicFetch = { postJson: jest.fn(() => new Promise(() => {})) };
      view([OLD, BOARD]);
      tab('whiteboard').click();
      const drop = new Event('drop', { bubbles: true, cancelable: true });
      drop.dataTransfer = { types: ['Files'], files: [new File(['x'], 'x.txt')] };
      document.getElementById('work-screen-pane').dispatchEvent(drop);
      expect(inFront()).toBe('files');
    });

    test('opened while the user is in another tab is only said, and marks the Files tab', async () => {
      window.monadicFetch = { postJson: jest.fn(async () => ({ attachment_id: 'a_1', name: 'x.txt', size: 1 })) };
      view([OLD, BOARD]);
      const input = document.getElementById('workbench-put-input');
      Object.defineProperty(input, 'files', { value: [new File(['x'], 'x.txt')], configurable: true });
      input.dispatchEvent(new Event('change'));
      for (let i = 0; i < 5; i += 1) await new Promise((r) => setTimeout(r, 0));
      const asked = sent.filter((s) => s.message === 'WORKBENCH_OPEN_ATTACHMENT').pop();
      tab('whiteboard').click();
      window.Workbench.onAttachmentOpened({ request: asked.request, status: 'accepted', item_id: 'i_x' });
      expect(inFront()).toBe('whiteboard');
      expect(tab('files').querySelector('.workbench-tab-mark').hidden).toBe(false);
      expect(status()).toBe('The file is on the work screen, in the Files tab.');
    });
  });

  describe("an earlier turn's desk", () => {
    const PAST = {
      type: 'workbench_turn_view', mid: 'm_1', request: 1, status: 'ok', by: 'user', put_away: 2, front: 'browser',
      items: [
        { id: 'p_notes', kind: 'file', preview: 'text', area: 'files', place: 'current', by: 'user', name: 'notes.txt', now: 'gone' },
        { id: 'p_old', kind: 'file', preview: 'text', area: 'files', place: 'latest', by: 'agent', name: 'old.txt', now: 'gone' },
        { id: 'p_wb', kind: 'file', render: 'whiteboard', preview: 'image', area: 'whiteboard', place: 'current', by: 'user',
          name: 'whiteboard-1.wb.json', now: 'same' },
        { id: 'p_browser', kind: 'browser', area: 'browser', place: 'current', by: 'agent', name: 'Tides',
          url: 'https://example.com/tides', now: 'gone' }
      ],
      assets: { p_wb: '/workbench/asset/copy' }, renders: {}
    };
    const pastItems = () => Array.from(document.querySelectorAll('#workbench-turn .workbench-turn-item')).map((n) => n.dataset.item);
    const turnBox = () => document.getElementById('workbench-turn');

    function openPast(data = PAST) {
      window.Workbench.showTurn('m_1', '2');
      window.Workbench.onTurnView(Object.assign({ chat_id: 'c_1' }, data, { request: sent.filter((s) => s.message === 'WORKBENCH_TURN_VIEW').pop().request }));
    }

    beforeEach(() => {
      require(js('monadic/workbench-turn.js'));
    });

    test("opens in the turn's front tab with the present desk hidden, and shows only that tab's items", () => {
      view([OLD, NEW, BOARD]);
      openPast();
      expect(inFront()).toBe('browser');
      expect(document.getElementById('workbench-view').hidden).toBe(true);
      expect(turnBox().hidden).toBe(false);
      expect(turnBox().getAttribute('aria-labelledby')).toBe('workbench-tab-browser');
      expect(tab('files').getAttribute('aria-controls')).toBe('workbench-turn');
      expect(pastItems()).toEqual(['p_browser']);
      expect(turnBox().querySelector('.workbench-turn-state code').textContent).toBe('https://example.com/tides');
    });

    test('is only looked at: no put button, nothing opened or selected by its tabs, no drawer', () => {
      view([OLD, NEW]);
      openPast();
      const before = sent.length;
      tab('whiteboard').click();
      expect(pastItems()).toEqual(['p_wb']);
      expect(turnBox().querySelector('img').getAttribute('src')).toBe('/workbench/asset/copy');
      tab('browser').click();
      expect(sent.slice(before)).toEqual([]);
      expect(window.WorkScreen.openBrowser).not.toHaveBeenCalled();
      expect(document.getElementById('workbench-put').hidden).toBe(true);
      expect(turnBox().querySelector('button:not(.workbench-turn-back)')).toBeNull();
    });

    test('Files lists the files of that turn tagged as the desk tags them, and how many were put away then', () => {
      view([OLD]);
      openPast();
      tab('files').click();
      expect(pastItems()).toEqual(['p_notes', 'p_old']);
      expect(Array.from(turnBox().querySelectorAll('.workbench-item-tag')).map((n) => n.textContent))
        .toEqual(['You · This turn', 'AI']);
      expect(turnBox().querySelector('.workbench-turn-away').textContent).toBe('2 put away then');
      tab('whiteboard').click();
      expect(turnBox().querySelector('.workbench-turn-away')).toBeNull();
    });

    test('moves along its tabs by the arrow keys, Home and End', () => {
      view([OLD]);
      openPast();
      tab('browser').dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }));
      expect(inFront()).toBe('files');
      expect(document.activeElement).toBe(tab('files'));
      expect(pastItems()).toEqual(['p_notes', 'p_old']);
      tab('files').dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true }));
      expect(pastItems()).toEqual(['p_browser']);
      tab('browser').dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }));
      expect(pastItems()).toEqual(['p_wb']);
    });

    test('says when a tab held nothing then', () => {
      view([OLD]);
      openPast(Object.assign({}, PAST, { items: PAST.items.slice(0, 2), front: 'files' }));
      expect(inFront()).toBe('files');
      tab('browser').click();
      expect(turnBox().querySelector('.workbench-turn-none').textContent).toBe('Nothing was in this tab.');
    });

    test("shows in its Browser tab the picture of the browser the user's message was sent with", () => {
      view([OLD]);
      const picture = { id: 'sent_p_1', kind: 'image', area: 'browser', place: 'current', by: 'user', preview: 'image',
                        now: 'same', sent: true };
      openPast(Object.assign({}, PAST, { items: PAST.items.slice(0, 2).concat([picture]),
                                         assets: { sent_p_1: 'data:image/png;base64,AAAA' } }));
      expect(inFront()).toBe('browser');
      expect(pastItems()).toEqual(['sent_p_1']);
      expect(turnBox().querySelector('.workbench-turn-none')).toBeNull();
      expect(turnBox().querySelector('.workbench-turn-name').textContent.trim()).toBe('The picture sent with the message');
      expect(turnBox().querySelector('img').getAttribute('src')).toBe('data:image/png;base64,AAAA');
      tab('files').click();
      expect(pastItems()).toEqual(['p_notes', 'p_old']);
    });

    test('back to now shows the present desk in the tab it was in, and the tabs choose it again', () => {
      view([OLD, NEW, BOARD]);
      tab('whiteboard').click();
      openPast();
      tab('files').click();
      turnBox().querySelector('.workbench-turn-back').click();
      expect(turnBox().hidden).toBe(true);
      expect(inFront()).toBe('whiteboard');
      expect(tab('whiteboard').getAttribute('aria-controls')).toBe('workbench-view');
      expect(document.getElementById('workbench-view').hidden).toBe(false);
      expect(shown()).toEqual(['i_wb']);
      tab('files').click();
      expect(shown()).toEqual(['i_new', 'i_old']);
      expect(document.getElementById('workbench-put').hidden).toBe(false);
    });

    test('a message sent meanwhile goes with the present tab, never the past one', () => {
      view([OLD, NEW]);
      openPast();
      tab('whiteboard').click();
      expect(window.Workbench.attentionNow()).toEqual({ area: 'files', item_id: null });
    });

    describe('never outlives its chat', () => {
      const present = () => {
        expect(turnBox().hidden).toBe(true);
        expect(pastItems()).toEqual([]);
        expect(document.getElementById('workbench-view').hidden).toBe(false);
        expect(window.Workbench.turnShown()).toBeNull();
      };

      test('another chat (a new one, a reset, a load, one continued) shows the present desk', () => {
        view([OLD, NEW]);
        openPast();
        expect(window.Workbench.turnShown()).toBe('m_1');
        revision += 1;
        window.Workbench.onView({ board: { board_id: 'b2', chat_id: 'c_2', revision: revision, items: [] }, approvals: {}, assets: {} });
        present();
        expect(inFront()).toBe('files');
        expect(tab('files').getAttribute('aria-controls')).toBe('workbench-view');
      });

      test("a connection's first view (a reload, a reconnect) shows the present desk, also of the same chat", () => {
        view([OLD, NEW]);
        openPast();
        view([OLD, NEW], { initial: true });
        present();
        expect(shown()).toEqual(['i_new', 'i_old']);
      });

      test("an answer for another chat, or one that came after the chat changed, is let go", () => {
        view([OLD, NEW]);
        window.Workbench.showTurn('m_1', '2');
        const request = sent.filter((s) => s.message === 'WORKBENCH_TURN_VIEW').pop().request;
        window.Workbench.onTurnView(Object.assign({}, PAST, { request: request, chat_id: 'c_other' }));
        expect(pastItems()).toEqual([]);
        expect(turnBox().hidden).toBe(true);
        revision += 1;
        window.Workbench.onView({ board: { board_id: 'b2', chat_id: 'c_2', revision: revision, items: [] }, approvals: {}, assets: {} });
        window.Workbench.onTurnView(Object.assign({}, PAST, { request: request }));
        present();
      });
    });

    test("its pictures are not drawn again once it went (their addresses were the connection's before)", () => {
      view([OLD, NEW]);
      openPast();
      tab('whiteboard').click();
      expect(turnBox().querySelector('img')).not.toBeNull();
      view([OLD, NEW], { initial: true });
      window.WorkbenchTurn.showArea('whiteboard');
      expect(turnBox().querySelector('img')).toBeNull();
      tab('whiteboard').click();
      expect(turnBox().querySelector('img')).toBeNull();
    });

    test("labels the turn's whiteboard by the turn and shows its picture, not a row of its file", () => {
      view([OLD]);
      openPast();
      tab('whiteboard').click();
      expect(turnBox().querySelector('.workbench-turn-name').textContent.trim()).toBe('The whiteboard at T2');
      expect(turnBox().querySelector('.workbench-turn-name').textContent).not.toContain('wb.json');
      expect(Array.from(turnBox().querySelectorAll('.workbench-item-tag')).map((n) => n.textContent)).toEqual(['You']);
      expect(turnBox().querySelector('img').getAttribute('src')).toBe('/workbench/asset/copy');
    });

    test("the AI's work meanwhile only marks its tab", () => {
      view([OLD, NEW, BOARD]);
      openPast();
      view([OLD, NEW, BOARD], { focus: { area: 'whiteboard', serial: 3 } });
      expect(inFront()).toBe('browser');
      expect(tab('whiteboard').querySelector('.workbench-tab-mark').hidden).toBe(false);
      expect(pastItems()).toEqual(['p_browser']);
    });
  });
});

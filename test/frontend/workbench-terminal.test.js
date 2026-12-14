/**
 * @jest-environment jsdom
 */
// The terminal tab: shown only in an app that has it, with the chat's runs
// as text; the user reads it (the runs are asked for in the conversation).
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('The terminal tab', () => {
  let revision;
  const FILE = { id: 'i_f', kind: 'file', preview: 'text', area: 'files', place: 'current', by: 'user', name: 'a.txt',
                 path: 'a.txt', sha256: 'a'.repeat(64), version: 'a'.repeat(64), status: 'ok' };
  const RUN = { id: 1, tool: 'run_bash_command', input: 'ls', folder: 'chats/c/runs/1', output: 'a.txt\n', truncated: false };

  function view(terminal, extra = {}) {
    revision += 1;
    window.Workbench.onView(Object.assign({
      board: { board_id: 'b1', chat_id: extra.chat || 'c_1', revision: revision, items: [FILE] },
      approvals: { i_f: 'tok' }, assets: {}, selected: null, terminal: terminal
    }, extra));
  }

  const tab = (area) => document.getElementById(`workbench-tab-${area}`);
  const inFront = () => ['files', 'whiteboard', 'browser', 'terminal'].find((area) => tab(area).getAttribute('aria-selected') === 'true');
  const log = () => document.querySelector('#workbench-view > .workbench-terminal');
  const key = (area, name) => tab(area).dispatchEvent(new KeyboardEvent('keydown', { key: name, bubbles: true }));

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = `
      <div id="work-screen-pane">
        <div class="workbench-head"><div class="workbench-put">
          <div id="workbench-tabs" role="tablist">
            <button type="button" id="workbench-tab-files" role="tab" aria-selected="true">Files<span class="workbench-tab-mark" hidden></span></button>
            <button type="button" id="workbench-tab-whiteboard" role="tab" tabindex="-1">Whiteboard<span class="workbench-tab-mark" hidden></span></button>
            <button type="button" id="workbench-tab-browser" role="tab" tabindex="-1">Browser<span class="workbench-tab-mark" hidden></span></button>
            <button type="button" id="workbench-tab-terminal" role="tab" tabindex="-1" hidden>Terminal<span class="workbench-tab-mark" hidden></span></button>
          </div>
          <button type="button" id="workbench-put"></button><input type="file" id="workbench-put-input" hidden>
        </div></div>
        <div id="workbench-view" role="tabpanel" hidden></div>
        <div id="workbench-turn" hidden></div>
      </div>
      <div id="workbench-status"></div>
      <div id="discourse"></div>
      <textarea id="message"></textarea>`;
    revision = 0;
    window.LayoutController = { isMenuHidden: () => false, setMenuHidden: jest.fn(), selectedPane: () => 'work', setPane: jest.fn() };
    window.WorkScreen = { refresh: jest.fn(), openBrowser: jest.fn() };
    window.safeWsSend = jest.fn();
    window.SessionState = { getMessages: () => [] };
    window.setAlert = jest.fn();
    global.fetch = jest.fn(() => new Promise(() => {}));
    delete global.webUIi18n;
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/workbench-places.js'));
    require(js('monadic/workbench-terminal.js'));
    require(js('monadic/workbench.js'));
  });

  test('is not shown, nor reached by the keys, in an app without it', () => {
    view({ available: false });
    expect(tab('terminal').hidden).toBe(true);
    tab('files').focus();
    key('files', 'End');
    expect(inFront()).toBe('browser');
    key('browser', 'ArrowRight');
    expect(inFront()).toBe('files');
    expect(window.Workbench.showArea('terminal', 'user')).toBe(false);
  });

  test("shows the chat's runs as text, and the desk again when another tab comes forward", () => {
    const sneaky = Object.assign({}, RUN, { id: 2, input: '<b>x</b>', output: '<img src=x onerror="window.hit=1">\n' });
    view({ available: true, runs: [RUN, sneaky] });
    expect(tab('terminal').hidden).toBe(false);
    tab('terminal').click();
    expect(inFront()).toBe('terminal');
    expect(log().querySelectorAll('.workbench-terminal-run')).toHaveLength(2);
    expect(log().querySelector('img, b')).toBeNull();
    expect(log().textContent).toContain('<img src=x onerror="window.hit=1">');
    expect(log().textContent).toContain('chats/c/runs/1');
    expect(window.hit).toBeUndefined();
    tab('files').click();
    expect(log()).toBeNull();
    expect(document.getElementById('workbench-view').classList.contains('workbench-view-terminal')).toBe(false);
  });

  test('gives way to the Files tab when the same chat is told its app has no terminal', () => {
    view({ available: true, runs: [RUN] });
    tab('terminal').click();
    view({ available: false });
    expect(tab('terminal').hidden).toBe(true);
    expect(inFront()).toBe('files');
    expect(log()).toBeNull();
  });

  test('shows code under its head, and a command or an install as its command line', () => {
    const code = Object.assign({}, RUN, { id: 2, tool: 'run_code', command: 'python', input: 'print(1)', output: '1\n', input_truncated: true });
    const install = Object.assign({}, RUN, { id: 3, tool: 'lib_installer', input: 'pip install numpy', folder: '', output: 'ok\n' });
    view({ available: true, runs: [code, install] });
    tab('terminal').click();
    const [first, second] = log().querySelectorAll('.workbench-terminal-run');
    expect(first.querySelector('.workbench-terminal-input').textContent).toBe('print(1)');
    expect(first.querySelector('.workbench-terminal-command').textContent).toBe('python');
    expect(first.querySelector('.workbench-terminal-note').textContent).toBe('What ran is shortened here.');
    expect(second.querySelector('.workbench-terminal-command').textContent).toBe('pip install numpy');
    expect(second.querySelector('.workbench-terminal-input')).toBeNull();
    expect(second.querySelector('.workbench-terminal-folder')).toBeNull();
  });

  test('says what it is for while the chat has no run', () => {
    view({ available: true, runs: [] });
    tab('terminal').click();
    expect(log().querySelector('.workbench-terminal-empty')).not.toBeNull();
  });

  test('comes forward for a run the AI made, and goes with a chat whose app has no terminal', () => {
    view({ available: true, runs: [] });
    view({ available: true, runs: [RUN] }, { focus: { area: 'terminal', serial: 1 } });
    expect(inFront()).toBe('terminal');
    expect(log().textContent).toContain('a.txt');
    view({ available: false }, { chat: 'c_2' });
    expect(tab('terminal').hidden).toBe(true);
    expect(inFront()).toBe('files');
  });
});

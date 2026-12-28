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
  const RUN = { id: 'tr_1', tool: 'run_bash_command', command_lines: ['ls'], folder: 'chats/c/runs/1', output_lines: ['a.txt'], truncated: false };

  function view(terminal, extra = {}) {
    revision += 1;
    window.Workbench.onView(Object.assign({
      board: { board_id: 'b1', chat_id: extra.chat || 'c_1', revision: revision, items: [FILE] },
      approvals: { i_f: 'tok' }, assets: {}, selected: null, terminal: terminal
    }, extra));
  }

  const tab = (area) => document.getElementById(`workbench-tab-${area}`);
  const inFront = () => ['files', 'whiteboard', 'browser', 'terminal'].find((area) => tab(area).getAttribute('aria-selected') === 'true');
  const log = () => document.querySelector('#workbench-view > .workbench-terminal-wrap > .workbench-terminal');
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
            <button type="button" id="workbench-tab-terminal" role="tab" tabindex="-1">Terminal<span class="workbench-tab-mark" hidden></span></button>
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

  test('says so in an app without it, reached as any tab, and is not told as the tab in front', () => {
    view({ available: false });
    tab('files').focus();
    key('files', 'End');
    expect(inFront()).toBe('terminal');
    expect(log().textContent).toContain('This app does not run code');
    view({ available: false });
    expect(inFront()).toBe('terminal');
    expect(window.Workbench.attentionNow()).toBeNull();
    view({ available: true, runs: [] });
    expect(log().textContent).toBe('The code and commands the AI runs in this chat are shown here.');
    expect(window.Workbench.attentionNow()).toMatchObject({ area: 'terminal' });
  });

  test("shows the chat's runs as text, and the desk again when another tab comes forward", () => {
    const sneaky = Object.assign({}, RUN, { id: 'tr_2', command_lines: ['<b>x</b>'], output_lines: ['<img src=x onerror="window.hit=1">'] });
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

  test('drops its runs when the same chat is told its app has no terminal', () => {
    view({ available: true, runs: [RUN] });
    tab('terminal').click();
    view({ available: false });
    expect(log().querySelector('.workbench-terminal-run')).toBeNull();
    expect(log().textContent).toContain('This app does not run code');
  });

  test('shows code under its head, and a command or an install as its command line', () => {
    const code = Object.assign({}, RUN, { id: 'tr_2', tool: 'run_code', command: 'python', command_lines: undefined, code_lines: ['print(1)'],
                                          output_lines: ['1'], input_truncated: true });
    const install = Object.assign({}, RUN, { id: 'tr_3', tool: 'lib_installer', command_lines: ['pip install numpy'], folder: '', output_lines: ['ok'] });
    view({ available: true, runs: [code, install] });
    tab('terminal').click();
    const [first, second] = log().querySelectorAll('.workbench-terminal-run');
    expect(first.querySelector('.workbench-terminal-input').textContent).toBe('print(1)');
    expect(first.querySelector('.workbench-terminal-name').textContent).toBe('python');
    expect(second.querySelector('.workbench-terminal-name').textContent).toBe('bash');
    expect(first.querySelector('.workbench-terminal-note').textContent).toBe('What ran is shortened here.');
    expect(second.querySelector('.workbench-terminal-command').textContent).toBe('pip install numpy');
    expect(second.querySelector('.workbench-terminal-input')).toBeNull();
    expect(second.querySelector('.workbench-terminal-folder')).toBeNull();
  });

  test('shows the code as text for a program no language is named after, and where the highlighted lines do not match', () => {
    const run = (command, id) => Object.assign({}, RUN, { id, tool: 'run_code', command, command_lines: undefined, code_lines: ['a <b>', 'c'], output_lines: [] });
    const kept = window.WorkbenchRender;
    const asked = [];
    window.WorkbenchRender = { highlightedLines: (_text, language) => { asked.push(language); return ['<i>one line</i>']; } };
    try {
      view({ available: true, runs: [run('constructor', 'tr_8'), run('toString', 'tr_9')] });
      tab('terminal').click();
      const drawn = Array.from(log().querySelectorAll('.workbench-terminal-line')).map((el) => el.innerHTML);
      expect(drawn).toEqual(['a &lt;b&gt;', 'c', 'a &lt;b&gt;', 'c']);
      expect(new Set(asked)).toEqual(new Set(['constructor', 'tostring']));
    } finally {
      window.WorkbenchRender = kept;
    }
  });

  test('highlights code in the language of its program and a command as shell, each line on its own, and leaves output as it is', () => {
    window.hljs = require(js('../vendor/js/highlight.min.js'));
    require(js('monadic/workbench-render.js'));
    const source = ['text = """<b>', 'two"""', '', 'print(text)'];
    const code = Object.assign({}, RUN, { id: 'tr_2', tool: 'run_code', command: 'python3', command_lines: undefined, code_lines: source, output_lines: ['print(1)'] });
    const other = Object.assign({}, code, { id: 'tr_3', command: 'unknown-program' });
    const command = Object.assign({}, RUN, { id: 'tr_4', command_lines: ['echo "<b>" # said'], output_lines: [] });
    view({ available: true, runs: [code, other, command] });
    tab('terminal').click();
    const [first, second, third] = log().querySelectorAll('.workbench-terminal-run');
    const shown = (run) => Array.from(run.querySelectorAll('.workbench-terminal-input > .workbench-terminal-line'));
    expect(shown(first).map((l) => l.textContent)).toEqual(source);
    expect(shown(first)[0].querySelector('.hljs-string')).not.toBeNull();
    expect(shown(first)[1].querySelector('.hljs-string')).not.toBeNull();
    expect(shown(second).map((l) => l.textContent)).toEqual(source);
    expect(second.querySelector('[class^="hljs"]')).toBeNull();
    expect(first.querySelector('.workbench-terminal-output [class^="hljs"]')).toBeNull();
    expect(third.querySelector('.workbench-terminal-command').textContent).toBe('echo "<b>" # said');
    expect(third.querySelector('.hljs-comment')).not.toBeNull();
    expect(third.querySelector('.workbench-terminal-output')).toBeNull();
    expect(log().querySelector('b')).toBeNull();
    delete window.hljs;
    delete window.WorkbenchRender;
  });

  test('warns only for a recorded apt install, without guessing from the command', () => {
    const install = { ...RUN, tool: 'lib_installer', command_lines: ['apt-get install -y demo'] };
    view({ available: true, runs: [install, { ...install, id: 'tr_2', packager: 'apt' }] });
    tab('terminal').click();
    const [old, current] = log().querySelectorAll('.workbench-terminal-run');
    expect(old.textContent).not.toContain('other chats');
    expect(current.textContent).toContain('other chats');
    expect(current.textContent).toContain('remain after you delete');
  });

  test('shows the runs of the newest reply that ran something, and leaves out those of earlier replies', () => {
    const run = (id, earlier) => Object.assign({}, RUN, { id, output_lines: [`out ${id}`] }, earlier ? { earlier: true } : {});
    const shown = () => Array.from(log().querySelectorAll('.workbench-terminal-run')).map((node) => node.dataset.run);
    view({ available: true, runs: [run('tr_1'), run('tr_2')] });
    tab('terminal').click();
    expect(shown()).toEqual(['tr_1', 'tr_2']);
    view({ available: true, runs: [run('tr_1', true), run('tr_2', true), run('tr_3')] });
    expect(shown()).toEqual(['tr_3']);
    // That reply deleted, the one before shows again.
    view({ available: true, runs: [run('tr_1'), run('tr_2')] });
    expect(shown()).toEqual(['tr_1', 'tr_2']);
  });

  test('says its lines can be selected, once there are some, until the user has selected text', () => {
    window.localStorage.clear();
    require(js('monadic/workbench-pointer.js'));
    const hint = () => document.querySelector('.workbench-terminal-bar .workbench-select-hint');
    view({ available: true, runs: [] });
    tab('terminal').click();
    expect(hint()).toBeNull();
    view({ available: true, runs: [RUN] });
    expect(hint()).not.toBeNull();
    window.WorkbenchPointer.selected();
    expect(hint()).toBeNull();
    view({ available: true, runs: [Object.assign({}, RUN, { id: 'tr_2' })] });
    expect(hint()).toBeNull();
    window.localStorage.clear();
  });

  test('says what it is for while the chat has no run', () => {
    view({ available: true, runs: [] });
    tab('terminal').click();
    expect(log().querySelector('.workbench-terminal-empty')).not.toBeNull();
  });

  it('knows which replies keep runs, earlier ones too', () => {
    const run = { tool: 'run_code', code_lines: ['1'], output_lines: ['1'] };
    window.WorkbenchTerminal.set({ available: true, runs: [{ ...run, id: 'tr_1', mid: 'a1', earlier: true }, { ...run, id: 'tr_2', mid: 'a2' }] });
    expect(['a1', 'a2', 'a3'].map((mid) => window.WorkbenchTerminal.ranIn(mid))).toEqual([true, true, false]);
    window.WorkbenchTerminal.set({ available: false });
    expect(window.WorkbenchTerminal.ranIn('a2')).toBe(false);
  });

  describe('marking lines', () => {
    const CODE = { id: 'tr_c', tool: 'run_code', command: 'python', folder: 'f', code_lines: ['a = 1', 'b = 2', 'print(a + b)'],
                   output_lines: ['3', '', 'done'] };
    const line = (part, n, run = 'tr_c') => log().querySelector(`.workbench-terminal-line[data-run="${run}"][data-part="${part}"][data-line="${n}"]`);
    const bar = () => document.querySelector('#workbench-view .workbench-terminal-bar');

    function select(from, fromOffset, to, toOffset) {
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.setBaseAndExtent(from, fromOffset, to, toOffset);
      log().dispatchEvent(new MouseEvent('mouseup', { bubbles: true }));
    }

    function shown(runs = [CODE]) {
      view({ available: true, runs: runs });
      tab('terminal').click();
    }

    test('marks the lines selected, by their numbers, holds the log, and goes with the next message', () => {
      shown();
      select(line('output', 1).firstChild, 0, line('output', 3).firstChild, 2);
      expect(window.WorkbenchTerminal.held()).toEqual({ run: 'tr_c', part: 'output', first: 1, last: 3 });
      expect(log().classList.contains('workbench-terminal-held')).toBe(true);
      expect(line('output', 2).classList.contains('workbench-line-held')).toBe(true);
      expect(line('code', 3).classList.contains('workbench-line-held')).toBe(false);
      expect(bar().textContent).toContain('Marked: lines 1–3 of the output');

      const offered = window.Workbench.selectionNow();
      expect(offered.data).toEqual({ kind: 'terminal', run: 'tr_c', part: 'output', first: 1, last: 3 });
      offered.sent();
      expect(window.WorkbenchTerminal.held()).toBeNull();
      expect(log().classList.contains('workbench-terminal-held')).toBe(false);
      expect(line('output', 2).classList.contains('workbench-line-held')).toBe(false);
    });

    test('keeps a mark within the part it began in, and leaves out a line the selection only reaches', () => {
      shown();
      select(line('code', 2).firstChild, 1, line('output', 2), 0);
      expect(window.WorkbenchTerminal.held()).toMatchObject({ part: 'code', first: 2, last: 3 });
      select(line('code', 1).firstChild, 0, line('code', 3).firstChild, 0);
      expect(window.WorkbenchTerminal.held()).toMatchObject({ part: 'code', first: 1, last: 2 });
      select(line('output', 3).firstChild, 1, line('code', 2).firstChild, 0);
      expect(window.WorkbenchTerminal.held()).toMatchObject({ part: 'output', first: 1, last: 3 });
    });

    test('does not draw the log again while it is held, counts the runs that came, and draws them once the mark is off', () => {
      shown();
      select(line('output', 1).firstChild, 0, line('output', 1).firstChild, 1);
      const held = line('output', 1);
      view({ available: true, runs: [CODE, RUN] });
      expect(line('output', 1)).toBe(held);
      expect(log().querySelector('[data-run="tr_1"]')).toBeNull();
      expect(bar().textContent).toContain('1 new runs');

      bar().querySelector('.workbench-selection-aside').click();
      expect(window.WorkbenchTerminal.held()).toBeNull();
      expect(log().querySelector('[data-run="tr_1"]')).not.toBeNull();
      expect(bar().textContent).not.toContain('new runs');
    });

    test('keeps the lines marked when a later reply runs something, until the mark is off', () => {
      const before = Object.assign({}, RUN, { id: 'tr_0', earlier: true });
      shown([before, CODE]);
      select(line('output', 1).firstChild, 0, line('output', 1).firstChild, 1);
      view({ available: true, runs: [before, Object.assign({ earlier: true }, CODE), RUN] });
      expect(window.WorkbenchTerminal.held()).toMatchObject({ run: 'tr_c', first: 1 });
      expect(line('output', 1)).not.toBeNull();
      expect(bar().textContent).toContain('1 new runs');

      bar().querySelector('.workbench-selection-aside').click();
      expect(line('output', 1)).toBeNull();
      expect(log().querySelector('[data-run="tr_1"]')).not.toBeNull();
    });

    test('counts every run that came while the lines are marked, whichever reply made it', () => {
      const run = (id, earlier) => Object.assign({}, RUN, { id }, earlier ? { earlier: true } : {});
      const old = run('tr_0', true);
      const code = Object.assign({ earlier: true }, CODE);
      shown([old, CODE]);
      select(line('output', 1).firstChild, 0, line('output', 1).firstChild, 1);
      view({ available: true, runs: [old, code, run('tr_1'), run('tr_2')] });
      expect(bar().textContent).toContain('2 new runs');
      // Marking other lines meanwhile keeps the count.
      select(line('output', 3).firstChild, 0, line('output', 3).firstChild, 1);
      view({ available: true, runs: [old, code, run('tr_1', true), run('tr_2', true), run('tr_3')] });
      expect(bar().textContent).toContain('3 new runs');

      bar().querySelector('.workbench-selection-aside').click();
      expect(Array.from(log().querySelectorAll('.workbench-terminal-run')).map((node) => node.dataset.run)).toEqual(['tr_3']);
    });

    test('keeps the tab in front while lines are marked', () => {
      shown();
      select(line('output', 1).firstChild, 0, line('output', 1).firstChild, 1);
      tab('files').click();
      expect(inFront()).toBe('terminal');
      window.WorkbenchTerminal.sent();
      tab('files').click();
      expect(inFront()).toBe('files');
    });

    test('expires a missing mark as soon as the view changes', () => {
      shown();
      select(line('output', 1).firstChild, 0, line('output', 1).firstChild, 1);
      expect(window.WorkbenchTerminal.held()).not.toBeNull();
      window.WorkbenchTerminal.set({ available: true, runs: [RUN] });
      expect(window.WorkbenchTerminal.held()).toBeNull();
      expect(log().querySelector('[data-run="tr_c"]')).toBeNull();
      expect(window.WorkbenchTerminal.expired()).toBe(true);
      expect(window.WorkbenchTerminal.expired()).toBe(false);
    });

    test('drops the terminal and marks when the chat hides words without waiting for a view', () => {
      shown();
      select(line('output', 1).firstChild, 0, line('output', 1).firstChild, 1);
      expect(window.WorkbenchTerminal.held()).not.toBeNull();
      document.body.classList.add('chat-tainted');
      try {
        document.dispatchEvent(new CustomEvent('wordtable:changed'));
        expect(window.WorkbenchTerminal.held()).toBeNull();
        expect(log()).toBeNull();
        view({ available: true, runs: [RUN] });
        expect(window.WorkbenchTerminal.available()).toBe(false);
        view({ available: true, runs: [RUN] }, { chat: 'c_2' });
        expect(window.WorkbenchTerminal.available()).toBe(true);
      } finally {
        document.body.classList.remove('chat-tainted');
      }
    });

    test('stops a message whose marked run is no longer kept, and says so', () => {
      shown();
      select(line('output', 1).firstChild, 0, line('output', 1).firstChild, 1);
      view({ available: true, runs: [RUN] });
      expect(window.Workbench.markGone()).toBe(true);
      expect(window.WorkbenchTerminal.held()).toBeNull();
      expect(bar().textContent).toContain('The marked lines are no longer kept');
      expect(window.Workbench.markGone()).toBe(false);
      expect(window.Workbench.selectionNow()).toBeNull();
    });

    test("answers a look with the mark's numbers only, or that the terminal is not in front", () => {
      shown();
      select(line('code', 1).firstChild, 0, line('code', 2).firstChild, 1);
      window.Workbench.onCapture({ id: 'cap', item_id: 'terminal', version: '', wants: ['terminal'] });
      expect(JSON.parse(global.fetch.mock.calls[0][1].body)).toEqual({ run: 'tr_c', part: 'code', first: 1, last: 2 });
      window.WorkbenchTerminal.sent();
      window.Workbench.onCapture({ id: 'cap2', item_id: 'terminal', version: '', wants: ['terminal'] });
      expect(JSON.parse(global.fetch.mock.calls[1][1].body)).toEqual({ note: 'no_mark' });
      tab('files').click();
      window.Workbench.onCapture({ id: 'cap3', item_id: 'terminal', version: '', wants: ['terminal'] });
      expect(JSON.parse(global.fetch.mock.calls[2][1].body)).toEqual({ note: 'not_shown' });
    });

    test('marks the same lines whichever way they were selected', () => {
      shown();
      select(line('code', 1).firstChild, 2, line('code', 3).firstChild, 0);
      const forward = window.WorkbenchTerminal.held();
      select(line('code', 3).firstChild, 0, line('code', 1).firstChild, 2);
      expect(window.WorkbenchTerminal.held()).toEqual(forward);
      expect(forward).toMatchObject({ part: 'code', first: 1, last: 2 });
    });

    test('keeps a selection that ends outside the lines within its part, and takes one ended outside the log', () => {
      shown([CODE, RUN]);
      const head = log().querySelector('[data-run="tr_1"] .workbench-terminal-head');
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.setBaseAndExtent(line('output', 1).firstChild, 0, head, 0);
      document.body.dispatchEvent(new MouseEvent('mouseup', { bubbles: true }));
      expect(window.WorkbenchTerminal.held()).toMatchObject({ run: 'tr_c', part: 'output', first: 1, last: 3 });
    });

    test("marks a command's lines as its own part", () => {
      const command = Object.assign({}, RUN, { id: 'tr_d', command_lines: ['cd a', 'ls'] });
      shown([command]);
      const at = (n) => log().querySelector(`[data-part="command"][data-line="${n}"]`).firstChild;
      select(at(2), 0, at(2), 2);
      expect(window.WorkbenchTerminal.held()).toEqual({ run: 'tr_d', part: 'command', first: 2, last: 2 });
      expect(document.querySelector('.workbench-selection-text').textContent).toBe('Marked: line 2 of the command');
      document.getElementById('discourse').innerHTML = '<div id="m1"><div class="card-text"></div></div>';
      window.Workbench.drawSelection('m1', { kind: 'terminal', run: 'tr_d', part: 'command', first: 1, last: 2 });
      expect(document.querySelector('#m1 .workbench-selection-note').textContent).toBe('Terminal: lines 1–2 of the command');
    });

    test('marks only the lines whose text was selected, when the selection ends or begins between lines', () => {
      shown();
      const part = line('code', 1).parentElement;
      select(line('code', 1).firstChild, 0, part, 1);
      expect(window.WorkbenchTerminal.held()).toMatchObject({ part: 'code', first: 1, last: 1 });
      select(part, 2, line('code', 1).firstChild, 0);
      expect(window.WorkbenchTerminal.held()).toMatchObject({ part: 'code', first: 1, last: 2 });
      select(part, 1, line('code', 3).firstChild, 0);
      expect(window.WorkbenchTerminal.held()).toMatchObject({ part: 'code', first: 2, last: 2 });
    });

    test('answers a look at the terminal in front, though the files tab keeps an attachment', () => {
      view({ available: true, runs: [CODE] });
      window.Workbench.showAttachment({ source: 'message', key: 'file:0:a.txt', kind: 'text', name: 'a.txt', data: 'a' });
      tab('terminal').click();
      select(line('output', 1).firstChild, 0, line('output', 1).firstChild, 1);
      window.Workbench.onCapture({ id: 'cap', item_id: 'terminal', version: '', wants: ['terminal'] });
      expect(JSON.parse(global.fetch.mock.calls[0][1].body)).toMatchObject({ part: 'output', first: 1, last: 1 });
    });

    test('tells the server the terminal is in front on the first view of a connection', () => {
      shown();
      global.safeWsSend.mockClear();
      view({ available: true, runs: [CODE, RUN] }, { initial: true });
      expect(global.safeWsSend).toHaveBeenCalledWith(expect.objectContaining({ message: 'WORKBENCH_SELECT', area: 'terminal' }),
        expect.anything());
    });

    test('names a single marked line as one line', () => {
      shown();
      select(line('code', 2).firstChild, 0, line('code', 2).firstChild, 1);
      expect(bar().textContent).toContain('Marked: line 2 of the code');
    });

    test('goes with the message, or stops it, while the pane is closed', () => {
      shown();
      select(line('output', 1).firstChild, 0, line('output', 1).firstChild, 1);
      window.LayoutController.selectedPane = () => 'menu';
      expect(window.Workbench.selectionNow().data).toMatchObject({ kind: 'terminal', first: 1, last: 1 });
      view({ available: true, runs: [RUN] });
      expect(window.Workbench.markGone()).toBe(true);
      window.Workbench.onCapture({ id: 'cap', item_id: 'terminal', version: '', wants: ['terminal'] });
      expect(JSON.parse(global.fetch.mock.calls[0][1].body)).toEqual({ note: 'not_shown' });
    });

    test('shows on a message the lines it pointed at, without them', () => {
      document.getElementById('discourse').innerHTML = '<div id="m1"><div class="card-text">What is this?</div></div>';
      window.Workbench.drawSelection('m1', { kind: 'terminal', run: 'tr_c', part: 'output', first: 4, last: 8 });
      expect(document.querySelector('#m1 .workbench-selection-note').textContent).toBe('Terminal: lines 4–8 of the output');
    });
  });

  test('comes forward for a run the AI made, and goes with a chat whose app has no terminal', () => {
    view({ available: true, runs: [] });
    view({ available: true, runs: [RUN] }, { focus: { area: 'terminal', serial: 1 } });
    expect(inFront()).toBe('terminal');
    expect(log().textContent).toContain('a.txt');
    view({ available: false }, { chat: 'c_2' });
    expect(inFront()).toBe('files');
  });

  describe('a new run while another pane is shown', () => {
    const RUN2 = Object.assign({}, RUN, { id: 'tr_2', asked: true });
    const RUN3 = Object.assign({}, RUN, { id: 'tr_3', asked: true });
    const marked = (area) => !tab(area).querySelector('.workbench-tab-mark').hidden;

    beforeEach(() => {
      window.LayoutController.selectedPane = () => 'menu';
      view({ available: true, runs: [RUN] }, { initial: true });
    });

    test('brings the work screen and the terminal forward, once for each new run this page asked for', () => {
      expect(window.LayoutController.setPane).not.toHaveBeenCalled();
      view({ available: true, runs: [RUN, RUN2] });
      expect(window.LayoutController.setPane).toHaveBeenCalledWith('work');
      expect(inFront()).toBe('terminal');
      window.LayoutController.setPane.mockClear();
      view({ available: true, runs: [RUN, RUN2] });
      expect(window.LayoutController.setPane).not.toHaveBeenCalled();
    });

    test('stays for a new run of an earlier reply, which the terminal does not show', () => {
      view({ available: true, runs: [RUN, Object.assign({ earlier: true }, RUN2)] });
      expect(window.LayoutController.setPane).not.toHaveBeenCalled();
      expect(inFront()).toBe('files');
      expect(marked('terminal')).toBe(false);
    });

    test("only shows another page's run in the terminal", () => {
      view({ available: true, runs: [RUN, Object.assign({}, RUN2, { asked: undefined })] });
      expect(window.LayoutController.setPane).not.toHaveBeenCalled();
      expect(inFront()).toBe('files');
    });

    test('leaves the pane while the user is typing, and marks the tab', () => {
      const box = document.getElementById('message');
      box.value = 'half a sentence';
      box.focus();
      view({ available: true, runs: [RUN, RUN2] });
      expect(window.LayoutController.setPane).not.toHaveBeenCalled();
      expect(inFront()).toBe('files');
      expect(marked('terminal')).toBe(true);
      // The focus the same work gives later keeps to the same rule.
      view({ available: true, runs: [RUN, RUN2] }, { focus: { area: 'terminal', serial: 1 } });
      box.value = '';
      expect(window.LayoutController.setPane).not.toHaveBeenCalled();
      expect(inFront()).toBe('files');
    });

    test('leaves the pane when the user moved to another tab since sending', () => {
      window.Workbench.attentionNow();
      tab('browser').click();
      view({ available: true, runs: [RUN, RUN2] });
      expect(window.LayoutController.setPane).not.toHaveBeenCalled();
      expect(inFront()).toBe('browser');
      expect(marked('terminal')).toBe(true);
    });

    test("comes forward when the message was sent with an earlier turn's desk shown, which goes back to now", () => {
      window.Workbench.showTurn('m_1', '1');
      window.LayoutController.setPane.mockClear();
      expect(window.Workbench.turnShown()).toBe('m_1');
      window.Workbench.attentionNow();
      expect(window.Workbench.turnShown()).toBeNull();
      view({ available: true, runs: [RUN, RUN2] });
      expect(window.LayoutController.setPane).toHaveBeenCalledWith('work');
      expect(inFront()).toBe('terminal');
    });

    test("leaves an earlier turn's desk opened after sending, and marks the tab", () => {
      window.Workbench.attentionNow();
      window.Workbench.showTurn('m_1', '1');
      view({ available: true, runs: [RUN, RUN2] });
      expect(window.Workbench.turnShown()).toBe('m_1');
      expect(inFront()).not.toBe('terminal');
      expect(marked('terminal')).toBe(true);
    });

    test('in a voice turn, judges a move from the tab in front as the user began to speak', () => {
      tab('browser').click();
      view({ available: true, runs: [RUN, Object.assign({}, RUN2, { voice: true, since: 'browser' })] });
      expect(inFront()).toBe('terminal');
      tab('files').click();
      view({ available: true, runs: [RUN, RUN2, Object.assign({}, RUN3, { voice: true, since: 'whiteboard' })] });
      expect(inFront()).toBe('files');
    });

    test('takes the runs there as the terminal comes back as not new', () => {
      view({ available: false });
      view({ available: true, runs: [RUN, RUN2] });
      expect(window.LayoutController.setPane).not.toHaveBeenCalled();
      expect(inFront()).toBe('files');
    });

    test("leaves the pane for the runs of another chat's first view", () => {
      view({ available: true, runs: [RUN2] }, { chat: 'c_2' });
      expect(window.LayoutController.setPane).not.toHaveBeenCalledWith('work');
    });
  });
});

/**
 * The terminal tab of the work screen: each run of code or a command the AI
 * made in the chat (run_code, run_bash_command, lib_installer), oldest first, as the server
 * keeps them (Monadic::Workbench::Terminal). Only read: the user asks for a
 * run in the conversation. Every text is set as text, never as markup.
 *
 * WorkbenchTerminal.set(data): the view's terminal ({ available, runs }).
 * WorkbenchTerminal.available(): whether the chat's app has the terminal.
 * WorkbenchTerminal.render(box, t): shows the runs in box; the end stays in
 *   view while the user has not scrolled up from it.
 * WorkbenchTerminal.leave(box): another tab in front: the desk shows again.
 * WorkbenchTerminal.forget(): another chat, or a connection's first view.
 */
(function (window) {
  'use strict';

  let available = false;
  let runs = [];
  // What box shows now, to draw again only when the runs changed.
  let drawnKey = null;

  function element(tag, className, text) {
    const el = document.createElement(tag);
    if (className) el.className = className;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function set(data) {
    available = !!(data && data.available);
    runs = available && Array.isArray(data.runs) ? data.runs.filter((run) => run && typeof run === 'object') : [];
  }

  function keyOf() {
    return runs.map((run) => run.id).join(' ');
  }

  // Whether the user is at the end of box (or near it).
  function atEnd(box) {
    return box.scrollHeight - box.scrollTop - box.clientHeight < 8;
  }

  function runNode(run, t) {
    const node = element('section', 'workbench-terminal-run');
    node.dataset.run = String(run.id);
    const head = element('div', 'workbench-terminal-head');
    const code = run.tool === 'run_code';
    if (code) {
      head.appendChild(element('span', 'workbench-terminal-prompt', '>'));
      head.appendChild(element('span', 'workbench-terminal-command', run.command || t('ui.workbench.terminalCode', 'Code')));
    } else {
      head.appendChild(element('span', 'workbench-terminal-prompt', '$'));
      head.appendChild(element('span', 'workbench-terminal-command', run.input));
    }
    if (run.folder) head.appendChild(element('span', 'workbench-terminal-folder', run.folder));
    node.appendChild(head);
    if (code) node.appendChild(element('pre', 'workbench-terminal-input', run.input));
    node.appendChild(element('pre', 'workbench-terminal-output', run.output));
    if (run.input_truncated) node.appendChild(element('div', 'workbench-terminal-note', t('ui.workbench.terminalInputShortened', 'What ran is shortened here.')));
    if (run.truncated) node.appendChild(element('div', 'workbench-terminal-note', t('ui.workbench.terminalShortened', 'The output is shortened here.')));
    return node;
  }

  function render(box, t) {
    if (!box) return;
    const key = keyOf();
    // The desk stays in box, out of sight (CSS), while the terminal is shown.
    box.classList.add('workbench-view-terminal');
    const old = box.querySelector(':scope > .workbench-terminal');
    if (old && drawnKey === key) return;
    const follow = !old || atEnd(old);
    const top = old ? old.scrollTop : 0;
    const log = element('div', 'workbench-terminal');
    log.setAttribute('role', 'log');
    log.setAttribute('aria-label', t('ui.workbench.tabTerminal', 'Terminal'));
    log.tabIndex = 0;
    if (runs.length === 0) {
      log.appendChild(element('p', 'workbench-terminal-empty', t('ui.workbench.terminalEmpty', 'The code and commands the AI runs in this chat are shown here.')));
    } else {
      runs.forEach((run) => log.appendChild(runNode(run, t)));
    }
    if (old) old.replaceWith(log);
    else box.appendChild(log);
    drawnKey = key;
    log.scrollTop = follow ? log.scrollHeight : top;
  }

  function leave(box) {
    if (!box) return;
    box.classList.remove('workbench-view-terminal');
    const log = box.querySelector(':scope > .workbench-terminal');
    if (log) log.remove();
  }

  function forget() {
    available = false;
    runs = [];
    drawnKey = null;
  }

  const api = { set, available: () => available, render, leave, forget };
  window.WorkbenchTerminal = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(typeof window !== 'undefined' ? window : globalThis);

/**
 * The terminal tab of the work screen: each run of code or a command the AI
 * made in its newest reply that ran any (run_code, run_bash_command,
 * lib_installer), oldest first, as the server keeps them
 * (Monadic::Workbench::Terminal). The runs of earlier replies (earlier) are
 * read from their turns' cards. Only read: the user asks for a
 * run in the conversation. Each run is drawn as a notebook's cell is: what
 * ran, highlighted, and under it what it printed. Every text is set as
 * text; the markup of highlighted code is highlight.js's spans.
 *
 * The user marks lines of one part (the code or command, or the output) of one run to
 * point at them: the server sends each part as its lines, and the mark is
 * their numbers. While a mark is held the log does not scroll or change
 * (new runs are counted in the bar); it goes with the next message, or is
 * taken off with ×. In a Live Conversation it stays until taken off, for
 * the AI to read when it looks at the work screen.
 *
 * WorkbenchTerminal.set(data): the view's terminal ({ available, runs });
 *   returns the latest new run shown that this page asked for, or null.
 * WorkbenchTerminal.available(): whether the chat's app has the terminal.
 *   In an app without it, render says so.
 * WorkbenchTerminal.partName(part, t): the word for a part.
 * WorkbenchTerminal.render(box, t): shows the runs in box; the end stays
 *   in view while the user has not scrolled up from it.
 * WorkbenchTerminal.leave(box): another tab in front: the desk shows again.
 * WorkbenchTerminal.forget(): another chat, or a connection's first view.
 * WorkbenchTerminal.held(): the mark ({ run, part, first, last }), or null.
 * WorkbenchTerminal.sent(): the mark went with a message: it is taken off.
 * WorkbenchTerminal.expired(): whether the marked run is no longer kept
 *   (the mark is then taken off and the user told).
 * WorkbenchTerminal.onMarks(fn): fn is called when the mark changes.
 */
(function (window) {
  'use strict';

  const PARTS = ['code', 'command', 'output'];

  let available = false;
  // The server said that the chat's app has no terminal.
  let absent = false;
  let runs = [];
  // What box shows now, to draw again only when the runs changed.
  let drawnKey = null;
  // The ids of every run kept as the user began to mark lines.
  let keptIds = new Set();
  // The lines marked: { run, part, first, last }, or null.
  let mark = null;
  // The user is told the marked run is no longer kept.
  let gone = false;
  let expiredMark = false;
  // The last render's box and words, to draw again on a change.
  let last = null;
  let listener = null;
  // The mark just came off: the log is drawn again where it was, not at its end.
  let keepPlace = false;

  function element(tag, className, text) {
    const el = document.createElement(tag);
    if (className) el.className = className;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function lines(value) {
    return Array.isArray(value) ? value.filter((line) => typeof line === 'string') : [];
  }

  // Returns the latest run shown that this page asked for and is new since
  // the last view (null when none): runs already there as the terminal becomes
  // available again are not new.
  function set(data) {
    const before = new Set(runs.map((run) => String(run.id)));
    const was = available;
    available = !!(data && data.available);
    absent = !!data && data.available === false;
    runs = available && Array.isArray(data.runs) ? data.runs.filter((run) => run && typeof run === 'object') : [];
    if (!available) takeOff();
    if (mark && !runs.some((run) => String(run.id) === mark.run)) {
      mark = null;
      gone = true;
      expiredMark = true;
      changed();
    }
    if (!was) return null;
    const asked = newest().filter((run) => run.asked === true && !before.has(String(run.id)));
    return asked.length ? asked[asked.length - 1] : null;
  }

  // The runs the log shows: the newest reply's.
  function newest() {
    return runs.filter((run) => run.earlier !== true);
  }

  // Whether the reply mid keeps runs, shown now or earlier.
  function ranIn(mid) {
    return runs.some((run) => run.mid === mid);
  }

  function keyOf() {
    return absent ? 'absent' : newest().map((run) => run.id).join(' ');
  }

  // Whether the user is at the end of box (or near it).
  function atEnd(box) {
    return box.scrollHeight - box.scrollTop - box.clientHeight < 8;
  }

  // Programs whose language has another name.
  const LANGUAGES = new Map([['node', 'javascript'], ['rscript', 'r']]);

  // The language what ran is written in: a program's name without its
  // version (python3), as highlight.js knows it.
  function languageOf(run) {
    if (run.tool !== 'run_code') return 'bash';
    const name = String(run.command || '').trim().split(/\s+/)[0].split('/').pop().toLowerCase().replace(/[\d.]+$/, '');
    return LANGUAGES.get(name) || name;
  }

  // The HTML of each of the lines highlighted as language, or null.
  function highlighted(texts, language) {
    const render = window.WorkbenchRender;
    const html = render && typeof render.highlightedLines === 'function' ? render.highlightedLines(texts.join('\n'), language) : null;
    return html && html.length === texts.length ? html : null;
  }

  function partNode(run, part, className) {
    const node = element('div', className);
    node.dataset.part = part;
    const texts = lines(run[`${part}_lines`]);
    const html = part === 'output' ? null : highlighted(texts, languageOf(run));
    texts.forEach((text, i) => {
      const line = element('div', 'workbench-terminal-line', html ? null : text);
      if (html) line.innerHTML = html[i];
      line.dataset.run = String(run.id);
      line.dataset.part = part;
      line.dataset.line = String(i + 1);
      node.appendChild(line);
    });
    return node;
  }

  function runNode(run, t) {
    const node = element('section', 'workbench-terminal-run');
    node.dataset.run = String(run.id);
    const head = element('div', 'workbench-terminal-head');
    const code = run.tool === 'run_code';
    head.appendChild(element('span', 'workbench-terminal-name', code ? run.command || t('ui.workbench.terminalCode', 'Code') : 'bash'));
    if (run.folder) head.appendChild(element('span', 'workbench-terminal-folder', run.folder));
    node.appendChild(head);
    if (run.packager === 'apt') {
      node.appendChild(element('p', 'workbench-terminal-note', t('ui.aptShared', 'Packages installed with apt affect other chats in this Python container and remain after you delete the chat.')));
    }
    node.appendChild(code ? partNode(run, 'code', 'workbench-terminal-input') : partNode(run, 'command', 'workbench-terminal-command'));
    if (lines(run.output_lines).length > 0) node.appendChild(partNode(run, 'output', 'workbench-terminal-output'));
    if (run.input_truncated) node.appendChild(element('div', 'workbench-terminal-note', t('ui.workbench.terminalInputShortened', 'What ran is shortened here.')));
    if (run.truncated) node.appendChild(element('div', 'workbench-terminal-note', t('ui.workbench.terminalShortened', 'The output is shortened here.')));
    return node;
  }

  // The marked lines shown as such in log.
  function showMark(log) {
    log.querySelectorAll('.workbench-terminal-line').forEach((line) => {
      const n = Number(line.dataset.line);
      line.classList.toggle('workbench-line-held', !!mark && line.dataset.run === mark.run &&
        line.dataset.part === mark.part && n >= mark.first && n <= mark.last);
    });
  }

  // The first line in view in log, and how far below the log's top it is.
  function lineInView(log) {
    const top = log.getBoundingClientRect().top;
    const line = Array.from(log.querySelectorAll('.workbench-terminal-line'))
      .find((el) => el.getBoundingClientRect().bottom > top);
    return line ? { run: line.dataset.run, part: line.dataset.part, line: line.dataset.line,
                    below: line.getBoundingClientRect().top - top } : null;
  }

  function findLine(log, at) {
    return Array.from(log.querySelectorAll('.workbench-terminal-line'))
      .find((el) => el.dataset.run === at.run && el.dataset.part === at.part && el.dataset.line === at.line) || null;
  }

  // How many runs came since the user began to mark lines.
  function newRuns() {
    return runs.filter((run) => !keptIds.has(String(run.id))).length;
  }

  function partName(part, t) {
    if (part === 'code') return t('ui.workbench.terminalPartCode', 'code');
    if (part === 'command') return t('ui.workbench.terminalPartCommand', 'command');
    return t('ui.workbench.terminalPartOutput', 'output');
  }

  // The bar above the log: the tab's name, and the mark, with × to take it
  // off, how many runs came while it held the log, or that the marked run
  // is gone.
  function drawBar(bar, t) {
    bar.replaceChildren(element('span', 'workbench-terminal-title', t('ui.workbench.tabTerminal', 'Terminal')));
    if (gone) {
      bar.appendChild(element('span', 'workbench-terminal-gone', t('ui.workbench.terminalMarkGone', 'The marked lines are no longer kept. Mark them again.')));
      return;
    }
    if (!mark) {
      const hint = newest().length > 0 && window.WorkbenchPointer ? window.WorkbenchPointer.selectHint() : null;
      if (hint) bar.appendChild(hint);
      return;
    }
    const chip = element('span', 'workbench-selection-chip');
    chip.appendChild(element('i', 'fa-solid fa-i-cursor'));
    const part = partName(mark.part, t);
    // It says which lines are marked; they go with the message the user
    // sends from the conversation, or are read in a live conversation.
    const words = mark.first === mark.last
      ? t('ui.workbench.terminalMarkedLine', 'Marked: line {first} of the {part}')
      : t('ui.workbench.terminalMarkedLines', 'Marked: lines {first}–{last} of the {part}');
    chip.appendChild(element('span', 'workbench-selection-text', words.replace('{first}', String(mark.first))
      .replace('{last}', String(mark.last)).replace('{part}', part)));
    const aside = element('button', 'btn btn-sm btn-icon workbench-selection-aside');
    aside.type = 'button';
    aside.innerHTML = '<i class="fa-solid fa-xmark" aria-hidden="true"></i>';
    const label = t('ui.workbench.clearMark', 'Take the mark off');
    aside.setAttribute('aria-label', label);
    aside.title = label;
    aside.addEventListener('click', () => takeOff());
    chip.appendChild(aside);
    bar.appendChild(chip);
    const count = newRuns();
    if (count > 0) {
      bar.appendChild(element('span', 'workbench-terminal-new', t('ui.workbench.terminalNewRuns', '{n} new runs').replace('{n}', String(count))));
    }
  }

  // A past desk has no selection and leaves the current log alone.
  function renderPast(box, data, t) {
    const log = element('div', 'workbench-terminal rounded shaded-panel');
    if (data.omitted > 0) {
      const note = t('ui.workbench.terminalOmitted', 'Older runs omitted: {n}').replace('{n}', String(data.omitted));
      log.appendChild(element('div', 'workbench-terminal-note', note));
    }
    (data.runs || []).forEach((run) => log.appendChild(runNode(run, t)));
    if (!log.childElementCount) log.appendChild(element('p', 'workbench-terminal-note workbench-terminal-empty', t('ui.workbench.turnEmptyTab', 'Nothing was in this tab.')));
    box.appendChild(log);
  }

  function drawLog(log, t) {
    log.replaceChildren();
    const shown = newest();
    if (shown.length === 0) {
      const empty = element('div', 'workbench-place-none workbench-terminal-empty');
      const icon = element('i', 'fa-solid fa-terminal');
      icon.setAttribute('aria-hidden', 'true');
      empty.append(icon, element('span', null, absent
        ? t('ui.workbench.terminalAbsent', 'This app does not run code. In an app that does, such as Code Interpreter, the code and commands the AI runs are shown here.')
        : t('ui.workbench.terminalEmpty', 'The code and commands the AI runs in this chat are shown here.')));
      log.appendChild(empty);
    } else {
      shown.forEach((run) => log.appendChild(runNode(run, t)));
    }
    drawnKey = keyOf();
  }

  function render(box, t) {
    if (!box) return;
    last = { box: box, t: t };
    // The desk stays in box, out of sight (CSS), while the terminal is shown.
    box.classList.add('workbench-view-terminal');
    let wrap = box.querySelector(':scope > .workbench-terminal-wrap');
    let log = wrap ? wrap.querySelector(':scope > .workbench-terminal') : null;
    if (!wrap) {
      wrap = element('div', 'workbench-terminal-wrap rounded shaded-panel');
      const bar = element('div', 'workbench-terminal-bar');
      log = element('div', 'workbench-terminal');
      log.setAttribute('role', 'log');
      log.setAttribute('aria-label', t('ui.workbench.tabTerminal', 'Terminal'));
      log.tabIndex = 0;
      wrap.append(bar, log);
      box.appendChild(wrap);
      drawnKey = null;
    }
    const bar = wrap.querySelector(':scope > .workbench-terminal-bar');
    // A mark holds the log as it is: the runs that came are counted.
    log.classList.toggle('workbench-terminal-held', !!mark);
    if (!mark && drawnKey !== keyOf()) {
      const fresh = drawnKey === null;
      const follow = fresh || (!keepPlace && atEnd(log));
      const at = follow ? null : lineInView(log);
      const top = log.scrollTop;
      drawLog(log, t);
      if (follow) {
        log.scrollTop = log.scrollHeight;
      } else {
        // The line that was at the top stays there; one pushed out leaves
        // the oldest run kept at the top.
        const line = at ? findLine(log, at) : null;
        log.scrollTop = line || !at ? top : 0;
        if (line) log.scrollTop += line.getBoundingClientRect().top - log.getBoundingClientRect().top - at.below;
      }
    }
    keepPlace = false;
    showMark(log);
    drawBar(bar, t);
  }

  function redraw() {
    if (last && last.box.isConnected && last.box.classList.contains('workbench-view-terminal')) {
      render(last.box, last.t);
    }
  }

  function changed() {
    redraw();
    if (typeof listener === 'function') listener();
  }

  // The part of log node is in, or null.
  function partOf(log, node) {
    const el = node && (node.nodeType === 1 ? node : node.parentElement);
    const part = el ? el.closest('.workbench-terminal-input, .workbench-terminal-command, .workbench-terminal-output') : null;
    return part && log.contains(part) ? part : null;
  }

  // Whether range covers some of line's text.
  function covers(range, line) {
    if (!range.intersectsNode(line)) return false;
    const within = line.ownerDocument.createRange();
    within.selectNodeContents(line);
    if (range.compareBoundaryPoints(Range.START_TO_START, within) > 0) within.setStart(range.startContainer, range.startOffset);
    if (range.compareBoundaryPoints(Range.END_TO_END, within) < 0) within.setEnd(range.endContainer, range.endOffset);
    return within.toString().length > 0;
  }

  // The lines the page's selection in log covers, as a mark: from the
  // first to the last line of the part the selection began in whose text
  // it covers, the same lines whichever way it was made. null when it did
  // not begin in a part of log, or covers no text of it.
  function markOf(log, selection) {
    if (!selection || selection.isCollapsed || !selection.rangeCount) return null;
    const part = partOf(log, selection.anchorNode);
    const own = part ? Array.from(part.children).filter((el) => el.classList.contains('workbench-terminal-line')) : [];
    if (own.length === 0 || !PARTS.includes(own[0].dataset.part)) return null;
    const range = selection.getRangeAt(0);
    const hit = own.map((line) => covers(range, line));
    const first = hit.indexOf(true);
    if (first < 0) return null;
    return { run: own[0].dataset.run, part: own[0].dataset.part, first: first + 1, last: hit.lastIndexOf(true) + 1 };
  }

  // The log the terminal shows now, or null.
  function shownLog() {
    if (!last || !last.box.isConnected || !last.box.classList.contains('workbench-view-terminal')) return null;
    return last.box.querySelector(':scope > .workbench-terminal-wrap > .workbench-terminal');
  }

  // The selection the user ended in log becomes the mark.
  function takeSelection(log) {
    const selection = typeof window.getSelection === 'function' ? window.getSelection() : null;
    const next = markOf(log, selection);
    if (!next) return;
    if (!mark) keptIds = new Set(runs.map((run) => String(run.id)));
    mark = next;
    if (window.WorkbenchPointer) window.WorkbenchPointer.selected();
    gone = false;
    expiredMark = false;
    if (typeof selection.removeAllRanges === 'function') selection.removeAllRanges();
    changed();
  }

  // The mark is taken off: the log scrolls again, from where it is.
  function takeOff() {
    if (!mark && !gone) return;
    mark = null;
    gone = false;
    expiredMark = false;
    keepPlace = true;
    changed();
  }

  function held() {
    return mark ? Object.assign({}, mark) : null;
  }

  function expired() {
    const wasExpired = expiredMark;
    expiredMark = false;
    return wasExpired;
  }

  function leave(box) {
    if (!box) return;
    box.classList.remove('workbench-view-terminal');
    const wrap = box.querySelector(':scope > .workbench-terminal-wrap');
    if (wrap) wrap.remove();
    drawnKey = null;
  }

  function forget() {
    if (last) leave(last.box);
    last = null;
    available = false;
    absent = false;
    runs = [];
    drawnKey = null;
    const had = !!mark || gone;
    mark = null;
    gone = false;
    expiredMark = false;
    if (had && typeof listener === 'function') listener();
  }

  // A selection that began in the log is taken when it ends, wherever the
  // pointer or the keys end it.
  if (typeof document !== 'undefined') {
    ['mouseup', 'keyup', 'touchend'].forEach((name) => document.addEventListener(name, () => {
      const log = shownLog();
      if (log) takeSelection(log);
    }));
  }

  const api = {
    set, available: () => available, ranIn, partName, render, renderPast, leave, forget, held, sent: takeOff, expired,
    onMarks: (fn) => { listener = fn; }
  };
  window.WorkbenchTerminal = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(typeof window !== 'undefined' ? window : globalThis);

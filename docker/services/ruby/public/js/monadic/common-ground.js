// What the user and the AI agreed on for the chat (lib/monadic/common_ground):
// the lines under the replies that changed it, and the list in the
// information pane. Both are drawn anew from the one list the server sends
// (common_ground), and every button goes with that list's version, so what
// is pressed is what is shown. The words are only ever written as text.
(function () {
  const TEXTS = {
    title: 'Common Ground', purpose: 'Purpose', wishes: 'Standing wishes', waiting: 'Keep using these?',
    own: 'Additional system prompt (your own)', empty: 'Nothing yet. Tell the AI in the chat how you want it to answer from now on.',
    note: 'Used in this chat only. What you ask for at the time comes first. To change it, tell the AI in the chat.',
    kept: 'From now on:', keptPurpose: 'Purpose of this chat:', stopped: 'No longer:',
    askAdd: 'Keep this for the rest of the chat?', askInstead: 'Keep it like this instead?', askReplace: 'Replace it with this?', askTake: 'Stop using this?',
    undo: 'Undo', keep: 'Keep', dontKeep: 'Do not keep this', replace: 'Replace', takeAway: 'Remove', leave: 'Leave as it is', use: 'Use',
    edited: 'Not in use, as the message it is from was edited.',
    editedGone: 'Not in use, as the message it is from was edited. Tell the AI in the chat what you want to keep.',
    fromFile: 'Not in use, as it was read from a file.', leftOut: 'Not given to the AI now, as it holds only part of a word you hide.', full: 'No more can be kept: remove one first.',
    changed: 'It had changed meanwhile. Check what is shown now.', busy: 'Wait until the AI has replied.',
    elsewhere: 'It could not be saved, as this chat was opened in another window or deleted. See it in the history.',
    unsaved: 'It is changed here, but could not be saved in the history.',
    failed: 'It could not be changed. Try again.', jump: 'Go to the message'
  };
  // The list as the server last sent it, or null in an app without one.
  let current = null;
  let waitingFor = null;
  let requests = 0;

  function t(key) {
    return (typeof getTranslation === 'function') ? getTranslation('ui.commonGround.' + key, TEXTS[key]) : TEXTS[key];
  }

  function node(tag, className, text) {
    const made = document.createElement(tag);
    if (className) made.className = className;
    if (text !== undefined) made.textContent = text;
    return made;
  }

  function icon(name) {
    const drawn = node('i', 'fas ' + name);
    drawn.setAttribute('aria-hidden', 'true');
    return drawn;
  }

  function press(op, target) {
    if (typeof window.safeWsSend !== 'function') return;
    const request = 'ground-' + (++requests);
    const sending = window.safeWsSend({ message: 'COMMON_GROUND', op, target, version: current.version, request });
    if (sending && sending.sent === false) return say('failed');
    waitingFor = request;
    render();
  }

  function button(label, op, target, primary) {
    const made = node('button', 'btn btn-sm ' + (primary ? 'btn-primary' : 'btn-secondary'), label);
    made.type = 'button';
    made.disabled = !!waitingFor;
    $on(made, 'click', () => press(op, target));
    return made;
  }

  function choices(...buttons) {
    const row = node('div', 'offer-choices');
    row.append(...buttons);
    return row;
  }

  function quoted(text, gone) {
    return node(gone ? 'del' : 'span', gone ? 'common-ground-was' : 'common-ground-words', text);
  }

  // A line that says what is so now, with the words before it struck out.
  function line(label, text, was, undo) {
    const row = node('div', 'common-ground-line');
    const words = node('div', 'common-ground-what');
    words.append(node('span', '', label), ' ', quoted(text === undefined ? was : text, text === undefined));
    if (text !== undefined && was) words.append(node('br'), quoted(was, true));
    row.append(icon('fa-seedling'), words);
    if (undo) row.append(button(t('undo'), 'undo', undo));
    return row;
  }

  function madeLine(change) {
    const label = change.text === undefined ? 'stopped' : change.slot === 'purpose' ? 'keptPurpose' : 'kept';
    return line(t(label), change.text, change.was, change.cid);
  }

  function question(proposal) {
    const box = node('div', 'common-ground-ask');
    const { cid, text, was, stopped } = proposal;
    if (stopped) box.append(line(t('stopped'), undefined, was, proposal.undoable && cid));
    const takes = text === undefined;
    const replaces = !takes && was && !stopped;
    box.append(node('div', '', t(takes ? 'askTake' : stopped ? 'askInstead' : replaces ? 'askReplace' : 'askAdd')), quoted(takes ? was : text));
    if (replaces) box.append(quoted(was, true));
    const yes = button(t(takes ? 'takeAway' : replaces ? 'replace' : 'keep'), 'accept', cid, true);
    if (!proposal.acceptable) {
      yes.disabled = true;
      box.append(node('div', 'common-ground-note', t('full')));
    }
    box.append(choices(yes, button(t(takes || replaces ? 'leave' : 'dontKeep'), 'decline', cid)));
    return box;
  }

  function drawLines() {
    document.querySelectorAll('.common-ground-bar').forEach((bar) => bar.remove());
    if (!current) return;
    const add = (mid, part) => {
      const card = $id(String(mid));
      const body = card && card.querySelector('.card-body');
      if (!body) return;
      let bar = body.querySelector('.common-ground-bar');
      if (!bar) bar = body.appendChild(node('div', 'common-ground-bar'));
      bar.append(part);
    };
    current.made.forEach((change) => add(change.mid, madeLine(change)));
    current.proposals.forEach((proposal) => add(proposal.mid, question(proposal)));
  }

  function jump(mid) {
    const card = $id(String(mid));
    if (!card) return null;
    const turn = card.dataset.turn;
    const made = node('button', 'btn btn-sm btn-tool', turn ? 'T' + turn : '');
    if (!turn) made.append(icon('fa-arrow-up-right-from-square'));
    made.type = 'button';
    made.title = t('jump');
    made.setAttribute('aria-label', t('jump') + (turn ? ' T' + turn : ''));
    $on(made, 'click', () => card.scrollIntoView({ block: 'start', behavior: 'smooth' }));
    return made;
  }

  function item(entry) {
    const row = node('div', 'common-ground-item');
    const words = node('div', 'common-ground-what');
    if (entry.text !== undefined) words.append(quoted(entry.text));
    if (entry.left_out) words.append(node('div', 'common-ground-note', t('leftOut')));
    if (entry.status !== 'active') {
      words.append(node('div', 'common-ground-note', t(entry.status === 'file' ? 'fromFile' : entry.usable ? 'edited' : 'editedGone')));
      const buttons = [button(t('takeAway'), 'drop', entry.id)];
      if (entry.usable) buttons.unshift(button(t('use'), 'confirm', entry.id, true));
      words.append(choices(...buttons));
    }
    row.append(words);
    const to = jump(entry.mid);
    if (to) row.append(to);
    return row;
  }

  function drawList() {
    const panel = $id('common-ground-panel');
    const body = $id('common-ground-list');
    if (!panel || !body) return;
    $toggle(panel, !!current);
    body.replaceChildren();
    if (!current) return;
    const group = (title, rows) => {
      if (rows.length) body.append(node('h6', 'common-ground-group', title), ...rows);
    };
    const inUse = current.entries.filter((entry) => entry.status === 'active');
    group(t('purpose'), inUse.filter((entry) => entry.slot === 'purpose').map(item));
    group(t('wishes'), inUse.filter((entry) => entry.slot !== 'purpose').map(item));
    group(t('waiting'), current.entries.filter((entry) => entry.status !== 'active').map(item));
    if (!current.entries.length) body.append(node('div', 'common-ground-note', t('empty')));
    const written = $id('own-instructions');
    if (written && written.value.trim()) {
      const row = node('div', 'common-ground-item');
      row.append(node('div', 'common-ground-what common-ground-own', written.value));
      group(t('own'), [row]);
    }
    if (current.entries.length) body.append(node('div', 'common-ground-note', t('note')));
  }

  function render() {
    drawLines();
    drawList();
  }

  function say(key) {
    if (window.CardNotice) window.CardNotice.show(t(key));
  }

  // The server's list (null: the app keeps none).
  function show(content) {
    current = content || null;
    waitingFor = null;
    render();
  }

  function result(data) {
    if (data.request !== waitingFor) return;
    waitingFor = null;
    if (!data.ok) say(['changed', 'busy', 'full', 'elsewhere'].includes(data.reason) ? data.reason : 'failed');
    else if (data.reason === 'unsaved') say('unsaved');
    render();
  }

  if (typeof document !== 'undefined') {
    document.addEventListener('own-instructions-change', drawList);
  }
  if (typeof window !== 'undefined') window.CommonGround = { show, result, render };
})();

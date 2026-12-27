/**
 * The status bar at the foot of the page: what goes on now, how to stop it,
 * and what the user has to know.
 *
 * Whoever has something to say says it with its kind (setAlert); what the
 * bar shows is decided here alone, in this order:
 *
 *   1. that the page is connecting again, or is not connected
 *   2. the work under way: the text of #monadic-spinner while that is shown,
 *      else the last progress said, for as long as it can be cancelled
 *   3. the newest notice (a warning), kept until it is closed
 *   4. the last result
 *
 * A notice never takes the place of the work under way or of its Cancel
 * button: a button counts the notices not shown, and opens them.
 *
 * What stops the user, a lost connection or an error, is told in a panel
 * that rises from the bar (#status-alarm) and nowhere else in the page. The
 * page above gets shorter by the panel's height, so nothing is covered.
 */
(function () {
  'use strict';

  const MAX_NOTICES = 5;

  // What each kind of message is to the bar; any other kind is a result.
  const PLACES = { offline: 'connection', stopped: 'connection', progress: 'progress', warning: 'notice', danger: 'notice' };

  const SPOKEN_AFTER_MS = 400;

  let connection = null;
  let progress = null;
  let result = null;
  let notices = [];
  let errors = []; // { text, mid }: kept until closed
  let startedAt = null;
  let timer = null;
  let speaking = null;
  let detail = null; // 'text' or 'notices' while the panel is open

  function t(key, fallback) {
    return typeof getTranslation === 'function' ? getTranslation(key, fallback) : fallback;
  }

  function shown(el) {
    return !!el && window.getComputedStyle(el).display !== 'none';
  }

  function plain(html) {
    const box = document.createElement('template');
    box.innerHTML = html;
    return box.content.textContent.replace(/\s+/g, ' ').trim();
  }

  function say(html, kind) {
    const message = { html: String(html), kind };
    const place = PLACES[kind];
    if (place === 'connection') connection = message;
    else if (place === 'progress') {
      progress = message;
      result = null;
    } else if (place === 'notice') {
      // Said again, it is the newest and counts once.
      notices = notices.filter((n) => plain(n.html) !== plain(message.html));
      notices.push(message);
      notices = notices.slice(-MAX_NOTICES);
    } else result = message;
    render();
  }

  // An error, as text; mid is the message that failed by it, when known.
  // What the bar says of the work that ended by it no longer holds.
  function fail(text, mid) {
    const error = { text: String(text), mid: mid || null };
    errors = errors.filter((e) => e.text !== error.text || e.mid !== error.mid);
    errors.push(error);
    errors = errors.slice(-MAX_NOTICES);
    result = { html: `<i class='fas fa-circle-check'></i> ${t('ui.messages.connected', 'Connected')}`, kind: 'secondary' };
    render();
  }

  // Adds a line to the error of a message; false when it is not shown.
  function addToError(mid, text) {
    const error = errors.find((e) => e.mid && e.mid === mid);
    if (!error) return false;
    error.text += `\n${text}`;
    render();
    return true;
  }

  function clearErrors() {
    errors = [];
    render();
  }

  // The page can talk to the server again.
  function online() {
    connection = null;
    render();
  }

  function clear() {
    progress = null;
    result = null;
    notices = [];
    errors = [];
    detail = null;
    render();
  }

  function close(notice) {
    notices = notices.filter((n) => n !== notice);
    if (!notices.length) detail = null;
    render();
  }

  // A notice that no longer holds.
  function withdraw(html) {
    const kept = notices.filter((n) => plain(n.html) !== plain(html));
    if (kept.length === notices.length) return;
    notices = kept;
    if (!notices.length) detail = null;
    render();
  }

  // The panel says what happened to the connection; the bar, what goes on.
  function connectionState() {
    return connection.kind === 'offline'
      ? { html: `<i class='fa-solid fa-spinner fa-spin'></i> ${t('ui.statusBar.reconnecting', 'Connecting again')}`, kind: 'progress' }
      : { html: `<i class='fa-solid fa-plug-circle-xmark'></i> ${t('ui.statusBar.notConnected', 'Not connected')}`, kind: 'secondary' };
  }

  // What the bar shows, and as what.
  function current() {
    const spinner = $id('monadic-spinner');
    const spinning = shown(spinner);
    const stoppable = shown($id('cancel_query'));
    const busy = spinning || stoppable;
    if (connection) return { as: 'connection', message: connectionState(), busy, stoppable };
    if (spinning) return { as: 'spinner', busy, stoppable };
    if (busy && (progress || result)) return { as: 'progress', message: progress || result, busy, stoppable };
    if (notices.length) return { as: 'notice', message: notices[notices.length - 1], busy, stoppable };
    return { as: 'result', message: result || progress, busy, stoppable };
  }

  function clock(ms) {
    const seconds = Math.floor(ms / 1000);
    return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}`;
  }

  // The time counts from when the work could first be cancelled to its end,
  // over all the steps in between.
  function tick(stoppable) {
    const el = $id('status-elapsed');
    if (stoppable && startedAt === null) startedAt = Date.now();
    if (!stoppable) startedAt = null;
    if (stoppable && !timer) timer = setInterval(() => tick(shown($id('cancel_query'))), 1000);
    if (!stoppable && timer) {
      clearInterval(timer);
      timer = null;
    }
    if (el) el.textContent = startedAt === null ? '' : clock(Date.now() - startedAt);
  }

  // Read aloud by a screen reader once the text stands still.
  function speak(text) {
    clearTimeout(speaking);
    speaking = setTimeout(() => {
      const live = $id('status-live');
      if (live && live.textContent !== text) live.textContent = text;
    }, SPOKEN_AFTER_MS);
  }

  // What each line was last given. The browser writes the same markup back
  // another way, and a line put in anew starts its turning icon over.
  const given = new WeakMap();

  function put(line, message) {
    if (given.get(line) !== message.html || !line.innerHTML) line.innerHTML = message.html;
    given.set(line, message.html);
    // From here on the text is the bar's, not the page's first one.
    line.removeAttribute('data-i18n');
  }

  function cut(line) {
    return line.scrollWidth > line.clientWidth + 1;
  }

  function alarmItem(icon, heading, text, onClose) {
    const item = document.createElement('div');
    item.className = 'status-alarm-item';
    const mark = document.createElement('i');
    mark.className = `fa-solid ${icon}`;
    mark.setAttribute('aria-hidden', 'true');
    const body = document.createElement('div');
    const head = document.createElement('div');
    head.className = 'status-alarm-heading';
    head.textContent = heading;
    body.append(head);
    if (text) {
      const rest = document.createElement('div');
      rest.textContent = text;
      body.append(rest);
    }
    item.append(mark, body);
    if (onClose) item.append(closeButton(onClose));
    return item;
  }

  let alarmDrawn = '';

  function drawAlarm() {
    const panel = $id('status-alarm');
    if (!panel) return;
    const drawn = JSON.stringify([connection, errors, t('ui.statusBar.errorHeading', '')]);
    if (drawn !== alarmDrawn) {
      alarmDrawn = drawn;
      const items = [];
      if (connection) {
        items.push(alarmItem('fa-plug-circle-xmark', plain(connection.html),
          connection.kind === 'offline' ? t('ui.statusBar.draftKept', 'What you typed stays here. This notice goes away once the page is connected.') : ''));
      }
      errors.slice().reverse().forEach((error) => {
        items.push(alarmItem('fa-circle-exclamation', t('ui.statusBar.errorHeading', 'An error occurred'), error.text, () => {
          errors = errors.filter((e) => e !== error);
          render();
        }));
      });
      panel.replaceChildren(...items);
      panel.hidden = !items.length;
    }
    makeRoom(panel);
  }

  let room = 0;

  // The page above ends where the panel begins. A conversation shown to its
  // end is still shown to its end.
  function makeRoom(panel) {
    const height = panel.hidden ? 0 : panel.offsetHeight;
    if (height === room) return;
    room = height;
    const main = $id('main');
    const atEnd = main && main.scrollHeight - main.scrollTop - main.clientHeight <= 2;
    document.documentElement.style.setProperty('--status-alarm-height', `${height}px`);
    if (atEnd) main.scrollTop = main.scrollHeight;
    if (window.uiUtils && window.uiUtils.adjustScrollButtons) window.uiUtils.adjustScrollButtons();
  }

  function drawDetail(now) {
    const panel = $id('status-detail');
    const items = $id('status-detail-items');
    if (!panel || !items) return;
    const list = detail === 'notices' ? notices.slice().reverse()
      : detail === 'text' && now.message ? [now.message] : [];
    panel.hidden = !list.length;
    items.replaceChildren(...list.map((message) => {
      const item = document.createElement('div');
      item.className = 'status-detail-item';
      const text = document.createElement('div');
      text.innerHTML = message.html;
      item.append(text);
      if (detail === 'notices') item.append(closeButton(() => close(message)));
      return item;
    }));
  }

  function closeButton(onClose) {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'btn-close';
    button.setAttribute('aria-label', t('ui.wordTable.close', 'Close'));
    button.addEventListener('click', onClose);
    return button;
  }

  function render() {
    const bar = $id('status-bar');
    const line = $id('status-message');
    if (!line) return;
    const now = current();
    if (now.message) put(line, now.message);
    else if (now.as === 'result' && !line.hasAttribute('data-i18n')) put(line, { html: '', kind: 'secondary' });
    drawAlarm();
    tick(now.stoppable);
    if (!bar) return;

    bar.dataset.shows = now.as;
    bar.dataset.kind = now.as === 'spinner' ? 'progress' : (now.message ? now.message.kind : 'secondary');
    const waiting = notices.length - (now.as === 'notice' ? 1 : 0);
    const count = $id('status-notices');
    if (count) {
      count.hidden = waiting < 1;
      const text = t('ui.statusBar.notices', 'Notices: {n}').replace('{n}', String(notices.length));
      count.querySelector('span').textContent = text;
      count.setAttribute('aria-label', text);
      count.dataset.count = String(notices.length);
      count.setAttribute('aria-expanded', String(detail === 'notices'));
    }
    const closer = $id('status-close');
    if (closer) closer.hidden = now.as !== 'notice';
    const full = $id('status-full');
    if (full) {
      full.hidden = true;
      full.hidden = now.as === 'spinner' || !cut(line);
      if (full.hidden && detail === 'text') detail = null;
      full.setAttribute('aria-expanded', String(detail === 'text'));
    }
    drawDetail(now);
    speak(now.as === 'spinner' ? plain($id('monadic-spinner').innerHTML) : line.textContent.trim());
  }

  function toggleDetail(which) {
    detail = detail === which ? null : which;
    render();
  }

  function init() {
    if (!$id('status-bar')) return;
    $on($id('status-full'), 'click', () => toggleDetail('text'));
    $on($id('status-notices'), 'click', () => toggleDetail('notices'));
    $on($id('status-close'), 'click', () => { if (notices.length) close(notices[notices.length - 1]); });
    document.addEventListener('keydown', (e) => {
      if (e.key !== 'Escape' || !detail || e.defaultPrevented) return;
      const opener = $id(detail === 'text' ? 'status-full' : 'status-notices');
      detail = null;
      render();
      if (opener && !opener.hidden) opener.focus();
    });
    // The spinner and Cancel are shown and hidden where the work is done.
    const watch = new MutationObserver(render);
    const spinner = $id('monadic-spinner');
    if (spinner) watch.observe(spinner, { attributes: true, attributeFilter: ['style', 'class'], childList: true, characterData: true, subtree: true });
    if ($id('cancel_query')) watch.observe($id('cancel_query'), { attributes: true, attributeFilter: ['style'] });
    watch.observe(document.body, { attributes: true, attributeFilter: ['class'] });
    window.addEventListener('resize', render);
    if (document.fonts && document.fonts.ready) document.fonts.ready.then(render);
    render();
  }

  window.StatusBar = { say, fail, addToError, clearErrors, online, clear, withdraw, render };

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();

  if (typeof module !== 'undefined' && module.exports) module.exports = window.StatusBar;
})();

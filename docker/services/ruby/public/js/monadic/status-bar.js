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
 *   3. the newest notice (a warning or an error), kept until it is closed
 *   4. the last result
 *
 * A notice never takes the place of the work under way or of its Cancel
 * button: a button counts the notices not shown, and opens them.
 *
 * A lost connection and an error are told here and nowhere else in the page.
 */
(function () {
  'use strict';

  const MAX_NOTICES = 5;

  // What each kind of message is to the bar; any other kind is a result.
  const PLACES = { offline: 'connection', unreachable: 'connection', stopped: 'connection', progress: 'progress', warning: 'notice', danger: 'notice' };

  const SPOKEN_AFTER_MS = 400;

  let connection = null;
  let progress = null;
  let result = null;
  let notices = [];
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

  // html: markup of the page's own, never a text from outside it as it is.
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
      notices = newest([...notices, message]);
    } else result = message;
    render();
  }

  // An error is a notice of what failed: text, and the message (mid) that
  // failed by it, when known. It is text, whatever is in it.
  function errorNotice(text, mid) {
    const box = document.createElement('div');
    box.textContent = text;
    return {
      text, mid, kind: 'danger',
      html: `<i class='fa-solid fa-circle-exclamation' aria-hidden='true'></i> <b>${t('ui.statusBar.errorHeading', 'Error:')}</b> ${box.innerHTML}`
    };
  }

  function isError(notice) {
    return notice.text !== undefined;
  }

  // As many as are kept: the oldest warnings go before an error does.
  function newest(list) {
    const over = list.length - MAX_NOTICES;
    const warnings = list.filter((n) => !isError(n));
    const gone = new Set([...warnings, ...list.filter(isError)].slice(0, Math.max(over, 0)));
    return list.filter((n) => !gone.has(n));
  }

  // What the bar says of the work that ended by the error no longer holds.
  function fail(text, mid) {
    const error = errorNotice(String(text), mid || null);
    notices = notices.filter((n) => !isError(n) || n.text !== error.text || n.mid !== error.mid);
    notices = newest([...notices, error]);
    result = { html: `<i class='fas fa-circle-check'></i> ${t('ui.messages.connected', 'Connected')}`, kind: 'secondary' };
    render();
  }

  // Adds a line to the error of a message; false when it is not kept.
  function addToError(mid, text) {
    const at = notices.findIndex((n) => isError(n) && n.mid && n.mid === mid);
    if (at < 0) return false;
    notices[at] = errorNotice(`${notices[at].text}\n${text}`, mid);
    render();
    return true;
  }

  function keepNotices(kept) {
    notices = kept;
    if (!notices.length) detail = null;
    render();
  }

  function clearErrors() {
    keepNotices(notices.filter((n) => !isError(n)));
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
    detail = null;
    render();
  }

  function close(notice) {
    keepNotices(notices.filter((n) => n !== notice));
  }

  // A notice that no longer holds.
  function withdraw(html) {
    const kept = notices.filter((n) => plain(n.html) !== plain(html));
    if (kept.length !== notices.length) keepNotices(kept);
  }

  // The page connects again by itself (offline), or once the user has done
  // what the message says (unreachable), or does not (stopped).
  function connectionState() {
    const message = connection.kind === 'offline' ? '' : `${connection.html.replace(/<i\s[^<>]*><\/i>/g, '').trim()} `;
    return connection.kind !== 'stopped'
      ? { html: `<i class='fa-solid fa-spinner fa-spin'></i> <b>${t('ui.statusBar.reconnecting', 'Connecting again.')}</b> ${message}${t('ui.statusBar.draftKept', 'What you typed stays here.')}`, kind: 'progress' }
      : { html: `<i class='fa-solid fa-plug-circle-xmark'></i> <b>${t('ui.statusBar.notConnected', 'Not connected.')}</b> ${message}`, kind: 'danger' };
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

  // Read aloud by a screen reader once the text stands still; at once, over
  // what it reads, when it is urgent.
  function speak(text, urgent) {
    clearTimeout(speaking);
    speaking = setTimeout(() => {
      const live = $id('status-live');
      if (!live || live.textContent === text) return;
      live.setAttribute('aria-live', urgent ? 'assertive' : 'polite');
      live.textContent = text;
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
      item.dataset.kind = message.kind;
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
      full.hidden = now.as === 'spinner' || !(cut(line) || (now.message && /\n/.test(now.message.text || '')));
      if (full.hidden && detail === 'text') detail = null;
      full.setAttribute('aria-expanded', String(detail === 'text'));
    }
    drawDetail(now);
    speak(now.as === 'spinner' ? plain($id('monadic-spinner').innerHTML) : line.textContent.trim(), bar.dataset.kind === 'danger');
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

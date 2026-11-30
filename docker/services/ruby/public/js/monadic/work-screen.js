/**
 * work-screen.js
 *
 * The chat's open browser, shown in its item on the work screen's desk as
 * it draws (the server relays its screencast: lib/monadic/work_screen.rb),
 * and operated there by the user while no reply runs.
 *
 * The item's body is the browser's view (view(instance)), kept as the same
 * element while the item is on the desk, in a frame whose corner is
 * dragged as an image's is. While that view can be seen (the Work screen
 * tab is selected, the side column and the window are shown, no earlier
 * turn is shown in place of the desk, the item is not folded and some of
 * it is within the screen), the page holds a work screen socket and is
 * subscribed to that browser; when it cannot, the operation ends and the
 * socket is closed. Shown again, the page subscribes afresh and waits for
 * the first frame. To open a socket the page asks its chat socket for a
 * pass (WORK_SCREEN_TOKEN) and shows it first.
 *
 * Each frame is decoded off screen and then drawn, only if it still belongs
 * to the stream shown; the server is told once it is drawn (frame-consumed),
 * and sends the next. A stream that ends or waits clears the image at once.
 *
 * Operating: the first press or key on the browser starts it (and makes
 * the browser the item chosen). Pointer positions are sent as fractions
 * of the image as drawn (object-fit: contain, centred), with the stream
 * and number of the frame drawn; a press outside the drawn image is not
 * sent. Keys go through a hidden one-line field: the server's keys and the
 * edit shortcuts (Command as Ctrl) as keys, typed and pasted text as text
 * (text being composed by an input method stays in the field until it is
 * committed). Esc, the item's Stop button, leaving the field, a reply
 * starting and the view going out of sight end it. What is typed is only
 * sent, never kept.
 *
 * When the chat's browser opens, it becomes an item of the workbench, which
 * brings it forward for the tab that opened it; the chat socket also says
 * so (browser_opened).
 */
(function() {
  'use strict';

  var REOPEN_DELAY = 1000;
  // Ends after which the same socket subscribes again: the tab is now in
  // another chat, or the chat was replaced (Reset), and that chat may have
  // its own browser.
  var RESUBSCRIBE = ['chat', 'replaced', 'slow'];
  // Milliseconds a notice stays in the item.
  var NOTICE_MS = 5000;
  // The keys the server takes by name (lib/monadic/work_screen/input.rb KEYS).
  var KEYS = ['Enter', 'Tab', 'Backspace', 'Delete', 'ArrowLeft', 'ArrowUp', 'ArrowRight', 'ArrowDown',
    'Home', 'End', 'PageUp', 'PageDown'];
  // The edit shortcuts, by the key's place (any keyboard layout).
  var SHORTCUTS = { KeyA: 'a', KeyZ: 'z', KeyY: 'y' };
  // The server's modifier bits (Command is sent as Ctrl).
  var ALT = 1;
  var CTRL = 2;
  var SHIFT = 8;
  // Characters, and bytes of one message, of one text input.
  var TEXT_CHARS = 2000;
  var MESSAGE_BYTES = 8 * 1024;
  var MAX_CLICKS = 3;
  // Pixels of a wheel turn counted in lines.
  var WHEEL_LINE = 16;

  var socket = null;
  var asking = false;
  var reopenTimer = null;
  var unavailable = false;
  var stream = null;
  // The browser this socket subscribed to (its instance), or null.
  var subscribed = null;
  // The frame on the image: { stream, n }, or null.
  var drawnFrame = null;
  // Bumped whenever what is shown is cleared: a frame decoded for an older
  // view is not drawn.
  var shownSerial = 0;
  // Each browser's view (instance => parts).
  var views = new Map();
  // Browsers the user has operated (the hint about what is sent is shown
  // until then).
  var operated = new Set();
  // The user's operation: whether it started, the press held, the move
  // and wheel waiting for the next animation frame, the keys held (by
  // code), whether text is being composed, and the dialog shown.
  var operating = false;
  var press = null;
  var moveRequest = 0;
  var wheelWaiting = null;
  var keysDown = new Map();
  var composing = false;
  var committed = null;
  var dialogOpen = false;

  function t(key, fallback) {
    return typeof webUIi18n !== 'undefined' ? webUIi18n.t(key) : fallback;
  }

  function workbench() {
    return window.Workbench || null;
  }

  function deskBrowser() {
    var wb = workbench();
    return wb && typeof wb.shownBrowser === 'function' ? wb.shownBrowser() : null;
  }

  function locked() {
    var wb = workbench();
    return !!(wb && typeof wb.locked === 'function' && wb.locked());
  }

  function paneVisible() {
    var lc = window.LayoutController;
    if (!lc || lc.selectedPane() !== 'work' || lc.isMenuHidden()) return false;
    if (document.visibilityState === 'hidden') return false;
    var br = window.BackgroundReply;
    return !(br && typeof br.isHeld === 'function' && br.isHeld());
  }

  // Whether the desk's browser can be seen now.
  function visible() {
    if (!paneVisible()) return false;
    var instance = deskBrowser();
    if (instance === null) return false;
    var wb = workbench();
    if (wb && typeof wb.turnShown === 'function' && wb.turnShown()) return false;
    var v = views.get(instance);
    if (!v || !v.root.isConnected || v.root.closest('[hidden], .is-folded')) return false;
    return v.intersecting;
  }

  // The work screen socket's address: the chat socket's host and port.
  function socketUrl() {
    var base = typeof window.monadicSocketBase === 'function' ? window.monadicSocketBase() : 'ws://localhost:4567';
    return base + '/work-screen';
  }

  // ---- the view ---------------------------------------------------------

  function el(tag, className, text) {
    var node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  // The view of a browser: the same element while it is on the desk.
  function view(instance) {
    var v = views.get(instance);
    if (v) return v.root;
    v = { instance: instance, intersecting: typeof IntersectionObserver !== 'function', noticeTimer: null };
    v.root = el('div', 'work-screen-live');
    v.root.tabIndex = 0;
    v.root.setAttribute('role', 'group');
    v.root.setAttribute('aria-label', t('ui.workbench.browserLabel', 'Browser: click it or press Enter to operate it'));
    v.hint = el('div', 'work-screen-live-hint text-secondary',
      t('ui.workbench.browserHint', 'Click or type in the browser to operate it. What it shows can be sent to the AI when it looks at it, and is kept as pictures of the turns.'));
    v.bar = el('div', 'work-screen-live-bar');
    v.status = el('div', 'work-screen-live-status text-secondary');
    v.status.setAttribute('role', 'status');
    v.status.setAttribute('aria-live', 'polite');
    v.end = el('button', 'btn btn-sm btn-secondary btn-outline work-screen-live-end',
      t('ui.workbench.browserStop', 'Stop operating'));
    v.end.type = 'button';
    v.end.hidden = true;
    v.bar.append(v.status, v.end);
    v.dialog = el('div', 'work-screen-live-dialog alert alert-warning mb-2');
    v.dialog.setAttribute('role', 'alertdialog');
    v.dialog.hidden = true;
    v.dialogKind = el('strong', 'work-screen-live-dialog-kind');
    v.dialogText = el('div', 'work-screen-live-dialog-text');
    v.dialogClose = el('button', 'btn btn-sm btn-secondary', t('ui.workbench.browserDialogClose', 'Close'));
    v.dialogClose.type = 'button';
    v.dialog.append(v.dialogKind, v.dialogText, v.dialogClose);
    v.frame = el('div', 'workbench-sizable work-screen-live-frame');
    v.image = el('img', 'work-screen-image');
    v.image.alt = t('ui.workbench.browser', 'Browser');
    v.image.draggable = false;
    v.image.hidden = true;
    v.note = el('div', 'work-screen-live-empty text-secondary');
    v.keys = el('input', 'work-screen-keys');
    v.keys.type = 'text';
    v.keys.setAttribute('autocomplete', 'off');
    v.keys.setAttribute('autocorrect', 'off');
    v.keys.setAttribute('autocapitalize', 'off');
    v.keys.spellcheck = false;
    v.keys.setAttribute('aria-label', t('ui.workbench.browserKeys', 'Keys to the browser (Esc to stop)'));
    v.frame.append(v.image, v.note, v.keys);
    v.root.append(v.bar, v.hint, v.dialog, v.frame);
    views.set(instance, v);
    wireView(v);
    drawHint(v);
    noteIn(v, 'workScreenConnecting', 'Connecting to the browser…');
    return v.root;
  }

  function current() {
    return subscribed === null ? null : views.get(subscribed) || null;
  }

  // Shows a message in place of the image (key under ui.sidePane).
  function noteIn(v, key, fallback) {
    v.image.removeAttribute('src');
    v.image.hidden = true;
    v.note.setAttribute('data-i18n', 'ui.sidePane.' + key);
    v.note.textContent = t('ui.sidePane.' + key, fallback);
    v.note.hidden = false;
  }

  function showMessage(key, fallback) {
    shownSerial += 1;
    drawnFrame = null;
    views.forEach(function(v) { noteIn(v, key, fallback); });
  }

  function showEmpty() {
    if (unavailable) {
      showMessage('workScreenUnavailable', 'The work screen is not available in this mode.');
    } else {
      showMessage('workScreenConnecting', 'Connecting to the browser…');
    }
  }

  // A short notice in the item (it goes after a while).
  function notice(v, key, fallback) {
    if (!v) return;
    v.status.textContent = t('ui.workbench.' + key, fallback);
    v.status.hidden = false;
    if (v.noticeTimer) clearTimeout(v.noticeTimer);
    v.noticeTimer = setTimeout(function() {
      v.noticeTimer = null;
      v.status.textContent = '';
    }, NOTICE_MS);
  }

  var NOTICES = {
    replying: ['replyingLock', 'The work screen can be changed when the reply ends.'],
    busy: ['browserBusy', 'The AI is using the browser. Try again in a moment.'],
    taken: ['browserTaken', 'The browser is being operated from another tab.'],
    dialog: ['browserDialogFirst', 'Close the page\'s dialog first.'],
    input_stale: ['browserStale', 'The page changed. Try again.'],
    too_long: ['browserTooLong', 'The text is too long to type at once.'],
    blocked: ['browserBlocked', 'Only web pages (http or https) can be opened here: the browser went to a blank page.'],
    new_window: ['browserNewWindow', 'The page opened a new window, which is not shown. The browser stays on this page.'],
    file_chooser: ['browserFileChooser', 'Choosing a file is not supported here.'],
    download_denied: ['browserDownload', 'Downloads are not supported here.']
  };
  // Endings that say nothing new (the stream stopped: its state says why).
  var QUIET_ENDS = ['stopped'];

  function tell(reason) {
    var known = NOTICES[reason] || ['browserNotSent', 'The input did not reach the browser.'];
    notice(current(), known[0], known[1]);
  }

  function drawHint(v) {
    v.hint.hidden = operated.has(v.instance);
  }

  function drawOperating() {
    views.forEach(function(v) {
      var on = operating && v.instance === subscribed;
      v.root.classList.toggle('is-operating', on);
      v.end.hidden = !on;
    });
  }

  // ---- the socket -------------------------------------------------------

  function send(message) {
    if (socket && socket.readyState === WebSocket.OPEN) socket.send(JSON.stringify(message));
  }

  // Subscribes to the desk's browser.
  function subscribe() {
    var browser = deskBrowser();
    if (browser === null || !socket || socket.readyState !== WebSocket.OPEN) return;
    subscribed = browser;
    stream = null;
    send({ type: 'subscribe', browser: browser });
  }

  // Drops the views of browsers no longer on the desk.
  function prune() {
    var instance = deskBrowser();
    views.forEach(function(v, key) {
      if (key === instance || v.root.isConnected) return;
      if (v.observer) v.observer.disconnect();
      if (v.noticeTimer) clearTimeout(v.noticeTimer);
      views.delete(key);
    });
  }

  // Brings the socket in line with whether the browser can be seen, and
  // with the browser on the desk; a reply ends the operation.
  function refresh() {
    prune();
    if (locked() && operating) endOperation();
    if (visible()) {
      if (!socket && !unavailable) askPass();
      else if (socket && subscribed !== deskBrowser()) {
        endOperation();
        showEmpty();
        subscribe();
      }
    } else {
      close();
    }
  }

  function askPass() {
    if (asking || reopenTimer || typeof window.safeWsSend !== 'function') return;
    asking = true;
    window.safeWsSend({ message: 'WORK_SCREEN_TOKEN' }, { silentDrop: true });
  }

  // The chat socket's answer to WORK_SCREEN_TOKEN.
  function onPass(token) {
    asking = false;
    if (socket || !visible() || typeof token !== 'string') return;
    var conn = new WebSocket(socketUrl());
    socket = conn;
    conn.onopen = function() {
      if (conn !== socket) return;
      conn.send(JSON.stringify({ type: 'auth', token: token }));
      subscribe();
    };
    conn.onmessage = function(event) {
      if (conn !== socket) return;
      var message;
      try { message = JSON.parse(event.data); } catch (_) { return; }
      if (message.type === 'state') onState(message);
      else if (message.type === 'frame') onFrame(message);
      else if (message.type === 'operation') onOperation(message);
      else if (message.type === 'dialog') onDialog(message);
      else if (message.type === 'notice') onNotice(message);
    };
    conn.onclose = function() {
      if (conn !== socket) return;
      endOperation();
      socket = null;
      stream = null;
      subscribed = null;
      showEmpty();
      if (visible() && !unavailable) reopenLater();
    };
  }

  function reopenLater() {
    if (reopenTimer) return;
    reopenTimer = setTimeout(function() {
      reopenTimer = null;
      refresh();
    }, REOPEN_DELAY);
  }

  function close() {
    if (reopenTimer) {
      clearTimeout(reopenTimer);
      reopenTimer = null;
    }
    endOperation();
    hideDialog();
    var conn = socket;
    socket = null;
    stream = null;
    subscribed = null;
    if (conn) conn.close();
    showEmpty();
  }

  function onState(message) {
    // A state of a browser this socket no longer watches.
    if (typeof message.browser === 'number' && message.browser !== subscribed) return;
    endOperation();
    hideDialog();
    if (message.state === 'live') {
      // Attached; nothing is drawn yet.
      stream = message.stream;
      showMessage('workScreenConnecting', 'Connecting to the browser…');
      return;
    }
    stream = null;
    if (message.state === 'ended' && message.reason === 'unavailable') unavailable = true;
    // The browser may have closed: the workbench says so.
    var wb = workbench();
    if (message.state === 'ended' && wb && typeof wb.onChanged === 'function') wb.onChanged();
    showEmpty();
    if (message.state !== 'ended') return;
    if (message.reason === 'connection') {
      // The chat socket reconnected: the pass this socket showed is gone.
      close();
      refresh();
    } else if (RESUBSCRIBE.indexOf(message.reason) !== -1) {
      subscribe();
    }
  }

  function onFrame(message) {
    if (message.stream !== stream || message.browser !== subscribed || typeof message.data !== 'string') return;
    var shown = shownSerial;
    var conn = socket;
    var decoded = new Image();
    decoded.src = 'data:image/jpeg;base64,' + message.data;
    decoded.decode().then(function() {
      if (conn !== socket || shown !== shownSerial || message.stream !== stream) return;
      var v = current();
      if (!v) return;
      v.image.src = decoded.src;
      v.image.hidden = false;
      v.note.hidden = true;
      drawnFrame = { stream: message.stream, n: message.n };
      send({ type: 'frame-consumed', stream: message.stream, n: message.n });
    }).catch(function() {
      // An image that does not decode is not drawn; the next one is sent
      // when the server's wait for this one runs out.
    });
  }

  function onOperation(message) {
    if (message.stream !== stream) return;
    // The page knows of the operations it starts and of those it ends
    // (an end it asked for may come after the next one started here); one
    // the server ended is ended here too, and why is said.
    if (message.state === 'ended' && message.reason !== 'user') {
      if (operating) leaveOperation();
      if (QUIET_ENDS.indexOf(message.reason) === -1) tell(message.reason);
    } else if (message.state === 'refused') {
      tell(message.reason);
    }
    drawOperating();
  }

  var DIALOGS = {
    alert: ['browserDialogAlert', 'The page says:'],
    confirm: ['browserDialogConfirm', 'The page asks (Close answers Cancel):'],
    prompt: ['browserDialogConfirm', 'The page asks (Close answers Cancel):'],
    beforeunload: ['browserDialogLeave', 'The page asks whether to leave it (Close stays):']
  };

  function onDialog(message) {
    if (message.stream !== stream) return;
    var v = current();
    if (!v) return;
    if (message.state !== 'open') {
      hideDialog();
      return;
    }
    var kind = DIALOGS[message.kind] || DIALOGS.alert;
    v.dialogKind.textContent = t('ui.workbench.' + kind[0], kind[1]);
    v.dialogText.textContent = typeof message.text === 'string' ? message.text : '';
    v.dialog.hidden = false;
    dialogOpen = true;
  }

  function hideDialog() {
    dialogOpen = false;
    views.forEach(function(v) {
      v.dialog.hidden = true;
      v.dialogText.textContent = '';
    });
  }

  function onNotice(message) {
    if (message.stream === stream) tell(message.reason);
  }

  // ---- operating --------------------------------------------------------

  // Where the image is drawn within box (its content box), at its natural
  // size scaled to fit and centred (object-fit: contain), or null.
  function drawnArea(box, natural) {
    if (!(box && natural && natural.width > 0 && natural.height > 0 && box.width > 0 && box.height > 0)) return null;
    var scale = Math.min(box.width / natural.width, box.height / natural.height);
    var width = natural.width * scale;
    var height = natural.height * scale;
    return { left: box.left + (box.width - width) / 2, top: box.top + (box.height - height) / 2, width: width, height: height };
  }

  // A point as fractions of area: null outside it, unless held to its
  // edges (a drag that went past them).
  function ratioIn(area, x, y, hold) {
    var rx = (x - area.left) / area.width;
    var ry = (y - area.top) / area.height;
    if (hold) return { x: Math.min(Math.max(rx, 0), 1), y: Math.min(Math.max(ry, 0), 1) };
    if (!(rx >= 0 && rx <= 1 && ry >= 0 && ry <= 1)) return null;
    return { x: rx, y: ry };
  }

  function areaOf(img) {
    var rect = img.getBoundingClientRect();
    var box = { left: rect.left + img.clientLeft, top: rect.top + img.clientTop, width: img.clientWidth, height: img.clientHeight };
    return drawnArea(box, { width: img.naturalWidth, height: img.naturalHeight });
  }

  function modifiersOf(e) {
    return (e.altKey ? ALT : 0) | (e.ctrlKey || e.metaKey ? CTRL : 0) | (e.shiftKey ? SHIFT : 0);
  }

  // Whether an input may go to the browser of v now; when not because a
  // reply runs or a dialog is open, the item says so.
  function startable(v) {
    if (!v || v.instance !== subscribed || !socket || socket.readyState !== WebSocket.OPEN) return false;
    if (!drawnFrame || drawnFrame.stream !== stream) return false;
    if (locked()) {
      tell('replying');
      return false;
    }
    if (dialogOpen) {
      tell('dialog');
      return false;
    }
    return true;
  }

  // Sends an input on the frame drawn; the first one starts the operation
  // and makes the browser the item chosen.
  function sendInput(v, message) {
    message.stream = drawnFrame.stream;
    message.n = drawnFrame.n;
    if (!operating) {
      operating = true;
      var wb = workbench();
      if (wb && typeof wb.chooseBrowser === 'function') wb.chooseBrowser(v.instance);
      operated.add(v.instance);
      drawHint(v);
      drawOperating();
    }
    send(message);
  }

  function focusKeys(v) {
    if (document.activeElement !== v.keys) v.keys.focus({ preventScroll: true });
  }

  // The operation ends here: what is waiting is dropped and the server is
  // told (it lets go of what was pressed).
  function endOperation() {
    if (!operating && !press) return;
    var was = operating;
    leaveOperation();
    if (was && stream !== null) send({ type: 'operation-end', stream: stream });
    drawOperating();
  }

  // What the page holds for the operation is let go.
  function leaveOperation() {
    operating = false;
    if (moveRequest) cancelAnimationFrame(moveRequest);
    moveRequest = 0;
    wheelWaiting = null;
    if (press) {
      var img = press.image;
      var id = press.id;
      press = null;
      try { img.releasePointerCapture(id); } catch (_) {}
    }
    keysDown.clear();
    composing = false;
    committed = null;
    views.forEach(function(v) { v.keys.value = ''; });
    drawOperating();
  }

  // Ends the operation from the item (Esc, Stop): focus stays on the item.
  function stopFromItem(v) {
    endOperation();
    v.root.focus({ preventScroll: true });
  }

  function sendMove() {
    moveRequest = 0;
    var v = current();
    if (!press || !press.next || !v) return;
    var at = press.next;
    press.next = null;
    press.at = at;
    sendInput(v, { type: 'mouse', action: 'move', x: at.x, y: at.y, clicks: 1, modifiers: press.modifiers });
  }

  // The press held is let go where the pointer was last.
  function releasePress(v, at) {
    if (!press || !v) return;
    if (moveRequest) {
      cancelAnimationFrame(moveRequest);
      moveRequest = 0;
    }
    var held = press;
    press = null;
    try { held.image.releasePointerCapture(held.id); } catch (_) {}
    var where = at || held.at;
    if (operating && drawnFrame) {
      sendInput(v, { type: 'mouse', action: 'up', x: where.x, y: where.y, clicks: held.clicks, modifiers: held.modifiers });
    }
  }

  function sendText(v, text) {
    if (!text) return;
    if (Array.from(text).length > TEXT_CHARS || utf8Length(text) + 64 > MESSAGE_BYTES) {
      tell('too_long');
      return;
    }
    if (!startable(v)) return;
    sendInput(v, { type: 'text', text: text });
  }

  function utf8Length(text) {
    var bytes = 0;
    Array.from(text).forEach(function(ch) {
      var cp = ch.codePointAt(0);
      bytes += cp < 0x80 ? (ch === '"' || ch === '\\' || cp < 0x20 ? 2 : 1) : cp < 0x800 ? 2 : cp < 0x10000 ? 3 : 4;
    });
    return bytes;
  }

  // The server's name of a key, or null (a key typed as text, or none).
  function keyName(e) {
    if (KEYS.indexOf(e.key) !== -1) return e.key;
    if ((e.ctrlKey || e.metaKey) && !e.altKey) {
      var name = SHORTCUTS[e.code] || SHORTCUTS['Key' + String(e.key || '').toUpperCase()];
      // Shift with Command or Ctrl and Z redoes.
      if (name === 'z' && e.shiftKey) return 'y';
      return name || null;
    }
    return null;
  }

  function wireView(v) {
    var img = v.image;
    if (typeof IntersectionObserver === 'function') {
      v.observer = new IntersectionObserver(function(entries) {
        var seen = entries.some(function(entry) { return entry.isIntersecting; });
        if (seen === v.intersecting) return;
        v.intersecting = seen;
        refresh();
      });
      v.observer.observe(v.frame);
    }
    // A drag is let go when the image moves or changes its size.
    if (typeof ResizeObserver === 'function') {
      new ResizeObserver(function() { releasePress(v); }).observe(v.frame);
    }

    img.addEventListener('pointerdown', function(e) {
      if (e.button !== 0 || press) return;
      // The field keeps the focus; the image is not dragged.
      e.preventDefault();
      if (!startable(v)) return;
      var area = areaOf(img);
      var at = area && ratioIn(area, e.clientX, e.clientY, false);
      if (!at) return;
      focusKeys(v);
      press = { id: e.pointerId, image: img, area: area, at: at, next: null,
        clicks: Math.min(Math.max(e.detail || 1, 1), MAX_CLICKS), modifiers: modifiersOf(e) };
      try { img.setPointerCapture(e.pointerId); } catch (_) {}
      sendInput(v, { type: 'mouse', action: 'down', x: at.x, y: at.y, clicks: press.clicks, modifiers: press.modifiers });
    });
    img.addEventListener('pointermove', function(e) {
      if (!press || e.pointerId !== press.id) return;
      press.next = ratioIn(press.area, e.clientX, e.clientY, true);
      if (!moveRequest) moveRequest = requestAnimationFrame(sendMove);
    });
    img.addEventListener('pointerup', function(e) {
      if (!press || e.pointerId !== press.id) return;
      releasePress(v, ratioIn(press.area, e.clientX, e.clientY, true));
    });
    ['pointercancel', 'lostpointercapture'].forEach(function(type) {
      img.addEventListener(type, function(e) {
        if (press && e.pointerId === press.id) releasePress(v);
      });
    });
    // The focus stays in the field, and nothing of the page is selected.
    img.addEventListener('mousedown', function(e) { e.preventDefault(); });
    // No menu of the image: the right button is not sent.
    img.addEventListener('contextmenu', function(e) { e.preventDefault(); });
    img.addEventListener('dragstart', function(e) { e.preventDefault(); });
    // The wheel scrolls the page while it is operated; otherwise the desk.
    img.addEventListener('wheel', function(e) {
      if (!operating || v.instance !== subscribed || !drawnFrame) return;
      e.preventDefault();
      var area = areaOf(img);
      var at = area && ratioIn(area, e.clientX, e.clientY, false);
      if (!at) return;
      var unit = e.deltaMode === 1 ? WHEEL_LINE : e.deltaMode === 2 ? area.height : 1;
      if (!wheelWaiting) {
        wheelWaiting = { at: at, dx: 0, dy: 0, modifiers: modifiersOf(e) };
        requestAnimationFrame(function() {
          var w = wheelWaiting;
          wheelWaiting = null;
          if (!w || !operating || !drawnFrame) return;
          sendInput(v, { type: 'wheel', x: w.at.x, y: w.at.y, dx: w.dx, dy: w.dy, modifiers: w.modifiers });
        });
      }
      wheelWaiting.dx += e.deltaX * unit;
      wheelWaiting.dy += e.deltaY * unit;
    }, { passive: false });

    var keys = v.keys;
    keys.addEventListener('keydown', function(e) {
      e.stopPropagation();
      // Keys while text is composed are the input method's.
      if (e.isComposing || composing || e.keyCode === 229) return;
      if (e.key === 'Escape') {
        e.preventDefault();
        stopFromItem(v);
        return;
      }
      var name = keyName(e);
      if (!name) return;
      e.preventDefault();
      if (!startable(v)) return;
      var shortcut = !!SHORTCUTS['Key' + name.toUpperCase()];
      keysDown.set(e.code || name, name);
      sendInput(v, { type: 'key', action: 'down', key: name, modifiers: shortcut ? CTRL : modifiersOf(e) });
    });
    keys.addEventListener('keyup', function(e) {
      e.stopPropagation();
      var code = e.code || keyName(e);
      var name = keysDown.get(code);
      if (!name) return;
      keysDown.delete(code);
      e.preventDefault();
      if (!operating || !drawnFrame) return;
      var shortcut = !!SHORTCUTS['Key' + name.toUpperCase()];
      sendInput(v, { type: 'key', action: 'up', key: name, modifiers: shortcut ? CTRL : modifiersOf(e) });
    });
    keys.addEventListener('keypress', function(e) { e.stopPropagation(); });
    keys.addEventListener('compositionstart', function() { composing = true; });
    keys.addEventListener('compositionend', function(e) {
      composing = false;
      var text = e.data || '';
      keys.value = '';
      committed = text;
      // An input event of the same commit may follow; it is not sent again.
      setTimeout(function() { committed = null; }, 0);
      sendText(v, text);
    });
    keys.addEventListener('input', function(e) {
      if (composing || e.isComposing) return;
      var text = e.inputType === 'insertText' ? e.data : null;
      keys.value = '';
      if (!text || text === committed) return;
      sendText(v, text);
    });
    // Pasted text is taken from the paste itself, nothing else of the clipboard.
    keys.addEventListener('paste', function(e) {
      e.preventDefault();
      e.stopPropagation();
      var text = e.clipboardData ? e.clipboardData.getData('text/plain') : '';
      sendText(v, text.replace(/\r\n?/g, '\n'));
    });
    keys.addEventListener('blur', function() {
      if (operating) endOperation();
    });
    // Enter on the item moves into it, ready for keys.
    v.root.addEventListener('keydown', function(e) {
      if (e.target !== v.root || (e.key !== 'Enter' && e.key !== ' ')) return;
      e.preventDefault();
      focusKeys(v);
    });
    v.end.addEventListener('click', function() { stopFromItem(v); });
    v.dialogClose.addEventListener('click', function() {
      if (stream !== null) send({ type: 'dialog-close', stream: stream });
    });
  }

  // A message for the work screen on the chat socket. The browser is an
  // item of the workbench, brought forward there for the tab that opened
  // it (workbench.js), which then subscribes to it; when the work screen
  // was full, the user is told.
  function onChatEvent(message) {
    if (message.event !== 'browser_opened') return;
    var wb = workbench();
    if (message.workbench === 'full' && wb && typeof wb.onBrowserFull === 'function') wb.onBrowserFull();
    refresh();
  }

  document.addEventListener('layoutchange', refresh);
  document.addEventListener('visibilitychange', refresh);
  // A drag is let go when the page around it scrolls or the window changes.
  document.addEventListener('scroll', function() { releasePress(current()); }, true);
  window.addEventListener('resize', function() { releasePress(current()); });

  window.WorkScreen = {
    refresh: refresh,
    view: view,
    onPass: onPass,
    onChatEvent: onChatEvent,
    // The chat socket (re)opened: a pass asked on the one before is not answered.
    onChatSocketOpen: function() {
      asking = false;
      refresh();
    },
    // For tests.
    drawnArea: drawnArea,
    ratioIn: ratioIn
  };

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = window.WorkScreen;
  }
})();

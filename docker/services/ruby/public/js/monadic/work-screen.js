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
 * subscribed to that browser; when it cannot, the operation ends at once
 * and the socket is closed after GRACE_MS, unless the view is seen again
 * before then. Shown again after the close, the page subscribes afresh; the
 * picture drawn last stays (dimmed) until the first frame comes, and no
 * input is sent on it. To open a socket the page asks its chat socket for
 * a pass (WORK_SCREEN_TOKEN) and shows it first.
 *
 * Each frame is decoded off screen and then drawn, only if it still belongs
 * to the stream shown; the server is told once it is drawn (frame-consumed),
 * and sends the next. A stream that ends or waits clears the image at once.
 *
 * The item's toolbar has Back and Forward, usable when the server says a
 * step that way may be taken (history) and no reply runs; a step is sent
 * as an input is, on the frame drawn, and starts the operation as a click
 * does. A spinner shows while the page's main frame loads (loading), from
 * when the user opens an address in this browser, until it stops, the
 * stream ends, or LOADING_MS passes; and while a stream waits for its first
 * frame. An address opened while no browser is drawn yet turns the work
 * screen's URL button into a spinner (OPENING_MS at most, MIN_SHOW_MS at
 * least) until a frame is drawn or the address did not open in the browser.
 *
 * While it is operated, moves with no button held go as hovers (once an
 * animation frame), and the image takes the pointer's shape the server
 * read there (cursor); the toolbar says it is operated. While it is not,
 * "Click to operate" shows over the picture near the pointer.
 *
 * Near the pointer, a thin scrollbar inside the image's right edge shows
 * where the page is scrolled (scroll: the server's three numbers, in the
 * page's CSS pixels). Dragging its thumb or pressing its track scrolls the
 * page with wheel inputs at SCROLL_POINT, sent as any input is (it starts
 * the operation as a click does).
 *
 * Operating: the first press or key on the browser starts it (and makes
 * the browser the item chosen). Pointer positions are sent as fractions
 * of the image as drawn (object-fit: contain, centred), with the stream
 * and number of the frame drawn; a press outside the drawn image is not
 * sent. Keys go through a hidden one-line field: the server's keys and the
 * edit shortcuts (Command as Ctrl) as keys, typed and pasted text as text
 * (text being composed by an input method stays in the field until it is
 * committed; the field sits where the browser was last pressed, and shows
 * the text being composed there, so the input method's choices show next
 * to it). Esc, the item's Stop button, leaving the field, a reply
 * starting and the view going out of sight end it. What is typed is only
 * sent, never kept.
 *
 * The work screen's Browser tab holds it: while another tab is in front,
 * the socket is closed at once (the picture drawn last stays). The tab
 * shown with no browser asks for one (WORKBENCH_BROWSER); while the
 * browser's services start, the tab shows a spinner and asks again.
 *
 * Marking: the toolbar has the pointer's buttons (workbench-pointer.js,
 * rectangles and ellipses). Pressing Point freezes the frame drawn: the operation
 * ends, the server is told (freeze, with the frame's stream and number) and
 * holds its own copy of that frame, and no frame is drawn until the view
 * goes back to live (a frame still on its way is only acknowledged). Marks
 * are drawn on a layer laid exactly over the image as drawn. The marks
 * (numbers only) go with the next message (marksNow), and the server draws
 * them on the frame it holds; the view goes back to live then, when the
 * user presses Back to live, when Point ends with no mark, and when the
 * server lets go of the frame (a reply began, the stream ended). Point is
 * shown but disabled until a frame is drawn, while the page loads, while a
 * reply runs, while a page's dialog is open and while the browser shows a
 * page on a local or private network (the server says so: local).
 *
 * When the chat's browser opens, it becomes an item of the workbench, which
 * brings it forward for the tab that opened it; the chat socket also says
 * so (browser_opened).
 */
(function() {
  'use strict';

  var REOPEN_DELAY = 1000;
  // Milliseconds the socket is kept after the view goes out of sight.
  var GRACE_MS = 30000;
  // Milliseconds the spinner shows at most without the server saying the
  // page stopped loading.
  var LOADING_MS = 20000;
  // How long the answer to a request about an application is waited for (a
  // browser may have to start first).
  var APP_ANSWER_MS = 90000;
  // Milliseconds the URL button waits at most for the browser to draw an
  // address opened, and shows that it waits at the least.
  var OPENING_MS = 60000;
  var MIN_SHOW_MS = 300;
  // Where on the image the scrollbar's wheel inputs are sent (over the
  // page's own scrollbar), its width and its thumb's least length, the
  // corner left free for sizing the frame, and the share of a viewport
  // a press on its track scrolls.
  var SCROLL_POINT = { x: 0.995, y: 0.5 };
  var SCROLLBAR_WIDTH = 10;
  var MIN_THUMB = 24;
  var CORNER = 16;
  var TRACK_PAGE = 0.9;
  // Ends after which the same socket subscribes again: the tab is now in
  // another chat, or the chat was replaced (Reset), and that chat may have
  // its own browser.
  var RESUBSCRIBE = ['chat', 'replaced', 'slow'];
  // Milliseconds a notice stays in the item.
  var NOTICE_MS = 5000;
  // While the browser's services start, the Browser tab asks again after
  // STARTING_WAIT_MS, at most STARTING_TRIES times.
  var STARTING_WAIT_MS = 5000;
  var STARTING_TRIES = 36;
  // The keys the server takes by name (lib/monadic/work_screen/input.rb KEYS).
  var KEYS = ['Enter', 'Tab', 'Backspace', 'Delete', 'ArrowLeft', 'ArrowUp', 'ArrowRight', 'ArrowDown',
    'Home', 'End', 'PageUp', 'PageDown'];
  // The edit shortcuts, by the key's place (any keyboard layout).
  var SHORTCUTS = { KeyA: 'a', KeyZ: 'z', KeyY: 'y' };
  // The server's modifier bits (Command is sent as Ctrl).
  var ALT = 1;
  var CTRL = 2;
  var SHIFT = 8;
  // Characters, and bytes of one message, of one text input (also of an
  // answer to a prompt).
  var TEXT_CHARS = 2000;
  var MESSAGE_BYTES = 8 * 1024;
  var MAX_CLICKS = 3;
  // Pixels of a wheel turn counted in lines.
  var WHEEL_LINE = 16;

  var socket = null;
  var asking = false;
  var reopenTimer = null;
  var graceTimer = null;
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
  // The number the server gave the dialog shown; an answer names it.
  var dialogId = null;
  // An address opened from the URL dialog while no browser was drawn:
  // { at, timer, ending }, or null.
  var opening = null;
  // The newest hover waiting for the next animation frame.
  var hover = null;
  var hoverRequest = 0;
  // The frame frozen for marking: { v, stream, n, confirmed } (confirmed
  // once the server holds it), or null.
  var frozen = null;
  // The number of the newest freeze, and of the newest question what is
  // under the marks: one frame may be frozen again, with another still.
  var asks = 0;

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
    v.root.setAttribute('aria-description', browserHint());
    v.bar = el('div', 'work-screen-live-bar');
    v.bar.setAttribute('role', 'toolbar');
    v.bar.setAttribute('aria-label', t('ui.workbench.browserTools', 'Browser controls'));
    v.back = navButton('back', 'fa-arrow-left', t('ui.workbench.browserBack', 'Back'));
    v.forward = navButton('forward', 'fa-arrow-right', t('ui.workbench.browserForward', 'Forward'));
    v.canGo = { back: false, forward: false };
    v.address = addressField();
    v.loading = el('span', 'work-screen-live-loading text-secondary');
    v.loading.setAttribute('role', 'status');
    var spin = el('i', 'fas fa-spinner fa-spin');
    spin.setAttribute('aria-hidden', 'true');
    v.loadingText = el('span', 'visually-hidden', t('ui.workbench.browserLoading', 'Loading the page…'));
    v.loading.append(spin, v.loadingText);
    v.loading.hidden = true;
    v.loadingOn = false;
    v.loadingTimer = null;
    v.status = el('div', 'work-screen-live-status text-secondary');
    v.status.setAttribute('role', 'status');
    v.status.setAttribute('aria-live', 'polite');
    v.end = el('button', 'btn btn-sm btn-secondary btn-outline work-screen-live-end',
      t('ui.workbench.browserStop', 'Stop operating'));
    v.end.type = 'button';
    v.end.hidden = true;
    v.resume = el('button', 'btn btn-sm btn-secondary btn-outline work-screen-live-resume',
      t('ui.workbench.browserBackToLive', 'Back to live'));
    v.resume.type = 'button';
    v.resume.hidden = true;
    v.running = runningApp();
    v.app = null;
    v.newer = newerBand();
    v.hasNewer = false;
    v.bar.append(v.back, v.forward, v.address, v.running.root, v.loading);
    v.markSurface = el('div', 'work-screen-mark-surface');
    v.markSurface.hidden = true;
    v.names = el('ul', 'work-screen-mark-names');
    v.names.setAttribute('aria-label', t('ui.workbench.componentsLabel', 'What the AI is told is under the marks'));
    v.names.setAttribute('aria-live', 'polite');
    v.names.hidden = true;
    if (window.WorkbenchPointer) {
      v.pointing = window.WorkbenchPointer.attach({
        surface: v.markSurface, where: function() { return 1; },
        changed: function() { askComponents(v); },
        drawingChanged: function(on) { drawingChanged(v, on); }
      });
      v.pointing.setPointable(true);
      v.bar.append(v.pointing.controls);
    }
    v.bar.append(v.resume, v.status, v.end);
    v.dialog = el('div', 'work-screen-live-dialog');
    v.dialog.setAttribute('role', 'alertdialog');
    v.dialog.hidden = true;
    v.dialogKind = el('strong', 'work-screen-live-dialog-kind');
    // Who opened the dialog (the host of its frame), apart from its text.
    v.dialogOrigin = el('div', 'work-screen-live-dialog-origin');
    v.dialogText = el('div', 'work-screen-live-dialog-text');
    // The text a prompt asks for, and the page's answer: OK or Cancel.
    v.dialogInput = el('input', 'form-control form-control-sm work-screen-live-dialog-input');
    v.dialogInput.type = 'text';
    v.dialogInput.maxLength = TEXT_CHARS;
    v.dialogInput.setAttribute('autocomplete', 'off');
    v.dialogInput.setAttribute('aria-label', t('ui.workbench.browserDialogAnswer', 'Answer to the page'));
    v.dialogInput.hidden = true;
    v.dialogButtons = el('div', 'work-screen-live-dialog-buttons');
    v.dialogOk = el('button', 'btn btn-sm btn-primary', t('ui.workbench.browserDialogOk', 'OK'));
    v.dialogOk.type = 'button';
    v.dialogCancel = el('button', 'btn btn-sm btn-secondary', t('ui.workbench.browserDialogCancel', 'Cancel'));
    v.dialogCancel.type = 'button';
    v.dialogButtons.append(v.dialogOk, v.dialogCancel);
    v.dialog.append(v.dialogKind, v.dialogOrigin, v.dialogText, v.dialogInput, v.dialogButtons);
    // The question about a button the AI of a live conversation offered
    // to press (press_offer), above the page it is on.
    v.ask = el('div', 'work-screen-live-ask');
    v.ask.setAttribute('role', 'group');
    v.ask.hidden = true;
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
    v.keysAt = null;
    // The page's own scrollbar, drawn over the image (the pointer only).
    v.scrollbar = el('div', 'work-screen-scrollbar');
    v.scrollbar.setAttribute('aria-hidden', 'true');
    v.scrollbar.hidden = true;
    v.thumb = el('div', 'work-screen-scrollbar-thumb');
    v.scrollbar.appendChild(v.thumb);
    v.scroll = null;
    v.near = false;
    v.drag = null;
    v.chip = el('div', 'work-screen-live-chip', t('ui.workbench.browserClickToOperate', 'Click to operate'));
    v.chip.setAttribute('aria-hidden', 'true');
    v.chip.hidden = true;
    v.frame.append(v.image, v.note, v.chip, v.scrollbar, v.keys, v.markSurface);
    v.root.append(v.bar, v.newer.root, v.dialog, v.ask, v.frame, v.names);
    views.set(instance, v);
    if (asked && asked.browser === instance) showAsk(v, asked);
    wireView(v);
    noteIn(v, 'workScreenConnecting', 'Connecting to the browser…');
    return v.root;
  }

  // A Back or Forward button of the toolbar (disabled until the server says
  // a step that way may be taken).
  function navButton(direction, icon, label) {
    var button = el('button', 'btn btn-sm btn-secondary btn-outline btn-icon work-screen-live-nav');
    button.type = 'button';
    button.dataset.direction = direction;
    button.setAttribute('aria-label', label);
    button.title = label;
    var i = el('i', 'fa-solid ' + icon);
    i.setAttribute('aria-hidden', 'true');
    button.appendChild(i);
    button.disabled = true;
    return button;
  }

  // An application the browser runs (live states: app): in front, its
  // name in place of the address, with loading it again and closing it;
  // behind the page, a button that brings it back.
  function runningApp() {
    var a = { root: el('div', 'work-screen-live-app') };
    a.root.hidden = true;
    a.name = el('span', 'work-screen-live-app-name');
    a.apart = el('span', 'work-screen-live-app-apart', t('ui.workbench.appNoNetwork', 'No network'));
    a.apart.title = t('ui.workbench.appNoNetworkHint', 'The application runs without a connection to the internet or your network.');
    a.front = appButton('front', 'fa-hammer', t('ui.workbench.appFront', 'Show the application'));
    a.page = appButton('page', 'fa-globe', t('ui.workbench.appPage', 'Show the web page'));
    a.reload = appButton('reload', 'fa-rotate-right', t('ui.workbench.appReload', 'Load the application again'));
    a.close = appButton('close', 'fa-xmark', t('ui.workbench.appClose', 'Close the application'));
    var icon = el('i', 'fa-solid fa-hammer');
    icon.setAttribute('aria-hidden', 'true');
    a.title = el('span', 'work-screen-live-app-title');
    a.title.append(icon, a.name);
    a.root.append(a.front, a.title, a.apart, a.reload, a.page, a.close);
    return a;
  }

  function appButton(action, icon, label) {
    var button = navButton(action, icon, label);
    delete button.dataset.direction;
    button.dataset.app = action;
    button.addEventListener('click', function(e) {
      e.stopPropagation();
      askApp(action);
    });
    return button;
  }

  // Asks the server for action on the application the browser runs.
  function askApp(action) {
    var v = current();
    if (!v || !v.app || appAsked || stream === null || typeof window.safeWsSend !== 'function') return;
    endOperation();
    var message = { message: 'WORKBENCH_APP', action: action, shown: v.shown, request: appRequest() };
    if (action === 'reload') message.path = v.app.path;
    // With no page kept behind it, an address is what is wanted there.
    typeNext = action === 'page' && !v.address.dataset.shown;
    setLoading(v, true);
    window.safeWsSend(message);
  }

  // The band under the bar while the application shown, which the user
  // acted on, has a newer version (newer): they choose when it is loaded.
  function newerBand() {
    var n = { root: el('div', 'work-screen-live-newer') };
    n.root.hidden = true;
    var icon = el('i', 'fa-solid fa-circle-info');
    icon.setAttribute('aria-hidden', 'true');
    n.text = el('span', 'work-screen-live-newer-text');
    n.text.setAttribute('role', 'status');
    n.load = el('button', 'btn btn-sm btn-primary', t('ui.workbench.appLoadNewer', 'Load it'));
    n.load.type = 'button';
    n.load.title = t('ui.workbench.appLoadNewerHint', 'What is on the page now is lost. What the application stored stays.');
    n.load.addEventListener('click', function(e) {
      e.stopPropagation();
      askApp('reload');
    });
    n.root.append(icon, n.text, n.load);
    return n;
  }

  function onNewer(message) {
    var v = current();
    if (message.stream !== stream || !v) return;
    v.hasNewer = message.newer === true;
    drawNav();
  }

  // The request about an application that waits for its answer: its number
  // (0 with none), and the timer that stops waiting.
  var appAsked = 0;
  var appSerial = 0;
  var appTimer = null;
  var typeNext = false;

  function appRequest() {
    appSerial += 1;
    appAsked = appSerial;
    clearTimeout(appTimer);
    appTimer = setTimeout(function() { appAnswered(appAsked); }, APP_ANSWER_MS);
    return appSerial;
  }

  // Whether request is the one waited for, which is then waited for no more.
  function appAnswered(request) {
    if (!appAsked || request !== appAsked) return false;
    appAsked = 0;
    clearTimeout(appTimer);
    setLoading(current(), false);
    return true;
  }

  // What the browser shows from this live state on: the application, or the
  // page. A picture of the other is not kept under the new name.
  function showsNow(message) {
    var v = current();
    if (!v) return;
    var app = message.app && typeof message.app.name === 'string' ? message.app : null;
    var before = v.app && v.app.shown ? v.app.path : '';
    var now = app && app.shown ? app.path : '';
    v.app = app;
    v.shown = message.shown;
    v.hasNewer = false;
    if (before !== now) v.image.hidden = true;
  }

  function drawApp(v, lock) {
    var shown = !!(v.app && v.app.shown);
    v.running.root.hidden = !v.app;
    v.running.root.classList.toggle('is-shown', shown);
    [v.back, v.forward, v.address, v.running.front].forEach(function(node) { node.hidden = shown; });
    [v.running.title, v.running.apart, v.running.reload, v.running.page, v.running.close].forEach(function(node) { node.hidden = !shown; });
    if (v.app) {
      v.running.name.textContent = v.app.name;
      v.running.title.title = `${v.app.name} (${v.running.apart.textContent})`;
      v.running.front.title = t('ui.workbench.appFront', 'Show the application') + ': ' + v.app.name;
      v.running.front.setAttribute('aria-label', v.running.front.title);
    }
    var newer = shown && v.hasNewer;
    v.newer.root.hidden = !newer;
    var says = newer ? t('ui.workbench.appNewer', 'There is a new version') : '';
    if (v.newer.text.textContent !== says) v.newer.text.textContent = says;
    [v.running.front, v.running.reload, v.running.page, v.running.close, v.newer.load].forEach(function(node) {
      node.disabled = lock || !!appAsked || v.instance !== subscribed || stream === null;
    });
  }

  function frameDrawn() {
    return stream !== null && !!drawnFrame && drawnFrame.stream === stream;
  }

  // The toolbar and the scrollbar: Back and Forward are usable when a step
  // that way may be taken, on a frame of this stream drawn, while no reply
  // runs; the spinner shows while the page loads, while the stream waits
  // for its first frame, and while an address opened waits for the browser.
  function drawNav() {
    var lock = locked();
    var desk = deskBrowser();
    views.forEach(function(v) {
      var mine = v.instance === subscribed;
      var ready = !lock && mine && frameDrawn();
      v.back.disabled = !(ready && v.canGo.back);
      v.forward.disabled = !(ready && v.canGo.forward);
      v.address.disabled = lock;
      drawApp(v, lock);
      var waiting = mine && stream !== null && !frameDrawn();
      v.loading.hidden = !(v.loadingOn || waiting || (opening && v.instance === desk));
      drawScrollbar(v);
      drawChip(v);
      drawMarking(v);
    });
  }

  // ---- marking ------------------------------------------------------------

  function frozenIn(v) {
    return !!(frozen && frozen.v === v);
  }

  // Why no mark can be drawn on v now ([key, text]), or null.
  function markBlock(v) {
    if (locked()) return ['replyingLock', 'The work screen can be changed when the reply ends.'];
    if (v.localPage) return ['browserMarkLocal', 'Pages on a local or private network are not sent to the AI, so they cannot be marked.'];
    if (frozenIn(v)) return null;
    if (v.instance !== subscribed || !frameDrawn() || v.image.hidden) {
      return ['browserMarkNoFrame', 'Marks can be made once the browser shows the page.'];
    }
    if (v.loadingOn) return ['browserMarkLoading', 'Marks can be made once the page has loaded.'];
    if (dialogOpen) return ['browserDialogFirst', 'Close the page\'s dialog first.'];
    return null;
  }

  // Point usable or not (and why), Back to live while frozen; a reply
  // that began lets go of the frame.
  function drawMarking(v) {
    if (!v.pointing) return;
    if (frozenIn(v) && locked()) unfreeze(false);
    if (frozenIn(v) && v.localPage) unfreeze(true);
    var block = markBlock(v);
    v.pointing.setEnabled(!block, block ? t('ui.workbench.' + block[0], block[1]) : null);
    v.resume.hidden = !frozenIn(v);
    v.root.classList.toggle('is-frozen', frozenIn(v));
  }

  // Point pressed: the frame drawn is frozen; Point ended with no mark:
  // back to live.
  function drawingChanged(v, on) {
    if (on && !frozenIn(v)) freezeView(v);
    else if (!on && frozenIn(v) && v.pointing.marks().length === 0) unfreeze(true);
  }

  // An application's marks are drawn on the still the server takes of it,
  // so not before it came.
  function freezeView(v) {
    if (!frameDrawn() || v.instance !== subscribed) return;
    endOperation();
    frozen = { v: v, stream: drawnFrame.stream, n: drawnFrame.n, ask: (asks += 1), confirmed: false };
    placeMarkSurface(v);
    v.markSurface.hidden = !!(v.app && v.app.shown);
    send({ type: 'freeze', stream: frozen.stream, n: frozen.n, ask: frozen.ask });
    drawNav();
  }

  // Back to live: the marks go; tell: the server is told (it lets go of
  // the frame), unless it let go of it itself.
  function unfreeze(tell) {
    var f = frozen;
    if (!f) return;
    frozen = null;
    if (tell && stream === f.stream) send({ type: 'resume', stream: f.stream });
    f.v.markSurface.hidden = true;
    drawNames(f.v, []);
    if (f.v.pointing) f.v.pointing.clear();
    drawNav();
    var wb = workbench();
    if (wb && typeof wb.marksChanged === 'function') wb.marksChanged();
  }

  // The layer for marks lies exactly over the image as drawn.
  function placeMarkSurface(v) {
    var area = areaOf(v.image);
    if (!area) return;
    var box = v.frame.getBoundingClientRect();
    var style = v.markSurface.style;
    style.left = (area.left - box.left - v.frame.clientLeft) + 'px';
    style.top = (area.top - box.top - v.frame.clientTop) + 'px';
    style.width = area.width + 'px';
    style.height = area.height + 'px';
  }

  // Whether the browser shows a page on a local or private network (the
  // server says so as it changes).
  function onLocal(message) {
    var v = current();
    if (message.stream !== stream || !v) return;
    v.localPage = message.local === true;
    drawNav();
  }

  // The server's answer to a freeze, or its letting go of the frame.
  function onFreeze(message) {
    if (!frozen || message.stream !== frozen.stream || message.ask !== frozen.ask) return;
    if (message.state === 'frozen') {
      confirmFrozen(message);
      return;
    }
    unfreeze(false);
    if (message.state === 'refused') tell(NOTICES[message.reason] ? message.reason : 'freeze_refused');
  }

  // The frame is held: with a still, that is what is marked, and drawn.
  function confirmFrozen(message) {
    var f = frozen;
    function ready() {
      if (frozen !== f) return;
      f.confirmed = true;
      f.components = message.components === true;
      placeMarkSurface(f.v);
      f.v.markSurface.hidden = false;
      askComponents(f.v);
    }
    if (typeof message.still !== 'string') return ready();
    var decoded = new Image();
    decoded.src = 'data:image/jpeg;base64,' + message.still;
    decoded.decode().then(function() {
      if (frozen !== f) return;
      f.v.image.src = decoded.src;
      ready();
    }).catch(function() { if (frozen === f) unfreeze(true); });
  }

  function markOf(m) {
    return { shape: m.shape, x: m.x, y: m.y, w: m.w, h: m.h, color: m.color };
  }

  // What is under the marks, asked of the server each time they change
  // (asked: the newest question; only its answer is drawn and sent).
  function askComponents(v) {
    if (!frozenIn(v) || !frozen.confirmed || !frozen.components) return;
    var marks = v.pointing.marks();
    frozen.asked = (asks += 1);
    frozen.digest = null;
    drawNames(v, []);
    if (marks.length > 0) {
      send({ type: 'components', stream: frozen.stream, ask: frozen.ask, n: frozen.asked, marks: marks.map(markOf) });
    }
  }

  // The name of a component as it is sent: its kind and all of its text.
  var KIND_NAMES = {
    button: ['Button', 'Button'], link: ['Link', 'Link'], input: ['Input', 'Field'], checkbox: ['Checkbox', 'Checkbox'],
    select: ['Select', 'Selection'], heading: ['Heading', 'Heading'], text: ['Words', 'Text'], image: ['Image', 'Image'],
    canvas: ['Canvas', 'Drawing area']
  };
  function componentName(c) {
    var name = t('ui.workbench.component' + KIND_NAMES[c.kind][0], KIND_NAMES[c.kind][1]);
    if (c.text) name += t('ui.workbench.componentText', ' "{text}"').replace('{text}', function() { return c.text; });
    if (c.disabled) name += ' ' + t('ui.workbench.componentDisabled', '(disabled)');
    return name;
  }

  function onComponents(message) {
    var f = frozen;
    if (!f || message.stream !== f.stream || message.ask !== f.ask || message.n !== f.asked || !Array.isArray(message.marks)) return;
    if (f.v.pointing.marks().length !== message.marks.length) return;
    drawNames(f.v, message.marks);
    f.digest = message.digest;
  }

  // Below the picture, where none covers another: for each mark, by its
  // number when there are several, all that the AI is told is there.
  function drawNames(v, marks) {
    v.names.replaceChildren();
    marks.forEach(function(told, i) {
      if (told.items.length === 0) return;
      var row = el('li', 'work-screen-mark-name');
      if (marks.length > 1) row.append(el('span', 'work-screen-mark-number', String(i + 1)));
      var list = el('div');
      told.items.forEach(function(c) { list.append(el('div', null, componentName(c))); });
      if (told.more > 0) {
        list.append(el('div', null, t('ui.workbench.componentsMore', 'and {n} more').replace('{n}', told.more)));
      }
      row.append(list);
      v.names.append(row);
    });
    v.names.hidden = v.names.childElementCount === 0;
  }

  // The marks on the frame frozen, to go with the message being sent:
  // { data, sent }, or null. Numbers only: the server draws them on the
  // frame it holds.
  function marksNow() {
    var f = frozen;
    if (!f || !f.confirmed || !f.v.pointing) return null;
    var wb = workbench();
    if (wb && typeof wb.takesImages === 'function' && !wb.takesImages()) return null;
    var marks = f.v.pointing.marks();
    if (marks.length === 0) return null;
    var data = { browser: f.v.instance, stream: f.stream, n: f.n, ask: f.ask, marks: marks.map(markOf) };
    // What is under them goes only as the user was shown it.
    if (f.digest) data.components = f.digest;
    return {
      data: data,
      // The server took the frame with the message: back to live.
      sent: function() { if (frozen === f) unfreeze(false); }
    };
  }

  function setLoading(v, on) {
    if (!v) return;
    if (v.loadingTimer) clearTimeout(v.loadingTimer);
    v.loadingTimer = on ? setTimeout(function() { setLoading(v, false); }, LOADING_MS) : null;
    v.loadingOn = on;
    drawNav();
  }

  // The stream shown ended: nothing is known of its history, loading or
  // scroll.
  function forgetPage() {
    views.forEach(function(v) {
      v.canGo = { back: false, forward: false };
      v.localPage = false;
      v.scroll = null;
      v.drag = null;
      if (v.loadingTimer) clearTimeout(v.loadingTimer);
      v.loadingTimer = null;
      v.loadingOn = false;
    });
    drawNav();
  }

  // ---- an address opened before the browser is drawn ---------------------

  // While no browser is on the desk, the wait is shown in the browser's
  // item before it starts (the address bar's, at the top of the desk).
  // typed: the address being opened is the one typed in that item.
  function startOpening(typed) {
    if (opening) clearTimeout(opening.timer);
    opening = { at: Date.now(), timer: setTimeout(timedOut, OPENING_MS), ending: false };
    if (deskBrowser() === null) showNewBrowser('opening', null, !!typed);
    drawNav();
  }

  function timedOut() {
    finishOpening(t('ui.modals.openUrlFailed', 'The page could not be opened in the work screen.'));
  }

  // The wait ends (shown MIN_SHOW_MS at the least).
  function endOpening() {
    if (!opening || opening.ending) return;
    var left = MIN_SHOW_MS - (Date.now() - opening.at);
    clearTimeout(opening.timer);
    if (left <= 0) {
      finishOpening();
      return;
    }
    opening.ending = true;
    opening.timer = setTimeout(finishOpening, left);
  }

  // The wait ends: the item before the browser starts goes, or says why
  // the page did not open (failure).
  function finishOpening(failure) {
    if (!opening) return;
    clearTimeout(opening.timer);
    opening = null;
    if (newBrowserShown()) {
      if (typeof failure === 'string' && failure) showNewBrowser('failed', failure);
      else hideNewBrowser();
    }
    drawNav();
  }

  // ---- the scrollbar ----------------------------------------------------

  function scrollable(v) {
    return !!(v.scroll && v.scroll.height > v.scroll.view + 1);
  }

  // The thumb's length and place on a track of length track (pixels), for
  // the page scrolled to top.
  function thumbOf(scroll, top, track) {
    var size = Math.min(track, Math.max(MIN_THUMB, track * scroll.view / scroll.height));
    var room = scroll.height - scroll.view;
    var at = room > 0 ? (track - size) * Math.min(Math.max(top / room, 0), 1) : 0;
    return { size: size, at: at };
  }

  // The track: inside the image's right edge, as drawn, clear of the
  // frame's corner; null when the image is not drawn.
  function trackOf(v) {
    var area = areaOf(v.image);
    if (!area) return null;
    var box = v.frame.getBoundingClientRect();
    var left = area.left - box.left - v.frame.clientLeft;
    var top = area.top - box.top - v.frame.clientTop;
    return { left: left + area.width - SCROLLBAR_WIDTH, top: top, length: Math.max(area.height - CORNER, 0) };
  }

  function drawScrollbar(v) {
    var track = null;
    var show = !!v.drag || (v.near && scrollable(v) && v.instance === subscribed && frameDrawn() &&
      !v.image.hidden && !locked() && visible());
    if (show) track = trackOf(v);
    if (!track || track.length < MIN_THUMB) {
      v.scrollbar.hidden = true;
      return;
    }
    var thumb = thumbOf(v.scroll, v.drag ? v.drag.top : v.scroll.top, track.length);
    v.scrollbar.style.left = track.left + 'px';
    v.scrollbar.style.top = track.top + 'px';
    v.scrollbar.style.height = track.length + 'px';
    v.thumb.style.height = thumb.size + 'px';
    v.thumb.style.top = thumb.at + 'px';
    v.scrollbar.hidden = false;
  }

  // Scrolls the page by dy CSS pixels: a wheel input on the frame drawn.
  function scrollBy(v, dy) {
    var amount = Math.round(dy);
    if (!amount || !frameDrawn() || locked()) return;
    sendInput(v, { type: 'wheel', x: SCROLL_POINT.x, y: SCROLL_POINT.y, dx: 0, dy: amount, modifiers: 0 });
  }

  // The thumb dragged: the page goes as far as the thumb did, in its
  // proportion.
  function dragTo(v, clientY) {
    var drag = v.drag;
    var room = v.scroll.height - v.scroll.view;
    var free = drag.length - drag.size;
    var moved = free > 0 ? (clientY - drag.y) * room / free : 0;
    drag.top = Math.min(Math.max(drag.from + moved, 0), room);
    if (!drag.request) {
      drag.request = requestAnimationFrame(function() {
        drag.request = 0;
        if (v.drag !== drag) return;
        scrollBy(v, drag.top - drag.sent);
        drag.sent = drag.top;
      });
    }
    drawScrollbar(v);
  }

  function endDrag(v) {
    var drag = v.drag;
    if (!drag) return;
    v.drag = null;
    if (drag.request) cancelAnimationFrame(drag.request);
    // What is left of the drag goes, unless the operation it started has
    // ended meanwhile.
    if (operating || drag.sent === drag.from) scrollBy(v, drag.top - drag.sent);
    try { v.thumb.releasePointerCapture(drag.id); } catch (_) {}
    drawScrollbar(v);
  }

  function wireScrollbar(v) {
    var near = function(on) {
      if (v.near === on) return;
      v.near = on;
      drawScrollbar(v);
      drawChip(v);
    };
    v.frame.addEventListener('pointerenter', function() { near(true); });
    v.frame.addEventListener('pointermove', function() { near(true); });
    v.frame.addEventListener('pointerleave', function() { near(false); });
    v.scrollbar.addEventListener('pointerdown', function(e) {
      e.preventDefault();
      e.stopPropagation();
      if (e.button !== 0 || v.drag || !scrollable(v) || !startable(v)) return;
      var track = trackOf(v);
      if (!track) return;
      focusKeys(v);
      var thumb = thumbOf(v.scroll, v.scroll.top, track.length);
      if (e.target === v.thumb) {
        v.drag = { id: e.pointerId, y: e.clientY, from: v.scroll.top, top: v.scroll.top, sent: v.scroll.top,
          length: track.length, size: thumb.size, request: 0 };
        try { v.thumb.setPointerCapture(e.pointerId); } catch (_) {}
        drawScrollbar(v);
        return;
      }
      // A press on the track scrolls a page's worth toward it.
      var rect = v.thumb.getBoundingClientRect();
      scrollBy(v, (e.clientY < rect.top ? -1 : 1) * v.scroll.view * TRACK_PAGE);
    });
    v.thumb.addEventListener('pointermove', function(e) {
      if (v.drag && e.pointerId === v.drag.id) dragTo(v, e.clientY);
    });
    ['pointerup', 'pointercancel', 'lostpointercapture'].forEach(function(type) {
      v.thumb.addEventListener(type, function(e) {
        if (v.drag && e.pointerId === v.drag.id) endDrag(v);
      });
    });
    ['mousedown', 'contextmenu', 'dragstart'].forEach(function(type) {
      v.scrollbar.addEventListener(type, function(e) { e.preventDefault(); });
    });
  }

  function onScroll(message) {
    var v = current();
    if (message.stream !== stream || !v) return;
    var numbers = [message.top, message.height, message.view];
    if (!numbers.every(function(n) { return typeof n === 'number' && isFinite(n) && n >= 0; })) return;
    v.scroll = { top: message.top, height: message.height, view: message.view };
    drawScrollbar(v);
  }

  // ---- the address bar and the Browser button ------------------------------

  var ADDRESS = /^(http|https):\/\/[^ "]+$/;
  var ADDRESS_CHARS = 2000;

  // An address bar: Enter opens what is typed in the chat's browser (the
  // same path as any address the user opens: WORKBENCH_OPEN_URL), Esc puts
  // back the address shown.
  function addressField() {
    var field = el('input', 'form-control form-control-sm work-screen-live-address');
    field.type = 'text';
    field.setAttribute('autocomplete', 'off');
    field.spellcheck = false;
    field.setAttribute('aria-label', t('ui.workbench.browserAddress', 'Address'));
    field.placeholder = t('ui.workbench.browserAddressPlaceholder', 'Type an address');
    field.addEventListener('keydown', function(e) {
      e.stopPropagation();
      if (e.isComposing || e.keyCode === 229) return;
      if (e.key === 'Escape') {
        e.preventDefault();
        field.value = field.dataset.shown || '';
        field.blur();
      } else if (e.key === 'Enter') {
        e.preventDefault();
        openAddress(field);
      }
    });
    return field;
  }

  // What is typed as the address to open: http(s) as typed; with no
  // scheme, https:// before it, when it starts with a host (a name with a
  // dot, or localhost, and a port when given); null for anything else (the
  // server checks it again: WORKBENCH_OPEN_URL).
  function webAddress(text) {
    var value = String(text || '').trim();
    if (!value || /\s/.test(value)) return null;
    var hostAndPort = /^[a-z0-9.-]+:\d+(?:[\/?#]|$)/i.test(value);
    var url;
    if (/^[a-z][a-z0-9+.-]*:/i.test(value) && !hostAndPort) {
      url = value;
    } else {
      var host = value.split(/[\/?#]/)[0].replace(/:\d+$/, '').toLowerCase();
      if (!(host === 'localhost' || /^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(host))) return null;
      url = 'https://' + value;
    }
    return ADDRESS.test(url) && url.length <= ADDRESS_CHARS ? url : null;
  }

  function openAddress(field) {
    if (locked()) {
      tell('replying');
      return;
    }
    var url = webAddress(field.value);
    if (!url) {
      var says = t('ui.workbench.browserAddressInvalid', 'Type a web address, such as example.com.');
      if (newBrowser && field === newBrowser.address) newBrowser.status.textContent = says;
      else notice(current(), 'browserAddressInvalid', 'Type a web address, such as example.com.');
      return;
    }
    field.value = url;
    if (typeof window.safeWsSend !== 'function') return;
    window.safeWsSend({ message: 'WORKBENCH_OPEN_URL', url: url });
    field.blur();
    var v = current();
    if (v && frameDrawn()) setLoading(v, true);
    else startOpening(!!newBrowser && field === newBrowser.address);
  }

  // The address the browser shows now (the server's): put in the bar,
  // unless the user is typing in it.
  function onAddress(message) {
    var v = current();
    if (message.stream !== stream || !v || typeof message.url !== 'string') return;
    v.address.dataset.shown = message.url;
    if (document.activeElement !== v.address) v.address.value = message.url;
    if (typeNext && !(v.app && v.app.shown)) {
      typeNext = false;
      if (!message.url && !v.address.disabled) v.address.focus();
    }
  }

  // The bar shown while the chat has no browser and no page kept: an
  // address typed there opens one (the browser starts only then).
  var newBrowser = null;
  // mode: 'address' (type one), 'opening' (the page is being opened) or
  // 'failed' (it was not, and why).
  // typed: an opening of the address typed in it (which stays).
  function showNewBrowser(mode, failure, typed) {
    if (!newBrowser) newBrowser = newBrowserItem();
    // At the top of the desk, as the browser's item would be (put back
    // there each time the desk is drawn).
    newBrowser.root.hidden = false;
    placeNewBrowser();
    newBrowser.status.textContent = '';
    newBrowser.address.disabled = locked();
    var waiting = mode === 'opening';
    newBrowser.spinner.hidden = !waiting;
    newBrowser.note.textContent = waiting ? t('ui.workbench.browserOpening', 'Opening the page in the browser…')
      : mode === 'failed' ? failure : t('ui.workbench.browserAddressHint', 'Type an address and press Enter to open it.');
    // Only what the user typed in it for this opening stays: an address
    // from before (an earlier opening, another chat) is never offered.
    if (mode === 'address' || (waiting && !typed)) newBrowser.address.value = '';
    if (!waiting) focusAddress(newBrowser.address, true);
  }

  // The address bar takes the keys, unless they are on the work screen's
  // tabs: the Browser tab opening its browser leaves them there, so the
  // arrow keys go on moving between the tabs (a click in the bar takes them).
  function focusAddress(field, scroll) {
    var active = document.activeElement;
    if (active && typeof active.closest === 'function' && active.closest('#workbench-tabs')) return;
    field.focus({ preventScroll: !scroll });
  }

  // The tab is in another chat now: nothing of the chat before stays in
  // the item that waits for a browser.
  var shownChat = null;
  function followChat() {
    var wb = workbench();
    var chat = wb && typeof wb.chatId === 'function' ? wb.chatId() : null;
    if (chat === shownChat) return;
    shownChat = chat;
    if (opening) {
      clearTimeout(opening.timer);
      opening = null;
    }
    if (newBrowser) {
      newBrowser.address.value = '';
      newBrowser.status.textContent = '';
      hideNewBrowser();
    }
  }

  // The browser's item before the browser starts, made as a browser item
  // is (workbench.js section and headOf): its head (its name, "You", ×;
  // nothing to drag or fold yet), the toolbar (Back and Forward off,
  // the spinner, the address bar) and the page's frame, which says what to
  // do.
  function newBrowserItem() {
    var item = { root: el('section', 'workbench-section is-focus work-screen-new-browser') };
    var bar = el('div', 'workbench-section-bar');
    var head = el('button', 'workbench-section-head', t('ui.workbench.browser', 'Browser'));
    head.type = 'button';
    head.setAttribute('aria-current', 'true');
    var tag = el('span', 'workbench-item-tag is-current is-by-user', t('ui.workbench.placeByUser', 'You'));
    var moves = el('span', 'workbench-section-moves');
    var close = el('button', 'btn btn-sm btn-icon sfp-row-menu workbench-item-away');
    close.type = 'button';
    close.setAttribute('aria-label', t('ui.workbench.browserCloseItem', 'Close the browser'));
    close.title = close.getAttribute('aria-label');
    close.appendChild(el('i', 'fa-solid fa-xmark'));
    close.addEventListener('click', hideNewBrowser);
    moves.appendChild(close);
    bar.append(head, tag, moves);
    var live = el('div', 'work-screen-live');
    var tools = el('div', 'work-screen-live-bar');
    tools.setAttribute('role', 'toolbar');
    tools.setAttribute('aria-label', t('ui.workbench.browserTools', 'Browser controls'));
    item.address = addressField();
    item.spinner = el('span', 'work-screen-live-loading text-secondary');
    var spin = el('i', 'fas fa-spinner fa-spin');
    spin.setAttribute('aria-hidden', 'true');
    item.spinner.append(spin, el('span', 'visually-hidden', t('ui.workbench.browserLoading', 'Loading the page…')));
    item.spinner.hidden = true;
    item.status = el('div', 'work-screen-live-status text-secondary');
    item.status.setAttribute('role', 'status');
    tools.append(navButton('back', 'fa-arrow-left', t('ui.workbench.browserBack', 'Back')),
      navButton('forward', 'fa-arrow-right', t('ui.workbench.browserForward', 'Forward')),
      item.address, item.spinner, item.status);
    var frame = el('div', 'workbench-sizable work-screen-live-frame work-screen-new-frame');
    frame.setAttribute('role', 'status');
    item.note = el('div', 'work-screen-live-empty text-secondary');
    frame.appendChild(item.note);
    live.append(tools, frame);
    var body = el('div', 'workbench-body');
    body.appendChild(live);
    item.root.append(bar, body);
    return item;
  }

  // At the top of the desk, which is not empty while it is there (the
  // note of an empty desk is hidden; a drop on the desk still puts a file).
  function placeNewBrowser() {
    if (!newBrowser) return;
    newBrowser.root.classList.toggle('is-away', !browserTabInFront());
    var desk = document.querySelector('#workbench-view .workbench-place-body[data-place="desk"]');
    if (desk) {
      if (desk.firstChild !== newBrowser.root) desk.insertBefore(newBrowser.root, desk.firstChild);
      return;
    }
    var view = $id('workbench-view');
    if (view && view.parentNode && newBrowser.root.nextSibling !== view) view.parentNode.insertBefore(newBrowser.root, view);
  }

  function hideNewBrowser() {
    if (!newBrowser) return;
    newBrowser.root.hidden = true;
  }

  function newBrowserShown() {
    return !!(newBrowser && !newBrowser.root.hidden);
  }

  // The Browser button: the browser on the desk is chosen, its address
  // bar ready; with none, the server opens it again on the page it showed
  // last, or says none is kept (onNoKeptPage).
  function openBrowser() {
    if (locked()) return;
    // Being opened: the item that waits is shown.
    if (opening && newBrowserShown()) {
      if (typeof newBrowser.root.scrollIntoView === 'function') newBrowser.root.scrollIntoView({ block: 'nearest' });
      focusAddress(newBrowser.address, false);
      return;
    }
    var instance = deskBrowser();
    var v = instance === null ? null : views.get(instance);
    if (v) {
      var wb = workbench();
      if (wb && typeof wb.chooseBrowser === 'function') wb.chooseBrowser(instance);
      focusAddress(v.address, true);
      return;
    }
    if (typeof window.safeWsSend !== 'function') return;
    window.safeWsSend({ message: 'WORKBENCH_BROWSER' });
    startOpening();
  }

  // The answer to WORKBENCH_BROWSER that opened no page: no page is kept
  // (an address bar to type one), or the browser's services are starting
  // (data.starting): the Browser tab shows a spinner, and it is asked
  // again while the tab is in front, until they run or STARTING_TRIES.
  var startingTimer = null;
  var startingTries = 0;
  function onNoKeptPage(data) {
    var wb = workbench();
    if (data && data.starting) {
      if (wb && typeof wb.browserStarting === 'function') wb.browserStarting(true);
      if (startingTimer || startingTries >= STARTING_TRIES) return;
      startingTries += 1;
      startingTimer = setTimeout(function() {
        startingTimer = null;
        if (browserTabInFront() && typeof window.safeWsSend === 'function') window.safeWsSend({ message: 'WORKBENCH_BROWSER' });
        else if (wb && typeof wb.browserStarting === 'function') wb.browserStarting(false);
      }, STARTING_WAIT_MS);
      return;
    }
    startingTries = 0;
    if (wb && typeof wb.browserStarting === 'function') wb.browserStarting(false);
    finishOpening();
    showNewBrowser('address');
  }

  // Whether the work screen shows its Browser tab (or has no tabs).
  function browserTabInFront() {
    var wb = workbench();
    var area = wb && typeof wb.shownArea === 'function' ? wb.shownArea() : null;
    return area === null || area === 'browser';
  }

  // ---- hovering and the pointer's shape ------------------------------------

  // A move with no button held, while the browser is operated: the newest
  // place goes once an animation frame (the page's hover effects follow,
  // and the server says the pointer's shape there).
  function hoverAt(v, e) {
    if (!operating || frozen || v.instance !== subscribed || !frameDrawn() || locked() || !visible()) return;
    var area = areaOf(v.image);
    var at = area && ratioIn(area, e.clientX, e.clientY, false);
    if (!at) return;
    hover = { v: v, at: at, modifiers: modifiersOf(e) };
    if (!hoverRequest) hoverRequest = requestAnimationFrame(sendHover);
  }

  function sendHover() {
    hoverRequest = 0;
    var h = hover;
    hover = null;
    if (!h || press || !operating || !frameDrawn() || locked()) return;
    sendInput(h.v, { type: 'mouse', action: 'move', x: h.at.x, y: h.at.y, clicks: 1, modifiers: h.modifiers, buttons: 0 });
  }

  // The pointer's shape the server read (one of its keywords), while the
  // browser is operated.
  function onCursor(message) {
    var v = current();
    if (message.stream !== stream || !v || !operating) return;
    if (typeof message.cursor !== 'string' || !/^[a-z-]{1,32}$/.test(message.cursor)) return;
    v.image.style.cursor = message.cursor;
  }

  // "Click to operate" over the picture while the pointer is there and the
  // browser can be operated but is not.
  function drawChip(v) {
    v.chip.hidden = !(v.near && !operating && !frozenIn(v) && v.instance === subscribed && frameDrawn() &&
      !v.image.hidden && !locked() && visible());
    // The chip takes no pointer (a click goes to the browser): what it
    // means is the picture's title while it is shown.
    if (v.chip.hidden) v.frame.removeAttribute('title');
    else v.frame.title = browserHint();
  }


  // ---- the field for keys -------------------------------------------------

  // The field goes where the browser was pressed (where its caret most
  // likely is), in the frame's own pixels.
  function placeKeys(v, x, y) {
    var box = v.frame.getBoundingClientRect();
    v.keysAt = { x: x - box.left - v.frame.clientLeft, y: y - box.top - v.frame.clientTop };
    drawKeys(v);
  }

  // At its place, and while text is composed in it, as wide as that text,
  // kept inside the frame.
  function drawKeys(v) {
    var keys = v.keys;
    var on = composing && keys.classList.contains('is-composing');
    if (!on) keys.style.width = '';
    if (!v.keysAt) return;
    var size = parseFloat(window.getComputedStyle(keys).fontSize) || 16;
    var frameWidth = v.frame.clientWidth;
    var frameHeight = v.frame.clientHeight;
    var width = on ? (Array.from(keys.value).length + 2) * size : 1;
    if (frameWidth > 0) width = Math.min(width, frameWidth);
    var height = on ? size * 2 : 1;
    var left = v.keysAt.x;
    var top = v.keysAt.y;
    if (frameWidth > 0) left = Math.min(left, frameWidth - width);
    if (frameHeight > 0) top = Math.min(top, frameHeight - height);
    keys.style.left = Math.max(left, 0) + 'px';
    keys.style.top = Math.max(top, 0) + 'px';
    keys.style.bottom = 'auto';
    if (on) keys.style.width = width + 'px';
  }

  function composeIn(v, on) {
    composing = on;
    v.keys.classList.toggle('is-composing', on);
    drawKeys(v);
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
    views.forEach(function(v) {
      v.root.classList.remove('is-stale');
      noteIn(v, key, fallback);
    });
  }

  // The picture drawn last stays, dimmed, and is no longer one an input
  // may be sent on.
  function keepPicture() {
    shownSerial += 1;
    drawnFrame = null;
    views.forEach(function(v) {
      if (v.image.hidden) noteIn(v, 'workScreenConnecting', 'Connecting to the browser…');
      else v.root.classList.add('is-stale');
    });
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
    v.status.classList.remove('is-read-out');
    if (v.noticeTimer) clearTimeout(v.noticeTimer);
    v.noticeTimer = setTimeout(function() {
      v.noticeTimer = null;
      v.status.textContent = '';
      drawOperating();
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
    download_denied: ['browserDownload', 'Downloads are not supported here.'],
    history_end: ['browserHistoryEnd', 'There is no page that way.'],
    frozen: ['browserFrozen', 'Go back to live to operate the browser.'],
    freeze_refused: ['browserMarkRefused', 'The picture could not be held for marking. Try again.'],
    history_blocked: ['browserHistoryBlocked', 'That page cannot be opened here: only web pages (http or https) can.']
  };
  // Endings that say nothing new (the stream stopped: its state says why).
  var QUIET_ENDS = ['stopped', 'marking'];

  function tell(reason) {
    var known = NOTICES[reason] || ['browserNotSent', 'The input did not reach the browser.'];
    notice(current(), known[0], known[1]);
  }

  // What operating the browser does, said by the "Click to operate" chip
  // (its title) and the item (its description).
  function browserHint() {
    return t('ui.workbench.browserHint', 'Click or type in the browser to operate it. What it shows can be sent to the AI when it looks at it, and is kept as pictures of the turns.');
  }

  // While the browser is operated: outlined, Stop shown, the status says
  // so (a notice shown takes its place a while), the pointer's shape the
  // server read; otherwise the shape that says a click starts it.
  function drawOperating() {
    views.forEach(function(v) {
      var on = operating && v.instance === subscribed;
      v.root.classList.toggle('is-operating', on);
      v.end.hidden = !on;
      if (!on) v.image.style.cursor = '';
      var says = on ? t('ui.workbench.browserOperating', 'Operating (Esc to stop)') : '';
      v.end.title = says;
      if (!v.noticeTimer && v.status.textContent !== says) v.status.textContent = says;
      // Beside an application's name the status is only read out: Stop says it.
      v.status.classList.toggle('is-read-out', on && !v.noticeTimer);
      drawChip(v);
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
      if (v.loadingTimer) clearTimeout(v.loadingTimer);
      views.delete(key);
    });
  }

  // Brings the socket in line with whether the browser can be seen, and
  // with the browser on the desk; a reply ends the operation.
  function refresh() {
    followChat();
    prune();
    if (locked() && operating) endOperation();
    if (deskBrowser() !== null) hideNewBrowser();
    else if (newBrowserShown()) {
      placeNewBrowser();
      newBrowser.address.disabled = locked();
    }
    drawNav();
    if (!browserTabInFront()) {
      close({ keep: true });
    } else if (visible()) {
      cancelGrace();
      if (!socket && !unavailable) askPass();
      else if (socket && subscribed !== deskBrowser()) {
        endOperation();
        showEmpty();
        subscribe();
      }
    } else {
      leaveSight();
    }
  }

  // Out of sight: the operation ends at once; the socket goes after
  // GRACE_MS (a pass asked meanwhile is not used: onPass checks).
  function leaveSight() {
    endOperation();
    if (!socket) {
      close({ keep: true });
      return;
    }
    if (graceTimer) return;
    graceTimer = setTimeout(function() {
      graceTimer = null;
      if (!visible()) close({ keep: true });
    }, GRACE_MS);
  }

  function cancelGrace() {
    if (graceTimer) clearTimeout(graceTimer);
    graceTimer = null;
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
      else if (message.type === 'history') onHistory(message);
      else if (message.type === 'loading') onLoading(message);
      else if (message.type === 'scroll') onScroll(message);
      else if (message.type === 'cursor') onCursor(message);
      else if (message.type === 'address') onAddress(message);
      else if (message.type === 'freeze') onFreeze(message);
      else if (message.type === 'components') onComponents(message);
      else if (message.type === 'local') onLocal(message);
      else if (message.type === 'newer') onNewer(message);
    };
    conn.onclose = function() {
      if (conn !== socket) return;
      unfreeze(false);
      endOperation();
      socket = null;
      stream = null;
      subscribed = null;
      forgetPage();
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

  // keep: the picture drawn last stays (the view only went out of sight).
  function close(options) {
    cancelGrace();
    if (reopenTimer) {
      clearTimeout(reopenTimer);
      reopenTimer = null;
    }
    unfreeze(false);
    endOperation();
    hideDialog();
    var conn = socket;
    socket = null;
    stream = null;
    subscribed = null;
    if (conn) conn.close();
    forgetPage();
    if (options && options.keep && !unavailable) keepPicture();
    else showEmpty();
  }

  function onState(message) {
    // A state of a browser this socket no longer watches.
    if (typeof message.browser === 'number' && message.browser !== subscribed) return;
    unfreeze(false);
    endOperation();
    hideDialog();
    forgetPage();
    if (message.state === 'live') {
      // Attached; nothing is drawn yet (a picture kept from before stays).
      stream = message.stream;
      showsNow(message);
      keepPicture();
      drawNav();
      return;
    }
    stream = null;
    drawNav();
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
    // Frozen for marking: not drawn, only acknowledged.
    if (frozen) {
      send({ type: 'frame-consumed', stream: message.stream, n: message.n });
      return;
    }
    var shown = shownSerial;
    var conn = socket;
    var decoded = new Image();
    decoded.src = 'data:image/jpeg;base64,' + message.data;
    decoded.decode().then(function() {
      if (conn !== socket || shown !== shownSerial || message.stream !== stream) return;
      // Frozen while it decoded: not drawn, only acknowledged (the server
      // sends no other frame until it is, and ends a stream left waiting).
      if (frozen) {
        send({ type: 'frame-consumed', stream: message.stream, n: message.n });
        return;
      }
      var v = current();
      if (!v) return;
      v.image.src = decoded.src;
      v.image.hidden = false;
      v.note.hidden = true;
      v.root.classList.remove('is-stale');
      drawnFrame = { stream: message.stream, n: message.n };
      endOpening();
      drawNav();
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

  // Each kind of dialog: what it says, and its OK and Cancel buttons
  // (an alert has OK only).
  var DIALOGS = {
    alert: { kind: ['browserDialogAlert', 'The page says:'], ok: ['browserDialogOk', 'OK'] },
    confirm: { kind: ['browserDialogConfirm', 'The page asks:'], ok: ['browserDialogOk', 'OK'],
      cancel: ['browserDialogCancel', 'Cancel'] },
    prompt: { kind: ['browserDialogPrompt', 'The page asks for text:'], ok: ['browserDialogOk', 'OK'],
      cancel: ['browserDialogCancel', 'Cancel'], input: true },
    beforeunload: { kind: ['browserDialogLeave', 'The page asks whether to leave it:'],
      ok: ['browserDialogLeaveOk', 'Leave'], cancel: ['browserDialogStay', 'Stay'] }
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
    dialogId = typeof message.id === 'number' ? message.id : null;
    v.dialogKind.textContent = t('ui.workbench.' + kind.kind[0], kind.kind[1]);
    v.dialogOrigin.textContent = typeof message.origin === 'string' ? message.origin : '';
    v.dialogOrigin.hidden = !v.dialogOrigin.textContent;
    v.dialogText.textContent = typeof message.text === 'string' ? message.text : '';
    v.dialogOk.textContent = t('ui.workbench.' + kind.ok[0], kind.ok[1]);
    v.dialogCancel.hidden = !kind.cancel;
    if (kind.cancel) v.dialogCancel.textContent = t('ui.workbench.' + kind.cancel[0], kind.cancel[1]);
    v.dialogInput.value = '';
    v.dialogInput.hidden = !kind.input;
    v.dialog.hidden = false;
    dialogOpen = true;
    drawNav();
  }

  // The user's answer to the page's dialog (accept: OK); the keys take
  // over again while the operation goes on.
  function answerDialog(v, accept) {
    if (stream === null || !dialogOpen || dialogId === null) return;
    var text = accept && !v.dialogInput.hidden ? v.dialogInput.value : '';
    send({ type: 'dialog-answer', stream: stream, id: dialogId, accept: accept, text: text });
    if (operating) focusKeys(v);
  }

  function hideDialog() {
    var was = dialogOpen;
    dialogOpen = false;
    dialogId = null;
    views.forEach(function(v) {
      v.dialog.hidden = true;
      v.dialogText.textContent = '';
    });
    if (was) drawNav();
  }

  function onNotice(message) {
    if (message.stream === stream) tell(message.reason);
  }

  function onHistory(message) {
    var v = current();
    if (message.stream !== stream || !v) return;
    v.canGo = { back: message.back === true, forward: message.forward === true };
    drawNav();
  }

  function onLoading(message) {
    if (message.stream === stream) setLoading(current(), message.loading === true);
  }

  // A step Back or Forward from the toolbar: sent as an input is, on the
  // frame drawn (it starts the operation as a click does).
  function goHistory(v, direction) {
    if (!startable(v) || !v.canGo[direction]) return;
    sendInput(v, { type: 'history', direction: direction });
    focusKeys(v);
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

  // Whether an input may go to the browser of v now (it can be seen, on a
  // frame of the stream drawn); when not because a reply runs or a dialog
  // is open, the item says so.
  function startable(v) {
    if (!v || v.instance !== subscribed || !socket || socket.readyState !== WebSocket.OPEN) return false;
    if (frozenIn(v)) {
      tell('frozen');
      return false;
    }
    // A socket kept while the view is out of sight takes no input.
    if (!visible()) return false;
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
    if (hoverRequest) cancelAnimationFrame(hoverRequest);
    hoverRequest = 0;
    hover = null;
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
    views.forEach(function(v) {
      v.keys.value = '';
      v.keys.classList.remove('is-composing');
      drawKeys(v);
    });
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
    sendInput(v, { type: 'mouse', action: 'move', x: at.x, y: at.y, clicks: 1, modifiers: press.modifiers, buttons: 1 });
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
      sendInput(v, { type: 'mouse', action: 'up', x: where.x, y: where.y, clicks: held.clicks, modifiers: held.modifiers,
        buttons: 0 });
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
      // The picture, or the list below it, which is read with the picture
      // scrolled away.
      var inSight = new Map();
      v.observer = new IntersectionObserver(function(entries) {
        entries.forEach(function(entry) { inSight.set(entry.target, entry.isIntersecting); });
        var seen = Array.from(inSight.values()).some(Boolean);
        if (seen === v.intersecting) return;
        v.intersecting = seen;
        refresh();
      });
      v.observer.observe(v.frame);
      v.observer.observe(v.names);
    }
    // A drag is let go when the image moves or changes its size.
    if (typeof ResizeObserver === 'function') {
      new ResizeObserver(function() {
        releasePress(v);
        drawScrollbar(v);
        if (frozenIn(v)) placeMarkSurface(v);
      }).observe(v.frame);
    }

    img.addEventListener('pointerdown', function(e) {
      if (e.button !== 0 || press) return;
      // The field keeps the focus; the image is not dragged.
      e.preventDefault();
      if (!startable(v)) return;
      var area = areaOf(img);
      var at = area && ratioIn(area, e.clientX, e.clientY, false);
      if (!at) return;
      placeKeys(v, e.clientX, e.clientY);
      focusKeys(v);
      press = { id: e.pointerId, image: img, area: area, at: at, next: null,
        clicks: Math.min(Math.max(e.detail || 1, 1), MAX_CLICKS), modifiers: modifiersOf(e) };
      try { img.setPointerCapture(e.pointerId); } catch (_) {}
      sendInput(v, { type: 'mouse', action: 'down', x: at.x, y: at.y, clicks: press.clicks, modifiers: press.modifiers,
        buttons: 1 });
    });
    img.addEventListener('pointermove', function(e) {
      if (!press) {
        hoverAt(v, e);
        return;
      }
      if (e.pointerId !== press.id) return;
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
    // The text being composed shows in the field, where the browser was
    // pressed; the input method shows its choices next to it.
    keys.addEventListener('compositionstart', function() { composeIn(v, true); });
    keys.addEventListener('compositionupdate', function() { drawKeys(v); });
    keys.addEventListener('compositionend', function(e) {
      var text = e.data || '';
      keys.value = '';
      composeIn(v, false);
      committed = text;
      // An input event of the same commit may follow; it is not sent again.
      setTimeout(function() { committed = null; }, 0);
      sendText(v, text);
    });
    keys.addEventListener('input', function(e) {
      if (composing || e.isComposing) {
        drawKeys(v);
        return;
      }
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
    // Moving to the page's dialog keeps the operation; the dialog is
    // answered within it.
    keys.addEventListener('blur', function(e) {
      if (dialogOpen && e.relatedTarget && v.dialog.contains(e.relatedTarget)) return;
      if (operating) endOperation();
    });
    // Enter on the item moves into it, ready for keys.
    v.root.addEventListener('keydown', function(e) {
      // Esc stops drawing a mark (or closes the look's menu).
      if (e.key === 'Escape' && v.pointing && v.pointing.escape()) {
        e.preventDefault();
        return;
      }
      if (e.target !== v.root || (e.key !== 'Enter' && e.key !== ' ')) return;
      e.preventDefault();
      focusKeys(v);
    });
    v.end.addEventListener('click', function() { stopFromItem(v); });
    v.resume.addEventListener('click', function() { if (frozenIn(v)) unfreeze(true); });
    wireScrollbar(v);
    v.back.addEventListener('click', function() { goHistory(v, 'back'); });
    v.forward.addEventListener('click', function() { goHistory(v, 'forward'); });
    v.dialogOk.addEventListener('click', function() { answerDialog(v, true); });
    v.dialogCancel.addEventListener('click', function() { answerDialog(v, false); });
    v.dialogInput.addEventListener('keydown', function(e) {
      if (e.isComposing || e.keyCode === 229) return;
      if (e.key === 'Enter') { e.preventDefault(); answerDialog(v, true); }
      else if (e.key === 'Escape') { e.preventDefault(); answerDialog(v, false); }
    });
    // Leaving the dialog for anything but the keys ends the operation, as
    // leaving the keys does.
    v.dialog.addEventListener('focusout', function(e) {
      var to = e.relatedTarget;
      if (to && (v.dialog.contains(to) || to === v.keys)) return;
      if (operating) endOperation();
    });
  }

  // Where the AI pressed in the browser (agent_press: x and y as fractions
  // of the viewport): a short mark over the picture, gone after
  // PRESS_MARK_MS. Nothing when that browser is not drawn.
  var PRESS_MARK_MS = 1200;
  function markPress(message) {
    var v = views.get(message.browser);
    if (!v || v.image.hidden || !(message.x >= 0 && message.x <= 1 && message.y >= 0 && message.y <= 1)) return;
    var area = areaOf(v.image);
    if (!area) return;
    var box = v.frame.getBoundingClientRect();
    var dot = el('div', 'work-screen-agent-press');
    dot.setAttribute('aria-hidden', 'true');
    dot.style.left = (area.left - box.left + message.x * area.width) + 'px';
    dot.style.top = (area.top - box.top + message.y * area.height) + 'px';
    v.frame.appendChild(dot);
    setTimeout(function() { dot.remove(); }, PRESS_MARK_MS);
  }

  // The question about a button (press_offer: offer_id, text, host,
  // seconds) and its end (press_closed: offer_id, state). The answer goes
  // to the server with the offer's id only; the server presses what the
  // offer kept. One question at a time: a new one takes the place of the
  // one before.
  var ASK_CLOSED_MS = 4000;
  var ASK_ANSWER_MS = 45000;
  var asked = null;
  // The offer allowed, until the server says what became of it.
  var allowed = null;
  var askTimer = null;
  function pressText(key, fallback, text) {
    return t('ui.browserPress.' + key, fallback).replace('{text}', function() { return text; });
  }
  function clearAsk(v) {
    if (askTimer !== null) { clearTimeout(askTimer); askTimer = null; }
    if (v) { v.ask.hidden = true; v.ask.replaceChildren(); }
  }
  function answerAsk(v, offer, answer) {
    if (asked !== offer) return;
    asked = null;
    if (typeof window.safeWsSend === 'function') {
      window.safeWsSend({ message: 'BROWSER_PRESS_LIVE', offer_id: offer.offer_id, answer: answer });
    }
    if (answer === 'allow') {
      clearAsk(null);
      allowed = offer;
      v.ask.querySelectorAll('button').forEach(function(button) { button.disabled = true; });
      askTimer = setTimeout(function() {
        askTimer = null;
        if (allowed === offer) { allowed = null; clearAsk(v); }
      }, ASK_ANSWER_MS);
    } else {
      closeAsk(v, offer.text, 'declined');
    }
  }
  function showAsk(v, offer) {
    clearAsk(v);
    var detail = el('div', 'work-screen-live-ask-text',
      pressText('detail', 'The AI would press "{text}" on the page in the work screen\'s browser.', offer.text));
    var parts = [detail];
    if (offer.host) parts.unshift(el('strong', 'work-screen-live-ask-host', offer.host));
    var allow = el('button', 'btn btn-sm btn-primary', t('ui.browserPress.ask', 'Allow this'));
    allow.type = 'button';
    var skip = el('button', 'btn btn-sm btn-secondary', t('ui.browserPress.skip', 'Set aside'));
    skip.type = 'button';
    var choices = el('div', 'offer-choices');
    choices.append(allow, skip);
    parts.push(choices);
    v.ask.replaceChildren.apply(v.ask, parts);
    v.ask.hidden = false;
    allow.addEventListener('click', function() { answerAsk(v, offer, 'allow'); });
    skip.addEventListener('click', function() { answerAsk(v, offer, 'skip'); });
    askTimer = setTimeout(function() {
      askTimer = null;
      if (asked !== offer) return;
      asked = null;
      closeAsk(v, offer.text, 'expired');
    }, offer.seconds * 1000);
  }
  // What became of the question, for a moment, in place of its buttons.
  function closeAsk(v, text, state) {
    clearAsk(v);
    var line = state === 'pressed'
      ? pressText('accepted', 'You let the AI press "{text}".', text)
      : pressText('declined', 'The AI did not press "{text}".', text);
    v.ask.replaceChildren(el('div', 'work-screen-live-ask-text', line));
    v.ask.hidden = false;
    askTimer = setTimeout(function() { askTimer = null; clearAsk(v); }, ASK_CLOSED_MS);
  }
  function onPressOffer(message) {
    if (typeof message.offer_id !== 'string' || typeof message.text !== 'string' || !(message.seconds > 0)) return;
    var before = asked && views.get(asked.browser);
    if (before) clearAsk(before);
    allowed = null;
    asked = { browser: message.browser, offer_id: message.offer_id, text: message.text,
              host: typeof message.host === 'string' ? message.host : '', seconds: message.seconds };
    var v = views.get(message.browser);
    if (v) showAsk(v, asked);
  }
  function onPressClosed(message) {
    var offer = [asked, allowed].find(function(o) { return o && o.offer_id === message.offer_id; });
    if (!offer) return;
    if (asked === offer) asked = null;
    if (allowed === offer) allowed = null;
    var v = views.get(offer.browser);
    if (v) closeAsk(v, offer.text, message.state);
  }

  // A message for the work screen on the chat socket. The browser is an
  // item of the workbench, brought forward there for the tab that opened
  // it (workbench.js), which then subscribes to it; when the work screen
  // was full, the user is told.
  function onChatEvent(message) {
    if (message.event === 'agent_press') {
      markPress(message);
      return;
    }
    if (message.event === 'press_offer') {
      onPressOffer(message);
      return;
    }
    if (message.event === 'press_closed') {
      onPressClosed(message);
      return;
    }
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

  // Marks drawn on the frame and not yet sent hold the Browser tab in
  // front (the work screen's tabs ask when the user moves; none when the
  // model takes no images, as no mark could go).
  function marksPending() {
    var f = frozen;
    if (!f || !f.v.pointing || f.v.pointing.marks().length === 0) return false;
    var wb = workbench();
    return !(wb && typeof wb.takesImages === 'function' && !wb.takesImages());
  }

  function registerMarks() {
    var wb = workbench();
    if (wb && typeof wb.registerMarks === 'function') wb.registerMarks('browser', marksPending);
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', registerMarks);
  else registerMarks();

  window.WorkScreen = {
    refresh: refresh,
    view: view,
    onPass: onPass,
    onChatEvent: onChatEvent,
    openBrowser: openBrowser,
    onNoKeptPage: onNoKeptPage,
    marksNow: marksNow,
    marksPending: marksPending,
    // The address the browser (instance) shows now, as the server said it
    // ('' when not known or not a web page).
    addressOf: function(instance) {
      var v = views.get(instance);
      return v ? v.address.dataset.shown || '' : '';
    },
    // The address did not open in the browser: failure says why (none for
    // one put on the work screen as a file).
    onOpenUrlDone: function(failure) {
      setLoading(current(), false);
      if (failure) finishOpening(failure);
      else endOpening();
    },
    // How a request about the application went (workbench_app).
    appRequest: appRequest,
    onAppDone: appAnswered,
    // The chat socket (re)opened: a pass asked on the one before is not answered.
    onChatSocketOpen: function() {
      asking = false;
      appAnswered(appAsked);
      refresh();
    },
    // For tests.
    drawnArea: drawnArea,
    thumbOf: thumbOf,
    ratioIn: ratioIn
  };

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = window.WorkScreen;
  }
})();

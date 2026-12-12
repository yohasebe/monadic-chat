// Disable various Electron warnings
process.env.ELECTRON_DISABLE_SECURITY_WARNINGS = '1';
process.env.ELECTRON_NO_ATTACH_CONSOLE = '1';
process.env.ELECTRON_ENABLE_LOGGING = '0';
process.env.ELECTRON_DEBUG_EXCEPTION_LOGGING = '0';

const { app, dialog, shell, Menu, Tray, BrowserWindow, ipcMain, nativeTheme, nativeImage, powerMonitor, clipboard, Notification } = require('electron');
const updater = require('./updater');
const { injectUpdateButton } = require('./update-ui');
// electron-context-menu is ESM-only; loaded dynamically in app.whenReady()
let extendedContextMenu = null;
const i18n = require('./i18n');
// SSOT for Python install options + Privacy/Extractor language lists.
// See `app/install_options.config.js` for the schema and the contract
// with `app/settings.html`'s build-state badges.
const installOptions = require('./install_options.config');
const opReferences = require('./op_references');
const { onUnlessFalse } = require('./setting_values');
const keyCheck = require('./key_check');
const helpData = require('./help_data');
const appSecret = require('./app_secret');
const { createRevealHandler, createTrashHandler, showSharedPath, NO_ANSWER } = require('./shared_folder_reveal');
const { copyAddressItems } = require('./context_menu_copy');
const { createPullProgress } = require('./pull_progress');
const { statusAfterClose } = require('./command_status');
const { writeStreamNoFollow, readStreamNoFollow, openReadNoFollow } = require('./no_follow_files');
const { monadicShEnv, monadicInvocation } = require('./monadic_env');
const { keepWarnings, createLineBuffer, versionsIn, translateConsole } = require('./build_output');
const designTokens = require('./design_tokens');
const { createThemeSync } = require('./theme_sync');
const { createFitHandler } = require('./fit_window');
const { createConsoleHistory, isReloadInput } = require('./console_history');

// Splash window for updates
let updateSplashWindow = null;

// Update splash disabled

// Disable hardware acceleration to reduce issues on some systems
app.disableHardwareAcceleration();

// Single instance lock
const gotTheLock = app.requestSingleInstanceLock();

let metRequirements = false;

if (!gotTheLock) {
  app.quit();
} else {
  app.on('second-instance', () => {
    // Someone tried to run a second instance, we should focus our window.
    if (mainWindow) {
      if (mainWindow.isMinimized()) mainWindow.restore();
      mainWindow.focus();
    }
  });
}

// app.commandLine.appendSwitch('no-sandbox');
app.name = 'Monadic Chat';

// if (process.platform === 'darwin') {
//   app.commandLine.appendSwitch('no-sound');
// }

// Allow autoplay of audio without user gesture in internal browser (Electron webview)
app.commandLine.appendSwitch('autoplay-policy', 'no-user-gesture-required');

// Audio configuration for all platforms
if (process.platform === 'darwin') {
  // macOS: Disable AudioServiceOutOfProcess to run audio in the main process
  // This prevents the separate audio helper process from interfering with
  // system-wide audio (e.g., other apps like PowerPoint playing audio)
  app.commandLine.appendSwitch('enable-features', 'WebRtcHWH264Encoding');
  app.commandLine.appendSwitch('disable-features', 'AudioServiceOutOfProcess');
} else {
  // Other platforms: Enable hardware audio acceleration
  app.commandLine.appendSwitch('enable-features', 'AudioServiceHWAVAudioIO,WebRtcHWH264Encoding');
}

const { exec, execSync, execFileSync, spawn } = require('child_process');
const path = require('path');
const fs = require('fs');
const os = require('os');
const https = require('https');
const net = require('net');
const crypto = require('crypto');

// Add debug mode for troubleshooting statusIndicator issues
const debugStatusIndicator = false;

let tray = null;
let justLaunched = true;
let currentStatus = 'Stopped';
let isQuitting = false;
let contextMenu = null;
let initialLaunch = true;
let lastUpdateCheckResult = null; // Store the last update check result
let lastKnownLatestVersion = null; // Latest version from the most recent check (for the inline download button)
// Preference for browser launch: 'external' or 'internal'
// Default browser mode: 'internal' for internal Electron view
let browserMode = 'internal';
// Menu Bar Mode: tracks whether the user enabled menu-bar-only mode (macOS)
let menuBarModeActive = false;

// Internal browser window reference and opener
let webviewWindow = null;
// Answers that finish while the Web UI window is hidden (background_reply.js).
const { BackgroundReplyState } = require('./background_reply');
const backgroundReply = new BackgroundReplyState();
// Notices shown and not yet dismissed (kept so they are not collected), with
// the page generation each was made for.
const backgroundNotices = new Map();
// Closing, hiding and showing the Web UI window
// (background_reply_controller.js); main passes in what touches Electron.
const { createBackgroundReplyController } = require('./background_reply_controller');
const backgroundReplyController = createBackgroundReplyController({
  state: backgroundReply,
  getWindow: () => webviewWindow,
  send: (channel, payload) => {
    if (webviewWindow && !webviewWindow.isDestroyed()) webviewWindow.webContents.send(channel, payload);
  },
  apply: ({ muted, throttle }) => {
    if (!webviewWindow || webviewWindow.isDestroyed()) return;
    webviewWindow.webContents.setAudioMuted(muted);
    webviewWindow.webContents.setBackgroundThrottling(throttle);
  },
  askToClose: async (win) => {
    const result = await dialog.showMessageBox(win, {
      type: 'warning',
      buttons: [i18n.t('menu.closeWebUI'), i18n.t('dialogs.cancel')],
      defaultId: 1,
      cancelId: 1,
      noLink: true,
      title: i18n.t('dialogs.backgroundHoldFailedTitle'),
      message: i18n.t('dialogs.backgroundHoldFailedTitle'),
      detail: i18n.t('dialogs.backgroundHoldFailedMessage')
    });
    return result.response === 0;
  },
  notify: (noticeKey, binding) => showBackgroundNotice(noticeKey, binding),
  closeNotices: () => closeBackgroundNotices(),
  menuChanged: () => updateContextMenu()
});
// noVNC viewer window reference
let novncWindow = null;
// State for in-page search to filter invisible matches
// State for in-page search (filtering invisible matches)
let findState = { term: '', forward: true, requestId: null };
const allowedLocalHosts = new Set(['localhost:4567', '127.0.0.1:4567']);

// Whether a URL is one of the app's own pages (http on an allowed host).
function isAppUrl(value) {
  try {
    const u = new URL(value);
    return u.protocol === 'http:' && allowedLocalHosts.has(`${u.hostname}:${u.port || '80'}`);
  } catch (_) {
    return false;
  }
}

// The policy the app window adds to every response of the app's server.
const APP_CSP = [
  "default-src 'self' http://localhost:4567 http://127.0.0.1:4567",
  "script-src 'self' 'unsafe-inline' 'unsafe-eval' blob: http://localhost:4567 http://127.0.0.1:4567",
  "style-src 'self' 'unsafe-inline' http://localhost:4567 http://127.0.0.1:4567",
  "style-src-elem 'self' 'unsafe-inline' http://localhost:4567 http://127.0.0.1:4567",
  "font-src 'self' data: http://localhost:4567 http://127.0.0.1:4567",
  "img-src 'self' data: blob: http://localhost:4567 http://127.0.0.1:4567",
  "connect-src 'self' ws://localhost:4567 ws://127.0.0.1:4567 http://localhost:4567 http://127.0.0.1:4567 https://paulrosen.github.io",
  "media-src 'self' data: blob: http://localhost:4567 http://127.0.0.1:4567",
  "worker-src 'self' blob: http://localhost:4567 http://127.0.0.1:4567",
  "child-src 'self' blob: http://localhost:4567 http://127.0.0.1:4567",
  "object-src 'none'"
].join('; ');

// The headers of a response of the app's server with the app's policy
// added. A policy the server sent is kept beside it (every policy of a
// response applies, so a response the server locked down, such as a
// worker or a file served in a sandbox, stays as the server made it).
// Other responses are left as they are.
function withAppPolicy(headers, url) {
  if (!isAppUrl(url)) return headers;
  const out = {};
  const sent = [];
  Object.keys(headers || {}).forEach((name) => {
    if (name.toLowerCase() === 'content-security-policy') {
      [].concat(headers[name]).forEach((value) => { if (value) sent.push(String(value)); });
    } else {
      out[name] = headers[name];
    }
  });
  out['Content-Security-Policy'] = [...sent, APP_CSP];
  return out;
}
function openWebViewWindow(url, forceReload = false) {
  if (webviewWindow && !webviewWindow.isDestroyed()) {
    if (forceReload) {
      // Force reload for restart
      webviewWindow.webContents.reload();
    }
    showWebViewWindow();
    return;
  }

  // Create a custom session for the WebView with specific permissions
  const { session } = require('electron');
  const customSession = session.fromPartition('persist:monadicchat', {
    cache: true
  });

  // The server takes requests that carry the app's secret only: the session
  // adds it to the window's requests to the server (app_secret.js).
  appSecret.attachTo(customSession);

  // The Origin header is left as the page sent it. The server refuses
  // changes and WebSocket connections whose Origin is not its own, so
  // writing the local origin in here would let any page loaded in this
  // window pass as the app.

  // The app's policy on every response of the app's server, beside any the
  // server sent (withAppPolicy).
  customSession.webRequest.onHeadersReceived(
    { urls: ['http://localhost:4567/*', 'http://127.0.0.1:4567/*'] },
    (details, callback) => {
      let responseHeaders = details.responseHeaders;
      try {
        responseHeaders = withAppPolicy(details.responseHeaders, details.url);
      } catch (e) {
        console.warn('Failed to apply CSP for response', e);
      }
      callback({ responseHeaders });
    }
  );

  // 1280x800 fits most screens. On a smaller one the window is maximized
  // instead: the window manager knows where docks and panels are, while the
  // work area Electron reports can include them (on Wayland it is the whole
  // screen), so a size computed from it still opened partly off-screen on a
  // 1024-wide Ubuntu desktop. Use the display the console window is on.
  const { screen } = require('electron');
  const display = (mainWindow && !mainWindow.isDestroyed())
    ? screen.getDisplayMatching(mainWindow.getBounds())
    : screen.getPrimaryDisplay();
  const { width: workWidth, height: workHeight } = display.workAreaSize;
  const smallScreen = workWidth < 1280 || workHeight < 800;
  webviewWindow = new BrowserWindow({
    width: Math.max(412, Math.min(1280, workWidth)),
    height: Math.max(600, Math.min(800, workHeight)),
    // Prevent width below 320px; mobile styles apply below 1024px
    minWidth: 412,
    minHeight: 600,
    title: 'Monadic Chat',
    // Add background color to match web app theme - at the correct level
    backgroundColor: '#DCDCDC',
    webPreferences: {
      preload: path.join(__dirname, 'webview-preload.js'),
      nodeIntegration: false,
      contextIsolation: true,
      spellcheck: false, // Disable spellcheck as it can interfere with keyboard events
      // Use custom session with proper security
      session: customSession,
      webSecurity: true, // Re-enable web security
      allowRunningInsecureContent: false,
      // Only enable DevTools in development mode
      devTools: !app.isPackaged
    }
  });
  if (smallScreen) webviewWindow.maximize();
  // Set permission request handler to auto-approve media access requests
  webviewWindow.webContents.session.setPermissionRequestHandler((webContents, permission, callback, details) => {
    const allowedPermissions = ['media', 'microphone', 'audioCapture'];

    try {
      const requestingUrl = details.requestingUrl || details.embedder;
      const origin = requestingUrl ? new URL(requestingUrl) : null;
      const host = origin ? `${origin.hostname}:${origin.port || (origin.protocol === 'https:' ? '443' : '80')}` : '';
      const isLocalAllowed = origin && allowedLocalHosts.has(host);

      // Not while the window is held in the background (closed during an answer).
      if (allowedPermissions.includes(permission) && backgroundReplyController.blocksMedia()) {
        callback(false);
        return;
      }
      if (allowedPermissions.includes(permission) && isLocalAllowed) {
        console.log(`Approving permission request for: ${permission} from ${host}`);
        callback(true);
        return;
      }
    } catch (e) {
      console.warn('Permission handler error', e);
    }

    // Deny other permission requests
    callback(false);
  });
  
  // Clear cache to ensure fresh CSS load
  webviewWindow.webContents.session.clearCache();

  webviewWindow.loadURL(url);

  // This window shows the app only. A link or redirect to anywhere else
  // opens in the system browser instead, so no other site's page runs here.
  webviewWindow.webContents.on('will-navigate', (event, navUrl) => {
    if (!isAppUrl(navUrl)) {
      event.preventDefault();
      if (navUrl.startsWith('https:') || navUrl.startsWith('http:')) {
        shell.openExternal(navUrl);
      }
    }
  });
  webviewWindow.webContents.on('will-redirect', (event, navUrl) => {
    if (!isAppUrl(navUrl)) event.preventDefault();
  });

  // Prevent blank windows from opening (e.g., image clicks in lightbox)
  webviewWindow.webContents.setWindowOpenHandler(({ url }) => {
    if (url.startsWith('https:') || url.startsWith('http:')) {
      shell.openExternal(url);
    }
    return { action: 'deny' };
  });

  // Open DevTools only if debugging
  if (process.env.DEBUG_CSS) {
    webviewWindow.webContents.openDevTools();
  }
  
  // Set interface language when page loads
  webviewWindow.webContents.on('did-finish-load', () => {
    const envPath = getEnvPath();
    if (envPath) {
      const envConfig = readEnvFile(envPath);
      const uiLanguage = envConfig.UI_LANGUAGE || 'en';
      webviewWindow.webContents.executeJavaScript(`
        document.cookie = "ui-language=${uiLanguage}; path=/; max-age=31536000";
        if (window.webUIi18n) {
          window.webUIi18n.setLanguage('${uiLanguage}');
        }
      `);
    }
  });
  
  // Filter out invisible matches: skip zero-sized selections
  webviewWindow.webContents.on('found-in-page', (event, result) => {
    // Only handle our own search requests
    if (result.requestId !== findState.requestId) return;
    // Ignore final update events
    if (result.finalUpdate) return;
    // Only skip when we have an active match
    if (result.activeMatchOrdinal && result.activeMatchOrdinal > 0) {
      const rect = result.selectionRect;
      // If selection has no size, skip this match
      if (!rect || rect.width === 0 || rect.height === 0) {
        webviewWindow.webContents.findInPage(findState.term, { forward: findState.forward, findNext: true });
      }
    }
  });
  // Custom menu is set further down in the code
  // Inject a floating button into the web page to bring the main window to front
  webviewWindow.webContents.on('dom-ready', () => {
    // Explicitly request microphone permission when the DOM is ready
    // Use a timeout to ensure the page is fully loaded before requesting permissions
    setTimeout(() => {
      webviewWindow.webContents.executeJavaScript('window.electronAPI.requestMediaPermissions()').then(result => {
        console.log('Media permissions request result:', result);
      }).catch(err => {
        console.error('Failed to request media permissions:', err);
      });
    }, 1000);
    
    const injectButtonJS = `
      (function() {
        const container = document.createElement('div');
        container.style.position = 'fixed';
        container.style.bottom = '10px';
        container.style.right = '10px';
        container.style.display = 'flex';
        container.style.gap = '6px';
        container.style.zIndex = '9999';
        // Initial transform to counteract zoom when factor = 1
        container.style.transform = 'scale(1)';
        container.style.transformOrigin = 'bottom right';

        // Two groups of the shared tool buttons (buttons.css): the page's
        // zoom, and leaving the page (start over, the console).
        function makeBtn(iconClass, onClick, tooltip) {
          const btn = document.createElement('button');
          btn.type = 'button';
          btn.className = 'btn btn-sm btn-tool btn-icon';
          // Use string concatenation to avoid nested template literals
          btn.innerHTML = '<i class="' + iconClass + '" aria-hidden="true"></i>';
          btn.title = tooltip;
          btn.setAttribute('aria-label', tooltip);
          btn.onclick = onClick;
          return btn;
        }
        function makeGroup(buttons) {
          const group = document.createElement('div');
          group.className = 'btn-panel btn-fab';
          buttons.forEach((btn) => group.appendChild(btn));
          return group;
        }

        container.appendChild(makeGroup([
          makeBtn('fa-solid fa-magnifying-glass-plus', () => window.electronAPI.zoomIn(), 'Zoom In'),
          makeBtn('fa-solid fa-magnifying-glass-minus', () => window.electronAPI.zoomOut(), 'Zoom Out'),
          makeBtn('fa-solid fa-magnifying-glass', () => window.electronAPI.zoomReset(), 'Reset Zoom')
        ]));
        container.appendChild(makeGroup([
          makeBtn('fa-solid fa-arrows-rotate', () => {
            if(confirm('Reset All will clear all data and return to the initial state, including app selection. Continue?')) {
              window.electronAPI.resetWebUI();
            }
          }, 'Reset All'),
          makeBtn('fa-solid fa-terminal', () => window.electronAPI.focusMainWindow(), 'Monadic Chat Console')
        ]));

        // The grip moves the buttons where they cover nothing: dragged, or
        // with the arrow keys (Shift: farther, Home: back to the corner).
        // Their place (from the window's bottom right) is kept for the next
        // page, and never leaves the window.
        const PLACE_KEY = 'monadic.floatingTools.place';
        const MARGIN = 10;
        let place = { right: MARGIN, bottom: MARGIN };
        try {
          const kept = JSON.parse(window.localStorage.getItem(PLACE_KEY) || 'null');
          if (kept && Number.isFinite(kept.right) && Number.isFinite(kept.bottom)) place = kept;
        } catch (_) { /* not kept: the corner */ }
        function keepPlace() {
          try { window.localStorage.setItem(PLACE_KEY, JSON.stringify(place)); } catch (_) { /* the corner next time */ }
        }
        // The place drawn, inside the window at the page's zoom.
        function putAt(next) {
          const box = container.getBoundingClientRect();
          const most = (size, own) => Math.max(0, size - own);
          place = {
            right: Math.round(Math.min(most(window.innerWidth, box.width), Math.max(0, next.right))),
            bottom: Math.round(Math.min(most(window.innerHeight, box.height), Math.max(0, next.bottom)))
          };
          container.style.right = place.right + 'px';
          container.style.bottom = place.bottom + 'px';
        }
        const grip = makeBtn('fa-solid fa-grip-vertical', () => {}, 'Move these buttons (drag, or the arrow keys)');
        grip.classList.add('btn-fab-grip');
        grip.style.cursor = 'move';
        grip.style.touchAction = 'none';
        grip.addEventListener('pointerdown', (e) => {
          if (e.button !== 0) return;
          e.preventDefault();
          const from = { x: e.clientX, y: e.clientY, right: place.right, bottom: place.bottom };
          if (grip.setPointerCapture) grip.setPointerCapture(e.pointerId);
          const move = (ev) => putAt({ right: from.right - (ev.clientX - from.x), bottom: from.bottom - (ev.clientY - from.y) });
          const stop = () => {
            grip.removeEventListener('pointermove', move);
            grip.removeEventListener('pointerup', stop);
            grip.removeEventListener('pointercancel', stop);
            keepPlace();
          };
          grip.addEventListener('pointermove', move);
          grip.addEventListener('pointerup', stop);
          grip.addEventListener('pointercancel', stop);
        });
        grip.addEventListener('keydown', (e) => {
          const by = e.shiftKey ? 50 : 10;
          const steps = { ArrowLeft: [by, 0], ArrowRight: [-by, 0], ArrowUp: [0, by], ArrowDown: [0, -by] };
          if (e.key === 'Home') putAt({ right: MARGIN, bottom: MARGIN });
          else if (steps[e.key]) putAt({ right: place.right + steps[e.key][0], bottom: place.bottom + steps[e.key][1] });
          else return;
          e.preventDefault();
          keepPlace();
        });
        container.insertBefore(grip, container.firstChild);

        document.body.appendChild(container);
        putAt(place);
        window.addEventListener('resize', () => putAt(place));
        // Adjust overlay container on zoom change: the buttons keep their
        // size on the screen, and their place stays inside the window.
        if (window.electronAPI && typeof window.electronAPI.onZoomChanged === 'function') {
          window.electronAPI.onZoomChanged((_event, factor) => {
            const scale = 1 / factor;
            // Use string concatenation to avoid nested template literals
            container.style.transform = 'scale(' + scale + ')';
            container.style.transformOrigin = 'bottom right';
            putAt(place);
          });
        }
      })();
    `;
    webviewWindow.webContents.executeJavaScript(injectButtonJS).catch(err => {
      console.error('Failed to inject focus button:', err);
    });
  });
  // Use the global application menu for edit/view roles
  
  // Register built-in shortcuts but don't intercept most keyboard events
  webviewWindow.webContents.on('before-input-event', (event, input) => {
    // Only intercept fullscreen toggle to make sure it works
    const isMac = process.platform === 'darwin';
    if (input.type === 'keyDown') {
      // Handle Mac minimize shortcut (Cmd+m)
      if (isMac && input.meta && !input.control && input.key.toLowerCase() === 'm') {
        webviewWindow.minimize();
        event.preventDefault();
        return;
      }
      // Handle Mac close window shortcut (Cmd+w)
      if (isMac && input.meta && !input.control && input.key.toLowerCase() === 'w') {
        webviewWindow.close();
        event.preventDefault();
        return;
      }
      // OS-specific fullscreen shortcuts
      if (isMac && input.control && input.meta && input.key.toLowerCase() === 'f') {
        const isFullScreen = webviewWindow.isFullScreen();
        webviewWindow.setFullScreen(!isFullScreen);
        event.preventDefault();
        return;
      } else if (!isMac && input.key === 'F11') {
        const isFullScreen = webviewWindow.isFullScreen();
        webviewWindow.setFullScreen(!isFullScreen);
        event.preventDefault();
        return;
      }
      // Handle zoom shortcuts only; let edit shortcuts fall through
      if (input.meta || input.control) {
        const key = input.key.toLowerCase();
        if (key === '+' || key === '=' || (input.shift && key === ';')) {
          // Handle zoom in: Cmd/Ctrl + '+' or '=' or ';' (with shift for Japanese keyboard)
          const wc = webviewWindow.webContents;
          const current = wc.getZoomFactor();
          Promise.resolve(current).then(f => {
            const newFactor = f + 0.1;
            wc.setZoomFactor(newFactor);
            wc.send('zoom-changed', newFactor);
          });
          event.preventDefault();
          return;
        } else if (key === '-') {
          // Handle zoom out: Cmd/Ctrl + '-'
          const wc = webviewWindow.webContents;
          const current = wc.getZoomFactor();
          Promise.resolve(current).then(f => {
            const newFactor = f - 0.1;
            wc.setZoomFactor(newFactor);
            wc.send('zoom-changed', newFactor);
          });
          event.preventDefault();
          return;
        } else if (key === '0') {
          // Handle zoom reset: Cmd/Ctrl + '0'
          const wc = webviewWindow.webContents;
          const defaultFactor = 1.0;
          wc.setZoomFactor(defaultFactor);
          wc.send('zoom-changed', defaultFactor);
          event.preventDefault();
          return;
        }
      }
      // Let all other keyboard events pass through to the webview
    }
  });
  // Closing hides the window: the conversation stays, and an answer still
  // running comes in.
  webviewWindow.on('close', (event) => {
    const allowed = backgroundReplyController.onClose({
      quitting: forceQuit,
      updating: !!(updater.isInstallInProgress && updater.isInstallInProgress())
    });
    if (!allowed) event.preventDefault();
  });
  webviewWindow.webContents.on('did-start-navigation', (details) => {
    if (details && details.isMainFrame && !details.isSameDocument) backgroundReplyController.pageNavigating();
  });
  webviewWindow.webContents.on('render-process-gone', () => backgroundReplyController.pageCrashed());
  webviewWindow.on('closed', () => {
    webviewWindow = null;
    backgroundReplyController.windowClosed();
  });
}

// Show the Web UI window again: from the tray, a notice, or opening it.
function showWebViewWindow() {
  backgroundReplyController.show();
}

// Close the Web UI window for good, also while an answer is running.
function closeWebViewWindow() {
  if (webviewWindow && !webviewWindow.isDestroyed()) webviewWindow.destroy();
}

function backgroundNoticesEnabled() {
  try {
    return onUnlessFalse((loadSettings() || {}).BACKGROUND_REPLY_NOTIFICATIONS);
  } catch (_) {
    return true;
  }
}

function closeBackgroundNotices() {
  for (const notice of backgroundNotices.keys()) {
    try { notice.close(); } catch (_) { /* already gone */ }
  }
  backgroundNotices.clear();
}

// A fixed text only: nothing of the conversation goes into a notice. A
// click shows the window only if it is the same window and the notice still
// applies to its page (background_reply_controller.js).
function showBackgroundNotice(messageKey, binding) {
  if (!webviewWindow || !backgroundNoticesEnabled() || !Notification.isSupported()) return;
  const notice = new Notification({ title: 'Monadic Chat', body: i18n.t(`messages.${messageKey}`), silent: false });
  backgroundNotices.set(notice, { win: webviewWindow, binding });
  const forget = () => backgroundNotices.delete(notice);
  notice.on('click', () => {
    const made = backgroundNotices.get(notice);
    forget();
    if (!made || made.win !== webviewWindow || made.win.isDestroyed()) return;
    if (backgroundReplyController.noticeStillApplies(made.binding)) showWebViewWindow();
  });
  notice.on('close', forget);
  notice.on('failed', forget);
  notice.show();
}

// Messages from the Web UI's own top frame only.
function fromWebViewPage(event) {
  return !!(webviewWindow && !webviewWindow.isDestroyed() && event.sender === webviewWindow.webContents &&
    event.senderFrame === event.sender.mainFrame && isAppUrl(event.senderFrame.url));
}

ipcMain.on('background-reply:ready', (event) => {
  if (!fromWebViewPage(event)) return;
  event.sender.send('background-reply:hello', backgroundReplyController.onReady());
});

// What the page sends is checked for its form here; which page and which
// operation it answers, in the controller.
function pageInfo(info) {
  if (!info || typeof info !== 'object') return null;
  return {
    generation: info.generation,
    op: info.op,
    running: info.running,
    pending: info.pending
  };
}

ipcMain.on('background-reply:report', (event, info) => {
  if (fromWebViewPage(event)) backgroundReplyController.onReport(pageInfo(info));
});
ipcMain.on('background-reply:held', (event, info) => {
  if (fromWebViewPage(event)) backgroundReplyController.onHeld(pageInfo(info));
});
ipcMain.on('background-reply:released', (event, info) => {
  if (fromWebViewPage(event)) backgroundReplyController.onReleased(pageInfo(info));
});
ipcMain.on('background-reply:finished', (event, info) => {
  if (!fromWebViewPage(event) || !info || typeof info !== 'object') return;
  backgroundReplyController.onFinished({
    generation: info.generation,
    requestId: typeof info.requestId === 'string' ? info.requestId.slice(0, 64) : '',
    outcome: ['done', 'no_reply', 'lost'].includes(info.outcome) ? info.outcome : 'no_reply'
  });
});


let dockerInstalled = false;
// Set when the requirements check found no Docker CLI. The periodic status
// check only runs once Docker is installed, so without this the status kept
// reading "Checking" for as long as the app was open.
let dockerMissing = false;
// The install guidance waits for the periodic status check: the first
// requirements check runs before the console page has loaded, and a message
// written then never reaches it.
let dockerMissingNoticePending = false;

// Docker was not found: say so in the status and in the console, not only in
// a dialog that is gone once closed. Start stays enabled because it runs the
// check again, so installing Docker while the app is open needs no restart.
function reportDockerMissing() {
  dockerMissing = true;
  dockerMissingNoticePending = true;
}

function showDockerMissingNotice() {
  dockerMissingNoticePending = false;
  const platform = ['win32', 'darwin'].includes(process.platform) ? process.platform : 'linux';
  writeToScreen(formatMessage('warning', `messages.dockerNotInstalled.${platform}`) + '<hr />');
}
let wsl2Installed = false;

// PATH with the folders a Docker CLI is installed in on macOS, after the
// app's own (the same folders monadic.sh adds).
function dockerSearchPath() {
  const extra = ['/usr/local/bin', '/opt/homebrew/bin', path.join(os.homedir(), '.docker', 'bin')];
  return [process.env.PATH || '', ...extra].filter(Boolean).join(':');
}

let dotenv;
if (app.isPackaged) {
  dotenv = require('dotenv');
} else {
  dotenv = require('dotenv');
}

const iconDir = app.isPackaged
  ? path.join(process.resourcesPath, 'app.asar', 'icons')
  : path.join(__dirname, '..', 'icons');

let monadicScriptPath = app.isPackaged
  ? path.join(process.resourcesPath, 'app', 'docker', 'monadic.sh')
  : path.join(__dirname, '..', 'docker', 'monadic.sh');

const designSheetsAt = { packaged: app.isPackaged, resourcesPath: process.resourcesPath, appDir: __dirname };
const loadDesignTokens = designTokens.createSheetsLoader({
  tokens: designTokens.tokensPath(designSheetsAt),
  buttons: designTokens.buttonsPath(designSheetsAt)
});

const isWindows = os.platform() === 'win32';
function monadicCmd(args) {
  return isWindows
    ? `wsl "${toUnixPath(monadicScriptPath)}" ${args}`
    : `"${monadicScriptPath}" ${args}`;
}

// Values written in config/env as 1Password references (op://...) are read
// here on the host, kept in memory until the app quits, and streamed into the
// Ruby container, which has no op CLI (see op_references.js). They never go
// into a file, a command line, a child's environment or a log.
const secretCache = new opReferences.SecretCache();

// Runs a monadic.sh subcommand with input on stdin, so the input appears
// neither in the command line nor in the environment. No shell is involved,
// and the call gives up after MONADIC_INPUT_TIMEOUT_MS: a WSL or Docker that
// stops answering must not leave the delivery below waiting for ever.
const MONADIC_INPUT_TIMEOUT_MS = 30000;
function runMonadicWithInput(subcommand, input) {
  const { cmd, argv } = monadicInvocation(monadicScriptPath, [subcommand], { toUnixPath });
  return opReferences.run(cmd, argv, input, MONADIC_INPUT_TIMEOUT_MS);
}

// Reads the references before the containers start, at most once per app
// run unless they change or some could not be read. A key that could not be
// read is reported by name and reason, and stays unset; the rest still work.
async function prepareSecretReferences() {
  const refs = opReferences.referencesIn(readEnvFile(getEnvPath()));
  const count = Object.keys(refs).length;
  if (count === 0) {
    secretCache.clear();
    return;
  }
  if (secretCache.needsRead(refs)) {
    writeToScreen(formatMessage('info', 'messages.opReferencesReading', { count }));
  }
  const { failures, fresh } = await secretCache.ensure(refs);
  if (!fresh) return;
  for (const [key, code] of Object.entries(failures)) {
    const reason = i18n.t(`messages.opReferenceReasons.${code}`);
    writeToScreen(formatMessage('warning', 'messages.opReferenceFailed', { key, reason }));
  }
}

// Hands the Ruby container what it needs from this app, once per start of
// that container: the secret every request to the server must carry (the
// server does not start without it), then the 1Password values, if any.
let secretDeliveryInFlight = false;
let appSecretDeliveredFor = null;
async function deliverSecretsIfNeeded() {
  if (secretDeliveryInFlight) return false;
  secretDeliveryInFlight = true;
  try {
    let startedAt = opReferences.startedAtFrom(await runMonadicWithInput('ruby-started-at', ''));
    if (!startedAt) return false;
    let delivered = false;
    if (startedAt !== appSecretDeliveredFor) {
      // A container left by another run of the app is started again by
      // monadic.sh, so the start the secret went to is the one it reports.
      const handed = await runMonadicWithInput('deliver-app-secret', appSecret.current());
      const { code } = handed;
      if (code === 3) {
        // The Ruby container was built before the server checked its
        // requests: monadic.sh stopped it, so nothing answers and no window
        // opens. Say so once per start of that container.
        appSecretDeliveredFor = startedAt;
        writeToScreen(formatMessage('warning', 'messages.requestCheckStaleContainer'));
        return true;
      }
      startedAt = code === 0 ? opReferences.startedAtFrom(handed) : null;
      if (!startedAt) {
        console.error('Could not hand the app secret to the Ruby container');
        return false;
      }
      appSecretDeliveredFor = startedAt;
      delivered = true;
    }
    if (!secretCache.hasValues() || startedAt === secretCache.deliveredFor) return delivered;
    const { code } = await runMonadicWithInput('deliver-secrets', secretCache.payload());
    if (code === 3) {
      // The Ruby container was built before this app could read 1Password
      // references, so it would send the op:// text to providers as keys.
      // Say so once per start of that container, and keep the values here.
      secretCache.deliveredFor = startedAt;
      writeToScreen(formatMessage('warning', 'messages.opReferencesStaleContainer'));
      return true;
    }
    if (code !== 0) {
      console.error('Could not hand the 1Password values to the Ruby container');
      return delivered;
    }
    secretCache.deliveredFor = startedAt;
    return true;
  } finally {
    secretDeliveryInFlight = false;
  }
}

// During a start the Ruby container comes up while monadic.sh is still
// running, and its entrypoint waits for the secret and the values, so
// deliver as soon as it appears rather than after the command returns.
function deliverWhenRubyStarts(timeoutMs = 120000) {
  const begun = Date.now();
  const tick = async () => {
    if (await deliverSecretsIfNeeded()) return;
    if (Date.now() - begun < timeoutMs) setTimeout(tick, 1000);
  };
  tick();
}

// Docker operations are encapsulated in this class
class DockerManager {
  constructor() {
    // Docker containers use fixed ports
    this.rubyPort = '4567';     // Ruby Sinatra web server
    this.jupyterPort = '8889';  // JupyterLab server
  }

  // Other methods remain unchanged
  async checkStatus() {
    // Docker status check
    return new Promise((resolve, reject) => {
      const cmd = monadicCmd('check');
      exec(cmd, (error, stdout, stderr) => {
        if (error) {
          console.error(`Docker status check error: ${error.message}`);
          reject(error);
        } else if (stderr) {
          console.error(`Docker status check stderr: ${stderr}`);
          reject(stderr);
        } else {
          const result = stdout.trim();
          // "denied": the daemon answered but this user may not use its
          // socket (Linux without docker-group membership).
          this.accessDenied = result === 'denied';
          const isRunning = result === '1';
          console.log(`Docker status check result: ${result}`);
          resolve(isRunning);
        }
      });
    });
  }

  // Message key explaining why Docker is unavailable. On Linux, Docker is
  // often the Docker Engine service rather than Docker Desktop, and a
  // missing docker-group membership looks like "not running" otherwise.
  dockerUnavailableMessageKey() {
    if (process.platform !== 'linux') return 'messages.dockerNotRunning';
    return this.accessDenied ? 'messages.dockerPermissionDenied' : 'messages.dockerEngineNotRunning';
  }

  startDockerDesktop() {
    return new Promise((resolve, reject) => {
      let command;
      switch (process.platform) {
        case 'darwin':
          command = 'open -a Docker';
          break;
        case 'win32':
          command = '"C:\\Program Files\\Docker\\Docker\\Docker Desktop.exe"';
          break;
        case 'linux':
          command = 'systemctl --user start docker-desktop';
          break;
        default:
          reject('Unsupported platform');
          return;
      }

      exec(command, (error) => {
        if (error) {
          reject('Failed to start Docker Desktop.');
        } else {
          resolve();
        }
      });
    });
  }

  // The engine the Docker CLI chooses, as monadic.sh resolves it (the same
  // place every command runs, inside WSL on Windows): { origin, context,
  // desktop, answers, engine, refused }, or null when it cannot be asked.
  runtimeInfo() {
    return new Promise((resolve) => {
      exec(monadicCmd('runtime'), { timeout: 20000 }, (error, stdout) => {
        if (error) return resolve(null);
        const info = {};
        for (const line of stdout.split('\n')) {
          const at = line.indexOf('=');
          // Shown in the console's HTML: plain characters only (a context
          // name is the user's own text).
          if (at > 0) info[line.slice(0, at).trim()] = line.slice(at + 1).trim().replace(/[^\w .,:()\/@+-]/g, '');
        }
        resolve(info);
      });
    });
  }

  async ensureDockerDesktopRunning() {
    const runtime = await this.runtimeInfo();
    if (runtime && runtime.refused) {
      writeToScreen(formatMessage('warning', 'messages.dockerRefused', { reason: runtime.refused }) + '<hr />');
      return;
    }
    if (runtime && runtime.answers === '1' && runtime.engine) {
      const engine = runtime.product || runtime.engine;
      writeToScreen(runtime.context
        ? formatMessage('info', 'messages.dockerEngineContext', { engine, context: runtime.context })
        : formatMessage('info', 'messages.dockerEngine', { engine }));
    }
    // The engine's name for the indicator (display only): what it calls
    // itself, or, when it does not answer, Docker for Docker Desktop's
    // context and the context's name otherwise.
    if (runtime) noteEngineName(runtime);
    // Check the engine's status
    const st = await this.checkStatus();
    if (!st && process.platform === 'linux' && this.accessDenied) {
      // Starting Docker cannot help: it is running, but not for this user.
      // Shown in the main window rather than a modal dialog, which would
      // cover the window at startup.
      writeToScreen(formatMessage('warning', this.dockerUnavailableMessageKey()) + '<hr />');
      return;
    }
    if (!st && runtime && runtime.desktop !== '1') {
      // Another engine is chosen: its owner starts it.
      writeToScreen(formatMessage('warning', this.dockerUnavailableMessageKey()) + '<hr />');
      return;
    }
    if (!st) {
      this.startDockerDesktop()
        .then(async () => {
          updateContextMenu(false);
          updateApplicationMenu();
          await new Promise(resolve => setTimeout(resolve, 120000));
          await this.checkStatus();
        })
        .catch(error => {
          console.error('Failed to start Docker Desktop:', error);
          if (process.platform === 'linux') {
            writeToScreen(formatMessage('warning', this.dockerUnavailableMessageKey()) + '<hr />');
          } else {
            dialog.showErrorBox(i18n.t('dialogs.error'), i18n.t('dialogs.dockerStartFailed'));
          }
        });
    }
  }

  // Check if Docker and WSL 2 are installed (Windows only) or Docker is installed (macOS and Linux)
  checkRequirements() {
    return new Promise((resolve, reject) => {
      if (os.platform() === 'win32') {
        exec('docker -v', function (err) {
          dockerInstalled = !err;
          dockerMissing = !dockerInstalled;
          exec('wsl -l -v', function (err) {
            wsl2Installed = !err;
            if (!dockerInstalled) {
              reportDockerMissing();
              reject("Docker is not installed. Please install Docker Desktop for Windows first.");
            } else if (!wsl2Installed) {
              reject("WSL 2 is not installed. Please install WSL 2 first.");
            } else {
              resolve();
            }
          });
        });
      } else if (os.platform() === 'darwin') {
        // The Docker CLI where Docker Desktop, Homebrew and other runtimes
        // put it; an app opened from the Finder has a short PATH.
        exec('docker -v', { env: { ...process.env, PATH: dockerSearchPath() } }, function (err, stdout) {
          dockerInstalled = !err && (stdout.includes('docker') || stdout.includes('Docker'));
          dockerMissing = !dockerInstalled;
          if (!dockerInstalled) {
            reportDockerMissing();
            reject("Docker is not installed. Please install Docker Desktop for Mac first.");
          } else {
            resolve();
          }
        });
      } else if (os.platform() === 'linux') {
        exec('docker -v', function (err, stdout) {
          dockerInstalled = stdout.includes('docker') || stdout.includes('Docker');
          dockerMissing = !dockerInstalled;
          if (!dockerInstalled) {
            reportDockerMissing();
            reject("Docker is not installed. Please install Docker Engine for Linux first.");
          } else {
            resolve();
          }
        });
      } else {
        reject('Unsupported platform');
      }
    });
  }

  async runCommand(command, message, statusWhileCommand, statusAfterCommand) {
    // Track if this is a restart command
    const isRestart = command === 'restart';
    const isBuildPython = command === 'build_python_container' || command === 'build_python_container_update';
    let buildTracker = isBuildPython ? { runDir: null, files: {}, status: 'in_progress' } : null;
    
    // Write the initial message to the screen
    writeToScreen(message);
    
    // Update the status indicator in the main window
    updateStatusIndicator(statusWhileCommand);
    // Docker command execution
    return this.checkStatus()
      .then(async (status) => {
        if (status && (command === 'start' || command === 'restart')) {
          await prepareSecretReferences();
          deliverWhenRubyStarts();
        }
        if (!status) {
          writeToScreen(formatMessage('info', this.dockerUnavailableMessageKey()) + '<hr />');
          // Reset status to 'Stopped' and update UI
          currentStatus = 'Stopped';
          updateStatusIndicator(currentStatus);
          updateContextMenu(false);
          return;
        } else {
          // Construct the command to execute
          const cmd = monadicCmd(`${command}`);
          
          // Update the current status and context menu
          currentStatus = statusWhileCommand;
          
          // Reset the fetchWithRetryCalled flag
          fetchWithRetryCalled = false;
          
          // Update the context menu and application menu
          updateContextMenu();
          updateApplicationMenu();
          
          // Simple command execution that handles SERVER STARTED messages
          let serverStartedReceived = false;
          return new Promise((resolve, reject) => {
            // Load environment variables from config file for Electron build
            const envPath = getEnvPath();
            const envConfig = readEnvFile(envPath);

            // For build commands, always force rebuild by setting FORCE_REBUILD=true
            const isBuildCommand = ['build', 'build_ruby_container', 'build_python_container', 'build_user_containers', 'build_privacy_container', 'build_extractor_container'].includes(command);
            const buildEnv = isBuildCommand ? { FORCE_REBUILD: 'true' } : {};

            let subprocess = spawn(cmd, [], {
              shell: true,
              env: {
                ...process.env,           // Keep existing environment variables
                ...monadicShEnv(envConfig), // Only the settings monadic.sh reads, never API keys
                ...buildEnv               // Add FORCE_REBUILD for build commands
              }
            });
            
            // Image downloads: their layer lines become one line on the
            // console, updated in place (the log files keep every line).
            const pulls = createPullProgress();
            let pullShownAt = 0;
            const showPull = (done) => {
              const now = Date.now();
              if (!done && now - pullShownAt < 250) return;
              pullShownAt = now;
              const { bytes, text: size } = pulls.progress();
              // Without a size yet (a small image arrives in one step), none is said.
              const key = done ? (bytes ? 'messages.pullDone' : 'messages.pullDoneNoSize')
                : (bytes ? 'messages.pullProgress' : 'messages.pullProgressNoSize');
              if (mainWindow && !mainWindow.isDestroyed()) {
                sendToConsole('pull-progress', { done, text: i18n.t(key, { size }) });
              }
              if (done) pulls.reset();
            };

            // Handled a whole line at a time (a marker or a warning cut
            // between two chunks would otherwise be missed or lost).
            const stdoutLines = createLineBuffer(function (output) {
              // The image download lines leave the block (see pulls).
              const { rest, took } = pulls.filter(output);
              if (took) showPull(false);
              if (!rest) return;
              if (pulls.active()) showPull(true);
              output = rest;
              
              // monadic.sh's named messages in the interface language
              let translatedOutput = translateConsole(output, (key) => {
                const text = i18n.t(key);
                return text === key ? null : text;
              });

              // Lines monadic.sh writes without a name
              if (output.includes('Privacy container build succeeded')) {
                translatedOutput = formatMessage('success', 'messages.buildPrivacyFinished');
              } else if (output.includes('Privacy container build failed')) {
                translatedOutput = formatMessage('error', 'messages.buildPrivacyFailed');
              } else if (output.includes('Extractor container build succeeded')) {
                translatedOutput = formatMessage('success', 'messages.buildExtractorFinished');
              } else if (output.includes('Extractor container build failed')) {
                translatedOutput = formatMessage('error', 'messages.buildExtractorFailed');
              } else if (output.includes('Build logs are available')) {
                translatedOutput = formatMessage('info', 'messages.buildLogsAvailable');
              } else if (output.includes('System available at:')) {
                // Extract URL and translate
                const urlMatch = output.match(/http:\/\/[0-9.:]+/);
                if (urlMatch) {
                  translatedOutput = `[HTML]: <p>${i18n.t('messages.systemAvailableAt')}: ${urlMatch[0]}</p>`;
                }
              } else if (output.includes('Monadic Chat app v') && output.includes('Container image v')) {
                const versions = versionsIn(output);
                if (versions) {
                  // Styled version info with visual separation
                  const appLabel = i18n.t('messages.versionInfoApp');
                  const containerLabel = i18n.t('messages.versionInfoContainer');
                  const containerVersion = versions.container
                    ? `v${versions.container}` : i18n.t('messages.containerNotBuilt');
                  translatedOutput = `[HTML]: <p style="display: flex; gap: 12px; align-items: center; flex-wrap: wrap;"><span class="msg-version-app" style="border-radius: 4px; padding: 2px 8px; font-size: 0.9em;"><i class="fa-solid fa-desktop" style="color: #4CACDC; margin-right: 4px;"></i>${appLabel} <strong>v${versions.app}</strong></span><span class="msg-version-container" style="border-radius: 4px; padding: 2px 8px; font-size: 0.9em;"><i class="fa-solid fa-cubes" style="color: #2496ED; margin-right: 4px;"></i>${containerLabel} <strong>${containerVersion}</strong></span></p>`;
                }
              }

              writeToScreen(keepWarnings(output, translatedOutput));

              // Parse build markers to optionally summarize into main window messages
              if (isBuildPython) {
                const mDir = output.match(/\[BUILD_RUN_DIR\]\s+(.*)/);
                if (mDir) buildTracker.runDir = mDir[1].trim();
                const mBuild = output.match(/\[BUILD_LOG\]\s+(.*)/); if (mBuild) buildTracker.files.build_log = mBuild[1].trim();
                const mPost = output.match(/\[POST_SETUP_LOG\]\s+(.*)/); if (mPost) buildTracker.files.post_install_log = mPost[1].trim();
                const mHealth = output.match(/\[HEALTH_JSON\]\s+(.*)/); if (mHealth) buildTracker.files.health_json = mHealth[1].trim();
                const mMeta = output.match(/\[META_JSON\]\s+(.*)/); if (mMeta) buildTracker.files.meta_json = mMeta[1].trim();
                const mDone = output.match(/\[BUILD_COMPLETE\]\s+(success|failed)/);
                if (mDone) {
                  buildTracker.status = mDone[1] === 'success' ? 'success' : 'failed';
                  // Emit a concise summary to the main window (messages area)
                  if (mainWindow && !mainWindow.isDestroyed()) {
                    const icon = buildTracker.status === 'success' ? '<i class="fa-solid fa-circle-check" style="color:#22ad50;"></i>' : '<i class="fa-solid fa-circle-exclamation" style="color:#DC4C64;"></i>';
                    const runDir = buildTracker.runDir ? buildTracker.runDir : '';
                    const result = i18n.t(buildTracker.status === 'success' ? 'messages.pythonBuildSucceeded' : 'messages.pythonBuildFailed');
                    sendToConsole('command-output', `[HTML]: <p>${icon} ${result} ${runDir ? i18n.t('messages.buildLogsLabel') + ' ' + runDir : ''}</p>`);
                  }
                }
              }
              
              // Check for server started message
              if (output.includes("[SERVER STARTED]")) {
                serverStartedReceived = true;
                fetchWithRetry('http://localhost:4567', appSecret.request())
                  .then((success) => {
                    if (success) {
                      // First set to Running state
                      currentStatus = "Running";
                      updateTrayImage("Running");
                      updateStatusIndicator("Running");
                      updateContextMenu(false);
                      
                      // Then set to Ready
                      currentStatus = "Ready";
                      updateStatusIndicator("Ready");
                      
                      writeToScreen(formatMessage('success', 'messages.systemInitComplete'));
                      helpData.settled().then((shown) => {
                        if (shown.state === 'not_installed') writeToScreen(formatMessage('info', 'messages.helpDataNotInstalled'));
                      });
                      
                      // Force a small delay to ensure status update is processed first
                      setTimeout(() => {
                        // Show the address and mark the server as started
                        if (mainWindow && !mainWindow.isDestroyed()) {
                          sendToConsole('display-network-url', {
                            localIP: '127.0.0.1'
                          });
                        }

                        // Then open based on browser mode preference
                        if (browserMode === 'internal') {
                          openWebViewWindow('http://localhost:4567', isRestart);
                        } else {
                          try {
                            // For restart, force reload by adding timestamp parameter
                            const browserUrl = isRestart ? 
                              `http://localhost:4567?reload=${Date.now()}` : 
                              'http://localhost:4567';
                            shell.openExternal(browserUrl).catch(err => {
                              console.error('Error opening browser:', err);
                              writeToScreen(formatMessage('warning', 'messages.openBrowserManually'));
                            });
                            writeToScreen(formatMessage('success', 'messages.openingBrowser'));
                          } catch (err) {
                            console.error('Error opening browser:', err);
                          }
                        }
                      }, 500);
                    } else {
                      // Server verification failed after max retries
                      writeToScreen(formatMessage('error', 'messages.serverVerifyFailed'));
                      // Reset status to allow retry
                      currentStatus = 'Stopped';
                      updateStatusIndicator(currentStatus);
                      updateContextMenu(false);
                    }
                  })
                  .catch(error => {
                    console.error('Fetch failed:', error);
                    // Reset status on error to prevent UI from getting stuck
                    currentStatus = 'Stopped';
                    updateStatusIndicator(currentStatus);
                    updateContextMenu(false);
                    writeToScreen(formatMessage('error', 'messages.errorConnecting'));
                  });
              }
            });
            subprocess.stdout.on('data', function (data) {
              stdoutLines.push(data.toString());
            });

            subprocess.stderr.on('data', function (data) {
              console.error(data.toString());
            });

            subprocess.on('close', function (code) {
              stdoutLines.flush();
              if (pulls.active()) showPull(true);
              if (code !== 0) {
                dialog.showErrorBox(i18n.t('dialogs.error'), i18n.t('dialogs.dockerCommandFailed', { code }));
              }

              // A command that starts the server leaves the status to the
              // check after SERVER STARTED, or ends Stopped without that line.
              const ended = statusAfterClose({ command, code, serverStarted: serverStartedReceived, statusAfterCommand });
              if (ended) {
                currentStatus = ended;
                updateTrayImage(ended);
                updateStatusIndicator(ended);
                updateContextMenu(false);
              }

              // Release subprocess handles from Electron's event loop before
              // resolving. Without this, Node sometimes keeps references to
              // the stdout/stderr streams and the child handle alive for long
              // enough to block `app.quit()` (observed symptom: app doesn't
              // close automatically after the auto-update's Docker stop).
              // Destroying the streams and unref'ing the subprocess makes the
              // resolution deterministic — the event loop has no reason to
              // stay awake on our account after this point.
              try {
                if (subprocess.stdout) {
                  subprocess.stdout.removeAllListeners();
                  subprocess.stdout.destroy();
                }
                if (subprocess.stderr) {
                  subprocess.stderr.removeAllListeners();
                  subprocess.stderr.destroy();
                }
                if (typeof subprocess.unref === 'function') {
                  subprocess.unref();
                }
              } catch (_e) {
                // Cleanup is best-effort. If streams are already destroyed or
                // the subprocess object is in an unexpected state, proceed —
                // resolution is what matters here.
              }

              resolve();
            });
          });
        }
      })
      .catch(error => {
        console.error('Error checking Docker status:', error);
        writeToScreen(`[ERROR]: ${error.message}`);
        // Reset status on error to prevent UI from getting stuck
        currentStatus = 'Stopped';
        updateStatusIndicator(currentStatus);
        updateContextMenu(false);
      });
  }
} // End of DockerManager class

// Create an instance of DockerManager
const dockerManager = new DockerManager();

// Compare two version strings (e.g., "1.2.3" vs "1.2.4")
function compareVersions(version1, version2) {
  // Parse version string into components. Split the prerelease into
  // dot-separated identifiers so we can compare them numerically when
  // both sides are integers — see semver.org §11.4.1.
  // Without this split, "beta.10" would compare as lexicographically LESS
  // than "beta.9" (because "1" < "9" in string order), causing the update
  // check to report the old version as "latest" when 10 is actually newer.
  const parseVersion = (version) => {
    const match = version.match(/^(\d+)\.(\d+)\.(\d+)(?:-([a-zA-Z0-9.-]+))?(?:\+[a-zA-Z0-9.-]+)?$/);
    if (!match) return null;

    return {
      major: parseInt(match[1], 10),
      minor: parseInt(match[2], 10),
      patch: parseInt(match[3], 10),
      prerelease: match[4] ? match[4].split('.') : []
    };
  };

  const v1 = parseVersion(version1);
  const v2 = parseVersion(version2);

  if (!v1 || !v2) {
    // Fallback to string comparison if parsing fails
    return version1.localeCompare(version2);
  }

  // Compare major.minor.patch
  if (v1.major !== v2.major) return v1.major - v2.major;
  if (v1.minor !== v2.minor) return v1.minor - v2.minor;
  if (v1.patch !== v2.patch) return v1.patch - v2.patch;

  // If versions are equal but one has prerelease, stable version is higher
  // (semver.org §11.3): 1.0.0 > 1.0.0-beta.3
  if (v1.prerelease.length === 0 && v2.prerelease.length > 0) return 1;
  if (v1.prerelease.length > 0 && v2.prerelease.length === 0) return -1;

  // Compare prerelease identifiers one by one (semver.org §11.4)
  const minLength = Math.min(v1.prerelease.length, v2.prerelease.length);
  for (let i = 0; i < minLength; i++) {
    const a = v1.prerelease[i];
    const b = v2.prerelease[i];
    const aIsNumeric = /^\d+$/.test(a);
    const bIsNumeric = /^\d+$/.test(b);

    if (aIsNumeric && bIsNumeric) {
      // Both numeric — compare as integers. This is the fix: "10" > "9"
      const numA = parseInt(a, 10);
      const numB = parseInt(b, 10);
      if (numA !== numB) return numA - numB;
    } else if (aIsNumeric !== bIsNumeric) {
      // semver.org §11.4.3: numeric identifiers have lower precedence
      return aIsNumeric ? -1 : 1;
    } else {
      // Both non-numeric — lexical comparison
      if (a !== b) return a < b ? -1 : 1;
    }
  }

  // If all compared identifiers are equal, the one with more is greater
  return v1.prerelease.length - v2.prerelease.length;
}

// Check for updates - called manually when user clicks "Check for Updates"
function checkForUpdates() {
  checkForUpdatesManual(true); // true = show dialog
}

// Version check - shows download link instead of auto-updating
// Node reports a failed connection to a multi-address host (IPv4 and IPv6
// both tried) as an AggregateError whose own message is empty; the reasons
// are in its inner errors. Used for the log only: the reason is an error code
// and a server address, which tells a user nothing they can act on.
function describeNetworkError(err) {
  if (!err) return 'unknown error';
  const inner = Array.isArray(err.errors) && err.errors.length > 0 ? err.errors[0] : null;
  return err.message || (inner && (inner.message || inner.code)) || err.code || String(err);
}

function checkForUpdatesManual(showDialog = false) {
  const url = 'https://raw.githubusercontent.com/yohasebe/monadic-chat/main/docker/services/ruby/lib/monadic/version.rb';

  https.get(url, (res) => {
    let data = '';

    res.on('data', (chunk) => {
      data += chunk;
    });

    res.on('end', () => {
      const versionRegex = /VERSION = "(.*?)"/;
      const match = data.match(versionRegex);

      if (match && match[1]) {
        const latestVersion = match[1];
        lastKnownLatestVersion = latestVersion;
        const currentVersion = app.getVersion();

        if (compareVersions(latestVersion, currentVersion) > 0) {
          if (showDialog) {
            // Show dialog only when menu is clicked
            dialog.showMessageBox(mainWindow, {
              type: 'info',
              buttons: [i18n.t('messages.downloadAndInstall'), i18n.t('dialogs.updateAvailable.viewReleases'), i18n.t('dialogs.cancel')],
              defaultId: 0,
              cancelId: 2,
              noLink: true,
              message: i18n.t('dialogs.updateAvailable.message'),
              detail: i18n.t('dialogs.updateAvailable.detail', { latest: latestVersion, current: currentVersion }),
              icon: path.join(iconDir, 'app-icon.png')
            }).then((result) => {
              if (result.response === 0) {
                // Start the electron-updater download; progress events are
                // forwarded to the renderer, and the "update-downloaded"
                // handler in updater.js prompts the user to restart.
                if (mainWindow && !mainWindow.isDestroyed()) {
                  sendToConsole('command-output',
                    formatMessage('info', 'messages.downloadingUpdate', { version: latestVersion }));
                }
                updater.downloadUpdate().catch((err) => {
                  console.error('downloadUpdate failed:', err);
                  // updater.js shows a fallback dialog linking to releases
                });
              } else if (result.response === 1) {
                // View all releases
                shell.openExternal('https://github.com/yohasebe/monadic-chat/releases');
              }
            });
          } else {
            // Display update notification in main window only on startup
            if (mainWindow && !mainWindow.isDestroyed()) {
              lastUpdateCheckResult = injectUpdateButton(
                formatMessage('warning', 'messages.newVersionAvailable', { version: latestVersion, current: currentVersion }),
                i18n.t('messages.downloadAndInstall'));
              sendToConsole('command-output', lastUpdateCheckResult);
            }
          }
        } else {
          if (showDialog) {
            // Show dialog only when menu is clicked
            dialog.showMessageBox(mainWindow, {
              type: 'info',
              buttons: [i18n.t('dialogs.ok')],
              message: i18n.t('dialogs.upToDate.message'),
              detail: i18n.t('dialogs.upToDate.detail', { version: currentVersion }),
              icon: path.join(iconDir, 'app-icon.png')
            });
          } else {
            // Display up-to-date message in main window only on startup
            if (mainWindow && !mainWindow.isDestroyed()) {
              lastUpdateCheckResult = formatMessage('success', 'messages.usingLatestVersion', { version: currentVersion });
              sendToConsole('command-output', lastUpdateCheckResult);
            }
          }
        }
      } else {
        if (showDialog) {
          // Show error dialog only when menu is clicked
          dialog.showErrorBox(i18n.t('dialogs.error'), i18n.t('messages.failedToRetrieveVersion'));
        } else {
          // Display error in main window only on startup
          if (mainWindow && !mainWindow.isDestroyed()) {
            lastUpdateCheckResult = formatMessage('info', 'messages.failedToRetrieveVersion');
            sendToConsole('command-output', lastUpdateCheckResult);
          }
        }
      }
    });
  }).on('error', (err) => {
    console.warn(`Update check failed: ${describeNetworkError(err)}`);
    if (showDialog) {
      // Show error dialog only when menu is clicked
      dialog.showErrorBox(i18n.t('dialogs.error'), i18n.t('messages.failedToCheckUpdates'));
    } else {
      // On startup the offline warning already says updates need a
      // connection; repeating it here would only add noise.
      if (startupOffline) return;
      if (mainWindow && !mainWindow.isDestroyed()) {
        sendToConsole('command-output',
          formatMessage('info', 'messages.failedToCheckUpdates'));
      }
    }
  });
}

// Remove Docker images, containers, and data
function removeDockerData() {
  let options = {
    type: 'question',
    // Removing everything is not the default; Esc and Enter both cancel.
    buttons: [i18n.t('dialogs.deleteAll'), i18n.t('dialogs.cancel')],
    defaultId: 1,
    cancelId: 1,
    noLink: true,
    message: i18n.t('dialogs.confirmRemoveDockerData'),
    detail: i18n.t('dialogs.removeDockerDataMessage'),
    icon: path.join(iconDir, 'app-icon.png')
  };

  dialog.showMessageBox(null, options).then((result) => {
    setTimeout(() => {
      if (result.response === 0) {
        dockerManager.runCommand('remove', formatMessage(null, 'messages.removingContainers'), 'Uninstalling', 'Uninstalled');
      } else {
        return false;
      }
    }, 1000);
  });
}

let mainWindow = null;
let settingsWindow = null;
let forceQuit = false;
let isQuittingDialogShown = false;
// Set when the startup connectivity probe gets no answer at all. The app keeps
// running (local models, the UI and settings work offline); the main window
// explains what needs a network once it has loaded.
let startupOffline = false;
// The console's messages and state are kept here; a page that has not
// loaded yet is given them all when it has (did-finish-load).
let mainWindowLoaded = false;
const consoleHistory = createConsoleHistory({ limit: 500 });

function sendToConsole(channel, ...args) {
  consoleHistory.record(channel, ...args);
  if (mainWindow && !mainWindow.isDestroyed() && mainWindowLoaded) {
    mainWindow.webContents.send(channel, ...args);
  }
}

async function quitApp() {
  if (isQuittingDialogShown || forceQuit) return;
  // Auto-update on quit has been disabled
  // Proceed with normal quit confirmation
  isQuittingDialogShown = true;

  let options = {
    type: 'question',
    buttons: [i18n.t('menu.quit'), i18n.t('dialogs.cancel')],
    defaultId: 0,
    cancelId: 1,
    noLink: true,
    title: i18n.t('dialogs.quitConfirmTitle'),
    message: i18n.t('dialogs.quitConfirmTitle'),
    detail: i18n.t('dialogs.quitConfirmMessage'),
    icon: path.join(iconDir, 'app-icon.png')
  };

  try {
    const result = await dialog.showMessageBox(mainWindow, options);
    if (result.response === 0) {
      try {
        const dockerStatus = await dockerManager.checkStatus();
        if (dockerStatus) {
          // Start the Docker stop process but don't wait for it to complete
          // This allows the app to quit more quickly while Docker handles cleanup in the background
          dockerManager.runCommand('stop', formatMessage(null, 'messages.stoppingAllProcesses'), 'Stopping', 'Quitting')
            .catch(error => {
              console.error('Error stopping Docker containers during quit:', error);
            });
          // Immediately proceed with cleanup - don't wait for Docker stop to complete
          cleanupAndQuit();
        } else {
          cleanupAndQuit();
        }
      } catch (error) {
        console.error('Error occurred during application quit:', error);
        cleanupAndQuit();
      }
    } else {
      isQuittingDialogShown = false;
    }
  } catch (err) {
    console.error('Error in quit dialog:', err);
    cleanupAndQuit();
  }
}

function cleanupAndQuit() {
  // Send a shutdown notification to the web app
  writeToScreen(formatMessage(null, 'messages.quittingMonadicChat'));
  
  // No shutdown notification needed with the simplified approach
  
  // Reduce delay from 3000ms to 1000ms to allow message to be processed by browser
  // This makes the app feel more responsive when quitting
  setTimeout(() => {
    if (tray) {
      tray.destroy();
      tray = null;
    }

    if (mainWindow) {
      mainWindow.removeAllListeners('close');
      mainWindow.close();
    }

    if (settingsWindow) {
      settingsWindow.removeAllListeners('close');
      settingsWindow.close();
    }

    if (novncWindow && !novncWindow.isDestroyed()) {
      novncWindow.close();
    }

    // Ensure we bypass any confirmation dialogs
    forceQuit = true;
    
    // Exit the app completely
    app.exit(0);
  }, 1000);
}

// Update the app's quit handler
// Drop the 1Password values held for the containers.
app.on('will-quit', () => secretCache.clear());

app.on('before-quit', (event) => {
  // If forceQuit is true, allow the app to quit normally without showing dialog
  if (forceQuit) {
    return; // Exit handler without preventing quit
  }

  // Auto-update path: when quitAndInstall is in flight, Squirrel.Mac has
  // already spawned its helper and is relying on a normal Electron quit
  // sequence to trigger the binary swap + relaunch. Our confirmation
  // dialog / forced `app.exit(0)` would short-circuit that, causing the
  // old binary to be relaunched. Passing the quit through preserves
  // Squirrel's contract.
  if (updater.isInstallInProgress && updater.isInstallInProgress()) {
    return;
  }

  // Otherwise, prevent quit and show confirmation dialog
  if (!isQuittingDialogShown) {
    event.preventDefault();
    quitApp();
  }
});

function openMainWindow() {
  createMainWindow();
  if (mainWindow && !mainWindow.isDestroyed()) {
    designTokens.showWindow(mainWindow, { focus: true });
  }
}

let statusMenuItem = {
  label: `${i18n.t('menu.status')}: ${i18n.t('status.stopped')}`,
  enabled: false
};

// Note: Old unused menuItems array removed.
// Actual menus are defined in:
// - Tray menu: freshMenuItems (line ~1809)
// - Application menu bar: Menu.buildFromTemplate (line ~1896)

let updateMessage = '';

// Auto-update related functions have been removed
// Updates are now handled manually through checkForUpdatesManual()

// Create update progress HTML file if it doesn't exist
function createUpdateProgressHTML() {
  const progressHtmlPath = path.join(__dirname, 'update-progress.html');
  if (!fs.existsSync(progressHtmlPath)) {
    const progressHtml = `<!DOCTYPE html>
<html>
<head>
  <meta charset="UTF-8">
  <title>Downloading Update</title>
  <style>
    body {
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      padding: 20px;
      text-align: center;
    }
    progress {
      width: 100%;
      height: 20px;
      margin-top: 15px;
    }
    .status {
      margin-top: 10px;
      font-size: 12px;
      color: #666;
    }
  </style>
</head>
<body>
  <h3>Downloading Update...</h3>
  <progress id="progressBar" value="0" max="100"></progress>
  <div id="progressText" class="status">0%</div>
  <div id="speedText" class="status"></div>
  
  <script>
    // Preload script will expose this method
    window.addEventListener('message', (event) => {
      if (event.data.type === 'update-progress') {
        const progress = event.data.progress;
        const progressBar = document.getElementById('progressBar');
        const progressText = document.getElementById('progressText');
        const speedText = document.getElementById('speedText');
        
        progressBar.value = progress.percent || 0;
        progressText.textContent = \`\${Math.round(progress.percent || 0)}%\`;
        
        if (progress.bytesPerSecond) {
          const speed = (progress.bytesPerSecond / 1024 / 1024).toFixed(2);
          const transferred = (progress.transferred / 1024 / 1024).toFixed(2);
          const total = (progress.total / 1024 / 1024).toFixed(2);
          speedText.textContent = \`\${speed} MB/s - \${transferred} MB / \${total} MB\`;
        }
      }
    });
  </script>
</body>
</html>`;

    fs.writeFileSync(progressHtmlPath, progressHtml);
  }
}

function initializeApp() {
  console.log('Initializing application...');
  
  // Load saved settings and initialize browser mode preference
  try {
    const settings = loadSettings() || {};
    // Fallback to internal if not set
    browserMode = settings.BROWSER_MODE || 'internal';
    console.log('Browser mode set to:', browserMode);

    // Apply login item setting (macOS and Windows only). Skipped in dev
    // runs: an unpackaged Electron binary cannot register a login item on
    // macOS and the OS logs "Operation not permitted" on every attempt.
    if (process.platform !== 'linux' && app.isPackaged) {
      const openAtLogin = settings.OPEN_AT_LOGIN === 'true';
      app.setLoginItemSettings({ openAtLogin });
    }

    // Apply Menu Bar Mode (macOS only)
    if (process.platform === 'darwin') {
      menuBarModeActive = settings.MENU_BAR_MODE === 'true';
      if (menuBarModeActive) {
        app.dock.hide();
      }
    }
  } catch (err) {
    console.error('Error loading browser mode setting:', err);
  }
  
  // Clear update state if we've gotten here after a successful update
  // Since this function only runs after a successful startup, it's safe
  // to clear any pending update state at this point
  const pendingUpdateState = readUpdateState();
  if (pendingUpdateState && pendingUpdateState.updateReady) {
    console.log('Update appears to have been successfully applied, clearing state');
    
    // Display a notification to the user that the update has been applied
    setTimeout(() => {
      if (mainWindow && !mainWindow.isDestroyed()) {
        sendToConsole('command-output', `
          [HTML]: <div class="msg-update-done" style="margin: 10px 0; padding: 10px; border-left: 4px solid #4caf50; border-radius: 4px;">
            <p style="margin: 0; font-weight: bold;">
              <i class="fa-solid fa-check-circle" style="color:#4caf50;"></i> 
              ${i18n.t('messages.updateSuccessfulVersion', { version: pendingUpdateState.version || app.getVersion() })}
            </p>
            <p style="margin: 5px 0 0 0;">
              ${i18n.t('messages.updateSuccessfulDesc')}
            </p>
          </div>
        `);
      }
    }, 2000); // Delay to ensure the main window is ready
    
    clearUpdateState();
  }
  
  // Manual update checking will be done after main window is created
  
  // Continue with the rest of the initialization
  (async () => {
    
    // Check internet connection with an explicit timeout. Any HTTP answer
    // means the network works: api.github.com answers 403 when the anonymous
    // rate limit is spent, which is not "offline". Only a failure to connect
    // or a timeout counts, and even then startup continues.
    try {
      const controller = new AbortController();
      const timeoutId = setTimeout(() => controller.abort(), 5000);
      await fetch('https://api.github.com', { signal: controller.signal });
      clearTimeout(timeoutId);
    } catch (error) {
      startupOffline = true;
      console.warn(`Startup connectivity check failed: ${error.message}`);
    }

    app.name = 'Monadic Chat';

    // Set up Docker status polling
    setInterval(updateDockerStatus, 5000);

    if (process.platform === 'darwin') {
      const stoppedImg = nativeImage.createFromPath(path.join(iconDir, 'StoppedTemplate.png'));
      stoppedImg.setTemplateImage(true);
      tray = new Tray(stoppedImg);
    } else {
      tray = new Tray(path.join(iconDir, 'Stopped.png'));
    }
    tray.setToolTip('Monadic Chat');
    tray.setContextMenu(contextMenu);

    extendedContextMenu({
      // Enable common edit actions via mouse across all windows
      showCopy: true,
      showCut: true,
      showPaste: true,
      showSelectAll: true,
      // Useful extras
      showSaveImageAs: true,
      showCopyImage: true,
      showInspectElement: true,
      showSearchWithGoogle: false,
      // Addresses are copied as plain text (see context_menu_copy.js)
      showCopyLink: false,
      showCopyImageAddress: false,
      prepend: (_actions, props) => copyAddressItems(props, clipboard)
    });

    // Menu Bar Mode: show Dock (and menu bar) when any window is focused,
    // hide Dock when all windows lose focus (macOS only)
    if (process.platform === 'darwin') {
      let dockBlurTimer = null;

      app.on('browser-window-focus', () => {
        if (!menuBarModeActive) return;
        if (dockBlurTimer) { clearTimeout(dockBlurTimer); dockBlurTimer = null; }
        if (!app.dock.isVisible()) {
          app.dock.show();
        }
      });

      app.on('browser-window-blur', () => {
        if (!menuBarModeActive) return;
        // Debounce: focus may be transferring between our own windows
        if (dockBlurTimer) clearTimeout(dockBlurTimer);
        dockBlurTimer = setTimeout(() => {
          dockBlurTimer = null;
          const anyFocused = BrowserWindow.getAllWindows().some(w => !w.isDestroyed() && w.isFocused());
          if (!anyFocused) {
            app.dock.hide();
          }
        }, 200);
      });
    }

    createMainWindow();
    
    updateStatus();
    
    // Update menus with localized labels after initialization
    updateApplicationMenu();
    updateTrayMenu();

    ipcMain.on('command', async (_event, command) => {
      try {
        switch (command) {
          case 'start': {
            // Immediate feedback: checkRequirements() below is async and can
            // take a few seconds; without this the button click looks ignored.
            // Show 'Starting' now, and revert to the prior status if we abort
            // before runCommand (which sets its own 'Starting') takes over.
            const prevStatus = currentStatus;
            updateStatusIndicator('Starting');
            dockerManager.checkRequirements()
              .then(() => promptForPendingRebuilds())
              .then((proceed) => {
                if (!proceed) { updateStatusIndicator(prevStatus); return; }
                dockerManager.runCommand('start', formatMessage(null, 'messages.monadicChatPreparing'), 'Starting', 'Running');
              })
              .catch((error) => {
                updateStatusIndicator(prevStatus);
                console.log(`Docker requirements check failed: ${error}`);
                // Show error dialog for Docker issues
                dialog.showErrorBox(i18n.t('dialogs.dockerErrorTitle'), error);
              });
            break;
          }
          case 'stop':
            // Inform the embedded browser to suppress reconnect noise (show "Stopped")
            try {
              if (webviewWindow && !webviewWindow.isDestroyed()) {
                webviewWindow.webContents.executeJavaScript(`
                  try {
                    window.silentReconnectMode = true;
                    document.cookie = 'silent_reconnect=true; path=/';
                  } catch(_) { console.warn("[Main] Silent reconnect setup failed:", _); }
                `);
              }
            } catch (e) {
              console.warn('Failed to set silentReconnectMode in webview:', e);
            }
            dockerManager.runCommand('stop', formatMessage(null, 'messages.monadicChatStopping'), 'Stopping', 'Stopped')
              .then(() => {
                // Send reset display command after stop is complete
                if (mainWindow && !mainWindow.isDestroyed()) {
                  // Send the last update check result along with reset command
                  sendToConsole('reset-display-to-initial', lastUpdateCheckResult);
                }
              });
            break;
          case 'restart':
            dockerManager.runCommand('restart', formatMessage(null, 'messages.monadicChatRestarting'), 'Restarting', 'Running');
            break;
          case 'browser': {
            const url = 'http://localhost:4567';
            // Verify server is actually running before opening browser
            fetch(url, appSecret.request())
              .then(response => {
                if (response.ok) {
                  // Server is running, open browser
                  if (browserMode === 'internal') {
                    openWebViewWindow(url);
                  } else {
                    openBrowser(url);
                  }
                } else {
                  throw new Error('Server not responding');
                }
              })
              .catch(error => {
                console.error('Server verification failed:', error);
                // Update UI to reflect actual server state
                currentStatus = 'Stopped';
                updateStatusIndicator('Stopped');
                updateTrayImage('Stopped');
                updateContextMenu(false);
                writeToScreen(formatMessage('error', 'messages.serverNotRunning'));
              });
            break;
          }
          case 'sharedfolder':
            openSharedFolder();
            break;
          // case 'logfolder':
          //   openLogFolder();
          //   break;
          case 'settings':
            openSettingsWindow();
            break;
          case 'exit':
            quitApp(mainWindow);
            break;
          // Container build commands
          case 'build':
            openMainWindow();
            dockerManager.runCommand('build',
              formatMessage(null, 'messages.buildingMonadicChat'),
              'Building', 'Stopped', false);
            break;
          case 'build_ruby_container':
            openMainWindow();
            dockerManager.runCommand('build_ruby_container',
              formatMessage(null, 'messages.buildingRubyContainer'),
              'Building', 'Stopped', false);
            break;
          case 'build_python_container':
            openMainWindow();
            dockerManager.runCommand('build_python_container',
              formatMessage(null, 'messages.buildingPythonContainer'),
              'Building', 'Stopped', false);
            break;
          case 'build_user_containers':
            openMainWindow();
            dockerManager.runCommand('build_user_containers',
              formatMessage(null, 'messages.buildingUserContainers'),
              'Building', 'Stopped', false);
            break;
          case 'build_privacy_container':
            openMainWindow();
            dockerManager.runCommand('build_privacy_container',
              formatMessage(null, 'messages.buildingPrivacyContainer'),
              'Building', 'Stopped', false);
            break;
          case 'build_extractor_container':
            openMainWindow();
            dockerManager.runCommand('build_extractor_container',
              formatMessage(null, 'messages.buildingExtractorContainer'),
              'Building', 'Stopped', false);
            break;
          // JupyterLab commands
          case 'open-jupyter':
            openJupyterLab();
            break;
          case 'stop-jupyter':
            openMainWindow();
            dockerManager.runCommand('stop-jupyter',
              formatMessage(null, 'messages.stoppingJupyterLab'),
              'Starting', 'Running');
            break;
          // Document DB commands
          case 'import-db':
            openMainWindow();
            dockerManager.runCommand('import-db',
              formatMessage(null, 'messages.importingDocumentDB'),
              'Importing', 'Stopped');
            break;
          case 'export-db':
            openMainWindow();
            dockerManager.runCommand('export-db',
              formatMessage(null, 'messages.exportingDocumentDB'),
              'Exporting', 'Stopped');
            break;
        }
      } catch (error) {
        console.error('Error during app initialization:', error);
      }
    });

    // Check requirements and update menu after the main window is ready
    dockerManager.checkRequirements()
      .then(() => {
        metRequirements = true;
      })
      .catch(error => {
        console.log(`Docker requirements check failed: ${error}`);
        // Show error dialog
        dialog.showErrorBox(i18n.t('dialogs.error'), error);
      })
      .finally(() => {
        updateApplicationMenu();
        // Only try to start Docker if we successfully met requirements
        if (metRequirements) {
          dockerManager.ensureDockerDesktopRunning();
        }
      });

    app.on('activate', () => {
      // Only create main window if it doesn't exist
      if (!mainWindow || mainWindow.isDestroyed()) {
        createMainWindow();
      } else {
        // If mainWindow exists, just show it
        designTokens.showWindow(mainWindow, { focus: true });
      }
    });

    // Handle custom URL protocol (monadic://)
    app.on('open-url', (event, url) => {
      event.preventDefault();

      // Parse the URL
      const urlParts = url.replace('monadic://', '').split('/');
      const command = urlParts[0];

      console.log(`Custom URL protocol received: ${url}, command: ${command}`);

      switch (command) {
        case 'show-browser':
          // Show internal browser window (start server if not running)
          if (currentStatus === 'Running' || currentStatus === 'Ready') {
            // Verify server is actually running before opening browser
            fetch('http://localhost:4567', appSecret.request())
              .then(response => {
                if (response.ok && browserMode === 'internal') {
                  openWebViewWindow('http://localhost:4567');
                } else if (!response.ok) {
                  throw new Error('Server not responding');
                }
              })
              .catch(error => {
                console.error('Server verification failed, restarting:', error);
                // Server not responding, need to start it
                currentStatus = 'Stopped';
                updateStatusIndicator('Stopped');
                updateTrayImage('Stopped');
                updateContextMenu(false);
                dockerManager.checkRequirements()
                  .then(() => {
                    dockerManager.runCommand('start', formatMessage(null, 'messages.monadicChatPreparing'), 'Starting', 'Running');
                  })
                  .catch((error) => {
                    console.log(`Docker requirements check failed: ${error}`);
                  });
              });
          } else {
            // Server not running - start it (will auto-open browser)
            dockerManager.checkRequirements()
              .then(() => {
                dockerManager.runCommand('start', formatMessage(null, 'messages.monadicChatPreparing'), 'Starting', 'Running');
              })
              .catch((error) => {
                console.log(`Docker requirements check failed: ${error}`);
              });
          }
          break;

        case 'minimize-browser':
          // Minimize internal browser window
          if (webviewWindow && !webviewWindow.isDestroyed()) {
            webviewWindow.minimize();
          }
          break;

        case 'hide-browser':
          // Hide (background) internal browser window, the same way closing
          // it does.
          backgroundReplyController.hideRequested();
          break;

        default:
          console.log(`Unknown monadic:// command: ${command}`);
      }
    });

    // Show main window if it exists
    if (mainWindow) {
      designTokens.showWindow(mainWindow);
    }

    // Set up window close handlers
    if (mainWindow) {
      mainWindow.on('close', (event) => {
        // Let the close proceed when an auto-update install is in flight;
        // otherwise Squirrel.Mac's internal app.quit() is aborted here and
        // the app stays running with just the window hidden, forcing the
        // user to quit manually (at which point the new version correctly
        // launches because the binary swap has completed in the background).
        if (isQuitting || (updater.isInstallInProgress && updater.isInstallInProgress())) {
          return;
        }
        event.preventDefault();
        mainWindow.hide();
      });
    }

    // Settings window close is handled in openSettingsWindow() with save-confirmation flow
  })();
}

// Convert Windows path to Unix path format
function toUnixPath(p) {
  return p.replace(/\\/g, '/').replace(/^([a-zA-Z]):/, '/mnt/$1').toLowerCase();
}

// ─── Document DB encryption ────────────────────────────────────────────
//
// AES-256-GCM with PBKDF2 (SHA-256, 600 000 iterations) over a per-export
// random salt. File layout (all big-endian):
//
//   magic    : 4 bytes  ("MQDB")
//   version  : 1 byte   (0x01)
//   salt     : 16 bytes
//   iv       : 12 bytes
//   ciphertext (variable)
//   authTag  : 16 bytes (last 16 bytes of the file)
//
// Streaming friendly (file size can be GB-scale): we pre-write the header,
// stream cipher.update(chunk) for each disk read chunk, then append the
// auth tag once cipher.final() resolves. Decrypt mirrors this — read
// header from the front, read auth tag from the tail (via stat()), stream
// the middle through the decipher.
//
// File format constants
const DB_ENC_MAGIC = Buffer.from([0x4d, 0x51, 0x44, 0x42]); // 'MQDB'
const DB_ENC_VERSION = 0x01;
const DB_ENC_SALT_BYTES = 16;
const DB_ENC_IV_BYTES = 12;
const DB_ENC_TAG_BYTES = 16;
const DB_ENC_HEADER_BYTES = 4 + 1 + DB_ENC_SALT_BYTES + DB_ENC_IV_BYTES;
const DB_ENC_KDF_ITERATIONS = 600000; // OWASP 2023 recommendation for PBKDF2-HMAC-SHA256

function encryptDbExport(plainPath, encPath, passphrase) {
  return new Promise((resolve, reject) => {
    const salt = crypto.randomBytes(DB_ENC_SALT_BYTES);
    const iv = crypto.randomBytes(DB_ENC_IV_BYTES);
    let key;
    try {
      key = crypto.pbkdf2Sync(passphrase, salt, DB_ENC_KDF_ITERATIONS, 32, 'sha256');
    } catch (err) {
      return reject(err);
    }
    const cipher = crypto.createCipheriv('aes-256-gcm', key, iv);

    // The input first: a failure there leaves nothing to clean up.
    let fin;
    let fout;
    try {
      fin = readStreamNoFollow(plainPath);
      fout = writeStreamNoFollow(encPath);
    } catch (err) {
      if (fin) fin.destroy();
      return reject(err);
    }
    fout.on('error', (err) => {
      fout.discard();
      reject(err);
    });

    // Header
    fout.write(DB_ENC_MAGIC);
    fout.write(Buffer.from([DB_ENC_VERSION]));
    fout.write(salt);
    fout.write(iv);

    fin.on('error', (err) => {
      fout.destroy();
      fout.discard();
      reject(err);
    });

    fin.on('data', (chunk) => {
      const enc = cipher.update(chunk);
      if (enc.length > 0) fout.write(enc);
    });
    fin.on('end', () => {
      try {
        const tail = cipher.final();
        if (tail.length > 0) fout.write(tail);
        fout.write(cipher.getAuthTag());
        fout.commit().then(resolve, reject);
      } catch (err) {
        fout.destroy();
        fout.discard();
        reject(err);
      }
    });
  });
}

function decryptDbImport(encPath, plainPath, passphrase) {
  return new Promise((resolve, reject) => {
    let stat;
    try {
      stat = fs.lstatSync(encPath);
    } catch (err) {
      return reject(err);
    }
    const totalSize = stat.size;
    if (totalSize < DB_ENC_HEADER_BYTES + DB_ENC_TAG_BYTES) {
      return reject(new Error('Encrypted DB file is truncated.'));
    }

    let fd;
    try {
      fd = openReadNoFollow(encPath);
    } catch (err) {
      return reject(err);
    }

    try {
      const headerBuf = Buffer.alloc(DB_ENC_HEADER_BYTES);
      fs.readSync(fd, headerBuf, 0, DB_ENC_HEADER_BYTES, 0);
      if (!headerBuf.subarray(0, 4).equals(DB_ENC_MAGIC)) {
        fs.closeSync(fd);
        return reject(new Error('Not an encrypted Monadic Chat DB export (magic mismatch).'));
      }
      if (headerBuf[4] !== DB_ENC_VERSION) {
        fs.closeSync(fd);
        return reject(new Error('Unsupported encrypted DB format version: ' + headerBuf[4]));
      }
      const salt = headerBuf.subarray(5, 5 + DB_ENC_SALT_BYTES);
      const iv = headerBuf.subarray(5 + DB_ENC_SALT_BYTES, 5 + DB_ENC_SALT_BYTES + DB_ENC_IV_BYTES);

      const tagBuf = Buffer.alloc(DB_ENC_TAG_BYTES);
      fs.readSync(fd, tagBuf, 0, DB_ENC_TAG_BYTES, totalSize - DB_ENC_TAG_BYTES);
      fs.closeSync(fd);

      const key = crypto.pbkdf2Sync(passphrase, salt, DB_ENC_KDF_ITERATIONS, 32, 'sha256');
      const decipher = crypto.createDecipheriv('aes-256-gcm', key, iv);
      decipher.setAuthTag(tagBuf);

      // The input first: a failure there leaves nothing to clean up.
      const fin = readStreamNoFollow(encPath, {
        start: DB_ENC_HEADER_BYTES,
        end: totalSize - DB_ENC_TAG_BYTES - 1
      });
      let fout;
      try {
        fout = writeStreamNoFollow(plainPath);
      } catch (err) {
        fin.destroy();
        throw err;
      }
      fout.on('error', (err) => {
        fout.discard();
        reject(err);
      });
      fin.on('error', (err) => {
        fout.destroy();
        fout.discard();
        reject(err);
      });

      fin.on('data', (chunk) => {
        const dec = decipher.update(chunk);
        if (dec.length > 0) fout.write(dec);
      });
      fin.on('end', () => {
        try {
          const tail = decipher.final();
          if (tail.length > 0) fout.write(tail);
          fout.commit().then(resolve, reject);
        } catch (err) {
          fout.destroy();
          // Drop the partial decrypt; an authentication failure produces an
          // unusable file, and the file in place is left as it was.
          fout.discard();
          reject(new Error('Decryption failed (wrong passphrase or tampered file).'));
        }
      });
    } catch (err) {
      try { fs.closeSync(fd); } catch (_) { /* ignore */ }
      reject(err);
    }
  });
}

// Open a small modal BrowserWindow that prompts for a passphrase. Returns
// a Promise that resolves to a string on submit, or null on cancel.
//
// `opts.confirmRequired` (default true) shows a "confirm" field; for
// decrypt-time prompts pass false to allow a single-field prompt.
function promptPassphrase(parent, opts) {
  const options = Object.assign({
    title: i18n.t('dialogs.exportDbPassphraseTitle'),
    hint: i18n.t('dialogs.exportDbPassphraseHint'),
    confirmRequired: true
  }, opts || {});
  // The window's own words, in the app's language.
  options.lang = i18n.getLanguage();
  options.labels = {
    windowTitle: i18n.t('dialogs.passphrase.windowTitle'),
    label: i18n.t('dialogs.passphrase.label'),
    confirmLabel: i18n.t('dialogs.passphrase.confirmLabel'),
    tooShort: i18n.t('dialogs.passphrase.tooShort'),
    mismatch: i18n.t('dialogs.passphrase.mismatch'),
    cancel: i18n.t('dialogs.cancel'),
    ok: i18n.t('dialogs.ok')
  };

  return new Promise((resolve) => {
    const win = new BrowserWindow({
      parent: parent || undefined,
      modal: !!parent,
      width: 400,
      height: options.confirmRequired ? 276 : 214,
      useContentSize: true,
      resizable: false,
      minimizable: false,
      maximizable: false,
      title: options.labels.windowTitle,
      show: false,
      autoHideMenuBar: true,
      webPreferences: {
        preload: path.join(__dirname, 'preload-passphrase.js'),
        contextIsolation: true,
        nodeIntegration: false,
        sandbox: true
      }
    });

    let resolved = false;
    let showTimer = null;
    function settle(value) {
      if (resolved) return;
      resolved = true;
      clearTimeout(showTimer);
      ipcMain.removeListener('passphrase-prompt:result', onResult);
      ipcMain.removeListener('passphrase-prompt:fit', onFit);
      if (!win.isDestroyed()) win.close();
      resolve(value);
    }

    function onResult(event, payload) {
      if (win.isDestroyed() || event.sender !== win.webContents) return;
      if (payload && payload.ok && typeof payload.passphrase === 'string') {
        settle(payload.passphrase);
      } else {
        settle(null);
      }
    }
    ipcMain.on('passphrase-prompt:result', onResult);

    // The page reports the height its content needs (titles and hints are
    // translated and wrap); the window takes it before it is shown. If no
    // report comes, the window is shown at its first size.
    let shown = false;
    function show() {
      if (shown) return;
      shown = true;
      designTokens.showWindow(win);
    }
    const onFit = createFitHandler(win, { width: 400, onFitted: show });
    ipcMain.on('passphrase-prompt:fit', onFit);

    win.on('closed', () => settle(null));
    designTokens.prepareWindow(win, loadDesignTokens);
    win.webContents.once('did-finish-load', () => {
      win.webContents.send('passphrase-prompt:init', options);
      showTimer = setTimeout(show, 1000);
    });
    win.loadFile(path.join(__dirname, 'passphrase-prompt.html'));
  });
}

// Fetch a URL with retries and a delay between attempts
function fetchWithRetry(url, options = {}, retries = 30, delay = 2000, timeout = 20000) {
  const attemptFetch = async (attempt) => {
    try {
      const controller = new AbortController();
      const timeoutId = setTimeout(() => controller.abort(), timeout);

      const response = await fetch(url, { ...options, signal: controller.signal });
      clearTimeout(timeoutId);

      if (!response.ok) {
        throw new Error(`HTTP error! status: ${response.status}`);
      }
      console.log(`Connecting to server: success`);
      return true;
    } catch (error) {
      const attemptMessage = `Connecting to server: attempt ${attempt} failed`;
      console.log(attemptMessage);
      // Only send to UI if English is selected (for other languages, these are intentionally hidden)
      const currentLang = i18n.currentLanguage || 'en';
      if (currentLang === 'en' && mainWindow && !mainWindow.isDestroyed()) {
        sendToConsole('command-output', attemptMessage);
      }
      
      if (attempt <= retries) {
        // Add more informative messages based on attempt number (English only)
        if (currentLang === 'en') {
          let statusMessage = '';
          if (attempt === 2) {
            statusMessage = `🚀 Starting Docker containers and Ruby server...`;
          } else if (attempt === 5) {
            statusMessage = `📦 Loading application modules...`;
          } else if (attempt === 10) {
            statusMessage = `⏳ Almost ready, please wait...`;
          }
          
          if (statusMessage) {
            console.log(statusMessage);
            if (mainWindow && !mainWindow.isDestroyed()) {
              sendToConsole('command-output', statusMessage);
            }
          }
        }
        
        const retryMessage = `Retrying in ${delay}ms . . .`;
        console.log(retryMessage);
        // Only send to UI if English is selected (for other languages, these are intentionally hidden)
        if (currentLang === 'en' && mainWindow && !mainWindow.isDestroyed()) {
          sendToConsole('command-output', retryMessage);
        }
        await new Promise(resolve => setTimeout(resolve, delay));
        return attemptFetch(attempt + 1);
      } else {
        // Only log error but don't throw it to avoid showing error dialog
        console.log(`Failed to connect to server after ${retries} attempts. Please check the error log in the log folder.`);
        // Return false instead of throwing error to indicate failure without causing an exception
        return false;
      }
    }
  };
  return attemptFetch(1);
}

let fetchWithRetryCalled = false;


function isPortTaken(port, callback) {
  const tester = net.createServer()
    .once('error', err => {
      if (err.code === 'EADDRINUSE') {
        callback(true);
      } else {
        callback(err);
      }
    })
    .once('listening', () => {
      tester.once('close', () => {
        callback(false);
      }).close();
    })
    .listen(port);
}

function updateStatus() {
  
  // Standard port check for Docker mode
  const port = 4567;
  isPortTaken(port, (taken) => {
    if (taken && !initialLaunch) {
      currentStatus = 'Starting';
      initialLaunch = false;
    } else {
      currentStatus = 'Stopped';
    }
    updateContextMenu(false);
    updateStatusIndicator(currentStatus);
  });
}

// Update the tray image based on the current status
function updateTrayImage(status) {
  if (tray) {
    let iconFile = status;
    if (status === 'Ready') {
      iconFile = 'Running';
    }
    try {
      if (process.platform === 'darwin') {
        let image = nativeImage.createFromPath(path.join(iconDir, `${iconFile}Template.png`));
        if (image.isEmpty()) {
          image = nativeImage.createFromPath(path.join(iconDir, 'BuildingTemplate.png'));
        }
        image.setTemplateImage(true);
        tray.setImage(image);
      } else {
        tray.setImage(path.join(iconDir, `${iconFile}.png`));
      }
    } catch (error) {
      console.error(`Error loading tray icon for status ${status}:`, error);
      tray.setImage(path.join(iconDir, 'Building.png'));
    }
  }
}

function updateContextMenu(disableControls = false) {
  updateTrayImage(currentStatus);
  if (tray) {
    // Create fresh menu items with current translations
    const freshMenuItems = [
      statusMenuItem,
      { type: 'separator' },
      {
        label: i18n.t('menu.start'),
        click: () => {
          openMainWindow();
          dockerManager.checkRequirements()
            .then(() => {
              dockerManager.runCommand('start', formatMessage(null, 'messages.monadicChatPreparing'), 'Starting', 'Running');
            })
            .catch((error) => {
              console.log(`Docker requirements check failed: ${error}`);
              dialog.showErrorBox(i18n.t('dialogs.dockerErrorTitle'), error);
            });
        },
        enabled: disableControls ? false : currentStatus === 'Stopped'
      },
      {
        label: i18n.t('menu.stop'),
        click: () => {
          openMainWindow();
          dockerManager.runCommand('stop', formatMessage(null, 'messages.monadicChatStopping'), 'Stopping', 'Stopped');
        },
        enabled: disableControls ? false : ['Running', 'Ready', 'Starting', 'Building'].includes(currentStatus)
      },
      {
        label: i18n.t('menu.restart'),
        click: () => {
          openMainWindow();
          dockerManager.runCommand('restart', formatMessage(null, 'messages.monadicChatRestarting'), 'Restarting', 'Running');
        },
        enabled: disableControls ? false : (currentStatus === 'Running' || currentStatus === 'Ready')
      },
      { type: 'separator' },
      {
        label: i18n.t('menu.openConsole'),
        click: () => {
          openMainWindow();
        }
      },
      // The Web UI window kept in the background after it was closed.
      ...(backgroundReply.hidden ? [
        { label: i18n.t('menu.showWebUI'), click: () => showWebViewWindow() },
        { label: i18n.t('menu.closeWebUI'), click: () => closeWebViewWindow() }
      ] : []),
      {
        label: i18n.t('menu.openBrowser'),
        click: () => {
          shell.openExternal('http://localhost:4567');
        },
        enabled: disableControls ? false : (currentStatus === 'Running' || currentStatus === 'Ready')
      },
      {
        label: i18n.t('menu.openNoVNC'),
        click: () => {
          openNoVNCWindow();
        },
        enabled: disableControls ? false : (currentStatus === 'Running' || currentStatus === 'Ready')
      },
      {
        label: i18n.t('menu.openSharedFolder'),
        click: () => {
          openSharedFolder();
        }
      },
      { type: 'separator' },
      {
        label: i18n.t('menu.settings'),
        click: () => {
          openSettingsWindow();
        }
      },
      {
        label: i18n.t('menu.quit'),
        click: () => {
          quitApp(mainWindow);
        }
      }
    ];
    
    contextMenu = Menu.buildFromTemplate(freshMenuItems);
    tray.setContextMenu(contextMenu);

    if (mainWindow && !mainWindow.isDestroyed()) {
      sendToConsole('update-controls', { status: currentStatus, disableControls });
    }
    updateApplicationMenu();
  }
}

function updateApplicationMenu() {
  // Make sure to update menu structure to reflect the current status
  // Read PRIVACY_FILTER / EXTRACTOR_SERVICE from env so the Build menus
  // reflect the user's opt-in choice, not just the Docker container status.
  const envCfg = loadSettings() || {};
  const privacyFilterOn = String(envCfg.PRIVACY_FILTER ?? 'true').toLowerCase() !== 'false';
  const extractorServiceOn = String(envCfg.EXTRACTOR_SERVICE || '').toLowerCase() === 'true';

  // Create standard menu
  const menu = Menu.buildFromTemplate([
    {
      label: i18n.t('menu.file'),
      submenu: [
        {
          label: i18n.t('menu.about'),
          click: () => {
            dialog.showMessageBox(mainWindow, {
              type: 'info',
              title: i18n.t('menu.about'),
              message: i18n.t('menu.aboutMessage', { version: app.getVersion() }),
              detail: i18n.t('menu.aboutDetail'),
              buttons: [i18n.t('dialogs.ok')],
              icon: path.join(iconDir, 'app-icon.png')
            });
          }
        },
        {
          type: 'separator'
        },
        {
          label: i18n.t('menu.checkForUpdates'),
          click: () => {
            openMainWindow();
            checkForUpdates();
          }
        },
        {
          label: i18n.t('menu.removeDockerData'),
          click: () => {
            removeDockerData();
          }
        },
        {
          label: i18n.t('menu.howToUninstall'),
          click: () => {
            shell.openExternal('https://yohasebe.github.io/monadic-chat/#/getting-started/uninstallation');
          }
        },
        {
          type: 'separator'
        },
        {
          label: i18n.t('menu.window'),
          accelerator: 'Cmd+N',
          click: () => {
            openMainWindow();
          }
        },
        {
          label: i18n.t('menu.minimize'),
          accelerator: 'Cmd+M',
          click: () => {
            if (mainWindow) {
              mainWindow.minimize();
            }
          }
        },
        {
          label: i18n.t('menu.close'),
          accelerator: 'Cmd+W',
          click: () => {
            if (mainWindow) {
              mainWindow.close();
            }
          }
        },
        {
          type: 'separator'
        },
        {
          label: i18n.t('menu.quit'),
          accelerator: process.platform === 'darwin' ? 'Cmd+Q' : 'Ctrl+Q',
          click: () => {
            quitApp(mainWindow);
          }
        }
      ]
    },
    // Standard Edit menu with role-based items so shortcuts work
    // in any focused window (including DevTools)
    {
      label: i18n.t('menu.edit'),
      submenu: [
        { role: 'undo' },
        { role: 'redo' },
        { type: 'separator' },
        { role: 'cut' },
        { role: 'copy' },
        { role: 'paste' },
        { type: 'separator' },
        { role: 'selectAll' }
      ]
    },
    {
      label: i18n.t('menu.actions'),
      submenu: [
        {
          label: i18n.t('menu.installOptions') || 'Install Options',
          click: () => {
            openSettingsWindow('install-options');
          }
        },
        { type: 'separator' },
        {
          label: i18n.t('menu.start'),
          click: () => {
            openMainWindow();
            dockerManager.checkRequirements()
              .then(() => {
                dockerManager.runCommand('start', formatMessage(null, 'messages.monadicChatPreparing'), 'Starting', 'Running');
              })
              .catch((error) => {
                console.log(`Docker requirements check failed: ${error}`);
                dialog.showErrorBox(i18n.t('dialogs.dockerErrorTitle'), error);
              });
          },
          enabled: currentStatus === 'Stopped'
        },
        {
          label: i18n.t('menu.stop'),
          click: () => {
            openMainWindow();
            dockerManager.runCommand('stop', formatMessage(null, 'messages.monadicChatStopping'), 'Stopping', 'Stopped');
          },
          enabled: ['Running', 'Ready', 'Starting', 'Building'].includes(currentStatus)
        },
        {
          label: i18n.t('menu.restart'),
          click: () => {
            openMainWindow();
            dockerManager.runCommand('restart', formatMessage(null, 'messages.monadicChatRestarting'), 'Restarting', 'Running');
          },
          enabled: currentStatus === 'Running' || currentStatus === 'Ready'
        },
        {
          type: 'separator'
        },
        
        // Docker build commands
          {
            label: i18n.t('menu.buildAll'),
            click: () => {
              openMainWindow();
              dockerManager.runCommand('build',
                formatMessage(null, 'messages.buildingMonadicChat'),
                'Building',
                'Stopped',
                false);
            },
            enabled: currentStatus === 'Stopped' || currentStatus === 'Uninstalled'
          },
          {
            label: i18n.t('menu.buildRubyContainer'),
            click: () => {
              openMainWindow();
              dockerManager.runCommand('build_ruby_container',
                formatMessage(null, 'messages.buildingRubyContainer'),
                'Building',
                'Stopped',
                false);
            },
            enabled: currentStatus === 'Stopped' || currentStatus === 'Uninstalled'
          },
          {
            label: i18n.t('menu.buildPythonContainer'),
            click: () => {
              openMainWindow();
              dockerManager.runCommand('build_python_container',
                formatMessage(null, 'messages.buildingPythonContainer'),
                'Building',
                'Stopped',
                false);
            },
            enabled: currentStatus === 'Stopped' || currentStatus === 'Uninstalled'
          },
          {
            label: i18n.t('menu.buildUserContainers'),
            click: () => {
              openMainWindow();
              dockerManager.runCommand('build_user_containers',
                formatMessage(null, 'messages.buildingUserContainers'),
                'Building',
                'Stopped',
                false);
            },
            enabled: currentStatus === 'Stopped' || currentStatus === 'Uninstalled'
          },
          {
            label: i18n.t('menu.buildPrivacyContainer'),
            click: () => {
              openMainWindow();
              dockerManager.runCommand('build_privacy_container',
                formatMessage(null, 'messages.buildingPrivacyContainer'),
                'Building',
                'Stopped',
                false);
            },
            enabled: (currentStatus === 'Stopped' || currentStatus === 'Uninstalled') && privacyFilterOn
          },
          {
            label: i18n.t('menu.buildExtractorContainer'),
            click: () => {
              openMainWindow();
              dockerManager.runCommand('build_extractor_container',
                formatMessage(null, 'messages.buildingExtractorContainer'),
                'Building',
                'Stopped',
                false);
            },
            enabled: (currentStatus === 'Stopped' || currentStatus === 'Uninstalled') && extractorServiceOn
          },
          {
            type: 'separator'
          },
          {
            label: i18n.t('menu.openJupyterLab'),
            click: () => openJupyterLab(),
            enabled: (currentStatus === 'Running' || currentStatus === 'Ready') && metRequirements
          },
          {
            label: i18n.t('menu.stopJupyterLab'),
            click: () => {
              dockerManager.runCommand('stop-jupyter', formatMessage(null, 'messages.stoppingJupyterLab'), 'Starting', 'Running');
            },
            enabled: (currentStatus === 'Running' || currentStatus === 'Ready') && metRequirements
          },
          {
            type: 'separator'
          },
          {
            label: i18n.t('menu.importDocumentDB'),
            click: async () => {
              // Importing wipes the qdrant volume and replaces it with the
              // contents of the tarball — irreversible. Confirm before
              // proceeding so an accidental click does not destroy the
              // user's saved conversations and PDFs.
              const result = await dialog.showMessageBox(mainWindow, {
                type: 'warning',
                buttons: [i18n.t('dialogs.importDbContinue'), i18n.t('dialogs.cancel')],
                defaultId: 1,
                cancelId: 1,
                noLink: true,
                title: i18n.t('dialogs.importDbConfirmTitle'),
                message: i18n.t('dialogs.importDbConfirmMessage'),
                detail: i18n.t('dialogs.importDbConfirmDetail'),
                icon: path.join(iconDir, 'app-icon.png')
              });
              if (result.response !== 0) return;

              // Detect which file is present. Prefer the encrypted form
              // when it exists so users do not accidentally import an
              // older plaintext copy left behind from a previous export.
              const dataDir = path.join(os.homedir(), 'monadic', 'data');
              const plainPath = path.join(dataDir, 'monadic-qdrant.tar.gz');
              const encPath = plainPath + '.enc';
              const hasEnc = fs.existsSync(encPath);
              const hasPlain = fs.existsSync(plainPath);
              if (!hasEnc && !hasPlain) {
                dialog.showErrorBox(i18n.t('dialogs.error'), i18n.t('dialogs.documentDbNotFound'));
                return;
              }

              let createdTempPlain = false;
              if (hasEnc) {
                const passphrase = await promptPassphrase(mainWindow, {
                  title: i18n.t('dialogs.importDbPassphraseTitle'),
                  hint: i18n.t('dialogs.importDbPassphraseHint'),
                  confirmRequired: false
                });
                if (passphrase === null) return;
                openMainWindow();
                writeToScreen(formatMessage(null, 'dialogs.importDbDecryptingMessage'));
                try {
                  await decryptDbImport(encPath, plainPath, passphrase);
                  createdTempPlain = true;
                } catch (err) {
                  writeToScreen('[ERROR]: ' + (err && err.message ? err.message : i18n.t('dialogs.importDbDecryptFailed')));
                  return;
                }
              }

              openMainWindow();
              try {
                await dockerManager.runCommand('import-db', formatMessage(null, 'messages.importingDocumentDB'), 'Importing', 'Stopped');
              } finally {
                // Remove the temporary decrypted tarball regardless of
                // whether the import succeeded — the qdrant volume has
                // already been wiped by monadic.sh, so leaving the
                // plaintext on disk only widens the leak surface.
                if (createdTempPlain) {
                  try { fs.unlinkSync(plainPath); } catch (_) { /* ignore */ }
                }
              }
            },
            enabled: currentStatus === 'Stopped' && metRequirements
          },
          {
            label: i18n.t('menu.exportDocumentDB'),
            click: async () => {
              // The plain export contains every saved conversation and
              // PDF in plaintext. Strongly steer the
              // user toward the encrypted variant; "Export Plain" is
              // still available but explicit.
              const result = await dialog.showMessageBox(mainWindow, {
                type: 'warning',
                buttons: [
                  i18n.t('dialogs.exportDbEncrypted'),
                  i18n.t('dialogs.exportDbPlain'),
                  i18n.t('dialogs.cancel')
                ],
                defaultId: 0,
                cancelId: 2,
                noLink: true,
                title: i18n.t('dialogs.exportDbConfirmTitle'),
                message: i18n.t('dialogs.exportDbConfirmMessage'),
                detail: i18n.t('dialogs.exportDbConfirmDetail'),
                icon: path.join(iconDir, 'app-icon.png')
              });
              if (result.response === 2) return;

              const encrypt = (result.response === 0);
              let passphrase = null;
              if (encrypt) {
                passphrase = await promptPassphrase(mainWindow, {
                  title: i18n.t('dialogs.exportDbPassphraseTitle'),
                  hint: i18n.t('dialogs.exportDbPassphraseHint'),
                  confirmRequired: true
                });
                if (passphrase === null) return;
              }

              // Run the plain export first; encrypt as a post-process.
              await dockerManager.runCommand('export-db', formatMessage(null, 'messages.exportingDocumentDB'), 'Exporting', 'Stopped');

              if (encrypt) {
                const dataDir = path.join(os.homedir(), 'monadic', 'data');
                const plainPath = path.join(dataDir, 'monadic-qdrant.tar.gz');
                const encPath = plainPath + '.enc';
                if (!fs.existsSync(plainPath)) return; // export already failed; success message logic in monadic.sh
                writeToScreen(formatMessage(null, 'dialogs.exportDbEncryptingMessage'));
                try {
                  await encryptDbExport(plainPath, encPath, passphrase);
                  // Remove the plaintext tarball so the encrypted file
                  // is the only artifact left on disk.
                  try { fs.unlinkSync(plainPath); } catch (_) { /* ignore */ }
                  writeToScreen('[HTML]: <p>' + i18n.t('dialogs.exportDbEncryptedSuccess') + '</p><hr />');
                } catch (err) {
                  writeToScreen('[HTML]: <p>' + i18n.t('dialogs.exportDbEncryptedFailed')
                    + ' (' + (err && err.message ? err.message : 'unknown') + ')</p><hr />');
                }
              }
            },
            enabled: currentStatus === 'Stopped' && metRequirements
          }
      ]
    },
    {
      label: i18n.t('menu.open'),
      submenu: [
        {
          label: i18n.t('menu.openConsole'),
          click: () => {
            openMainWindow();
          }
        },
        {
          label: i18n.t('menu.openBrowser'),
          click: () => {
            shell.openExternal('http://localhost:4567');
          },
          enabled: currentStatus === 'Running' || currentStatus === 'Ready'
        },
        {
          label: i18n.t('menu.openNoVNC'),
          click: () => {
            openNoVNCWindow();
          },
          enabled: currentStatus === 'Running' || currentStatus === 'Ready'
        },
        { type: 'separator' },
        {
          label: i18n.t('menu.openSharedFolder'),
          click: () => {
            openMainWindow();
            openSharedFolder();
          }
        },
        {
          label: i18n.t('menu.openConfigFolder'),
          click: () => {
            openMainWindow();
            openConfigFolder();
          }
        },
        {
          label: i18n.t('menu.openLogFolder'),
          click: () => {
            openMainWindow();
            openLogFolder();
          }
        },
        { type: 'separator' },
        {
          label: i18n.t('menu.settings'),
          click: () => {
            openSettingsWindow();
          }
        }
      ]
    },
    {
      label: i18n.t('menu.help'),
      submenu: [
        {
          label: i18n.t('menu.documentation'),
          click: () => {
            openBrowser('https://yohasebe.github.io/monadic-chat/', true);
          }
        }
      ]
    }
    ,
    {
      label: i18n.t('menu.window'),
      submenu: [
        {
          role: 'minimize',
          accelerator: process.platform === 'darwin' ? 'Cmd+M' : 'Ctrl+M'
        },
        {
          role: 'close',
          accelerator: process.platform === 'darwin' ? 'Cmd+W' : 'Ctrl+W'
        },
        { type: 'separator' },
        {
          // Reloads the focused window, except the console (see isReloadInput)
          label: i18n.t('menu.reload'),
          accelerator: process.platform === 'darwin' ? 'Cmd+R' : 'Ctrl+R',
          click: (_item, win) => {
            if (win && win !== mainWindow && win.webContents) win.webContents.reload();
          }
        },
        // Only show DevTools option in development mode
        ...(app.isPackaged ? [] : [{
          role: 'toggleDevTools',
          accelerator: process.platform === 'darwin' ? 'Alt+Cmd+I' : 'Ctrl+Shift+I'
        }])
      ]
    }
  ]);

  Menu.setApplicationMenu(menu);
}

// Update tray menu with localized labels
function updateTrayMenu() {
  if (!tray) return;
  
  // Update the global statusMenuItem with translated status
  statusMenuItem.label = translateStatus(currentStatus || 'Stopped');
  
  const menuItems = [
    statusMenuItem,
    { type: 'separator' },
    {
      label: i18n.t('menu.startDockerContainers'),
      click: () => {
        openMainWindow();
        dockerManager.checkRequirements()
          .then(() => {
            dockerManager.runCommand('start', formatMessage(null, 'messages.monadicChatPreparing'), 'Starting', 'Running');
          })
          .catch((error) => {
            console.log(`Docker requirements check failed: ${error}`);
            dialog.showErrorBox(i18n.t('dialogs.error'), error);
          });
      }
    },
    {
      label: i18n.t('menu.stopDockerContainers'),
      click: () => {
        openMainWindow();
        dockerManager.runCommand('stop', formatMessage(null, 'messages.stoppingDockerServices'), 'Stopping', 'Stopped');
      }
    },
    { type: 'separator' },
    {
      label: i18n.t('tray.show'),
      click: () => {
        openMainWindow();
      }
    },
    {
      label: i18n.t('menu.settings'),
      click: () => {
        openSettingsWindow();
      }
    },
    { type: 'separator' },
    {
      label: i18n.t('tray.quit'),
      click: () => {
        quitApp(mainWindow);
      }
    }
  ];
  
  const contextMenu = Menu.buildFromTemplate(menuItems);
  tray.setContextMenu(contextMenu);
}

// Helper function to translate status values
function translateStatus(status) {
  if (!status) return '';
  // i18n.t returns the key itself when there is no translation.
  const key = `status.${status.toLowerCase().replace(/\s+/g, '')}`;
  const label = i18n.t(key);
  return label === key ? status : label;
}

// Helper function to format HTML messages with translations
function formatMessage(type, messageKey, params = {}) {
  const icons = {
    info: '<i class="fa-solid fa-circle-info" style="color:#61b0ff;"></i>',
    success: '<i class="fa-solid fa-circle-check" style="color: #22ad50;"></i>',
    warning: '<i class="fa-solid fa-circle-exclamation" style="color: #FF7F07;"></i>',
    error: '<i class="fa-solid fa-circle-exclamation" style="color:#DC4C64;"></i>',
    sync: '<i class="fa-solid fa-sync fa-spin"></i>',
    server: '<i class="fa-solid fa-server" style="color:#DC4C64;"></i>',
    laptop: '<i class="fa-solid fa-laptop" style="color:#4CACDC;"></i>',
    ruby: '<i class="fa-solid fa-gem" style="color:#CC342D;"></i>',
    python: '<i class="fa-brands fa-python" style="color:#3776AB;"></i>',
    ollama: '<i class="fa-solid fa-horse icon-ollama"></i>'
  };
  
  let message = i18n.t(messageKey, params);
  if (type && icons[type]) {
    // Include data attributes for re-translation
    return `[HTML]: <p data-i18n-key="${messageKey}" data-i18n-type="${type}" data-i18n-params='${JSON.stringify(params)}'>${icons[type]} ${message}</p>`;
  }
  return `[HTML]: <p data-i18n-key="${messageKey}" data-i18n-params='${JSON.stringify(params)}'>${message}</p>`;
}

// Send a message to the renderer process to write to the screen
function writeToScreen(text) {
  // No additional preprocessing needed - the renderer will handle HTML tags correctly
  sendToConsole('command-output', text);
}

// The console's first message: how to start (whether the container engine
// runs is shown by the indicator, and said when it does not)
function openingMessageHtml() {
  return `
    [HTML]: 
    <p><b>Monadic Chat</b></p>
    <p>${i18n.t('messages.pressStartButton')}</p>
    <hr />`;
}

// Send a message to the renderer process to update the status indicator
function updateStatusIndicator(status) {
  if (debugStatusIndicator) {
    console.log(`[STATUS INDICATOR] Setting status to: ${status}`);
    console.trace();
  }
  
  // Update current status
  currentStatus = status;
  
  // Update the global statusMenuItem with translated status
  const translatedStatus = translateStatus(status);
  statusMenuItem.label = translatedStatus;
  
  // Send both the original status and translated version
  sendToConsole('update-status-indicator', status, translatedStatus);
  // Also update the settings window if open
  if (settingsWindow && !settingsWindow.isDestroyed()) {
    settingsWindow.webContents.send('update-status-indicator', status, translatedStatus);
  }

  // Update tray menu to reflect the new status
  updateContextMenu(false);
}

// IPC handler for programmatic chat capture (no Selenium)
// (removed) capture-chat-screenshot IPC handler

let pendingCloseTimers = { settings: null };

// ---------------- Translations loader for renderer ----------------
ipcMain.handle('get-translations', async (_e, lang) => {
  try {
    const fs = require('fs');
    const path = require('path');
    const baseDir = path.join(__dirname, 'translations');
    const safeLang = (lang || 'en').toLowerCase();
    const candidate = path.join(baseDir, `${safeLang}.json`);
    const fallback = path.join(baseDir, `en.json`);
    let data = null;
    if (fs.existsSync(candidate)) {
      data = JSON.parse(fs.readFileSync(candidate, 'utf8'));
    } else if (fs.existsSync(fallback)) {
      data = JSON.parse(fs.readFileSync(fallback, 'utf8'));
    } else {
      return {};
    }
    return data || {};
  } catch (err) {
    console.error('Failed to load translations:', err);
    return {};
  }
});

// The console window's own background, seen before its page paints: the
// light value is unchanged; dark is the page's dark body (tokens.css
// --bg-body).
function consoleBackground() {
  return nativeTheme.shouldUseDarkColors ? '#18191b' : '#f0f0f0';
}

// The settings window's own background: its page's body color in light and
// in dark (tokens.css --bg-panel).
function settingsBackground() {
  return nativeTheme.shouldUseDarkColors ? '#25272a' : '#f5f5f7';
}

function createMainWindow() {
  if (mainWindow) return;
  // A new window has not loaded yet; notices wait for its did-finish-load.
  mainWindowLoaded = false;

  mainWindow = new BrowserWindow({
    width: 820,
    minWidth: 820,
    height: 480,
    minHeight: 480,
    webPreferences: {
      nodeIntegration: false,
      contextIsolation: true,
      preload: path.join(__dirname, 'preload.js'),
      contentSecurityPolicy: "default-src 'self' http://localhost:4567 http://127.0.0.1:4567; style-src 'self' 'unsafe-inline' http://localhost:4567 http://127.0.0.1:4567; font-src 'self' data: http://localhost:4567 http://127.0.0.1:4567; script-src 'self' 'unsafe-inline' http://localhost:4567 http://127.0.0.1:4567; connect-src 'self' http://localhost:4567 ws://localhost:4567 http://127.0.0.1:4567 ws://127.0.0.1:4567 https://raw.githubusercontent.com; img-src 'self' data: http://localhost:4567 http://127.0.0.1:4567; worker-src 'self';",
      devTools: !app.isPackaged, // Only enable DevTools in development
      spellcheck: false // Disable spellcheck to avoid IMKit related errors
    },
    title: "Monadic Chat",
    useContentSize: true,
    // Shown once its page has the design variables (designTokens.showWindow)
    show: false,
    // Show menu bar to enable standard shortcuts
    autoHideMenuBar: false,
    backgroundColor: consoleBackground()
  });

  // Check if port 4567 is already in use on initial launch
  if (justLaunched) {
    isPortTaken(4567, function (taken) {
      if (taken) {
        currentStatus = 'Port in use';
        updateContextMenu(false); // Update context menu immediately if port is in use
        updateStatusIndicator(currentStatus); // Update status indicator immediately if port is in use
      }
    });
  };

  mainWindow.webContents.setWindowOpenHandler(({ url }) => {
    if (url.startsWith('https:') || url.startsWith('http:')) {
      shell.openExternal(url)
    }
    return { action: 'deny' }
  })

  designTokens.prepareWindow(mainWindow, loadDesignTokens);
  mainWindow.loadFile(path.join(__dirname, 'index.html'));
  designTokens.showWindow(mainWindow);
  
  // Ensure initial messages are sent after the window loads
  mainWindow.webContents.once('did-finish-load', () => {
    // Send initial status and version
    sendToConsole('update-status-indicator', currentStatus);
    sendToConsole('update-version', app.getVersion());

    if (startupOffline) {
      writeToScreen(formatMessage('warning', 'messages.noInternetAtStartup') + '<hr />');
    }
    sendEngineName();
    
    // Send interface language to Web UI
    const envPath = getEnvPath();
    let interfaceLanguage = 'en';
    if (envPath) {
      const envConfig = readEnvFile(envPath);
      interfaceLanguage = envConfig.UI_LANGUAGE || 'en';
      mainWindow.webContents.send('ui-language-changed', { 
        language: interfaceLanguage 
      });
    }
    
    // Set cookies
    mainWindow.webContents.executeJavaScript(`
      document.cookie = "ui-language=${interfaceLanguage}; path=/; max-age=31536000";
    `);
    
    // Send opening message if just launched
    if (justLaunched) {
      writeToScreen(openingMessageHtml());
      justLaunched = false;
      
      // Offline at startup: the warning above already says updates need a
      // connection, and a check that cannot succeed would leave the
      // "checking" line spinning with nothing to replace it.
      if (!startupOffline) {
        // Show update checking message
        writeToScreen(`[HTML]: <p class="msg-checking" style="font-size: 12px;"><i class="fa-solid fa-sync fa-spin"></i> ${i18n.t('messages.checkingForUpdates')}</p>`);

        // Check for updates after main window is loaded (no dialog)
        setTimeout(() => {
          checkForUpdatesManual(false); // false = no dialog, only main window notification
        }, 2000); // Delay to ensure window is fully loaded
      }
    }
  });

  // Every load of the console page (the first one, or one more if it
  // happens anyway) gets the messages and state kept so far; later ones are
  // sent as they come. Registered after the handler above, so what that
  // writes is in the first restore.
  mainWindow.webContents.on('did-navigate', () => {
    mainWindowLoaded = false;
  });
  mainWindow.webContents.on('did-finish-load', () => {
    mainWindow.webContents.send('console-restore', consoleHistory.snapshot());
    mainWindowLoaded = true;
  });

  // Register standard keyboard shortcuts
  mainWindow.webContents.on('before-input-event', (event, input) => {
    // The console does not reload: its page shows what main keeps.
    if (isReloadInput(input)) {
      event.preventDefault();
      return;
    }
    // For Cmd+C / Ctrl+C (Copy)
    if ((input.meta || input.control) && input.key === 'c') {
      mainWindow.webContents.copy();
    }
    // Disable Cmd+A / Ctrl+A (Select All) in main window
    else if ((input.meta || input.control) && input.key === 'a') {
      event.preventDefault();
    }
  });


  mainWindow.on('closed', () => {
    mainWindow = null;
  });

  // Create minimal application menu with only Edit functionality for keyboard shortcuts
  const template = [
    {
      label: 'Edit',
      submenu: [
        { role: 'undo' },
        { role: 'redo' },
        { type: 'separator' },
        { role: 'cut' },
        { role: 'copy' },
        { role: 'paste' },
        { role: 'delete' }
      ]
    }
  ];

  // Don't set menu here - updateApplicationMenu() handles it

  mainWindow.on('close', (event) => {
    // See the matching handler near line ~1865 for rationale — the
    // install-in-progress bypass keeps Squirrel.Mac's quit path unblocked.
    if (isQuitting || (updater.isInstallInProgress && updater.isInstallInProgress())) {
      return;
    }
    event.preventDefault();
    mainWindow.hide();
  });
}

// The shared folder on this computer: ~/monadic/data, and on Windows the
// same folder inside WSL, where the containers mount it from. WSL's own
// $HOME is used as it is (not rebuilt as /home/<name>), and nothing is put
// into a shell command line. Throws when it cannot be found.
function resolveHostSharedRoot() {
  if (os.platform() !== 'win32') {
    return path.join(os.homedir(), 'monadic', 'data');
  }
  return wslMonadicPath('data');
}

// The Windows path of ~/monadic/<entry> inside WSL, from WSL's own $HOME.
// entry is one of the fixed names below, never user input.
function wslMonadicPath(entry) {
  if (!['data', 'config', 'config/env', 'log'].includes(entry)) throw new Error(`unknown entry: ${entry}`);
  const out = execFileSync('wsl.exe', ['sh', '-c', `wslpath -w "$HOME/monadic/${entry}"`], { encoding: 'utf8', timeout: 15000 });
  const found = out.trim();
  if (!found) throw new Error(`WSL did not give ~/monadic/${entry}`);
  return found;
}

function openSharedFolder() {
  let folderPath;
  try {
    folderPath = resolveHostSharedRoot();
  } catch (error) {
    console.error('Error retrieving the shared folder path:', error);
    return;
  }

  // create folderPath if it does not exist
  if (!fs.existsSync(folderPath)) {
    fs.mkdirSync(folderPath, {recursive: true});
  }

  shell.openPath(folderPath).then((result) => {
    if (result) {
      // result is a non-empty error string when the OS could not open the
      // folder — tell the user instead of failing silently.
      console.error('Error opening path:', result);
      dialog.showErrorBox(i18n.t('dialogs.openFolderFailed'), `${folderPath}\n\n${result}`);
    }
  });
}

function openConfigFolder() {
  let folderPath;
  if (os.platform() === 'darwin' || os.platform() === 'linux') {
    folderPath = path.join(os.homedir(), 'monadic', 'config');
  } else if (os.platform() === 'win32') {
    try {
      folderPath = wslMonadicPath('config');
    } catch (error) {
      console.error('Error retrieving WSL path:', error);
      return;
    }
  }
  
  // create folderPath if it does not exist
  if (!fs.existsSync(folderPath)) {
    fs.mkdirSync(folderPath, {recursive: true});
  }

  shell.openPath(folderPath).then((result) => {
    if (result) {
      // result is a non-empty error string when the OS could not open the
      // folder — tell the user instead of failing silently.
      console.error('Error opening path:', result);
      dialog.showErrorBox(i18n.t('dialogs.openFolderFailed'), `${folderPath}\n\n${result}`);
    }
  });
}

function openLogFolder() {
  let folderPath;
  if (os.platform() === 'darwin' || os.platform() === 'linux') {
    folderPath = path.join(os.homedir(), 'monadic', 'log');
  } else if (os.platform() === 'win32') {
    try {
      folderPath = wslMonadicPath('log');
    } catch (error) {
      console.error('Error retrieving WSL path:', error);
      return;
    }
  }
  
  // create folderPath if it does not exist
  if (!fs.existsSync(folderPath)) {
    fs.mkdirSync(folderPath, {recursive: true});
  }

  shell.openPath(folderPath).then((result) => {
    if (result) {
      // result is a non-empty error string when the OS could not open the
      // folder — tell the user instead of failing silently.
      console.error('Error opening path:', result);
      dialog.showErrorBox(i18n.t('dialogs.openFolderFailed'), `${folderPath}\n\n${result}`);
    }
  });
}

function openBrowser(url, outside = false, forceOpen = false) {
  // No more client mode modifications needed

  const openCommands = {
    win32: ['cmd', ['/c', 'start', url]],
    darwin: ['open', [url]],
    linux: ['xdg-open', [url]]
  };

  const platform = os.platform();

  if (!openCommands[platform]) {
    console.error('Unsupported platform');
    return;
  }

  // Enhanced browser opening function used in multiple places
  const launchBrowser = () => {
    console.log(`Opening browser to: ${url}`);
    writeToScreen(formatMessage('success', 'messages.openingBrowser'));
    
    // Use shell.openExternal instead of spawn for more reliable behavior
    shell.openExternal(url).catch(err => {
      console.error('Error opening browser with shell.openExternal:', err);
      // Fallback to spawn if shell.openExternal fails
      try {
        spawn(...openCommands[platform]);
        console.log('Browser opened with spawn fallback');
      } catch (spawnErr) {
        console.error('Error opening browser with spawn fallback:', spawnErr);
        writeToScreen(formatMessage('warning', 'messages.browserOpenFailed'));
      }
    });
  };
  
  // For forced opens or when current status is Ready/Running, bypass port checking
  if (outside || forceOpen || currentStatus === 'Ready' || currentStatus === 'Running') {
    // Open immediately without checking the port again
    launchBrowser();
    return;
  }

  // Otherwise wait until the port is taken before opening the browser
  const port = 4567;
  const timeout = 20000;
  const interval = 500;
  let time = 0;
  const timer = setInterval(() => {
    isPortTaken(port, (taken) => {
      if (taken) {
        clearInterval(timer);
        writeToScreen(formatMessage('success', 'messages.serverRunningOnPort'));
        launchBrowser();
      } else {
        if (time == 0) {
          // Reduce UI noise: log to console output instead of user-facing messages
          writeToScreen(i18n.t('messages.waitingForServer'));
        }
        time += interval;
        if (time >= timeout) {
          clearInterval(timer);
          dialog.showErrorBox(i18n.t('dialogs.error'), i18n.t('dialogs.serverStartFailed'));
        }
      }

// (Removed duplicate openWebViewWindow; unified earlier definition is used)
    });
  }, interval);
}

// JupyterLab in the system browser: started first unless it answers
// (run_jupyter.sh), then opened only once it answers.
const JUPYTER_URL = 'http://127.0.0.1:8889';

function jupyterAnswers() {
  return new Promise((resolve) => {
    const request = require('http').get(`${JUPYTER_URL}/api/status`, { timeout: 3000 }, (response) => {
      response.resume();
      resolve(response.statusCode === 200);
    });
    request.on('timeout', () => request.destroy());
    request.on('error', () => resolve(false));
  });
}

async function openJupyterLab() {
  openMainWindow();
  await dockerManager.runCommand('start-jupyter', formatMessage(null, 'messages.startingJupyterLab'), 'Starting', 'Running');
  if (await jupyterAnswers()) shell.openExternal(`${JUPYTER_URL}/lab/tree`);
}

function openNoVNCWindow() {
  if (novncWindow && !novncWindow.isDestroyed()) {
    novncWindow.focus();
    return;
  }

  novncWindow = new BrowserWindow({
    width: 1300,
    height: 900,
    minWidth: 800,
    minHeight: 600,
    title: 'noVNC - Browser View',
    webPreferences: {
      nodeIntegration: false,
      contextIsolation: true,
      devTools: !app.isPackaged
    }
  });

  const novncBaseUrl = 'http://localhost:7900';
  const novncUrl = `${novncBaseUrl}/?autoconnect=1&resize=scale`;
  novncWindow.loadURL(novncUrl);

  // Hide the noVNC control bar once the page loads
  novncWindow.webContents.on('did-finish-load', () => {
    novncWindow.webContents.insertCSS(`
      #noVNC_control_bar_anchor {
        display: none !important;
      }
    `).catch(() => {});
  });

  // Block navigation away from noVNC (e.g., clicking external links in the noVNC UI)
  novncWindow.webContents.on('will-navigate', (event, url) => {
    if (!url.startsWith(novncBaseUrl)) {
      event.preventDefault();
      shell.openExternal(url).catch(err => console.error('Failed to open external link from noVNC:', err));
    }
  });

  // Handle load failure (e.g., Selenium container not running)
  novncWindow.webContents.on('did-fail-load', (_event, _errorCode, errorDescription) => {
    console.warn(`[noVNC] Failed to load: ${errorDescription}`);
    novncWindow.loadURL(`data:text/html,${encodeURIComponent(`
      <!DOCTYPE html>
      <html><head><meta charset="utf-8"><style>
        body { font-family: -apple-system, system-ui, sans-serif; display: flex;
               align-items: center; justify-content: center; height: 100vh; margin: 0;
               background: #f5f5f5; color: #333; }
        .msg { text-align: center; }
        h2 { margin-bottom: 8px; }
        button { margin-top: 16px; padding: 8px 20px; font-size: 14px; cursor: pointer;
                 border: 1px solid #ccc; border-radius: 4px; background: #fff; }
        button:hover { background: #e8e8e8; }
      </style></head>
      <body><div class="msg">
        <h2>noVNC is not available</h2>
        <p>The Selenium container may not be running yet.</p>
        <button onclick="location.href='${novncUrl}'">Retry</button>
      </div></body></html>
    `)}`);
  });

  novncWindow.on('closed', () => {
    novncWindow = null;
  });
}

function openSettingsWindow(category = null) {
  if (!settingsWindow) {
    const mainBounds = mainWindow.getBounds();
    settingsWindow = new BrowserWindow({
      devTools: !app.isPackaged, // Only enable DevTools in development
      x: mainBounds.x,
      y: mainBounds.y,
      width: Math.min(mainBounds.width, 900),
      height: Math.min(mainBounds.height, 700),
      minWidth: 700,
      minHeight: 480,
      parent: mainWindow,
      modal: false,
      show: false,
      backgroundColor: settingsBackground(),
      frame: true,
      title: 'Monadic Chat Settings',
      webPreferences: {
        nodeIntegration: false,
        contextIsolation: true,
        preload: path.join(__dirname, 'preload.js'),
        contentSecurityPolicy: "default-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; script-src 'self' 'unsafe-inline'; connect-src 'self' https://raw.githubusercontent.com; img-src 'self' data:; worker-src 'self';"
      }
    });

    designTokens.prepareWindow(settingsWindow, loadDesignTokens);
    settingsWindow.loadFile(path.join(__dirname, 'settings.html'));
    
    // Send the current interface language to the settings window after it loads
    settingsWindow.webContents.once('did-finish-load', () => {
      const envPath = getEnvPath();
      if (envPath) {
        const envConfig = readEnvFile(envPath);
        const uiLanguage = envConfig.UI_LANGUAGE || 'en';
        settingsWindow.webContents.executeJavaScript(`
          document.cookie = "ui-language=${uiLanguage}; path=/; max-age=31536000";
          if (typeof settingsI18n !== 'undefined') {
            settingsI18n.setLanguage('${uiLanguage}');
          }
        `);
      }
      // Navigate to a specific category tab if requested
      if (category) {
        settingsWindow.webContents.executeJavaScript(
          `document.querySelector('[data-category="${category}"]')?.click();`
        );
      }
    });
    // Context menu with standard edit actions for mouse operations
    extendedContextMenu({
      window: settingsWindow,
      showUndo: true,
      showRedo: true,
      showCut: true,
      showCopy: true,
      showPaste: true,
      showSelectAll: true
    });

    settingsWindow.on('close', (event) => {
      // During auto-update install, let Squirrel's quit complete without
      // prompting the save-confirmation flow on the settings window.
      if (isQuitting || (updater.isInstallInProgress && updater.isInstallInProgress())) {
        return;
      }
      // Ask renderer if it wants to save before closing
      event.preventDefault();
      settingsWindow.webContents.send('attempt-close-settings');
      // Fallback: force hide if renderer does not respond within 3s
      if (pendingCloseTimers.settings) clearTimeout(pendingCloseTimers.settings);
      pendingCloseTimers.settings = setTimeout(() => {
        try {
          if (settingsWindow && !settingsWindow.isDestroyed()) {
            console.warn('[Main] Forcing hide of Settings (renderer unresponsive)');
            settingsWindow.hide();
          }
        } catch (_) { console.warn("[Main] Settings window operation failed:", _); }
      }, 3000);
    });
  } else {
    // Re-open: page already loaded, send fresh settings from disk
    sendSettingsToRenderer(settingsWindow.webContents);
    // Navigate to a specific category tab if requested
    if (category) {
      settingsWindow.webContents.executeJavaScript(
        `document.querySelector('[data-category="${category}"]')?.click();`
      );
    }
  }
  designTokens.showWindow(settingsWindow);
}

// Send fresh settings from disk to a renderer window
function sendSettingsToRenderer(webContents) {
  const settings = loadSettings();
  if (process.platform !== 'linux') {
    settings.OPEN_AT_LOGIN = app.getLoginItemSettings().openAtLogin ? 'true' : 'false';
  }
  if (process.platform === 'darwin') {
    settings.MENU_BAR_MODE = menuBarModeActive ? 'true' : 'false';
  }
  settings.APP_VERSION = app.getVersion();
  settings.DOCKER_STATUS = currentStatus || 'Stopped';
  settings.MET_REQUIREMENTS = metRequirements ? 'true' : 'false';
  settings._BUILD_OPTIONS_SNAPSHOTS = readBuildOptionsSnapshots();
  // The key fields of providers that are not offered are hidden and not saved.
  settings._HIDDEN_API_KEYS = keyCheck.unofferedKeys(loadUnsupportedProviders());
  webContents.send('load-settings', settings);
}

// Snapshot of the options each container was last built with, recorded by
// docker/monadic.sh after every successful build. The Settings UI compares
// the live form values against these snapshots in real time to render a
// "rebuild needed" badge on the affected sections, without round-tripping
// through the main process on every checkbox toggle.
function readBuildOptionsSnapshots() {
  const logDir = path.join(os.homedir(), 'monadic', 'log');
  const read = (name) => {
    try {
      const text = fs.readFileSync(path.join(logDir, name), 'utf8').replace(/\r\n/g, '\n');
      return dotenv.parse(text);
    } catch {
      return null;
    }
  };
  return {
    python_service: read('python_build_options.txt'),
    privacy_service: read('privacy_build_options.txt'),
    extractor_service: read('extractor_build_options.txt')
  };
}

// Ask monadic.sh which service images actually exist in the docker image
// store. Resolves to { python, privacy, extractor } booleans, or null when
// the daemon is unreachable or the output is unparseable — callers must
// then fall back to the snapshot-file heuristic instead of inferring
// "absent" from a failed query.
function queryContainerImageStatus() {
  return new Promise((resolve) => {
    // timeout: a wedged Docker daemon would otherwise block the Start
    // sequence indefinitely before the rebuild dialog can appear. On
    // timeout err is set, so we fall through to the snapshot heuristic.
    exec(monadicCmd('image-status'), { timeout: 10000 }, (err, stdout) => {
      const out = String(stdout || '');
      if (err || out.includes('DOCKER_NOT_RUNNING')) return resolve(null);
      const status = {};
      out.split('\n').forEach(line => {
        const m = line.trim().match(/^([a-z]+)=(present|absent)$/);
        if (m) status[m[1]] = m[2] === 'present';
      });
      if (!('python' in status) || !('privacy' in status) || !('extractor' in status)) {
        return resolve(null);
      }
      resolve(status);
    });
  });
}

// Compute the set of containers that would produce a different image if the
// user clicked Build now. Returns an empty array when everything is in sync.
// The Start button uses this to prompt for an optional rebuild before
// launching the app so users do not silently keep running with stale
// containers.
//
// "Not yet built" is derived from the actual docker image store
// (imageStatus from queryContainerImageStatus) — the snapshot files are an
// option-diff baseline only. Deciding "built" from snapshot existence made
// the state derive from a side channel that drifted both ways: full builds
// wrote no snapshots (fresh installs were re-prompted and python was built
// twice), and pruned images went undetected. When imageStatus is null
// (daemon down), snapshot existence remains the fallback signal.
function computePendingContainerBuilds(imageStatus = null) {
  const env = readEnvFile(getEnvPath());
  const snapshots = readBuildOptionsSnapshots();
  const truthy = (v) => String(v ?? '').toLowerCase() === 'true';
  // PRIVACY_FILTER defaults to ON when unset (the Privacy container is part of the default build set).
  const privacyEnabled = String(env.PRIVACY_FILTER ?? 'true').toLowerCase() !== 'false';
  const notBuilt = (service, snapshot) =>
    imageStatus ? !imageStatus[service] : !snapshot;
  const result = [];

  // Python: always relevant (no master flag); never-built also counts.
  // Sourced from install_options.config.js (SSOT) — adding a new
  // PYOPT_* / INSTALL_* checkbox only requires editing that file plus
  // the Dockerfile ARG/RUN, never this rebuild-detection helper.
  // The `_update` command variant is intentionally NOT in runCommand's
  // FORCE_REBUILD list: monadic.sh then takes the smart path — pulling
  // the prebuilt default image when no options are selected, or building
  // with --cache-from so only the enabled option layers are paid for.
  // The explicit menu action keeps `build_python_container` (clean
  // --no-cache rebuild).
  const pyKeys = installOptions.ENV_KEYS_PYTHON;
  const pyPrev = snapshots.python_service;
  if (notBuilt('python', pyPrev)) {
    result.push({
      container: 'python_service',
      label: i18n.t('dialogs.pendingBuilds.pythonContainer'),
      changed: null,
      buildCommand: 'build_python_container_update',
      minutes: '3–15'
    });
  } else if (pyPrev) {
    const changed = pyKeys.filter(k => pyPrev[k] !== undefined && String(pyPrev[k]) !== String(env[k] ?? 'false'));
    if (changed.length) {
      result.push({
        container: 'python_service',
        label: i18n.t('dialogs.pendingBuilds.pythonContainer'),
        changed,
        buildCommand: 'build_python_container_update',
        minutes: '3–15'
      });
    }
  }

  // Privacy: default-on. All language models are baked into the image and
  // PRIVACY_LANGS is applied at runtime, so the only rebuild-needed signal
  // is "never built before".
  if (privacyEnabled && notBuilt('privacy', snapshots.privacy_service)) {
    result.push({
      container: 'privacy_service',
      label: i18n.t('dialogs.pendingBuilds.privacyContainer'),
      changed: null,
      buildCommand: 'build_privacy_container',
      minutes: '3–5'
    });
  }

  // Extractor: only if master is on. OCR languages/backend are runtime
  // settings (EXTRACTOR_LANGS/EXTRACTOR_OCR via compose environment), so
  // like Privacy the only rebuild-needed signal is "never built before".
  if (truthy(env.EXTRACTOR_SERVICE) && notBuilt('extractor', snapshots.extractor_service)) {
    result.push({
      container: 'extractor_service',
      label: 'Library Quality Pack',
      changed: null,
      buildCommand: 'build_extractor_container',
      minutes: '5–10'
    });
  }

  return result;
}

// PRIVACY_LANGS / EXTRACTOR_LANGS are runtime settings: compose injects
// them into the service containers as environment, so a change only needs
// the running container recreated — never an image rebuild. monadic.sh
// `refresh-service` runs `compose up -d`, which recreates the container
// only when its effective config changed, and is a no-op (NOT_RUNNING)
// when the container is stopped: the next on-demand start picks up the
// new values anyway.
function refreshServiceContainersForLangChange(prevLangs, newEnv) {
  [['privacy', 'PRIVACY_LANGS'], ['extractor', 'EXTRACTOR_LANGS']].forEach(([service, key]) => {
    const before = prevLangs[key] ?? '';
    const after = newEnv[key] ?? '';
    if (String(before) === String(after)) return;
    const cmd = monadicCmd(`refresh-service ${service}`);
    exec(cmd, { env: { ...process.env, ...monadicShEnv(newEnv) } }, (err, stdout) => {
      if (err) {
        console.error(`refresh-service ${service} failed:`, err.message);
        return;
      }
      if (String(stdout || '').includes('REFRESHED')) {
        writeToScreen(`[HTML]: <p><i class='fa-solid fa-rotate' style='color:#61b0ff;'></i> ${i18n.t('messages.languageSettingsApplied', { service })}</p>`);
      }
    });
  });
}

// Start-time gate: if any container needs rebuilding to reflect the saved
// settings, prompt the user with three choices — rebuild then start, start
// anyway with the existing images, or cancel. Returns a Promise<boolean>:
// true means proceed with the Start sequence, false means abort it. When
// the user opts to rebuild, we run each pending build sequentially through
// the same dockerManager.runCommand path the Settings → Actions buttons
// already use, so log/progress display works without extra plumbing.
async function promptForPendingRebuilds() {
  const imageStatus = await queryContainerImageStatus();
  const pending = computePendingContainerBuilds(imageStatus);
  if (pending.length === 0) return true;

  // A container that was never built is not "stale": on a fresh install
  // nothing has been saved or built yet. Skipping it does not leave the
  // feature broken either — ensure-service sets the container up the first
  // time an app needs it, so that first use is the one that waits.
  const notBuiltOnly = pending.every(p => !p.changed);
  const someNotBuilt = pending.some(p => !p.changed);
  const lines = pending
    .map((p) => {
      const minutes = i18n.t('dialogs.pendingBuilds.minutes', { range: p.minutes });
      if (notBuiltOnly) return `• ${p.label} (${minutes})`;
      const reason = p.changed ? i18n.t('dialogs.pendingBuilds.optionsChanged', { options: p.changed.join(', ') }) : i18n.t('dialogs.pendingBuilds.notBuilt');
      return `• ${p.label} — ${reason} (${minutes})`;
    })
    .join('\n');
  const dialogText = notBuiltOnly
    ? {
        title: i18n.t('dialogs.pendingBuilds.setupTitle'),
        message: i18n.t('dialogs.pendingBuilds.setupMessage'),
        detail: `${lines}\n\n${i18n.t('dialogs.pendingBuilds.setupDetail')}`,
        buttons: [i18n.t('dialogs.pendingBuilds.setupButton'), i18n.t('dialogs.pendingBuilds.startNow'), i18n.t('dialogs.cancel')]
      }
    : {
        title: i18n.t('dialogs.pendingBuilds.rebuildTitle'),
        message: i18n.t('dialogs.pendingBuilds.rebuildMessage'),
        detail: `${lines}\n\n` + (someNotBuilt
          ? i18n.t('dialogs.pendingBuilds.rebuildDetailSomeNotBuilt')
          : i18n.t('dialogs.pendingBuilds.rebuildDetail')),
        buttons: [i18n.t('dialogs.pendingBuilds.rebuildButton'), i18n.t('dialogs.pendingBuilds.startAnyway'), i18n.t('dialogs.cancel')]
      };
  const choice = await dialog.showMessageBox(mainWindow, {
    type: 'question',
    ...dialogText,
    defaultId: 0,
    cancelId: 2,
    noLink: true
  });

  if (choice.response === 2) return false;
  if (choice.response === 1) return true;

  // Rebuild and Start: walk through pending builds in order. Each await
  // resolves only when runCommand finishes, so the user sees them progress
  // sequentially in the main window log.
  for (const p of pending) {
    await dockerManager.runCommand(
      p.buildCommand,
      formatMessage(null, 'messages.monadicChatPreparing'),
      'Building',
      'Stopped'
    );
  }
  return true;
}

function getEnvPath() {
  if (os.platform() === 'win32') {
    try {
      // The same file writeEnvContent narrows with chmod in WSL.
      return wslMonadicPath('config/env');
    } catch (error) {
      console.error('Error getting WSL path:', error);
      return null;
    }
  } else {
    return path.join(os.homedir(), 'monadic', 'config', 'env');
  }
}

// The env file holds API keys: only its owner may read or write it.
// writeFileSync's mode applies only when it creates the file, so an existing
// file is narrowed as well. On Windows the file is inside WSL (see
// getEnvPath) and a mode set through the \\wsl$ share does not reach it, so
// WSL changes it.
function writeEnvContent(envPath, content) {
    fs.writeFileSync(envPath, content, { encoding: 'utf8', mode: 0o600 });
    if (process.platform !== 'win32') {
        fs.chmodSync(envPath, 0o600);
        return;
    }
    try {
        execFileSync('wsl.exe', ['--exec', 'sh', '-c', 'chmod 600 "$HOME/monadic/config/env"'], { timeout: 15000, windowsHide: true });
    } catch (error) {
        console.error('Could not restrict the env file in WSL:', error.message);
    }
}

// Read the ENV file; if it does not exist, create it
function readEnvFile(envPath) {
    try {
        let envContent = fs.readFileSync(envPath, 'utf8');
        envContent = envContent.replace(/\r\n/g, '\n');
        return dotenv.parse(envContent);
    } catch {
        const envDir = path.dirname(envPath);
        fs.mkdirSync(envDir, { recursive: true });
        writeEnvContent(envPath, '');
        return {};
    }
}

// Write the ENV file as key=value lines, each ending in a newline. Users are
// told to add settings to this file by hand; without the final newline an
// appended line (`echo KEY=value >> env`) runs into the last existing one.
function writeEnvFile(envPath, envConfig) {
    const envContent = Object.entries(envConfig)
        .map(([key, value]) => `${key}=${value}\n`)
        .join('');

    try {
        writeEnvContent(envPath, envContent);
        return true;
    } catch (error) {
        console.error('Error saving settings:', error);
        return false;
    }
}

// Functions to manage update state persistence using the existing env file
// Save update state to the env file
function saveUpdateState(state) {
  try {
    const envPath = getEnvPath();
    if (!envPath) {
      console.error('Failed to get env path');
      return false;
    }
    
    let envConfig = readEnvFile(envPath);
    
    // Store update state properties in env config
    envConfig.UPDATE_READY = state.updateReady ? 'true' : 'false';
    envConfig.UPDATE_VERSION = state.version || '';
    envConfig.UPDATE_TIMESTAMP = state.timestamp || Date.now();
    
    // Write back to env file
    writeEnvFile(envPath, envConfig);
    console.log('Update state saved to env file:', state);
    return true;
  } catch (error) {
    console.error('Failed to save update state:', error);
    return false;
  }
}

// Read update state from env file
function readUpdateState() {
  try {
    const envPath = getEnvPath();
    if (!envPath) {
      return null;
    }
    
    const envConfig = readEnvFile(envPath);
    
    // Only return state object if UPDATE_READY exists
    if (envConfig.UPDATE_READY) {
      return {
        updateReady: envConfig.UPDATE_READY === 'true',
        version: envConfig.UPDATE_VERSION || '',
        timestamp: parseInt(envConfig.UPDATE_TIMESTAMP) || 0
      };
    }
  } catch (error) {
    console.error('Failed to read update state:', error);
  }
  return null;
}

// Clear update state in env file
function clearUpdateState() {
  try {
    const envPath = getEnvPath();
    if (!envPath) {
      return false;
    }
    
    let envConfig = readEnvFile(envPath);
    
    // Remove update state properties
    delete envConfig.UPDATE_READY;
    delete envConfig.UPDATE_VERSION;
    delete envConfig.UPDATE_TIMESTAMP;
    
    // Write back to env file
    writeEnvFile(envPath, envConfig);
    console.log('Update state cleared from env file');
    return true;
  } catch (error) {
    console.error('Failed to clear update state:', error);
    return false;
  }
}

// Check for pending updates at startup
function checkPendingUpdates() {
  try {
    const state = readUpdateState();
    if (state && state.updateReady) {
      console.log('Found pending update to install:', state);
      
      // We now only clear the state after confirming successful installation
      // This helps prevent update loss if installation fails
      
      // Check if the update is too old (more than 7 days)
      const now = Date.now();
      const updateAge = now - (state.timestamp || now);
      const maxAge = 7 * 24 * 60 * 60 * 1000; // 7 days in milliseconds
      
      if (updateAge > maxAge) {
        console.log('Update is too old (over 7 days), clearing state');
        clearUpdateState();
        return false;
      }
      
      // Return true to indicate we have a pending update
      return true;
    }
  } catch (error) {
    console.error('Error checking pending updates:', error);
  }
  return false;
}

// Save the settings received from the settings UI
function saveSettings(data) {
    const envPath = getEnvPath();
    if (envPath) {
        // Ensure that TTS_DICT_PATH is not undefined
        if (typeof data.TTS_DICT_PATH === 'undefined' || data.TTS_DICT_PATH === null) {
            data.TTS_DICT_PATH = ''; // default to an empty string if undefined
        }
        
        // Read the existing configuration from the file
        let envConfig = readEnvFile(envPath);
        
        // Check if TTS_DICT_PATH has changed and copy the file to config directory
        if (data.TTS_DICT_PATH !== envConfig.TTS_DICT_PATH) {
            // Remove old TTS_DICT_DATA environment variable since we're not using it anymore
            delete data.TTS_DICT_DATA;
            
            if (data.TTS_DICT_PATH && data.TTS_DICT_PATH !== '') {
                try {
                    // Copy the dictionary file to the config directory
                    const configDir = path.dirname(envPath);
                    const ttsDictFile = path.join(configDir, 'TTS_DICT.csv');
                    fs.copyFileSync(data.TTS_DICT_PATH, ttsDictFile);
                    console.log(`TTS Dictionary copied to ${ttsDictFile}`);
                } catch (error) {
                    console.error('Error copying TTS dictionary file:', error);
                }
            } else {
                // If path is empty, try to remove the TTS_DICT.csv file
                try {
                    const configDir = path.dirname(envPath);
                    const ttsDictFile = path.join(configDir, 'TTS_DICT.csv');
                    if (fs.existsSync(ttsDictFile)) {
                        fs.unlinkSync(ttsDictFile);
                        console.log(`TTS Dictionary file removed from ${ttsDictFile}`);
                    }
                } catch (error) {
                    console.error('Error removing TTS dictionary file:', error);
                }
            }
        }
        
        // Normalize install option booleans to string 'true'/'false'
        // Sourced from install_options.config.js (SSOT) plus
        // EXTRACTOR_SERVICE which is the master toggle for the Quality
        // Pack container (its language sub-checkboxes are stored
        // separately as EXTRACTOR_LANGS).
        const installOptionKeys = [...installOptions.ENV_KEYS_PYTHON, 'EXTRACTOR_SERVICE'];
        installOptionKeys.forEach(k => {
            if (k in data) data[k] = data[k] ? 'true' : 'false';
        });
        // PRIVACY_LANGS: English is mandatory; ensure it's always first in
        // the comma-separated list even if the renderer somehow omits it.
        if ('PRIVACY_LANGS' in data) {
            const tokens = String(data.PRIVACY_LANGS || '').split(',').map(s => s.trim()).filter(Boolean);
            if (!tokens.includes('en')) tokens.unshift('en');
            data.PRIVACY_LANGS = tokens.join(',');
        }
        // EXTRACTOR_LANGS follows the same pattern; English baseline always present.
        if ('EXTRACTOR_LANGS' in data) {
            const tokens = String(data.EXTRACTOR_LANGS || '').split(',').map(s => s.trim()).filter(Boolean);
            if (!tokens.includes('en')) tokens.unshift('en');
            data.EXTRACTOR_LANGS = tokens.join(',');
        }

        // Capture pre-save runtime language values so changed selections can
        // be pushed to running service containers after the file is written.
        const prevLangs = {
            PRIVACY_LANGS: envConfig.PRIVACY_LANGS,
            EXTRACTOR_LANGS: envConfig.EXTRACTOR_LANGS
        };

        // Override existing settings with new data (empty string values are included)
        Object.assign(envConfig, data);
        // Write the updated configuration back to the file
        const written = writeEnvFile(envPath, envConfig);

        // Apply language changes to running privacy/extractor containers
        // (runtime env refresh — no rebuild involved).
        refreshServiceContainersForLangChange(prevLangs, envConfig);
        return written;
    }
    return false;
}

function loadSettings() {
  const envPath = getEnvPath();
  return envPath ? readEnvFile(envPath) : {};
}

// The settings carry the API keys, so only the Settings window's own page
// may read or save them. The main window shares its preload but shows
// content from outside the app.
function isSettingsSender(event) {
  return !!(settingsWindow && !settingsWindow.isDestroyed() &&
    event.sender === settingsWindow.webContents &&
    event.senderFrame === event.sender.mainFrame);
}

ipcMain.on('request-settings', (event) => {
  if (!isSettingsSender(event)) return;
  sendSettingsToRenderer(event.sender);
});

function modelSpecPath() {
  return app.isPackaged
    ? path.join(process.resourcesPath, 'app', 'docker', 'services', 'ruby', 'public', 'js', 'monadic', 'model_spec.js')
    : path.join(__dirname, '..', 'docker', 'services', 'ruby', 'public', 'js', 'monadic', 'model_spec.js');
}

// providerDefaults from model_spec.js, or null when it cannot be read.
function loadProviderDefaults() {
  try {
    return require(modelSpecPath()).providerDefaults || null;
  } catch (_) {
    return null;
  }
}

// unsupportedProviders from model_spec.js ({} when it cannot be read).
function loadUnsupportedProviders() {
  try {
    return require(modelSpecPath()).unsupportedProviders || {};
  } catch (_) {
    return {};
  }
}

// Checks the key typed in a Settings row (saved or not) with its provider.
// An op:// reference is read from 1Password: the value already read for the
// same reference is reused, and any other is read once for this check only,
// never added to the values handed to the Ruby container. One check at a
// time, so 1Password prompts do not pile up. The answer carries status codes
// and default model ids only.
let keyCheckQueue = Promise.resolve();
const keyChecksInFlight = new Set();
ipcMain.handle('check-api-key', async (event, payload) => {
  if (!isSettingsSender(event)) return null;
  const envKey = payload && typeof payload.envKey === 'string' ? payload.envKey : '';
  const value = payload && typeof payload.value === 'string' ? payload.value.trim() : '';
  if (!Object.prototype.hasOwnProperty.call(keyCheck.PROVIDERS, envKey)) return { status: 'unsupported' };
  if (keyChecksInFlight.has(envKey)) return { status: 'busy' };
  keyChecksInFlight.add(envKey);
  const run = keyCheckQueue.then(async () => {
    try {
      let key = value;
      if (opReferences.isReference(value)) {
        key = secretCache.lookup(envKey, value);
        if (!key) {
          const { value: read, failure } = await opReferences.resolveOne(value);
          if (!read) return { status: 'opFailed', reason: failure || 'failed' };
          key = read;
        }
      }
      return await keyCheck.checkKey({
        envKey,
        key,
        providerDefaults: loadProviderDefaults(),
        unsupportedProviders: loadUnsupportedProviders(),
        env: loadSettings()
      });
    } catch (_) {
      return { status: 'unexpected' };
    } finally {
      keyChecksInFlight.delete(envKey);
    }
  });
  keyCheckQueue = run.catch(() => {});
  return run;
});

// The help data, for the settings window: the server's state of it, and
// starting its installation (the server decides whether it may start).
ipcMain.handle('help-data-status', (event) => (isSettingsSender(event) ? helpData.status() : null));
ipcMain.handle('help-data-install', (event) => (isSettingsSender(event) ? helpData.install() : null));

// Handle check-for-updates request from settings window
ipcMain.on('check-for-updates-from-settings', () => {
  checkForUpdates();
});

// Inline "Download & Install" button: start the download directly. downloadUpdate()
// re-checks electron-updater's state internally, so this is safe even though our
// primary version check goes through raw.githubusercontent.com. Mirrors the
// dialog's "Download & Install" branch (progress feedback + fallback dialog).
ipcMain.on('start-update-download', () => {
  if (mainWindow && !mainWindow.isDestroyed()) {
    sendToConsole('command-output',
      formatMessage('info', 'messages.downloadingUpdate', { version: lastKnownLatestVersion || '' }));
  }
  updater.downloadUpdate().catch((err) => {
    console.error('downloadUpdate failed:', err);
    // updater.js shows a fallback dialog linking to releases.
  });
});

// Handle open-external-url request from settings window
ipcMain.on('open-external-url', (_event, url) => {
  if (typeof url === 'string' && (url.startsWith('https://') || url.startsWith('http://'))) {
    shell.openExternal(url);
  }
});

// Reveal a vocabulary ${TOKEN} target in the OS file explorer (Finder /
// Explorer / file-manager), cross-platform via Electron `shell`. A directory
// opens directly; a file is revealed in its containing folder. Best-effort:
// invalid/missing paths are ignored rather than surfaced as errors.
// Clipboard bridge for the webview preload. Electron 44 removed the
// `clipboard` module from renderer processes, so the preload asks the main
// process instead. Origin is checked on the preload side, which knows the
// page's own location; these handlers only move the text.
// Electron 44 also made these return promises, so a synchronous try/catch
// never sees a rejection — measured on 44.1.1, where a failing readText
// rejects rather than throwing. Await them and catch that instead. On
// Electron 39 the same code works: awaiting a plain string is a no-op.
ipcMain.handle('clipboard-read-text', async () => {
  try {
    return await clipboard.readText();
  } catch (e) {
    return '';
  }
});

// Answers when the write has actually happened, so the preload can report a
// failure rather than assuming success.
ipcMain.handle('clipboard-write-text', async (_event, text) => {
  try {
    await clipboard.writeText(typeof text === 'string' ? text : String(text ?? ''));
    return true;
  } catch (e) {
    return false;
  }
});

ipcMain.on('reveal-path', (_event, targetPath) => {
  try {
    if (typeof targetPath !== 'string' || targetPath.trim() === '') return;

    // Dual-mode translation: in production the Ruby backend runs INSIDE the
    // container, so ${SHARED} resolves to the container path (/monadic/data).
    // The file manager runs on the HOST, where the same data lives at the
    // mounted ~/monadic/data. Map the container shared prefix back to the host
    // mount. Dev-mode paths are already host paths and pass through untouched.
    let resolved = targetPath;
    const containerShared = '/monadic/data';
    if (resolved === containerShared || resolved.startsWith(containerShared + '/')) {
      const hostShared = resolveHostSharedRoot();
      resolved = path.join(hostShared, resolved.slice(containerShared.length));
    }

    // Only the shared folder itself is opened. Anything else, a folder too,
    // is shown in its parent (showItemInFolder selects it when present):
    // code a model runs can make a folder the system opens as an app
    // (Name.app on macOS), and opening it would run it.
    showSharedPath(resolved, { resolveRoot: resolveHostSharedRoot, fs, shell });
  } catch (err) {
    console.warn('[reveal-path] failed:', err && err.message);
  }
});

// The shared folder page shows an entry of the shared folder (see
// shared_folder_reveal.js for what is checked first).
ipcMain.handle('shared-folder-reveal', createRevealHandler({
  resolveRoot: resolveHostSharedRoot,
  isAppUrl,
  // The app's own window, its top frame (not a page shown in a frame of it).
  isAppSender: (event) => !!(webviewWindow && !webviewWindow.isDestroyed() && event.sender === webviewWindow.webContents &&
    event.senderFrame === event.sender.mainFrame),
  shell,
  fs,
  platform: os.platform()
}));

// The server's description of one entry of the shared folder, asked just
// before the entry is moved to the trash: whether it may go is the server's
// rule (protected entries, chats open in a tab). null when the answer cannot
// be read, NO_ANSWER when the server cannot be reached; nothing is removed
// then.
function askSharedEntry(relativePath) {
  return new Promise((resolve) => {
    const http = require('http');
    const req = http.get({
      host: '127.0.0.1',
      port: 4567,
      path: `/api/shared_folder/entry?path=${encodeURIComponent(relativePath)}`,
      headers: appSecret.withSecret({ Host: '127.0.0.1:4567', Accept: 'application/json' }),
      timeout: 10000
    }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => { body += chunk; });
      res.on('end', () => {
        try {
          const data = JSON.parse(body);
          resolve(res.statusCode === 200 && data && data.success ? data.item : null);
        } catch (_) {
          resolve(null);
        }
      });
    });
    req.on('timeout', () => { req.destroy(); resolve(NO_ANSWER); });
    req.on('error', () => resolve(NO_ANSWER));
  });
}

// Asks, in a dialog of the desktop app, before entries of the shared folder
// are moved to the trash; the page cannot answer it. Cancel is the default.
// chats: the number of chats the history removes with them, when it does.
async function confirmSharedTrash(paths, chats) {
  if (!webviewWindow || webviewWindow.isDestroyed()) return false;
  const shown = paths.slice(0, 5).join('\n') + (paths.length > 5 ? '\n' + i18n.t('dialogs.sharedFolderTrash.more', { count: paths.length - 5 }) : '');
  const result = await dialog.showMessageBox(webviewWindow, {
    type: 'warning',
    buttons: [i18n.t('dialogs.sharedFolderTrash.move'), i18n.t('dialogs.cancel')],
    defaultId: 1,
    cancelId: 1,
    noLink: true,
    message: chats
      ? i18n.t('dialogs.sharedFolderTrash.historyMessage', { chats, count: paths.length })
      : i18n.t('dialogs.sharedFolderTrash.message', { count: paths.length }),
    detail: shown
  });
  return result.response === 0;
}

// The shared folder page moves entries to the system's trash (see
// shared_folder_reveal.js for what is checked).
ipcMain.handle('shared-folder-trash', createTrashHandler({
  resolveRoot: resolveHostSharedRoot,
  isAppUrl,
  isAppSender: (event) => !!(webviewWindow && !webviewWindow.isDestroyed() && event.sender === webviewWindow.webContents &&
    event.senderFrame === event.sender.mainFrame),
  askEntry: askSharedEntry,
  confirm: confirmSharedTrash,
  shell,
  fs,
  platform: os.platform()
}));

// Handle immediate UI language change
ipcMain.on('change-ui-language', (_event, language) => {
  // Apply UI language change immediately
  i18n.setLanguage(language);
  updateApplicationMenu();
  
  // Update tray menu if it exists
  if (tray) {
    updateTrayMenu();
  }
  
  // Notify all windows about the language change
  if (mainWindow && !mainWindow.isDestroyed()) {
    mainWindow.webContents.send('ui-language-changed', { language });
  }
  
  // Also notify the internal browser if it exists
  if (internalBrowser && !internalBrowser.isDestroyed()) {
    internalBrowser.webContents.send('ui-language-changed', { language });
  }
});

// Handle settings save from settings window. Returns { success } so the
// renderer only shows the saved state once the env file is actually written.
ipcMain.handle('save-settings', (event, data) => {
  if (!isSettingsSender(event)) return { success: false };
  // Check if interface language has changed
  const envPath = getEnvPath();
  const oldConfig = envPath ? readEnvFile(envPath) : {};
  const uiLanguage = data.UI_LANGUAGE;
  const oldUiLanguage = oldConfig.UI_LANGUAGE;
  const languageChanged = uiLanguage && uiLanguage !== oldUiLanguage;

  let saved = false;
  try {
    saved = saveSettings(data);
  } catch (error) {
    console.error('Error saving settings:', error);
  }

  // Rebuild the menu so settings-driven enable rules (e.g. PRIVACY_FILTER)
  // pick up the new env values without requiring a UI language change.
  updateApplicationMenu();

  // Apply login item setting (macOS/Windows only). Skipped in dev runs —
  // see the matching guard in initialization.
  if (process.platform !== 'linux' && app.isPackaged) {
    app.setLoginItemSettings({
      openAtLogin: data.OPEN_AT_LOGIN === true || data.OPEN_AT_LOGIN === 'true'
    });
  }

  // Apply Menu Bar Mode (macOS only)
  // The blur handler will auto-hide the Dock when focus leaves all windows.
  if (process.platform === 'darwin') {
    menuBarModeActive = data.MENU_BAR_MODE === true || data.MENU_BAR_MODE === 'true';
    // Ensure Dock is visible while settings window is still focused
    if (!app.dock.isVisible()) {
      app.dock.show();
    }
  }

  // Apply UI language change
  if (uiLanguage) {
    i18n.setLanguage(uiLanguage);
    updateApplicationMenu();
    // Also update tray menu if it exists
    if (tray) {
      updateTrayMenu();
    }
    
    // If language changed, clear messages and show initial message in new language
    if (languageChanged && mainWindow && !mainWindow.isDestroyed()) {
      // Clear the messages area
      sendToConsole('clear-messages');
      
      // Re-send the initial message in the new language
      writeToScreen(openingMessageHtml());
      
      // Re-send update check result if available
      if (lastUpdateCheckResult) {
        // Regenerate the message with the new language
        const currentVersion = app.getVersion();
        if (lastUpdateCheckResult.includes('fa-circle-check')) {
          // Using latest version
          lastUpdateCheckResult = formatMessage('success', 'messages.usingLatestVersion', { version: currentVersion });
        } else if (lastUpdateCheckResult.includes('fa-circle-exclamation')) {
          // New version available - extract version from the message
          const versionMatch = lastUpdateCheckResult.match(/v([0-9.\\-a-z]+)/i);
          if (versionMatch) {
            lastUpdateCheckResult = injectUpdateButton(
              formatMessage('warning', 'messages.newVersionAvailable', { version: versionMatch[1], current: currentVersion }),
              i18n.t('messages.downloadAndInstall'));
          }
        } else if (lastUpdateCheckResult.includes('fa-circle-info')) {
          // Failed to retrieve version
          lastUpdateCheckResult = formatMessage('info', 'messages.failedToRetrieveVersion');
        }
        writeToScreen(lastUpdateCheckResult);
      }
      
      // Update the status indicator with translated text
      updateStatusIndicator(currentStatus);
    }
  }
  
  // Apply browser mode immediately without restart
  if (data.BROWSER_MODE) {
    browserMode = data.BROWSER_MODE;
    if (mainWindow && mainWindow.webContents) {
      mainWindow.webContents.send('update-browser-mode', { mode: browserMode });
    }
  }
  
  // If language changed, also update the web UI
  if (languageChanged && mainWindow && mainWindow.webContents) {
    // Update cookie for Web UI
    mainWindow.webContents.executeJavaScript(`
      document.cookie = "ui-language=${uiLanguage}; path=/; max-age=31536000";
    `);
    
    // Send language change event
    mainWindow.webContents.send('interface-language-changed', {
      language: uiLanguage
    });
  }

  return { success: saved };
});

// This is the main entry point for app initialization
app.whenReady().then(async () => {
  // Load ESM-only modules dynamically
  const contextMenuModule = await import('electron-context-menu');
  extendedContextMenu = contextMenuModule.default;

  // Register custom protocol handler for monadic:// URLs
  // This enables AppleScript and other tools to control the internal browser
  if (!app.isDefaultProtocolClient('monadic')) {
    app.setAsDefaultProtocolClient('monadic');
  }

  // Initialize electron-updater wiring. The actual update check continues to
  // happen in checkForUpdatesManual() via raw.githubusercontent.com; this
  // module takes over when the user clicks "Download & Install" in the
  // "Update Available" dialog, handling the GitHub Releases download,
  // graceful Docker container stop, and relaunch.
  updater.init({
    dockerManager,
    getMainWindow: () => mainWindow,
    sendToConsole,
    log: console
  });

  // Initialize i18n with saved UI language
  const envPath = getEnvPath();
  if (envPath) {
    // Migrate INTERFACE_LANGUAGE to UI_LANGUAGE if needed
    try {
      const content = fs.readFileSync(envPath, 'utf8');
      if (content.includes('INTERFACE_LANGUAGE=')) {
        const newContent = content.replace(/INTERFACE_LANGUAGE=/g, 'UI_LANGUAGE=');
        writeEnvContent(envPath, newContent);
      }
    } catch (error) {
      console.error('Error migrating env file:', error);
    }

    // Load and set UI language
    const envConfig = readEnvFile(envPath);
    if (envConfig.UI_LANGUAGE) {
      i18n.setLanguage(envConfig.UI_LANGUAGE);
    }
  }

  // Setup power management handlers for sleep/resume events
  powerMonitor.on('suspend', () => {
    console.log('System is going to sleep');
  });

  powerMonitor.on('resume', () => {
    console.log('System resumed from sleep');
    // Verify server state after resume
    if (currentStatus === 'Running' || currentStatus === 'Ready') {
      // Check if server is actually still running
      fetch('http://localhost:4567', appSecret.request())
        .then(response => {
          if (!response.ok) {
            throw new Error('Server not responding');
          }
          console.log('Server verified after resume');
        })
        .catch(error => {
          console.error('Server not responding after resume:', error);
          // Reset status to reflect actual state
          currentStatus = 'Stopped';
          updateStatusIndicator('Stopped');
          updateTrayImage('Stopped');
          updateContextMenu(false);
          writeToScreen(formatMessage('warning', 'messages.serverStoppedAfterSleep'));
        });
    }

    // Reset TTS spinner state in the WebView to prevent stale "Processing audio" spinner
    // Note: Only hide spinner, don't reset TTS flags to avoid conflicts with visibilitychange handler
    if (webviewWindow && !webviewWindow.isDestroyed()) {
      const resetSpinnerScript = `
        (function() {
          console.log('[powerMonitor resume] Checking spinner state after system wake');

          // Only hide spinner if it's showing "Processing audio" and no active processing
          var spinner = document.getElementById('monadic-spinner');
          if (spinner && spinner.style.display !== 'none') {
            var spanEl = spinner.querySelector('span');
            var isProcessingAudio = spanEl && spanEl.textContent.includes('Processing');
            var stillProcessing = window.streamingResponse === true ||
                                  window.callingFunction === true ||
                                  window.runningSecondaryApp === true;

            if (isProcessingAudio && !stillProcessing) {
              console.log('[powerMonitor resume] Hiding stale Processing audio spinner');
              spinner.style.display = 'none';
              var iconEl = spinner.querySelector('span i');
              if (iconEl) {
                iconEl.className = 'fas fa-comment fa-pulse';
              }
              if (spanEl) {
                spanEl.innerHTML = '<i class="fas fa-comment fa-pulse"></i> Starting';
              }
            }
          }
        })();
      `;
      webviewWindow.webContents.executeJavaScript(resetSpinnerScript).catch(err => {
        console.warn('[powerMonitor resume] Failed to check spinner state:', err);
      });
    }
  });

  // Setup update-related error handlers first
  process.on('uncaughtException', (error) => {
    console.error('Uncaught exception during update process:', error);
    // Close splash screen if it's open
    if (updateSplashWindow && !updateSplashWindow.isDestroyed()) {
      updateSplashWindow.close();
      updateSplashWindow = null;
    }
    // Don't automatically initialize the app here to avoid double initialization
  });

  // Handle unhandled promise rejections to prevent silent crashes
  process.on('unhandledRejection', (reason, promise) => {
    console.error('Unhandled promise rejection:', reason);
    console.error('Promise:', promise);
    // Close splash screen if it's open
    if (updateSplashWindow && !updateSplashWindow.isDestroyed()) {
      updateSplashWindow.close();
      updateSplashWindow = null;
    }
    // Log but don't crash - let the app continue if possible
  });
  
  // The theme setting is read before the first window is made (at most a
  // second), and read again on changes and after the computer wakes.
  const themeSync = createThemeSync({ cookies: require('electron').session.fromPartition('persist:monadicchat').cookies, nativeTheme });
  await themeSync.start();
  powerMonitor.on('resume', () => { themeSync.refresh(); });
  nativeTheme.on('updated', () => {
    if (mainWindow && !mainWindow.isDestroyed()) mainWindow.setBackgroundColor(consoleBackground());
    if (settingsWindow && !settingsWindow.isDestroyed()) settingsWindow.setBackgroundColor(settingsBackground());
  });

  // Check for pending updates before initializing the app
  const pendingUpdateState = readUpdateState();
  if (pendingUpdateState && pendingUpdateState.updateReady) {
    console.log('Found pending update to install:', pendingUpdateState);
    
    // Show splash screen while applying update
    showUpdateSplash();
    
    // Clear update state since we're now starting after an update
    clearUpdateState();
    
    // Proceed with normal initialization immediately
    // The splash screen is shown in parallel and doesn't block the update process
    initializeApp();
    
    // Close splash screen after a delay to ensure it's visible
    setTimeout(() => {
      if (updateSplashWindow && !updateSplashWindow.isDestroyed()) {
        updateSplashWindow.close();
        updateSplashWindow = null;
      }
      console.log('Update has been installed successfully');
    }, 2000); // Show splash for 2 seconds
  } else {
    // No pending updates, proceed with normal initialization
    initializeApp();
  }
});

// Removed duplicate app.on('window-all-closed') and app.on('activate')

ipcMain.on('close-settings', () => {
  // Treat as an attempt to close; renderer decides to confirm or stay
  if (settingsWindow && !settingsWindow.isDestroyed()) {
    settingsWindow.webContents.send('attempt-close-settings');
  }
});

ipcMain.on('confirm-close-settings', () => {
  if (pendingCloseTimers.settings) clearTimeout(pendingCloseTimers.settings);
  if (settingsWindow && !settingsWindow.isDestroyed()) settingsWindow.hide();
});


// Handle restart request from renderer process - removed automatic restart functionality
// as it could interrupt active server instances
ipcMain.on('restart-app', () => {
  // This functionality is now deprecated - we ask the user to restart manually
  console.log('Restart request received but manual restart is preferred');
});

// Handle clear messages request from renderer process
ipcMain.on('clear-messages', () => {
  console.log('Clearing message area due to mode change');
});

// Handle zoom commands from internal browser
// Zoom In: increase page zoom for webview content only
ipcMain.on('zoom-in', () => {
  if (webviewWindow && !webviewWindow.isDestroyed()) {
    const wc = webviewWindow.webContents;
    const current = wc.getZoomFactor();
    // Handle promise or direct number
    Promise.resolve(current).then(f => {
      const newFactor = f + 0.1;
      wc.setZoomFactor(newFactor);
      // Notify webview to adjust overlay
      wc.send('zoom-changed', newFactor);
    });
  }
});
// Zoom Out: decrease page zoom for webview content only
ipcMain.on('zoom-out', () => {
  if (webviewWindow && !webviewWindow.isDestroyed()) {
    const wc = webviewWindow.webContents;
    const current = wc.getZoomFactor();
    Promise.resolve(current).then(f => {
      const newFactor = f - 0.1;
      wc.setZoomFactor(newFactor);
      wc.send('zoom-changed', newFactor);
    });
  }
});
// Zoom Reset: reset to default zoom factor
ipcMain.on('zoom-reset', () => {
  if (webviewWindow && !webviewWindow.isDestroyed()) {
    const wc = webviewWindow.webContents;
    const defaultFactor = 1.0;
    wc.setZoomFactor(defaultFactor);
    wc.send('zoom-changed', defaultFactor);
  }
});

// Find in page: listen for search requests from webview preload
ipcMain.on('find-in-page', (_event, searchText) => {
  if (webviewWindow && !webviewWindow.isDestroyed() && searchText) {
    // Clear previous highlights
    webviewWindow.webContents.stopFindInPage('clearSelection');
    // Initialize search state
    findState.term = searchText;
    findState.forward = true;
    try {
      // Start a new find request, store its ID
      findState.requestId = webviewWindow.webContents.findInPage(searchText);
    } catch (err) {
      console.error('Error performing findInPage:', err);
    }
  }
});
// Stop find in page: clear search highlights
ipcMain.on('stop-find-in-page', () => {
  if (webviewWindow && !webviewWindow.isDestroyed()) {
    try {
      webviewWindow.webContents.stopFindInPage('clearSelection');
    } catch (err) {
      console.error('Error performing stopFindInPage:', err);
    }
  }
});
// Find navigation: next/prev match controls (Enter/Shift+Enter or ◀/▶)
ipcMain.on('find-in-page-nav', (_event, {term, forward}) => {
  if (webviewWindow && !webviewWindow.isDestroyed() && term) {
    // Update search state
    findState.term = term;
    findState.forward = forward;
    try {
      // Request next/prev match
      findState.requestId = webviewWindow.webContents.findInPage(term, {forward: forward, findNext: true});
    } catch (err) {
      console.error('Error performing findInPage navigation:', err);
    }
  }
});
// Reset Web UI: reload the webview to start a fresh session
ipcMain.on('reset-web-ui', async () => {
  if (webviewWindow && !webviewWindow.isDestroyed()) {
    try {
      // Clear storage data but preserve cookies (theme, voice settings, etc.)
      // Only clear localStorage, sessionStorage, and cache
      await webviewWindow.webContents.session.clearStorageData({
        storages: ['localstorage', 'sessionstorage', 'cachestorage', 'shadercache']
      });
      console.log('Web UI session data cleared (cookies preserved)');

      // Reload the page to get a fresh UI
      webviewWindow.reload();
    } catch (err) {
      console.error('Error clearing web UI session:', err);
      // Try to reload anyway
      webviewWindow.reload();
    }
  }
});

// Add IPC handler for selecting TTS dictionary file
ipcMain.handle('select-tts-dict', async (event) => {
    // It writes the env file, so it answers the Settings window only.
    if (!isSettingsSender(event)) return '';
    const result = await dialog.showOpenDialog({
        properties: ['openFile'],
        filters: [{ name: i18n.t('dialogs.ttsDictFilter'), extensions: ['csv'] }]
    });
    if (!result.canceled && result.filePaths.length > 0) {
        // Save the file path
        const filePath = result.filePaths[0];
        
        try {
            // Store the path and copy the file to config directory
            const envPath = getEnvPath();
            if (envPath) {
                let envConfig = readEnvFile(envPath);
                envConfig.TTS_DICT_PATH = filePath;
                
                // Remove old TTS_DICT_DATA if it exists
                if (envConfig.TTS_DICT_DATA) {
                    delete envConfig.TTS_DICT_DATA;
                }
                
                // Copy the file to the config directory. If the copy fails the
                // dictionary is NOT installed, so report failure instead of
                // returning the path (which made the settings field show the
                // dictionary as installed on a silent copy error).
                try {
                    const configDir = path.dirname(envPath);
                    const ttsDictFile = path.join(configDir, 'TTS_DICT.csv');
                    fs.copyFileSync(filePath, ttsDictFile);
                    console.log(`TTS Dictionary copied to ${ttsDictFile}`);
                } catch (error) {
                    console.error('Error copying TTS dictionary file:', error);
                    return '';
                }

                writeEnvFile(envPath, envConfig);
            }

            return filePath;
        } catch (error) {
            console.error('Error reading TTS dictionary file:', error);
            dialog.showErrorBox(i18n.t('dialogs.error'), `${i18n.t('dialogs.ttsDictReadFailed')} ${error.message}`);
            return '';
        }
    }
    return '';
});
// Bring the main window to the foreground when requested by the internal webview
ipcMain.on('focus-main-window', () => {
  if (mainWindow) {
    if (mainWindow.isMinimized()) mainWindow.restore();
    designTokens.showWindow(mainWindow, { focus: true });
  }
});
// Open external URLs in the default browser when requested by the renderer
ipcMain.on('open-external', (_event, url) => {
  shell.openExternal(url).catch(err => console.error('Failed to open external link:', err));
});
// Open noVNC viewer window when requested by the webview
ipcMain.on('open-novnc', () => {
  openNoVNCWindow();
});

// ============================================
// Theme Management (Dark Mode Support)
// ============================================

// Until the Web UI's theme setting is read (theme_sync.js, in app.whenReady)
// the native theme follows the system. It applies to window frames, dialogs
// and prefers-color-scheme in every window.
nativeTheme.themeSource = 'system';

// Keep track of last check time to reduce frequency
let lastDockerStatusCheckTime = 0;
const DOCKER_STATUS_CHECK_INTERVAL = 2000; // Check every 2 seconds for better responsiveness

let lastSecretDeliveryCheck = 0;
// The container engine's name (display only): what the engine calls itself,
// or, while it does not answer, Docker for Docker Desktop's context and the
// context's name otherwise. A name not from the engine is asked again once
// the engine answers.
let engineName = null;
let engineNameFromEngine = false;
let engineNameAsking = false;
let engineNameAskedAt = 0;
// The CLI's context can change while the app runs: the name is asked again
// now and then.
const ENGINE_NAME_RECHECK_MS = 60000;

function noteEngineName(runtime) {
  engineNameFromEngine = Boolean(runtime.product);
  engineName = runtime.product || (runtime.desktop === '1' ? 'Docker' : runtime.context) || 'Docker';
  sendEngineName();
}

function sendEngineName() {
  if (engineName) sendToConsole('engine-name', engineName);
}
async function updateDockerStatus() {
  const now = Date.now();
  // Only perform check if enough time has passed since last check
  if (now - lastDockerStatusCheckTime < DOCKER_STATUS_CHECK_INTERVAL) {
    return;
  }
  lastDockerStatusCheckTime = now;
  
  // Check Docker status
  if (dockerMissing && mainWindow && !mainWindow.isDestroyed()) {
    sendToConsole('docker-desktop-status-update', 'not-installed');
    if (dockerMissingNoticePending && !mainWindow.webContents.isLoading()) showDockerMissingNotice();
  }
  if (dockerInstalled) {
    const status = await dockerManager.checkStatus();
    if (status && !engineNameAsking &&
        (!engineNameFromEngine || now - engineNameAskedAt >= ENGINE_NAME_RECHECK_MS)) {
      engineNameAsking = true;
      engineNameAskedAt = now;
      dockerManager.runtimeInfo()
        .then((runtime) => { if (runtime) noteEngineName(runtime); })
        .finally(() => { engineNameAsking = false; });
    }
    // The Ruby container can be restarted outside a Start (rebuilds,
    // restarts of dependent services); its new instance needs the secret and
    // the values too.
    if (status && now - lastSecretDeliveryCheck >= 5000) {
      lastSecretDeliveryCheck = now;
      deliverSecretsIfNeeded();
    }
    if (mainWindow && !mainWindow.isDestroyed()) {
      // Pass Docker status to UI (running or not)
      sendToConsole('docker-desktop-status-update', status);
      sendEngineName();
      // if status is false, meaning Docker Desktop is not running,
      // update the context menu and buttons only if the current status is not "Stopped"
      if (!status && currentStatus !== 'Stopped') {
        currentStatus = 'Stopped';
        updateContextMenu(false);
        updateStatusIndicator(currentStatus);
        writeToScreen('[SERVER STOPPED]');
        const key = process.platform === 'linux' ? dockerManager.dockerUnavailableMessageKey() : 'messages.dockerNotRunningStart';
        writeToScreen(formatMessage('info', key) + '<hr />');
      }
    }
  }
}

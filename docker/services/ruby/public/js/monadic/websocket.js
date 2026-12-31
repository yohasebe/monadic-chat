/////////////////////////////
// set up the websocket
//////////////////////////////

// CRITICAL: Initialize window.apps if not already defined (by utilities.js)
// WebSocket handlers need to write to the global apps object
// Don't create a local variable - always use window.apps directly
if (typeof window.apps === 'undefined') {
  window.apps = {};
}
// Create a reference to window.apps for backward compatibility
// This ensures any writes to 'apps' actually modify window.apps
const apps = window.apps;

// Respect the mark that suppresses noisy reconnects after an intentional stop
if (stoppedOnPurpose()) window.silentReconnectMode = true;

// Note: WebSocket connection will be established after ensureMonadicTabId() is defined
// See bottom of this file for actual connection initialization
let ws;  // Will be set after tab ID is ready
// Shared mutable state - accessible via window for ws-visibility-handler.js
if (typeof window._wsIsConnecting === 'undefined') window._wsIsConnecting = false;
if (typeof window._wsReconnectionTimer === 'undefined') window._wsReconnectionTimer = null;

// Properly close WebSocket connection before creating new one
// This prevents connection accumulation after sleep/wake cycles
function closeCurrentWebSocket() {
  if (ws) {
    try {
      // Remove event handlers to prevent callbacks on old connection
      ws.onopen = null;
      ws.onclose = null;
      ws.onerror = null;
      ws.onmessage = null;

      if (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING) {
        ws.close(1000, 'Creating new connection');
      }
    } catch (e) {
      console.warn('[WebSocket] Error closing old connection:', e);
    }
    ws = null;
  }
}
window.initialLoadComplete = false; // Flag to track initial load
if (typeof window.skipAssistantInitiation === 'undefined') {
  window.skipAssistantInitiation = false;
}
if (typeof window.isProcessingImport === 'undefined') {
  window.isProcessingImport = false;
}

// Lightweight timeline logger to trace initialization order
// Entries are stored in window._timeline for debugging (access via console)
// Capped at 200 entries to prevent unbounded memory growth in long sessions
if (!window.logTL) {
  const MAX_TIMELINE = window._timelineMaxSize || 200;
  window.logTL = function(event, payload) {
    try {
      const ts = new Date().toISOString();
      const entry = Object.assign({ ts, event }, payload || {});
      window._timeline = window._timeline || [];
      window._timeline.push(entry);
      if (window._timeline.length > MAX_TIMELINE) {
        window._timeline = window._timeline.slice(-MAX_TIMELINE);
      }
    } catch (_) { console.warn("[WebSocket] Timeline logging failed:", _); }
  };
}

// OpenAI API token verification
window.verified = null;

const { renderMessage } = window.WsContentRenderer || {};
const { registerAudioElement, stopAllActiveAudio } = window.WsAudioPlayback || {};

if (typeof window.suppressParamBroadcastCount === 'undefined') {
  window.suppressParamBroadcastCount = 0;
}


// Auto-speech suppression, TTS toast, foreground detection now in ws-auto-speech.js
const { setAutoSpeechSuppressed, isAutoSpeechSuppressed, isForegroundTab,
        resetAutoSpeechSpinner, showTtsNotice, hideTtsToast,
        ensureThinkingSpinnerVisible, scheduleAutoTtsSpinnerTimeout
      } = window.WsAutoSpeech || {};

// Constants from ws-audio-constants.js
const AUDIO_QUEUE_DELAY = (window.WsAudioConstants || {}).AUDIO_QUEUE_DELAY || 20;
const AUDIO_ERROR_DELAY = (window.WsAudioConstants || {}).AUDIO_ERROR_DELAY || 50;

// WebSocket timing constants - from ws-audio-constants.js
const PING_INTERVAL_MS = (window.WsAudioConstants || {}).PING_INTERVAL_MS || 30000;
const TOKEN_VERIFY_TIMEOUT_MS = (window.WsAudioConstants || {}).TOKEN_VERIFY_TIMEOUT_MS || 30000;
const VERIFY_CHECK_INTERVAL_MS = (window.WsAudioConstants || {}).VERIFY_CHECK_INTERVAL_MS || 1000;
const RESPONSE_TIMEOUT_MS = (window.WsAudioConstants || {}).RESPONSE_TIMEOUT_MS || 30000;
// How many times a page closes a connection that gave it a message it
// cannot read, and the code it closes with.
const UNREADABLE_CLOSES = 3;
const UNREADABLE_CLOSE_CODE = 4000;
const RESPONSE_TIMEOUT_SLOW_MS = (window.WsAudioConstants || {}).RESPONSE_TIMEOUT_SLOW_MS || 60000;
// BUSY_CHECK_INTERVAL_MS, BUSY_CHECK_MAX_WAIT_MS now in ws-streaming-handler.js

// Stop-button highlighting, checkAndHideSpinner now in ws-auto-speech.js
const { highlightStopButton, removeStopButtonHighlight, checkAndHideSpinner } = window.WsAutoSpeech || {};

// IME tracking + Easy Submit keyboard shortcuts now in ws-input-handler.js

const setCopyCodeButton = window.setCopyCodeButton;

//////////////////////////////
// WebSocket event handlers
//////////////////////////////

// In browser environments, wsHandlers is defined globally in websocket-handlers.js
let wsHandlers = window.wsHandlers;

let reconnectDelay = (window.WsAudioConstants || {}).baseReconnectDelay || 1000;

// Ping interval management now in ws-ping.js (window.WsPing).
// Thin wrappers preserve the `ws` closure so existing call sites
// (and window.startPing / window.stopPing consumers) keep working.
function startPing() {
  window.WsPing.start(function() { return ws; }, PING_INTERVAL_MS);
}

function stopPing() {
  window.WsPing.stop();
}

window.chatBottom = $id("chat-bottom");
window.autoScroll = true;

const mainPanel = $id("main-panel");
window.mainPanel = mainPanel;

// Per-tab identifier now in ws-tab-id.js.
// window.monadicTabId is initialized eagerly by that module at load time.
// Call window.getMonadicTabId() at the point of use to re-resolve the ID.

// handleFragmentMessage, debugFragmentSummary, resetFragmentDebug
// — extracted to ws-fragment-handler.js (window.WsFragmentHandler)

// Make defaultApp globally available
window.defaultApp = DEFAULT_APP;

// isElementInViewport now in ws-content-renderer.js
const isElementInViewport = window.isElementInViewport;

const applyDrawIO = window.applyDrawIO;

// ABC notation, toggle, and source-code helpers now in ws-content-renderer.js
const applyToggle = window.applyToggle;
const addToggleSourceCode = window.addToggleSourceCode;
const formatSourceCode = window.formatSourceCode;
const cleanupListCodeBlocks = window.cleanupListCodeBlocks;
const applyAbc = window.applyAbc;

// Browser/feature detection and audio constants now in ws-audio-constants.js
const { isIOS, isIPad, isMobileIOS, isChrome, isSafari, isFirefox,
        hasMediaSourceSupport, hasAudioContextSupport,
        maxReconnectAttempts, baseReconnectDelay
      } = window.WsAudioConstants || {};

// audioContext, mediaSource, audio, sourceBuffer, audioDataQueue now in ws-audio-playback.js
// Local mutable aliases needed because connect_websocket reassigns these
let mediaSource = null;
let audio = null;
let sourceBuffer = null;
let audioDataQueue = [];
let mediaSourceOpenHandler = null;
let sourceBufferUpdateEndHandler = null;
let audioCanPlayHandler = null;
let processAudioDataQueue = function() {};
let audioContext = null;


// addToGlobalAudioQueue now in ws-audio-queue.js


// initializeMediaSourceForAudio, resetAudioElements, resetSessionState,
// playAudioDirectly, playWithAudioElement, parseSequenceNumber,
// addToAudioQueue, processSequentialAudio, processGlobalAudioQueue,
// clearAudioQueue, playAudioFromQueue, playAudioForIOSFromQueue,
// processIOSAudioBufferWithQueue, playAudioForIOS, processIOSAudioBuffer,
// playPCMAudio, createWAVFromPCM, processAudioDataQueue, processAudio
// — all extracted to ws-audio-playback.js and ws-audio-queue.js
const initializeMediaSourceForAudio = window.initializeMediaSourceForAudio;
const resetAudioElements = window.resetAudioElements;
const playAudioDirectly = window.playAudioDirectly;
const playWithAudioElement = window.playWithAudioElement;
const playAudioForIOS = window.playAudioForIOS;
const processIOSAudioBuffer = window.processIOSAudioBuffer;
const processAudio = window.processAudio;
// Queue functions from ws-audio-queue.js
const clearAudioQueue = window.clearAudioQueue;
const addToAudioQueue = window.addToAudioQueue;
const resetSessionState = window.resetSessionState;


window.responseStarted = false;
window.callingFunction = false;
// Track if we're currently streaming a response
window.streamingResponse = false;
// Track whether reasoning/thinking fragments are currently streaming
let reasoningStreamActive = false;
// Track tool execution progress across the full tool chain
window.toolCallCount = 0;
window.currentToolName = '';
// Track spinner check interval to prevent duplicates
window.spinnerCheckInterval = null;

// isSystemBusy, ensureThinkingSpinnerVisible, scheduleAutoTtsSpinnerTimeout now in ws-auto-speech.js
const { isSystemBusy } = window.WsAutoSpeech || {};
window.setReasoningStreamActive = function(value) {
  reasoningStreamActive = !!value;
};
window.isReasoningStreamActive = function() {
  return reasoningStreamActive;
};

// Tool execution progress indicator now in ws-tool-status-ui.js
// (window.WsToolStatusUi, also exported as window.updateToolStatus / window.clearToolStatus
// for back-compat with ws-tool-handler.js which does free-variable lookup).

// The server's WebSocket address: the host and port the page was opened at.
function monadicSocketBase() {
  return `ws://${window.location.hostname || 'localhost'}:${window.location.port || '4567'}`;
}
window.monadicSocketBase = monadicSocketBase;

function connect_websocket(callback) {
  let wsUrl = monadicSocketBase();
  // Always resolve the tab ID through the getter so it tracks sessionStorage changes.
  const tabId = window.getMonadicTabId ? window.getMonadicTabId() : null;

  if (tabId) {
    const separator = wsUrl.includes('?') ? '&' : '?';
    wsUrl = `${wsUrl}${separator}tab_id=${encodeURIComponent(tabId)}`;
  }

  if (window.debugWebSocket) console.log(`[WebSocket] Connecting to: ${wsUrl}`);
  const ws = new WebSocket(wsUrl);

// Tracks which app was loaded from server parameters/import. Keep empty by default.
// Exposed on window for access from extracted handler modules (ws-app-data-handlers.js)
window.loadedApp = "Chat";

  // Nothing is told to the server before its settings of this connection are
  // taken (setUpShownApp).
  window.settingsInSync = false;
  window.messagesAwaited = true; // until the session's messages are shown
  window.chatAwaited = false;
  window.appAwaitingSettings = null;

  // Restore session state on page load
  if (window.SessionState) {
    window.SessionState.restore();
    // If we have a saved app, restore it to window.lastApp
    if (window.SessionState.app && window.SessionState.app.current) {
      window.lastApp = window.SessionState.app.current;
      if (window.debugWebSocket) console.log('[Session Restore] Restored lastApp from SessionState:', window.lastApp);
    }
    // The model chosen in it, for a session the server has no settings of
    if (!window.initialAppLoaded && window.SessionState.app) window.restoredModel = window.SessionState.app.model;
  }

  // The connection proves itself first (MonadicWs.prove); the page uses it
  // from onProven on.
  ws.monadicProven = false;
  ws.onopen = function () { window.MonadicWs.prove(ws); };

  ws.onProven = function () {
    // The tries to connect are counted until a connection is proved.
    ws._reconnectAttempts = 0;
    if (window.debugWebSocket) console.log(`[WebSocket] Connection established successfully to ${wsUrl}`);
    // A connection means the server is back, so an intentional stop is over.
    // The mark of it survives a page reload; left in place it kept
    // silent mode on and reconnect_websocket dropped every send.
    try {
      window.silentReconnectMode = false;
      forgetForSession('silent_reconnect');
    } catch (_) { console.warn("[WebSocket] Silent reconnect cleanup failed:", _); }
    // Answers go to the connection that asked: what was asked over the one
    // before gets none now.
    if (window.HistoryPanel && typeof window.HistoryPanel.connectionOpened === 'function') window.HistoryPanel.connectionOpened();
    // Update state if available
    if (window.UIState) {
      window.UIState.set('wsConnected', true);
      window.UIState.set('wsReconnecting', false);
    }
    window.StatusBar.online();
    // Drain any messages that safeWsSend queued while we were
    // disconnected. Done first so an idempotent RESET/LOAD/DELETE
    // queued by the user lands before the standard CHECK_TOKEN flow.
    // See docs_dev/frontend/safe_ws_send.md.
    if (window.MonadicWs && typeof window.MonadicWs.drainQueue === 'function') {
      try { window.MonadicWs.drainQueue(); } catch (e) { console.warn('[WebSocket] drainQueue failed:', e); }
    }
    const verifyingText = typeof webUIi18n !== 'undefined' ?
      webUIi18n.t('ui.messages.verifyingToken') : 'Verifying token';
    setAlert(`<i class='fa-solid fa-bolt'></i> ${verifyingText}`, "progress");
    if (!isForegroundTab()) {
      const spinnerEl = $id('monadic-spinner');
      $hide(spinnerEl);
    }
    // Get UI language from the saved setting or default to 'en'
    const uiLanguage = savedSetting('ui-language') || 'en';
    // CHECK_TOKEN fires immediately after onopen — ws is OPEN by
    // construction, so the wrapper's OPEN branch is the only path
    // taken in practice. silentDrop because this is internal
    // infrastructure (the verify cycle below handles the failure
    // surface for the user) and a redundant alert here would race
    // with the "Verifying token" warning toast we just set above.
    window.safeWsSend({
      message: "CHECK_TOKEN",
      initial: true,
      // No key goes from the page: the server checks the one it has.
      ui_language: uiLanguage
    }, { silentDrop: true });

    // The work screen opens its socket again with a pass from this one.
    if (window.WorkScreen) {
      try { window.WorkScreen.onChatSocketOpen(); } catch (_) {}
    }

    // The Library tab: fetch the list once the connection is up (the tab is
    // there in every app).
    if (window.libraryPanel) {
      try { window.libraryPanel.requestList(); } catch (_) {}
    }

    // Detect browser/device capabilities for audio handling
    const runningOnFirefox = navigator.userAgent.indexOf('Firefox') !== -1;

    if (window.debugWebSocket) console.log(`[Device Detection] Details - hasMediaSourceSupport: ${hasMediaSourceSupport}, isIOS: ${isIOS}, isIPad: ${isIPad}, isMobileIOS: ${isMobileIOS}, Firefox: ${runningOnFirefox}`);

    // Setup media handling based on browser capabilities
    if (hasMediaSourceSupport && !isMobileIOS) {
      // Full MediaSource support available (desktop browsers, iPad)
      if (!mediaSource) {

        try {
          // CRITICAL: Clean up existing handlers before creating new MediaSource
          // This prevents listener accumulation (same pattern as WebSocket fix)
          if (mediaSource && mediaSourceOpenHandler) {
            try {
              mediaSource.removeEventListener('sourceopen', mediaSourceOpenHandler);
            } catch (e) {
              // Ignore errors during cleanup
            }
          }
          if (sourceBuffer && sourceBufferUpdateEndHandler) {
            try {
              sourceBuffer.removeEventListener('updateend', sourceBufferUpdateEndHandler);
            } catch (e) {
              // Ignore errors during cleanup
            }
          }

          mediaSource = new MediaSource();
          window.mediaSource = mediaSource; // Sync to window for ws-audio-handler.js

          // Create named handler for sourceopen (stored for later removal)
          mediaSourceOpenHandler = function() {
            try {
              // Check if mediaSource is still valid and in correct state
              if (!mediaSource || mediaSource.readyState !== 'open') {
                // This is expected during sourceopen event - MediaSource transitions to 'open'
                // No warning needed as this is normal behavior
                if (mediaSource && mediaSource.readyState === 'closed') {
                  // MediaSource was closed, fall back to basic mode
                  window.basicAudioMode = true;
                  return;
                }
                // Otherwise, continue - sourceopen event means it's transitioning to open
              }

              if (runningOnFirefox) {
                // Firefox needs special handling
                window.firefoxAudioMode = true;
                window.firefoxAudioQueue = [];

                processAudioDataQueue = function() {
                  if (window.firefoxAudioQueue && window.firefoxAudioQueue.length > 0) {
                    const audioData = window.firefoxAudioQueue.shift();
                    try {
                      const blob = new Blob([audioData], { type: 'audio/mpeg' });
                      const url = URL.createObjectURL(blob);

                      const tempAudio = new Audio(url);
                      registerAudioElement(tempAudio); // Track for stop button
                      tempAudio.onended = function() {
                        URL.revokeObjectURL(url);
                        if (window.firefoxAudioQueue.length > 0) {
                          processAudioDataQueue();
                        }
                      };

                      tempAudio.play().catch(e => console.error("Firefox audio playback error:", e));
                    } catch (e) {
                      console.error("Firefox audio processing error:", e);
                    }
                  }
                };
                window.processAudioDataQueue = processAudioDataQueue; // Sync to window
              } else {
                // Chrome and others work well with mpeg
                // Check if mediaSource is valid before using it
                if (!mediaSource) {
                  console.warn("MediaSource is null, falling back to basic audio mode");
                  window.basicAudioMode = true;
                  return;
                }

                sourceBuffer = mediaSource.addSourceBuffer('audio/mpeg');
                // Store handler reference for proper cleanup
                sourceBufferUpdateEndHandler = processAudioDataQueue;
                sourceBuffer.addEventListener('updateend', sourceBufferUpdateEndHandler);
                window.processAudioDataQueue = processAudioDataQueue; // Sync to window
              }
            } catch (e) {
              console.error("Error setting up MediaSource: ", e);
              // Fallback to basic audio mode if MediaSource setup fails
              window.basicAudioMode = true;
            }
          };

          mediaSource.addEventListener('sourceopen', mediaSourceOpenHandler);
        } catch (e) {
          console.error("Error creating MediaSource: ", e);
          // Fallback to basic audio mode if MediaSource creation fails
          window.basicAudioMode = true;
        }
      }

      if (!audio && mediaSource) {
        try {
          // Reset if switching from Web Speech API mode
          if (window.lastTTSMode === 'web_speech') {
            resetAudioElements();
            // Re-create MediaSource after reset
            if ('MediaSource' in window && !window.basicAudioMode) {
              try {
                mediaSource = new MediaSource();
                window.mediaSource = mediaSource;
              } catch (e) {
                console.error("Error creating MediaSource after reset: ", e);
                window.basicAudioMode = true;
              }
            }
          }

          audio = new Audio();
          registerAudioElement(audio); // Track for stop button
          audio.src = URL.createObjectURL(mediaSource);
          window.audio = audio; // Export to window for global access
          window.audioDataQueue = audioDataQueue; // Sync queue to window
        } catch (e) {
          console.error("Error creating audio element: ", e);
          // Fallback to basic audio mode

          window.basicAudioMode = true;
        }
      }
    } else {
      // No MediaSource support (iOS Safari) - use basic audio mode

      window.basicAudioMode = true;

      // Add a CSS class to body for iOS-specific styling if needed
      if (isIOS) {
        document.body.classList.add("ios-device");
        if (isMobileIOS) {
          document.body.classList.add("mobile-ios-device");
        } else if (isIPad) {
          document.body.classList.add("ipad-device");
        }
      }
    }

    // Note: CHECK_TOKEN is sent in ws.onopen handler (line 2112-2117)
    // No need to send it again here

    // Add timeout for token verification (30 seconds)
    let verificationTimeout = setTimeout(function() {
      if (!window.verified) {
        console.warn('[Token Verification] Timeout after 30 seconds');
        // Set to partial to allow proceeding with limited functionality
        window.verified = "partial";

        // Show timeout error message
        const timeoutText = typeof webUIi18n !== 'undefined' ?
          webUIi18n.t('ui.messages.tokenVerificationTimeout') :
          'Token verification timed out. Proceeding with limited functionality.';
        setAlert(`<i class='fa-solid fa-triangle-exclamation'></i> ${timeoutText}`, "warning");

        clearInterval(verificationCheckTimer);
      }
    }, TOKEN_VERIFY_TIMEOUT_MS);

    // Check verified status at a regular interval
    let verificationCheckTimer = setInterval(function () {
      if (window.verified) {
        if (!window.initialLoadComplete) {  // Only send LOAD on initial connection
          // Get UI language from the saved setting or default to 'en'
          const uiLanguage = savedSetting('ui-language') || 'en';
          // LOAD is idempotent (in the wrapper's default set) and
          // fires from the verify-poll interval, not a user click.
          // silentDrop avoids alerting on internal infrastructure.
          window.safeWsSend({ message: "LOAD", ui_language: uiLanguage }, { silentDrop: true });
          window.initialLoadComplete = true; // Set the flag after the initial load
        }
        startPing();
        if (callback) {
          callback(ws);
        }
        clearInterval(verificationCheckTimer);
        clearTimeout(verificationTimeout); // Clear timeout when verification succeeds
      }
    }, VERIFY_CHECK_INTERVAL_MS);
  }

  // Helper function to append a card to the discourse
  function appendCard(role, badge, html, lang, mid, status, images, turnNumber = null) {
    const htmlElement = createCard(role, badge, html, lang, mid, status, images, false, turnNumber);
    const discourseEl = $id("discourse");
    if (discourseEl) discourseEl.appendChild(htmlElement);

    // Live Conversation: keep the streaming surfaces (assistant temp-card,
    // live user transcript) BELOW every finalized card, and follow the
    // newest content when auto-scroll is on. Cards can land while a stream
    // is still open (order-gate timeout, barge-in), which otherwise leaves
    // the in-progress card stranded above newer cards.
    if (document.body.classList.contains('lc-app') &&
        window.LiveConversation && typeof window.LiveConversation.onCardAppended === 'function') {
      window.LiveConversation.onCardAppended();
    }

    // Defer applyRenderers to ensure DOM is fully ready
    if (window.MarkdownRenderer) {
      setTimeout(() => {
        window.MarkdownRenderer.applyRenderers(htmlElement);
      }, 0);
    }
    updateItemStates();

    // Use toBool helper for defensive boolean evaluation
    const toBool = window.toBool || ((value) => {
      if (typeof value === 'boolean') return value;
      if (typeof value === 'string') return value === 'true';
      return !!value;
    });

    if (toBool(params["toggle"])) {
      applyToggle(htmlElement);
    }

    formatSourceCode(htmlElement);
    cleanupListCodeBlocks(htmlElement);

    setCopyCodeButton(htmlElement);
  }

  // Expose appendCard for extracted handler modules
  window.appendCard = appendCard;

  // Helper function to display an error message
  function displayErrorMessage(message) {
    if (message === "") {
      message = "Something went wrong.";
    }
    setAlert(message, "error");
  }

  ws.onmessage = function (event) {
    // Register a safety timeout to prevent UI getting stuck in disabled state
    // This will be cleared for normal responses but will run if something goes wrong
    // Use longer timeout for providers known to have slower initial responses
    const currentProvider = window.currentLLMProvider || '';
    const isSlowProvider = ['deepseek'].includes(currentProvider.toLowerCase());
    const timeoutDuration = isSlowProvider ? RESPONSE_TIMEOUT_SLOW_MS : RESPONSE_TIMEOUT_MS;

    const messageTimeout = setTimeout(function() {
      const userPanelEl = $id("user-panel");
      const sendBtnEl = $id("send");
      if (userPanelEl && userPanelEl.style.display !== "none" && sendBtnEl && sendBtnEl.disabled) {

        ["send", "clear", "voice", "ai_user"].forEach(function(id) {
          const el = $id(id);
          if (el) el.disabled = false;
        });
        const msgEl = $id("message");
        if (msgEl) msgEl.disabled = false;
        const roleEl = $id("select-role");
        if (roleEl) roleEl.disabled = false;
        const spinnerEl = $id("monadic-spinner");
        $hide(spinnerEl);
        const cancelEl = $id("cancel_query");
        $hide(cancelEl);

        // Reset state flags
        if (window.responseStarted !== undefined) window.responseStarted = false;
        if (window.callingFunction !== undefined) window.callingFunction = false;
        if (window.streamingResponse !== undefined) window.streamingResponse = false;

        const providerInfo = isSlowProvider ? ` (${currentProvider} may have slower initial responses)` : '';
        const timedOutText = typeof webUIi18n !== 'undefined' ?
          webUIi18n.t('ui.messages.operationTimedOut') : 'Operation timed out. UI reset.';
        setAlert(`<i class='fas fa-exclamation-triangle'></i> ${timedOutText}${providerInfo}`, "warning");
      }
    }, timeoutDuration);  // Dynamic timeout based on provider

    let data;
    try {
      data = JSON.parse(event.data);

      // Debug: Log all incoming WebSocket messages with additional context (only when debugging)
      if (window.debugWebSocket && data["type"]) {
        console.log(`[WS] Received message type: ${data["type"]}, content length: ${JSON.stringify(data).length}`);
        if (data["type"] === "info") {
          console.log(`[WS-INFO] Full info message:`, data);
        }
      }

      // Clear the safety timeout for valid responses
      clearTimeout(messageTimeout);
    } catch (error) {
      console.error("Error parsing WebSocket message:", error && error.name);
      clearTimeout(messageTimeout);
      // A connection that gave a message the page cannot read is not used
      // again: it is closed and the page connects anew (a few times at most
      // in the page's life).
      if (ws.readyState === WebSocket.OPEN && (window._wsUnreadableCloses || 0) < UNREADABLE_CLOSES) {
        window._wsUnreadableCloses = (window._wsUnreadableCloses || 0) + 1;
        ws.close(UNREADABLE_CLOSE_CODE);
      }
      return;
    }
    if (window.debugWebSocket) {
      console.log(`[WS-SWITCH] About to process message type: ${data["type"]}`);
    }
    // Speech for an answer started before the last Cancel is not played, nor
    // its progress or end shown.
    if (window.BackgroundReply && typeof window.BackgroundReply.refusesSpeech === 'function' &&
        window.BackgroundReply.refusesSpeech(data)) {
      return;
    }
    if (window.BackgroundReply && typeof window.BackgroundReply.refusesPiece === 'function' &&
        window.BackgroundReply.refusesPiece(data)) {
      return;
    }
    switch (data["type"]) {
      case "fragment_with_audio": {
        const wah = window.WsAudioHandler;
        if (wah && typeof wah.handleFragmentWithAudio === 'function') {
          wah.handleFragmentWithAudio(data);
        }
        break;
      }

      case "wait": {
        const wtoolwh = window.WsToolHandler;
        if (wtoolwh && typeof wtoolwh.handleWait === 'function') {
          wtoolwh.handleWait(data);
        }
        break;
      }

      case "clear_fragments": {
        const wth = window.WsThinkingHandler;
        if (wth && typeof wth.handleClearFragments === 'function') {
          wth.handleClearFragments(data);
        }
        break;
      }

      case "history_list":
      case "history_renamed":
      case "history_folders":
      case "history_deleted":
      case "history_resumed": {
        if (window.HistoryPanel) window.HistoryPanel.onMessage(data);
        break;
      }

      case "import_result": {
        // The tab's connection took (or could not take) an imported
        // conversation; the import dialog waits for this.
        if (typeof window.onImportResult === 'function') {
          window.onImportResult(data);
        }
        break;
      }

      case "second_opinion_offer": {
        // The AI offered a second opinion on its reply: the Ask chip.
        if (window.SecondOpinion) window.SecondOpinion.renderOffer(data);
        break;
      }

      case "browser_press_offer": {
        // The AI offered to press a button of the browser: the chip.
        if (window.BrowserPress) window.BrowserPress.renderOffer(data);
        break;
      }

      case "code_run_offer": {
        // The AI asked to be allowed to run code in the chat: the chip.
        if (window.CodeRunConsent) window.CodeRunConsent.renderOffer(data);
        break;
      }

      case "history_offer": {
        // The AI asked to be allowed to look in the past chats: the chip.
        if (window.HistoryConsent) window.HistoryConsent.renderOffer(data);
        break;
      }

      case "history_readings": {
        if (window.Workbench && typeof window.Workbench.pastChatsNamed === 'function') window.Workbench.pastChatsNamed(data);
        break;
      }

      case "privacy_export_data": {
        const wph3 = window.WsPrivacyHandler;
        if (wph3 && typeof wph3.handleExportData === 'function') {
          wph3.handleExportData(data);
        }
        break;
      }

      case "privacy_export_error": {
        const wph4 = window.WsPrivacyHandler;
        if (wph4 && typeof wph4.handleExportError === 'function') {
          wph4.handleExportError(data);
        }
        break;
      }

      case "privacy_export_estimate": {
        const wph5 = window.WsPrivacyHandler;
        if (wph5 && typeof wph5.handleExportEstimate === 'function') {
          wph5.handleExportEstimate(data);
        }
        break;
      }

      // The images this chat sent near what its export may hold.
      case "sent_images_near_limit": {
        const mb = Math.max(1, Math.round((Number(data.bytes) || 0) / (1024 * 1024)));
        if (typeof setAlert === 'function') {
          const tr = (k, f) => (typeof webUIi18n !== 'undefined' && webUIi18n.t(k)) || f;
          setAlert(tr('ui.sentImagesNearLimit', 'The images sent in this chat take about {size} MB; its export is nearing what a file may hold.')
            .replace('{size}', String(mb)), 'warning');
        }
        break;
      }

      case "tool_executing": {
        const wtoolh = window.WsToolHandler;
        if (wtoolh && typeof wtoolh.handleToolExecuting === 'function') {
          wtoolh.handleToolExecuting(data);
        }
        break;
      }

      case "thinking":
      case "reasoning": {
        const wthh = window.WsThinkingHandler;
        if (wthh && typeof wthh.handleThinking === 'function') {
          wthh.handleThinking(data);
        }
        break;
      }

      case "web_speech": {
        const tth = window.WsTTSHandler;
        if (tth && typeof tth.handleWebSpeech === 'function') {
          tth.handleWebSpeech(data);
        }
        break;
      }

      case "audio": {
        // Held in the background by the desktop app: dropped, not queued.
        if (window.BackgroundReply && window.BackgroundReply.isHeld()) break;
        const wahAudio = window.WsAudioHandler;
        if (wahAudio && typeof wahAudio.handleAudio === 'function') {
          wahAudio.handleAudio(data);
        }
        break;
      }

      // Speech-to-speech audio arrives as ~100ms deltas and is scheduled
      // ahead of time rather than queued; see ws-sts-playback.js.
      case "sts_audio_delta": {
        // Held in the background by the desktop app: dropped, not scheduled.
        if (window.BackgroundReply && window.BackgroundReply.isHeld()) break;
        const sts = window.WsStsPlayback;
        if (sts && typeof sts.handleStsAudioDelta === 'function') {
          sts.handleStsAudioDelta(data);
        }
        const lcDelta = window.LiveConversation;
        if (lcDelta && typeof lcDelta.onAssistantAudio === 'function') {
          lcDelta.onAssistantAudio();
        }
        break;
      }

      case "sts_audio_done": {
        const sts = window.WsStsPlayback;
        if (sts && typeof sts.handleStsAudioDone === 'function') {
          sts.handleStsAudioDone(data);
        }
        const stsUsage = window.WsStsUsage;
        if (stsUsage && typeof stsUsage.handleStsAudioDone === 'function') {
          stsUsage.handleStsAudioDone(data);
        }
        const lcDone = window.LiveConversation;
        if (lcDone && typeof lcDone.onAssistantAudioEnd === 'function') {
          lcDone.onAssistantAudioEnd();
        }
        break;
      }

      case "sts_audio_cancelled": {
        const sts = window.WsStsPlayback;
        if (sts && typeof sts.handleStsAudioCancelled === 'function') {
          sts.handleStsAudioCancelled(data);
        }
        const lcCancel = window.LiveConversation;
        if (lcCancel && typeof lcCancel.onAssistantAudioEnd === 'function') {
          lcCancel.onAssistantAudioEnd();
        }
        break;
      }

      // Tool-use visibility for speech-to-speech turns.
      case "sts_tool_call": {
        const lcTool = window.LiveConversation;
        if (lcTool && typeof lcTool.onToolCall === 'function') {
          lcTool.onToolCall(data);
        }
        break;
      }

      // Live Conversation state relays (see live-conversation.js).
      case "sts_vad": {
        const lcVad = window.LiveConversation;
        if (lcVad && typeof lcVad.onStsVad === 'function') lcVad.onStsVad(data);
        break;
      }

      case "live_code_run": {
        const lcCode = window.LiveConversation;
        if (lcCode && typeof lcCode.onCodeRun === 'function') lcCode.onCodeRun(data);
        break;
      }

      case "sts_session": {
        const lcSession = window.LiveConversation;
        if (lcSession && typeof lcSession.onStsSession === 'function') lcSession.onStsSession(data);
        break;
      }

      // In-place refresh of an interrupted card's text (late transcript.done
      // carries fuller text than the barge-in freeze point).
      case "sts_card_text": {
        const lcCard = window.LiveConversation;
        if (lcCard && typeof lcCard.onCardText === 'function') lcCard.onCardText(data);
        break;
      }

      case "tts_progress": {
        const tth = window.WsTTSHandler;
        if (tth && typeof tth.handleTTSProgress === 'function') {
          tth.handleTTSProgress(data);
        }
        break;
      }

      case "tts_complete": {
        const tth = window.WsTTSHandler;
        if (tth && typeof tth.handleTTSComplete === 'function') {
          tth.handleTTSComplete(data);
        }
        break;
      }

      case "tts_stopped": {
        const ttsStopHandler = window.WsTTSHandler;
        if (ttsStopHandler && typeof ttsStopHandler.handleTTSStopped === 'function') {
          ttsStopHandler.handleTTSStopped(data);
        }
        break;
      }

      case "tts_notice": {
        const tth = window.WsTTSHandler;
        if (tth && typeof tth.handleTTSNotice === 'function') {
          tth.handleTTSNotice(data);
        }
        break;
      }

      case "pong": {
        break;
      }

      case "work_screen_token": {
        if (window.WorkScreen) window.WorkScreen.onPass(data.token);
        break;
      }

      case "workbench_open_url": {
        // An address the user opened on the work screen: a PDF put there as
        // a file, or the page in the chat's browser. What opened is selected
        // in this tab; a PDF put as a file is said so, and an address that
        // did not open says why.
        const say = (key) => (typeof webUIi18n !== 'undefined' ? webUIi18n.t(key) : key);
        const keys = { invalid_url: 'ui.modals.openUrlInvalid', browser_starting: 'ui.modals.openUrlStarting',
                       too_large: 'ui.workbench.putTooLarge', unreachable: 'ui.modals.openUrlUnreachable',
                       internal_address: 'ui.modals.openUrlInternal',
                       url_used: 'ui.workbench.urlUsed', now_full: 'ui.workbench.nowFull',
                       replying: 'ui.workbench.replyingLock', no_address: 'ui.workbench.pageNoAddress' };
        const failure = data.success ? null : say(keys[data.error] || 'ui.modals.openUrlFailed');
        // The wait shown when the address was sent ends unless the browser
        // loads it (an address that did not open says why there).
        if ((!data.success || data.as_file) && window.WorkScreen && typeof window.WorkScreen.onOpenUrlDone === 'function') {
          window.WorkScreen.onOpenUrlDone(failure);
        }
        if (data.success) {
          if (data.item_id && window.Workbench && typeof window.Workbench.showOwn === 'function') {
            window.Workbench.showOwn(data.item_id);
          }
          if (data.as_file && typeof setAlert === 'function') setAlert(say('ui.modals.openUrlAsFile'), 'info');
        } else if (typeof setAlert === 'function') {
          const notice = ['browser_starting', 'url_used', 'now_full', 'replying'].includes(data.error);
          setAlert(failure, notice ? 'warning' : 'error');
        }
        break;
      }

      case "workbench_app": {
        // An application of this chat run in the browser, or switched.
        const say = (key) => (typeof webUIi18n !== 'undefined' ? webUIi18n.t(key) : key);
        // An answer that is not waited for any more changes nothing here.
        if (!window.WorkScreen || !window.WorkScreen.onAppDone(data.request)) break;
        if (data.success) {
          if (data.item_id && window.Workbench && typeof window.Workbench.showOwn === 'function') {
            window.Workbench.showOwn(data.item_id);
          }
        } else if (typeof setAlert === 'function') {
          const keys = { replying: 'ui.workbench.replyingLock', browser_starting: 'ui.modals.openUrlStarting',
                         gone: 'ui.workbench.appGone', too_large: 'ui.workbench.putTooLarge',
                         changed: 'ui.workbench.appChanged', not_reloaded: 'ui.workbench.appNotReloaded' };
          const notice = ['browser_starting', 'replying', 'changed'].includes(data.error);
          setAlert(say(keys[data.error] || 'ui.workbench.appFailed'), notice ? 'warning' : 'error');
        }
        break;
      }

      case "workbench_page_text": {
        // The text of the page the browser shows, for the message box.
        if (typeof window.onPageText === 'function') window.onPageText(data);
        break;
      }

      case "workbench_browser": {
        // The Browser tab, with no page kept (the work screen asks for an
        // address) or with the browser's services starting.
        if (window.WorkScreen && typeof window.WorkScreen.onNoKeptPage === 'function') window.WorkScreen.onNoKeptPage(data);
        break;
      }

      case "jupyter_opened": {
        if (window.Workbench) window.Workbench.onJupyterOpened(data);
        break;
      }

      case "work_screen": {
        if (window.WorkScreen) window.WorkScreen.onChatEvent(data);
        break;
      }

      case "workbench": {
        if (window.Workbench) window.Workbench.onView(data);
        break;
      }

      case "workbench_result": {
        if (window.Workbench) window.Workbench.onResult(data);
        break;
      }

      case "workbench_marks_kept_erased": {
        if (window.Workbench && typeof window.Workbench.onMarksKeptErased === 'function') window.Workbench.onMarksKeptErased(data);
        break;
      }
      case "workbench_picture": {
        if (window.Workbench && typeof window.Workbench.onPicture === 'function') window.Workbench.onPicture(data);
        break;
      }
      case "library_conversation_draft": {
        if (window.libraryPanel && typeof window.libraryPanel.handleConversationDraft === 'function') {
          window.libraryPanel.handleConversationDraft(data);
        }
        break;
      }
      case "library_from_workbench": {
        if (window.Workbench && typeof window.Workbench.onToLibrary === 'function') window.Workbench.onToLibrary(data);
        break;
      }
      case "workbench_sent_image": {
        if (window.Workbench && typeof window.Workbench.onSentImage === 'function') window.Workbench.onSentImage(data);
        break;
      }
      case "workbench_download": {
        if (window.Workbench) window.Workbench.onDownload(data);
        break;
      }

      case "workbench_attachment_opened": {
        if (window.Workbench) window.Workbench.onAttachmentOpened(data);
        break;
      }
      case "workbench_opened": {
        if (window.Workbench) window.Workbench.onOpened(data);
        break;
      }

      case "workbench_versions": {
        if (window.Workbench) window.Workbench.onVersions(data);
        break;
      }

      case "workbench_selected": {
        if (window.Workbench) window.Workbench.onSelected(data);
        break;
      }

      case "workbench_changed": {
        if (window.Workbench) window.Workbench.onChanged();
        break;
      }

      // The answer to a new whiteboard or a save of one.
      case "workbench_whiteboard": {
        if (window.Workbench && typeof window.Workbench.onWhiteboard === 'function') window.Workbench.onWhiteboard(data);
        break;
      }

      // The answer to restoring the whiteboard to a state a turn left.
      case "workbench_whiteboard_restore": {
        if (window.Workbench && typeof window.Workbench.onWhiteboardRestore === 'function') window.Workbench.onWhiteboardRestore(data);
        break;
      }

      // An earlier turn's work screen, asked for from its card.
      case "workbench_turn_view": {
        if (window.Workbench && typeof window.Workbench.onTurnView === 'function') window.Workbench.onTurnView(data);
        break;
      }

      // The image this tab painted of a whiteboard that left Now: taken or not.
      case "workbench_whiteboard_image": {
        if (window.Workbench && typeof window.Workbench.onWhiteboardImage === 'function') window.Workbench.onWhiteboardImage(data);
        break;
      }

      // The AI pointed at a part of what this tab shows.
      case "workbench_point": {
        if (window.Workbench && typeof window.Workbench.onPoint === 'function') window.Workbench.onPoint(data);
        break;
      }

      // A reply ended without its message: what it looked at in the work
      // screen is drawn on the user's message.
      case "workbench_capture": {
        if (window.Workbench && typeof window.Workbench.onCapture === 'function') window.Workbench.onCapture(data);
        break;
      }

      case "workbench_looks": {
        if (window.Workbench && typeof window.Workbench.drawLooks === 'function' && Array.isArray(data.looks)) {
          window.Workbench.drawLooks(data.mid, data.looks);
        }
        break;
      }

      case "word_table": {
        if (window.WordTable) window.WordTable.handleTable(data);
        break;
      }

      case "words_found": {
        if (window.WordTable) window.WordTable.handleFound(data);
        break;
      }

      case "words_changed": {
        if (window.WordTable) window.WordTable.handleChanged(data);
        break;
      }

      case "language_updated": {
        const wsh = window.WsSessionHandler;
        if (wsh && typeof wsh.handleLanguageUpdated === 'function') {
          wsh.handleLanguageUpdated(data);
        }
        break;
      }

      case "processing_status": {
        const wsh = window.WsSessionHandler;
        if (wsh && typeof wsh.handleProcessingStatus === 'function') {
          wsh.handleProcessingStatus(data);
        }
        break;
      }

      case "system_info": {
        const wsh = window.WsSessionHandler;
        if (wsh && typeof wsh.handleSystemInfo === 'function') {
          wsh.handleSystemInfo(data);
        }
        break;
      }

      case "error": {
        if (data["not_accepted"] && window.BackgroundReply) window.BackgroundReply.onRefused();
        if (data["not_accepted"] && window.OwnInstructions) window.OwnInstructions.notAccepted();
        const werr = window.WsErrorHandler;
        if (werr && typeof werr.handleError === 'function') {
          werr.handleError(data);
        }
        break;
      }

      case "token_verified": {
        const wch = window.WsConnectionHandler;
        if (wch && typeof wch.handleTokenVerified === 'function') {
          wch.handleTokenVerified(data);
        }
        break;
      }

      case "open_ai_api_error": {
        const wch = window.WsConnectionHandler;
        if (wch && typeof wch.handleOpenAIAPIError === 'function') {
          wch.handleOpenAIAPIError(data);
        }
        break;
      }
      case "token_not_verified": {
        const wch = window.WsConnectionHandler;
        if (wch && typeof wch.handleTokenNotVerified === 'function') {
          wch.handleTokenNotVerified(data);
        }
        break;
      }
      case "secret_references_unresolved": {
        const wch = window.WsConnectionHandler;
        if (wch && typeof wch.handleSecretReferencesUnresolved === 'function') {
          wch.handleSecretReferencesUnresolved(data);
        }
        break;
      }
      case "apps": {
        const adh = window.WsAppDataHandlers;
        if (adh && typeof adh.handleAppsMessage === 'function') {
          adh.handleAppsMessage(data);
        }
        break;
      }
      case "parameters": {
        const adh = window.WsAppDataHandlers;
        if (adh && typeof adh.handleParametersMessage === 'function') {
          adh.handleParametersMessage(data);
        }
        break;
      }
      case "elevenlabs_voices": {
        const adh = window.WsAppDataHandlers;
        if (adh && typeof adh.handleElevenLabsVoices === 'function') {
          adh.handleElevenLabsVoices(data);
        }
        break;
      }
      case "gemini_voices": {
        const adh = window.WsAppDataHandlers;
        if (adh && typeof adh.handleGeminiVoices === 'function') {
          adh.handleGeminiVoices(data);
        }
        break;
      }
      case "mistral_voices": {
        const adh = window.WsAppDataHandlers;
        if (adh && typeof adh.handleMistralVoices === 'function') {
          adh.handleMistralVoices(data);
        }
        break;
      }
      case "stt": {
        const lcStt = window.LiveConversation;
        if (lcStt && typeof lcStt.onStt === 'function') lcStt.onStt(data);
        const wsh = window.WsSessionHandler;
        if (wsh && typeof wsh.handleSTT === 'function') {
          wsh.handleSTT(data);
        }
        break;
      }
      case "stt_partial": {
        const lcSttP = window.LiveConversation;
        if (lcSttP && typeof lcSttP.onSttPartial === 'function') lcSttP.onSttPartial(data);
        const wsh = window.WsSessionHandler;
        if (wsh && typeof wsh.handleSTTPartial === 'function') {
          wsh.handleSTTPartial(data);
        }
        break;
      }
      case "info": {
        const wih = window.WsInfoHandler;
        if (wih && typeof wih.handleInfo === 'function') {
          wih.handleInfo(data);
        }
        break;
      }
      case "library_conversations": {
        if (window.libraryPanel && typeof window.libraryPanel.handleConversations === 'function') {
          window.libraryPanel.handleConversations(data);
        }
        break;
      }
      case "library_deleted": {
        if (window.libraryPanel && typeof window.libraryPanel.handleDeletedMessage === 'function') {
          window.libraryPanel.handleDeletedMessage(data);
        }
        break;
      }
      case "tool_unlocked": {
        // The session just widened its tool set via request_tool (progressive
        // tool disclosure). Re-fetch the Workflow Viewer graph so the chart
        // reflects the newly unlocked skills (open-lock / check markers).
        if (typeof window.WorkflowViewer !== 'undefined' &&
            typeof window.WorkflowViewer.reloadCurrent === 'function') {
          window.WorkflowViewer.reloadCurrent();
        }
        break;
      }
      case "library_renamed": {
        if (window.libraryPanel && typeof window.libraryPanel.handleRenamedMessage === 'function') {
          window.libraryPanel.handleRenamedMessage(data);
        }
        break;
      }
      case "library_conversation_data": {
        if (window.libraryPanel && typeof window.libraryPanel.handleConversationData === 'function') {
          window.libraryPanel.handleConversationData(data);
        }
        break;
      }
      case "change_status": {
        const wsh = window.WsSessionHandler;
        if (wsh && typeof wsh.handleChangeStatus === 'function') {
          wsh.handleChangeStatus(data);
        }
        break;
      }
      case "common_ground":
        if (window.CommonGround) window.CommonGround.show(data.content);
        break;
      case "common_ground_result":
        if (window.CommonGround) window.CommonGround.result(data);
        break;
      case "delete_plan":
      case "delete_result":
        if (window.CardDeletion) window.CardDeletion.receive(data);
        break;
      case "delete_refused":
        if (window.CardDeletion) window.CardDeletion.notice();
        break;
      case "past_messages": {
        const settle = window.CardDeletion && window.CardDeletion.reloaded();
        const wmr = window.WsMessageRenderer;
        if (wmr && typeof wmr.handlePastMessages === 'function') {
          wmr.handlePastMessages(data);
        }
        if (settle) settle(Array.isArray(data.content) ? data.content : []);
        if (window.HistoryPanel) window.HistoryPanel.refreshSoon();
        break;
      }
      case "message": {
        const wtoolmh = window.WsToolHandler;
        if (wtoolmh && typeof wtoolmh.handleMessage === 'function') {
          wtoolmh.handleMessage(data);
        }
        break;
      }
      case "ai_user_started": {
        const auh = window.WsAIUserHandler;
        if (auh && typeof auh.handleAIUserStarted === 'function') {
          auh.handleAIUserStarted(data);
        }
        break;
      }
      case "ai_user": {
        const auh = window.WsAIUserHandler;
        if (auh && typeof auh.handleAIUser === 'function') {
          auh.handleAIUser(data);
        }
        break;
      }
      case "ai_user_finished": {
        const auh = window.WsAIUserHandler;
        if (auh && typeof auh.handleAIUserFinished === 'function') {
          auh.handleAIUserFinished(data);
        }
        break;
      }
      case "ai_user_error": {
        // Refused before it started (the server's ai_user_* refusals).
        if (["ai_user_requires_conversation", "ai_user_busy"].includes(data["content"]) && window.BackgroundReply) {
          window.BackgroundReply.onRefused();
        }
        const auh = window.WsAIUserHandler;
        if (auh && typeof auh.handleAIUserError === 'function') {
          auh.handleAIUserError(data);
        }
        break;
      }

      case "success": {
        const wsh = window.WsSessionHandler;
        if (wsh && typeof wsh.handleSuccess === 'function') {
          wsh.handleSuccess(data);
        }
        break;
      }

      case "edit_success": {
        const wmr = window.WsMessageRenderer;
        if (wmr && typeof wmr.handleEditSuccess === 'function') {
          wmr.handleEditSuccess(data);
        }
        break;
      }

      case "html": {
        // The answer arrived: nothing of the message is to be given back now.
        // (A message sent after a stop waits for its own.)
        if (!data.stopped) window.pendingSend = null;
        const wsh = window.WsHtmlHandler;
        if (wsh && typeof wsh.handleHtml === 'function') {
          wsh.handleHtml(data);
        }
        // A button pressed with the user's leave in a live conversation,
        // kept on the reply that came after it.
        const pressed = data.content && data.content.browser_press;
        if (window.BrowserPress && pressed && pressed.state === 'accepted') window.BrowserPress.renderMessage(data.content);
        // The chat was kept in the history with this answer.
        if (window.HistoryPanel) window.HistoryPanel.refreshSoon();
        break;
      }
      case "user": {
        const wsu = window.WsStreamingHandler;
        if (wsu && typeof wsu.handleUser === 'function') {
          wsu.handleUser(data);
        }
        break;
      }

      case "display_sample": {
        const wmr = window.WsMessageRenderer;
        if (wmr && typeof wmr.handleDisplaySample === 'function') {
          wmr.handleDisplaySample(data);
        }
        break;
      }

      case "sample_success": {
        const wsh = window.WsSessionHandler;
        if (wsh && typeof wsh.handleSampleSuccess === 'function') {
          wsh.handleSampleSuccess(data);
        }
        break;
      }

      case "reply_state": {
        if (window.BackgroundReply) window.BackgroundReply.onReplyState(data);
        break;
      }

      case "reply_cancel": {
        if (window.BackgroundReply && typeof window.BackgroundReply.onReplyToken === 'function') {
          window.BackgroundReply.onReplyToken(ws, data);
        }
        break;
      }

      case "streaming_complete": {
        const wstream = window.WsStreamingHandler;
        if (wstream && typeof wstream.handleStreamingComplete === 'function') {
          wstream.handleStreamingComplete(data);
        }
        break;
      }

      case "cancel": {
        // The answer was stopped: its stop token goes.
        if (window.BackgroundReply && typeof window.BackgroundReply.forgetStopToken === 'function') {
          window.BackgroundReply.forgetStopToken();
        }
        const wcancel = window.WsErrorHandler;
        if (wcancel && typeof wcancel.handleCancel === 'function') {
          wcancel.handleCancel(data);
        }
        break;
      }

      case "mcp_status": {
        // Handle MCP server status
        handleMCPStatus(data["content"]);
        break;
      }

      default: {
        const wsd = window.WsStreamingHandler;
        if (wsd && typeof wsd.handleDefaultMessage === 'function') {
          wsd.handleDefaultMessage(data);
        }
        // Live Conversation live view: assistant streaming mirrors into the
        // 2-zone display (inert unless LC live view is active — the module
        // gates internally). Existing temp-card path is untouched.
        if (data["type"] === "fragment" && window.LiveConversation &&
            typeof window.LiveConversation.onAssistantFragment === 'function') {
          window.LiveConversation.onAssistantFragment(data);
        }
      }
    }
  }

  ws.onclose = function (_e) {
    if (window.CardDeletion) window.CardDeletion.cancel(true);
    window.initialLoadComplete = false;
    // Answers still running end here as far as the page can tell, and the
    // page takes input again: nothing more comes for them.
    if (window.WordTable) window.WordTable.connectionLost();
    const repliesLost = window.BackgroundReply ? window.BackgroundReply.onConnectionLost() : 0;
    if (repliesLost > 0) {
      window._replyInterrupted = true;
      if (window.wsHandlers && typeof window.wsHandlers.endInterruptedReply === 'function') {
        window.wsHandlers.endInterruptedReply();
      }
    }

    // CRITICAL: Reset isConnecting flag when connection closes
    // This prevents handleVisibilityChange from being permanently blocked
    // if connection fails before onopen callback fires
    window._wsIsConnecting = false;

    // Update state if available
    if (window.UIState) {
      window.UIState.set('wsConnected', false);
      window.UIState.set('wsReconnecting', true);
    }
    // A Live Conversation cannot survive the client socket: the audio path
    // is gone and a transparent resume would silently drop whatever was
    // said meanwhile. End it honestly; the user re-Starts (seeding rebuilds
    // context from the saved messages).
    if (window.LiveConversation && window.LiveConversation.isActive &&
        window.LiveConversation.isActive()) {
      window.LiveConversation.stopConversation();
    }
    // A page that is no longer let in (a browser opened before the app was
    // started again) says how to come back, and does not try again.
    if (window.MonadicWs && window.MonadicWs.notLetIn()) {
      const againText = getTranslation('ui.messages.openFromAppAgain', 'Open Monadic Chat from the app again (Open in External Browser).');
      setAlert(`<i class='fa-solid fa-right-to-bracket'></i> ${againText}`, "stopped");
      if (window.UIState) window.UIState.set('wsReconnecting', false);
      try { stopPing(); } catch(_) { console.warn("[WebSocket] Ping stop failed:", _); }
      return;
    }
    // Show a mode-appropriate message: an explicit Stop (silent mode) reads
    // as "Stopped"; anything else gets the usual "Connection lost" notice
    if (window.silentReconnectMode || stoppedOnPurpose()) {
      const stoppedText = typeof webUIi18n !== 'undefined' ? webUIi18n.t('ui.messages.stopped') : 'Stopped';
      setAlert(`<i class='fa-solid fa-circle-pause'></i> ${stoppedText}`, "stopped");
      // Do not attempt reconnection in silent mode
      try { stopPing(); } catch(_) { console.warn("[WebSocket] Ping stop failed:", _); }
      return;
    } else {
      const lostText = getTranslation('ui.messages.connectionLost', 'Connection lost');
      setAlert(`<i class='fa-solid fa-server'></i> ${lostText}`, "offline");
    }
    reconnect_websocket(ws);
  }

  ws.onerror = function (err) {
    console.error(`[WebSocket] Socket error for ${wsUrl}:`, err.message || 'Unknown error');

    // Reset isConnecting flag on error (onclose will also reset, but be safe)
    window._wsIsConnecting = false;

    // Update state if available
    if (window.UIState) {
      window.UIState.set('wsConnected', false);
    }

    // Get connection details if not localhost
    if (window.location.hostname && window.location.hostname !== 'localhost' && window.location.hostname !== '127.0.0.1') {
      const host = window.location.hostname;
      const port = window.location.port || "4567";

      // Show helpful error message
      const connectionFailedText = getTranslation('ui.messages.connectionFailed', 'Connection failed');
      setAlert(`<i class='fa-solid fa-circle-exclamation'></i> ${connectionFailedText} - ${host}:${port}`, "offline");
    } else {
      // Generic error for localhost
      const connectionFailedText = getTranslation('ui.messages.connectionFailed', 'Connection failed');
      setAlert(`<i class='fa-solid fa-circle-exclamation'></i> ${connectionFailedText}`, "offline");
    }

    ws.close();
  }
  return ws;
}

// reconnect_websocket — extracted to ws-reconnect-handler.js (window.WsReconnectHandler)
// Uses window._wsReconnectionTimer and window.ws for shared state
const reconnect_websocket = window.reconnect_websocket;

// handleVisibilityChange and visibilitychange listener
// — extracted to ws-visibility-handler.js (window.WsVisibilityHandler)
// Uses window._wsIsConnecting and window._wsReconnectionTimer for shared state

// Clean up WebSocket when the page goes. Not on beforeunload: that also
// comes before a navigation that is then stopped, and the page stays.
window.addEventListener('pagehide', function() {
  stopPing();

  if (window._wsReconnectionTimer) {
    clearTimeout(window._wsReconnectionTimer);
    window._wsReconnectionTimer = null;
  }

  if (typeof clearAudioQueue === 'function') clearAudioQueue();
  if (window.firefoxAudioQueue) window.firefoxAudioQueue = [];

  // Release MediaSource/SourceBuffer/Audio via playback module
  const pb = window.WsAudioPlayback || {};
  const sb = pb.getSourceBuffer ? pb.getSourceBuffer() : null;
  const ms = pb.getMediaSource ? pb.getMediaSource() : null;
  const aud = pb.getAudio ? pb.getAudio() : null;
  const ac = pb.getAudioContext ? pb.getAudioContext() : null;

  if (sb) { try { if (sb.updating) sb.abort(); } catch (e) { console.warn("[Audio] SourceBuffer abort failed:", e); } }
  if (ms && ms.readyState === 'open') { try { ms.endOfStream(); } catch (e) { console.warn("[Audio] MediaSource.endOfStream failed:", e); } }
  if (aud) { aud.pause(); aud.src = ''; aud.load(); }
  if (ac && ac.state !== 'closed') { ac.close().catch(function(e) { console.warn("[Audio] AudioContext close failed:", e); }); }
  if (window.audioCtx && window.audioCtx.state !== 'closed') {
    window.audioCtx.close().catch(function(e) { console.warn("[Audio] Global AudioContext close failed:", e); });
  }

  closeCurrentWebSocket();
});

// Export functions for browser environment
window.connect_websocket = connect_websocket;
// reconnect_websocket is now in ws-reconnect-handler.js
window.closeCurrentWebSocket = closeCurrentWebSocket;
// handleVisibilityChange is now in ws-visibility-handler.js
window.startPing = startPing;
window.stopPing = stopPing;


// Support for Jest testing environment (CommonJS)
// Re-export from extracted modules for backward compatibility
if (typeof module !== 'undefined' && module.exports) {
  const _pb = (typeof window !== 'undefined' && window.WsAudioPlayback) || {};
  const _q = (typeof window !== 'undefined' && window.WsAudioQueue) || {};
  const _ui = (typeof window !== 'undefined' && window.WsUiHelpers) || {};
  module.exports = {
    connect_websocket,
    reconnect_websocket: (typeof window !== 'undefined' && window.reconnect_websocket) || function() {},
    handleVisibilityChange: (typeof window !== 'undefined' && window.handleVisibilityChange) || function() {},
    startPing,
    stopPing,
    updateAIUserButtonState: _ui.updateAIUserButtonState || updateAIUserButtonState,
    playAudioDirectly: _pb.playAudioDirectly || playAudioDirectly,
    playWithAudioElement: _pb.playWithAudioElement || playWithAudioElement,
    playAudioForIOS: _pb.playAudioForIOS || playAudioForIOS,
    processIOSAudioBuffer: _pb.processIOSAudioBuffer || processIOSAudioBuffer,
    clearAudioQueue: _q.clearAudioQueue || clearAudioQueue,
    resetAudioElements: _pb.resetAudioElements || resetAudioElements,
    resetSessionState: _q.resetSessionState || resetSessionState,
    initializeMediaSourceForAudio: _pb.initializeMediaSourceForAudio || initializeMediaSourceForAudio,
    addToAudioQueue: _q.addToAudioQueue || addToAudioQueue
  };
}

// Initialize WebSocket connection AFTER ensureMonadicTabId is defined
// This ensures tab_id is available when connecting
ws = connect_websocket();
window.ws = ws;  // Make ws globally accessible


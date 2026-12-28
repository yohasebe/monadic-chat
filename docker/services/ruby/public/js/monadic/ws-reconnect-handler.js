/**
 * ws-reconnect-handler.js
 *
 * WebSocket reconnection logic with exponential backoff.
 * Handles connection state transitions (CLOSED → new connection,
 * CLOSING/CONNECTING → schedule retry, OPEN → reset counters).
 *
 * Shared mutable state accessed via window:
 *   window._wsReconnectionTimer - pending reconnection setTimeout id
 *   window.ws                   - the active WebSocket instance
 *
 * Extracted from websocket.js for modularity.
 */
(function() {
  'use strict';

  // Improved WebSocket reconnection logic with proper cleanup and retry handling
  // Note: Parameter renamed from 'ws' to 'currentWs' to avoid shadowing the window.ws variable
  // The one timer of a try that waits its turn. It is forgotten when it
  // fires, so that a timer still held means a try still to come.
  function later(what, delay) {
    window._wsReconnectionTimer = setTimeout(() => {
      window._wsReconnectionTimer = null;
      what();
    }, delay);
  }

  // What is to be done once a connection is there (a send that found
  // none). Kept here and not with one try, so that a second caller while a
  // try is under way, or a try that starts over, loses none of it.
  const waiting = [];
  function hold(callback) {
    if (typeof callback === 'function' && callback !== runWaiting && !waiting.includes(callback)) waiting.push(callback);
  }
  function runWaiting(ws) {
    waiting.splice(0).forEach((callback) => {
      try { callback(ws); } catch (error) { console.error("Error after WebSocket reconnection:", error); }
    });
  }

  // No connection will come of this try (not let in, stopped on purpose,
  // tried for long): what waited is handed over now, once, and not kept for
  // a later connection. Each such send goes through safeWsSend, which on a
  // connection that is not open sends nothing, says so and leaves the
  // input as it was.
  function giveUp() {
    runWaiting(window.ws);
  }

  // The app's own window is let in again when Monadic Chat is started
  // again; another browser has to be opened from the app.
  function cannotConnect() {
    return window.electronAPI
      ? [getTranslation('ui.messages.connectionRetrying', 'Start Monadic Chat if it is stopped.'), 'unreachable']
      : [getTranslation('ui.messages.connectionReopen', 'If Monadic Chat was stopped, copy what you typed, start it, and open this page from the app again.'), 'stopped'];
  }

  function reconnect_websocket(currentWs, callback) {
    hold(callback);
    // A page the server no longer lets in opens no connection: it is
    // opened from the app again (MonadicWs.prove).
    if (window.MonadicWs && typeof window.MonadicWs.notLetIn === 'function' && window.MonadicWs.notLetIn()) return giveUp();
    // In silent mode (intentional stop), suppress reconnection attempts.
    // An open socket needs no reconnection, so it falls through to the OPEN
    // case below, which runs the callback and ends silent mode. Returning
    // here for an open socket dropped every send after a Stop: the mark
    // outlives a page reload, and sends go through this function.
    try {
      const silent = window.silentReconnectMode || stoppedOnPurpose();
      const target = currentWs || window.ws;
      const open = target && target.readyState === WebSocket.OPEN;
      if (silent && !open) {
        return giveUp();
      }
    } catch (_) { console.warn("[WebSocket] Silent reconnect check failed:", _); }

    // Prevent multiple reconnection attempts for the same WebSocket
    if (currentWs && currentWs._isReconnecting) {
      if (window.debugWebSocket) console.log("Already attempting to reconnect, skipping duplicate attempt");
      // Between slow tries a send is not held: it is told at once.
      if (currentWs._reconnectAttempts > ((window.WsAudioConstants || {}).maxReconnectAttempts || 5)) giveUp();
      return;
    }

    // Store reconnection attempts in the WebSocket object itself
    // This ensures each WebSocket manages its own reconnection state
    if (currentWs && currentWs._reconnectAttempts === undefined) {
      currentWs._reconnectAttempts = 0;
    }

    // Get constants from ws-audio-constants.js
    const maxReconnectAttempts = (window.WsAudioConstants || {}).maxReconnectAttempts || 5;
    const baseReconnectDelay = (window.WsAudioConstants || {}).baseReconnectDelay || 1000;

    // After the quick tries the page goes on trying, slowly, until the
    // server is there again. What waited is handed over at each such try.
    const slow = Boolean(currentWs && currentWs._reconnectAttempts >= maxReconnectAttempts);
    if (slow) giveUp();

    // Mark as reconnecting
    if (currentWs) {
      currentWs._isReconnecting = true;
    }

    // Calculate exponential backoff delay (use currentWs for attempt tracking, fallback to 0)
    const attemptCount = (currentWs && currentWs._reconnectAttempts) || 0;
    const slowReconnectDelay = (window.WsAudioConstants || {}).slowReconnectDelay || 15000;
    const delay = slow ? slowReconnectDelay : baseReconnectDelay * Math.pow(1.5, attemptCount);

    // A connection on its way is looked at again soon, also between slow tries.
    const soon = slow ? baseReconnectDelay : delay;

    // Clear any existing reconnection timer
    if (window._wsReconnectionTimer) {
      clearTimeout(window._wsReconnectionTimer);
      window._wsReconnectionTimer = null;
    }

    try {
      // Check WebSocket state (use currentWs if provided, otherwise check window.ws)
      const wsToCheck = currentWs || window.ws;
      const currentState = wsToCheck ? wsToCheck.readyState : WebSocket.CLOSED;

      switch (currentState) {
        case WebSocket.CLOSED:
          // Socket is closed, create a new one
          if (currentWs) {
            currentWs._reconnectAttempts = (currentWs._reconnectAttempts || 0) + 1;
          }

          // Stop any active ping interval
          if (typeof window.stopPing === 'function') {
            window.stopPing();
          }

          const currentAttempts = currentWs ? currentWs._reconnectAttempts : 0;

          // Get connection details
          let connectionDetails = "";
          let host = "localhost";
          let port = "4567";

          // Get hostname from browser URL if not localhost
          if (window.location.hostname && window.location.hostname !== 'localhost' && window.location.hostname !== '127.0.0.1') {
            host = window.location.hostname;
            port = window.location.port || "4567";
            connectionDetails = ` to ${host}:${port}`;
          }

          // In silent mode, do not spam connection messages
          if (!window.silentReconnectMode) {
            if (slow) {
              const [text, kind] = cannotConnect();
              setAlert(`<i class='fa-solid fa-server'></i> ${text}`, kind);
            } else {
              setAlert(`<i class='fa-solid fa-sync fa-spin'></i> Connecting${connectionDetails}...`, "offline");
            }
          }

          // Clear audio state before reconnection to prevent stale sequences
          try {
            if (typeof window.clearAudioQueue === 'function') {
              window.clearAudioQueue();
            }
          } catch (e) {
            console.warn('[reconnect_websocket] Error clearing audio queue:', e);
          }

          // CRITICAL: Close old WebSocket before creating new one to prevent connection accumulation
          if (typeof window.closeCurrentWebSocket === 'function') {
            window.closeCurrentWebSocket();
          }

          // Create new connection and assign to window.ws. The count of
          // tries goes with it (a proved connection starts it again), and a
          // try after the first waits its turn.
          const openNext = () => {
            // Refused in the meantime, the page opens nothing; and where
            // something else opened a connection while this try waited,
            // that one is the connection, and the callback waits for it.
            if (window.MonadicWs && typeof window.MonadicWs.notLetIn === 'function' && window.MonadicWs.notLetIn()) return giveUp();
            const opened = window.ws;
            if (opened && opened !== wsToCheck && opened.readyState !== WebSocket.CLOSED) {
              if (waiting.length) reconnect_websocket(opened);
              return;
            }
            window.ws = window.connect_websocket(runWaiting);
            if (window.ws) window.ws._reconnectAttempts = currentAttempts;
          };
          if (currentAttempts > 1) {
            later(openNext, delay);
          } else {
            openNext();
          }
          break;

        case WebSocket.CLOSING:
          // Wait for socket to fully close before reconnecting
          if (window.debugWebSocket) console.log(`Socket is closing. Waiting ${soon}ms before reconnection attempt.`);
          later(() => {
            if (currentWs) {
              currentWs._isReconnecting = false; // Reset flag before next attempt
            }
            reconnect_websocket(currentWs);
          }, soon);
          break;

        case WebSocket.CONNECTING:
          // Socket is still trying to connect, wait a bit before checking again
          if (window.debugWebSocket) console.log(`Socket is connecting. Checking again in ${soon}ms.`);
          later(() => {
            if (currentWs) {
              currentWs._isReconnecting = false; // Reset flag before next attempt
            }
            reconnect_websocket(currentWs);
          }, soon);
          break;

        case WebSocket.OPEN:
          // Open and still proving itself: the callback waits for it.
          if (window.MonadicWs && typeof window.MonadicWs.usable === 'function' && !window.MonadicWs.usable(wsToCheck)) {
            later(() => {
              if (currentWs) currentWs._isReconnecting = false; // Reset flag before looking again
              reconnect_websocket(window.ws);
            }, baseReconnectDelay);
            break;
          }
          // Connection is successful, reset counters on the active connection
          if (window.ws) {
            window.ws._reconnectAttempts = 0;
            window.ws._isReconnecting = false;
          }

          // Start ping to keep connection alive
          if (typeof window.startPing === 'function') {
            window.startPing();
          }

          // Update UI
          const connectedMsg = typeof webUIi18n !== 'undefined' ? webUIi18n.t('ui.messages.connected') : 'Connected';
          // Clear silent mode and its mark when successfully connected again
          try {
            window.silentReconnectMode = false;
            forgetForSession('silent_reconnect');
          } catch(_) { console.warn("[WebSocket] Silent reconnect cleanup failed:", _); }
          setAlert(`<i class='fa-solid fa-circle-check'></i> ${connectedMsg}`, "info");

          // What waited for a connection is done now
          runWaiting(window.ws);
          break;
      }
    } catch (error) {
      console.error("Error during WebSocket reconnection:", error);

      // Schedule another attempt with backoff on error
      later(() => {
        // Increment attempt counter on error
        if (currentWs) {
          currentWs._reconnectAttempts = (currentWs._reconnectAttempts || 0) + 1;
          currentWs._isReconnecting = false; // Reset flag before next attempt
        }
        reconnect_websocket(currentWs);
      }, delay);
    }
  }

  // Monadic Chat was started again while the page stayed open: the stop on
  // purpose is over, and the page connects at once, with what was typed.
  function serverStarted() {
    window.silentReconnectMode = false;
    forgetForSession('silent_reconnect');
    const ws = window.ws;
    if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) return;
    if (ws) {
      ws._reconnectAttempts = 0;
      ws._isReconnecting = false;
    }
    reconnect_websocket(ws);
  }

  // Export to window for browser usage
  window.reconnect_websocket = reconnect_websocket;

  window.WsReconnectHandler = {
    reconnect_websocket: reconnect_websocket,
    serverStarted: serverStarted,
    later: later
  };

  // Support for Jest testing environment (CommonJS)
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = window.WsReconnectHandler;
  }
})();

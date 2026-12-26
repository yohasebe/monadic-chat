/**
 * monadic-ws.js — single-source-of-truth wrapper around `ws.send(...)`.
 *
 * Background: prior to this helper, 39 of 40 callsites in the codebase
 * called `ws.send(JSON.stringify(payload))` with no null-guard and no
 * non-OPEN guard. When the WebSocket dropped (idle close, network blip,
 * page hibernation) and the reconnect was still in flight, every one
 * of those callsites threw "Cannot read properties of null (reading
 * 'send')" or "WebSocket is already in CLOSING or CLOSED state".
 *
 * Symmetric with monadic-fetch.js: that helper enforces a contract for
 * all HTTP I/O, this helper enforces one for all WebSocket I/O. See
 * docs_dev/frontend/safe_ws_send.md for the API, the queue and the
 * replayable message types.
 *
 * Usage:
 *   const r = window.safeWsSend({ message: 'RESET' });
 *   if (r.sent || r.queued) {
 *     // Operation is in flight; safe to update UI optimistically.
 *   } else {
 *     // safeWsSend has already alerted the user. Caller should not
 *     // close modals or otherwise advance state.
 *   }
 *
 * Hook from websocket.js onopen:
 *   if (window.MonadicWs && typeof window.MonadicWs.drainQueue === 'function') {
 *     window.MonadicWs.drainQueue();
 *   }
 */
(function (window) {
  'use strict';

  // Message types whose server-side handlers are idempotent under
  // replay (docs_dev/frontend/safe_ws_send.md). Anything
  // not in this set defaults to non-idempotent (safer to fail fast
  // than to risk a silent double-send for non-replayable actions like
  // CHAT messages).
  const IDEMPOTENT_MESSAGE_TYPES = new Set([
    'PING',
    'RESET',
    'LOAD',
    'HTML',
    'CHECK_TOKEN',
    'CANCEL',
    'DELETE',
    'EDIT',
    'STOP_TTS',
    'UPDATE_PARAMS',
    'UPDATE_LANGUAGE',
    'LIBRARY_LIST',
    'LIBRARY_DELETE',
    'LIBRARY_GET_CONVERSATION',
    'LIBRARY_RENAME',
    'HISTORY_LIST'
  ]);

  // Queue caps: 20 entries total, 30s TTL per entry, 500ms dedup
  // window. Tuned for "two reset clicks while reconnecting" not "store
  // a session's worth of messages."
  const QUEUE_CAP = 20;
  const QUEUE_TTL_MS = 30_000;
  const DEDUP_WINDOW_MS = 500;

  // Closure-scoped queue. Each entry: { payload, queuedAt, key }.
  // Exposed only via the helper API below — not via window directly,
  // so test code uses the same accessors the rest of the codebase will.
  let queue = [];

  function readyStateName(ws) {
    if (!ws) return 'NULL';
    switch (ws.readyState) {
      case WebSocket.CONNECTING: return 'CONNECTING';
      // Open but not proved yet (see prove): nothing is sent on it but
      // its pass, so what is sent meanwhile waits as for a connection
      // still opening.
      case WebSocket.OPEN: return ws.monadicProven === false ? 'CONNECTING' : 'OPEN';
      case WebSocket.CLOSING: return 'CLOSING';
      case WebSocket.CLOSED: return 'CLOSED';
      default: return 'UNKNOWN';
    }
  }

  function payloadKey(payload) {
    // Cheap dedup key. JSON.stringify is fine here: payloads are
    // small and infrequent at this layer; the alternative (deep
    // equality) is more code than the dedup is worth.
    try { return JSON.stringify(payload); } catch (_) { return null; }
  }

  function notifyReconnecting() {
    if (typeof window.setAlert !== 'function') return;
    const text = (typeof window.webUIi18n !== 'undefined' && window.webUIi18n.t)
      ? window.webUIi18n.t('ui.messages.reconnecting')
      : 'Reconnecting…';
    // The leading text content equals the key when no translation is
    // registered for it — fall back to English so the toast stays
    // readable during the i18n catch-up phase.
    const display = (text === 'ui.messages.reconnecting') ? 'Reconnecting…' : text;
    try {
      window.setAlert(`<i class='fa-solid fa-spinner fa-spin'></i> ${display}`, 'offline');
    } catch (_) { /* never let the alert path break the send path */ }
  }

  function notifyFailed() {
    const text = (typeof window.webUIi18n !== 'undefined' && window.webUIi18n.t)
      ? window.webUIi18n.t('ui.messages.connectionLost')
      : 'Connection lost. Please retry.';
    const display = (text === 'ui.messages.connectionLost') ? 'Connection lost. Please retry.' : text;
    try {
      // alert() is intentional here: this is a fail-fast for actions
      // the user expected to take effect immediately (CHAT send, AI_USER,
      // TTS). A non-blocking toast would let them think the action
      // succeeded and click again.
      window.alert(display);
    } catch (_) { /* never let the alert path break the caller */ }
  }

  // What the user did themselves: they are told when it was not carried out.
  const USER_ACTIONS = new Set(['RESET', 'DELETE', 'EDIT', 'LIBRARY_DELETE', 'LIBRARY_RENAME']);

  function pruneExpired(now) {
    if (queue.length === 0) return;
    const cutoff = now - QUEUE_TTL_MS;
    const dropped = queue.filter(function (entry) { return entry.queuedAt < cutoff; });
    queue = queue.filter(function (entry) { return entry.queuedAt >= cutoff; });
    if (dropped.some(function (entry) { return USER_ACTIONS.has(entry.payload.message); })) notifyDropped();
  }

  function notifyDropped() {
    if (typeof window.setAlert !== 'function') return;
    const key = 'ui.messages.actionDropped';
    const text = window.webUIi18n && window.webUIi18n.t ? window.webUIi18n.t(key) : key;
    const display = text === key ? 'What you did while the connection was lost was not carried out. Do it again.' : text;
    try {
      window.setAlert(`<i class='fa-solid fa-circle-exclamation'></i> ${display}`, 'warning');
    } catch (_) { /* never let the alert path break the send path */ }
  }

  function enforceCap() {
    if (queue.length <= QUEUE_CAP) return true;
    // Drop oldest PING first — those are background heartbeats and
    // their loss is harmless. If the queue is full of non-PING entries
    // we reject the new one (handled by caller).
    const pingIdx = queue.findIndex(function (entry) {
      return entry.payload && entry.payload.message === 'PING';
    });
    if (pingIdx !== -1) {
      queue.splice(pingIdx, 1);
      return true;
    }
    return false;
  }

  // Set when the server refuses this page a pass for its socket (see prove).
  let notLetIn = false;

  function triggerReconnect() {
    // Reuse the existing reconnect machinery rather than implementing
    // our own. _wsIsConnecting is the codebase's existing dedup flag
    // for "do not start a second connect while one is in flight."
    if (window._wsIsConnecting) return;
    // A try that waits its turn (ws-reconnect-handler.js) opens the
    // connection; what is queued here goes out on it.
    if (window._wsReconnectionTimer) return;
    // A page the server no longer lets in opens no connection (see prove).
    if (notLetIn) return;
    if (typeof window.connect_websocket !== 'function') return;
    try {
      window._wsIsConnecting = true;
      window.ws = window.connect_websocket();
      // Note: connect_websocket sets the new ws on window.ws and wires
      // its onopen/onclose. The drain happens when onopen fires and
      // calls our drainQueue hook (added to websocket.js as a 3-line
      // touch).
    } catch (err) {
      window._wsIsConnecting = false;
      try { console.error('[safeWsSend] reconnect trigger failed:', err); } catch (_) {}
    }
  }

  function safeWsSend(payload, opts) {
    opts = opts || {};
    const messageType = (payload && payload.message) || 'UNKNOWN';
    const isIdempotent = (opts.idempotent !== undefined)
      ? !!opts.idempotent
      : IDEMPOTENT_MESSAGE_TYPES.has(messageType);
    const allowReconnect = (opts.allowReconnect !== undefined)
      ? !!opts.allowReconnect
      : isIdempotent;
    const alertOnFail = opts.alertOnFail !== false;
    const silentDrop = !!opts.silentDrop;

    const ws = window.ws;
    const state = readyStateName(ws);

    // Fast path.
    if (state === 'OPEN') {
      try {
        ws.send(JSON.stringify(payload));
        return { sent: true, queued: false, state: state };
      } catch (err) {
        // Extremely rare: ws was OPEN but send threw (usually means
        // the underlying socket transitioned in the same tick). Fall
        // through to the queue path.
        try { console.warn('[safeWsSend] send threw on OPEN socket:', err); } catch (_) {}
      }
    }

    // Non-idempotent + not OPEN: fail fast.
    if (!allowReconnect) {
      if (alertOnFail && !silentDrop) notifyFailed();
      return {
        sent: false,
        queued: false,
        state: state,
        error: new Error('WebSocket not OPEN and message ' + messageType + ' is not safe to replay.')
      };
    }

    // Queue for replay.
    const now = Date.now();
    pruneExpired(now);

    // Dedup: identical payload queued in the last DEDUP_WINDOW_MS is
    // coalesced (keeps rage-click Reset from flooding the queue).
    const key = payloadKey(payload);
    // payloadKey returns null when JSON.stringify throws (circular
    // references, BigInt, etc.). Queueing such a payload would put
    // drainQueue into a re-throw / re-queue loop that only exits via
    // the 30s TTL. Fail fast so the caller sees the error
    // immediately instead of waiting half a minute for a phantom
    // recovery that never comes.
    if (key === null) {
      try { console.warn('[safeWsSend] payload not serializable; refusing to queue.'); } catch (_) {}
      if (alertOnFail && !silentDrop) notifyFailed();
      return {
        sent: false,
        queued: false,
        state: state,
        error: new Error('payload not JSON-serializable')
      };
    }
    if (key) {
      const recent = queue.find(function (entry) {
        return entry.key === key && (now - entry.queuedAt) < DEDUP_WINDOW_MS;
      });
      if (recent) {
        return { sent: false, queued: true, deduped: true, state: state };
      }
    }

    queue.push({ payload: payload, queuedAt: now, key: key });

    if (!enforceCap()) {
      // Cap exceeded and no PING to drop — reject this entry.
      queue.pop();
      if (alertOnFail && !silentDrop) notifyFailed();
      return {
        sent: false,
        queued: false,
        state: state,
        error: new Error('WebSocket send queue is full (' + QUEUE_CAP + ').')
      };
    }

    if (!silentDrop) notifyReconnecting();

    // CONNECTING / CLOSING: existing transition will fire onopen. We
    // do not start a new reconnect.
    if (state === 'CONNECTING' || state === 'CLOSING') {
      return { sent: false, queued: true, state: state };
    }

    // CLOSED / NULL: trigger reconnect ourselves.
    triggerReconnect();
    return { sent: false, queued: true, state: state };
  }

  function drainQueue() {
    const ws = window.ws;
    if (!ws || ws.readyState !== WebSocket.OPEN) return;

    const now = Date.now();
    pruneExpired(now);

    // Snapshot then clear so retries-during-drain don't double-process.
    const snapshot = queue.slice();
    queue = [];

    let sentCount = 0;
    for (let i = 0; i < snapshot.length; i++) {
      try {
        ws.send(JSON.stringify(snapshot[i].payload));
        sentCount++;
      } catch (err) {
        // The socket transitioned mid-drain. Re-queue the remainder
        // for the next onopen and bail.
        try { console.warn('[safeWsSend] drain send failed mid-batch:', err); } catch (_) {}
        for (let j = i; j < snapshot.length; j++) queue.push(snapshot[j]);
        break;
      }
    }
    if (sentCount > 0) {
      try { console.log('[safeWsSend] drained ' + sentCount + ' queued message(s).'); } catch (_) {}
    }
    return sentCount;
  }

  function _peekQueue() {
    return queue.slice();
  }

  function _resetQueueForTests() {
    queue = [];
  }

  window.safeWsSend = safeWsSend;
  // The server does nothing for a connection until its first message
  // shows a pass (lib/monadic/utils/socket_proof.rb). The pass is asked for
  // over HTTP, where the request carries what lets this page use the
  // server; it is good for one connection. When the server says the
  // connection is proved, ws.onProven runs, as onopen would. From the call
  // of prove until then the page's own handler sees no message: none
  // before the pass is sent, and after it only the server's word.
  //
  // The pass is asked for and the server's word awaited within limits
  // shorter than the server waits for the pass. Without a pass, or without
  // the server's word, the connection is closed and tried again as any
  // lost one, unless the server refused this page (it was opened in a
  // browser before the app was started again): then the page is not let
  // in, and no connection is opened until it is opened from the app again.
  const PASS_LIMIT_MS = 8000;
  const PROVEN_LIMIT_MS = 5000;

  async function askPass(ws) {
    const stop = new AbortController();
    const timer = setTimeout(function () { stop.abort(); }, PASS_LIMIT_MS);
    // A connection that closed needs no pass.
    const closed = function () { stop.abort(); };
    if (typeof ws.addEventListener === 'function') ws.addEventListener('close', closed);
    try {
      const answer = await fetch('/socket/pass', { method: 'POST', cache: 'no-store', signal: stop.signal });
      return { status: answer.status, pass: answer.ok ? (await answer.text()).trim() : null };
    } catch (_) {
      // The server is away: the connection closes and is tried again.
      return { status: 0, pass: null };
    } finally {
      clearTimeout(timer);
      if (typeof ws.removeEventListener === 'function') ws.removeEventListener('close', closed);
    }
  }

  async function prove(ws) {
    const pageHandler = ws.onmessage;
    let sent = false;
    let waiting = null;
    ws.onmessage = function (event) {
      if (!sent) return;
      let proven = false;
      try { proven = JSON.parse(event.data).type === 'proven'; } catch (_) { /* not the server's word */ }
      if (!proven) return;
      clearTimeout(waiting);
      ws.onmessage = pageHandler;
      ws.monadicProven = true;
      if (typeof ws.onProven === 'function') ws.onProven();
    };

    const asked = await askPass(ws);
    // The server's refusal counts whatever became of the connection.
    if (asked.status === 401 || asked.status === 403) notLetIn = true;
    if (ws.readyState !== WebSocket.OPEN) return;
    if (!asked.pass) {
      ws.close();
      return;
    }
    sent = true;
    waiting = setTimeout(function () { if (!ws.monadicProven) ws.close(); }, PROVEN_LIMIT_MS);
    ws.send(JSON.stringify({ message: 'AUTH', pass: asked.pass }));
  }

  // Whether the page can use the connection: open and proved.
  function usable(ws) {
    return !!ws && ws.readyState === WebSocket.OPEN && ws.monadicProven !== false;
  }

  window.MonadicWs = {
    drainQueue: drainQueue,
    prove: prove,
    notLetIn: function () { return notLetIn; },
    usable: usable,
    isIdempotent: function (messageType) { return IDEMPOTENT_MESSAGE_TYPES.has(messageType); },
    _peekQueue: _peekQueue,
    _resetQueueForTests: _resetQueueForTests,
    _config: {
      QUEUE_CAP: QUEUE_CAP,
      QUEUE_TTL_MS: QUEUE_TTL_MS,
      DEDUP_WINDOW_MS: DEDUP_WINDOW_MS
    }
  };
})(window);

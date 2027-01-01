/**
 * ws-tab-id.js
 *
 * Per-browser-tab identifier generation and persistence.
 * Extracted from websocket.js for modularity.
 *
 * Uses sessionStorage so the ID survives reloads of the same tab
 * but differs between tabs (unlike localStorage which would share).
 * Falls back to a time+random seed if sessionStorage/crypto is
 * unavailable. The ID is exported as window.monadicTabId and via
 * the getter window.getMonadicTabId for consumers that need to
 * re-resolve it after sessionStorage changes.
 */
(function() {
  'use strict';

  // What a page that goes leaves for the next one in its tab.
  const HANDED_ON = 'monadicTabHandedOn';
  const OF_TAB = ['monadicTabId', 'monadicState'];

  // Puts back what the page found, until it is known whose it is.
  let putBack = null;
  let own = null; // the ID this page began with

  function lockOf(id) {
    return 'monadic-tab:' + id;
  }

  // A page finds its tab's ID here when it is loaded again, and so does a
  // copied tab, whose ID belongs to the page it was copied from. The one
  // was handed the ID on; without that the page begins as a new tab, and
  // takes the ID back only when no page has it (the browser had ended the
  // page without telling it).
  function settleTab() {
    const untilGone = () => new Promise(() => {});
    const locks = navigator.locks;
    const found = sessionStorage.getItem('monadicTabId');
    const handedOn = sessionStorage.getItem(HANDED_ON) === found;
    sessionStorage.removeItem(HANDED_ON);
    if (!locks) return;
    if (found && !handedOn) {
      const kept = OF_TAB.map((key) => [key, sessionStorage.getItem(key)]);
      OF_TAB.forEach((key) => sessionStorage.removeItem(key));
      putBack = () => kept.forEach(([key, value]) => {
        // The ID comes first: the chat is the server's, also without the state.
        try { if (value !== null) sessionStorage.setItem(key, value); } catch (_) { /* no room */ }
      });
      locks.request(lockOf(found), { ifAvailable: true }, (lock) => {
        const back = putBack;
        putBack = null;
        if (!lock) return undefined;
        // Kept first: a page that cannot keep it stays a new tab.
        sessionStorage.setItem(HANDED_ON, found);
        back();
        window.location.reload();
        return untilGone();
      }).catch(() => { putBack = null; }); // it stays the new tab it is
    }
    own = ensureMonadicTabId();
    locks.request(lockOf(own), untilGone).catch(() => {});
  }

  window.addEventListener('pagehide', function () {
    if (putBack) return putBack(); // the next page finds out
    try { sessionStorage.setItem(HANDED_ON, sessionStorage.getItem('monadicTabId')); } catch (_) { /* nothing is handed on */ }
  });
  window.addEventListener('pageshow', function (event) {
    if (!event.persisted) return;
    // The same page again: it goes on with its own ID.
    try {
      sessionStorage.removeItem(HANDED_ON);
      if (!own || sessionStorage.getItem('monadicTabId') === own) return;
      sessionStorage.removeItem('monadicState');
      sessionStorage.setItem('monadicTabId', own);
    } catch (_) { /* nothing was kept */ }
  });

  function ensureMonadicTabId() {
    try {
      if (typeof sessionStorage !== 'undefined') {
        var tabId = sessionStorage.getItem('monadicTabId');
        if (!tabId) {
          tabId = (typeof crypto !== 'undefined' && crypto.randomUUID) ?
            crypto.randomUUID() :
            'tab-' + Date.now() + '-' + Math.random().toString(36).slice(2);
          sessionStorage.setItem('monadicTabId', tabId);
        }
        window.monadicTabId = tabId;
        return tabId;
      }
    } catch (e) {
      console.warn('[Session] Unable to access sessionStorage for tab ID:', e);
    }
    if (!window.monadicTabId) {
      window.monadicTabId = 'tab-' + Date.now() + '-' + Math.random().toString(36).slice(2);
    }
    return window.monadicTabId;
  }

  // Back-compat export: websocket.js and other modules call this as a
  // function to re-resolve the ID on demand.
  window.getMonadicTabId = ensureMonadicTabId;

  // A tab's chat lives on the tab's own connection; HTTP requests that read
  // it (the export, an app's graph) say which tab they come from.
  window.monadicTabQuery = function () {
    const id = ensureMonadicTabId();
    return id ? '?tab_id=' + encodeURIComponent(id) : '';
  };

  // Eager initialization at bundle load so window.monadicTabId is
  // immediately available to any consumer that reads it synchronously
  // (rather than through window.getMonadicTabId()).
  try { settleTab(); } catch (_) { putBack = null; /* no storage: the ID is this page's only */ }
  ensureMonadicTabId();

  window.WsTabId = {
    ensure: ensureMonadicTabId
  };

  // Support for Jest testing environment (CommonJS)
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = window.WsTabId;
  }
})();

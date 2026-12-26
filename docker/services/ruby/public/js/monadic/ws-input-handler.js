/**
 * ws-input-handler.js
 *
 * Message-box IME tracking and Easy Submit keyboard shortcuts.
 * Extracted from websocket.js for modularity.
 *
 * Registers listeners on window load so the #message element is
 * guaranteed to exist. Handles:
 *   - compositionstart / compositionend to flag IME state on #message
 *   - Right Arrow to activate voice input when Easy Submit is on
 *   - Enter to submit when focus is outside the textarea and IME is idle
 */
(function() {
  'use strict';

  // A checkbox takes neither the arrows nor Enter.
  function isField(target) {
    return Boolean(target && target.closest && target.closest('input:not([type="checkbox"]), textarea, select, [contenteditable]:not([contenteditable="false"])'));
  }

  function init() {
    var message = $id('message');
    if (!message) return;

    message.addEventListener('compositionstart', function() {
      message.dataset.ime = 'true';
    });

    message.addEventListener('compositionend', function() {
      message.dataset.ime = 'false';
    });

    document.addEventListener('keydown', function(event) {
      var easySubmitEl = $id('check-easy-submit');
      var messageEl = $id('message');
      var easySubmitChecked = easySubmitEl && easySubmitEl.checked;
      var messageHasFocus = document.activeElement === messageEl;

      // An open dialog owns the keyboard: Enter and the arrows there belong
      // to its fields and buttons, not to the chat (MonadicDialog marks the
      // page's root while one is open).
      if (document.documentElement.hasAttribute('data-dialog-open')) return;

      // A key typed in another field (a text on the whiteboard, a search), or
      // taken by what it was pressed on (tabs, a chosen shape), is not for
      // the chat.
      if (event.defaultPrevented || (event.target !== messageEl && isField(event.target))) return;

      // Right Arrow — activate voice input while the session is running
      if (easySubmitChecked && !messageHasFocus && event.key === 'ArrowRight') {
        event.preventDefault();
        var voiceEl = $id('voice');
        var mainPanelEl = $id('main-panel');
        if (voiceEl && !voiceEl.disabled && mainPanelEl && mainPanelEl.style.display !== 'none') {
          voiceEl.click();
        }
      }

      // Enter — submit message when focus is not in the textarea
      if (easySubmitChecked && !messageHasFocus && event.key === 'Enter' && message.dataset.ime !== 'true') {
        if (message.value.trim() !== '') {
          event.preventDefault();
          if (typeof window.isForegroundTab === 'function' && !window.isForegroundTab()) {
            // Ignore auto-submit when tab is not in foreground
          } else {
            var sendEl = $id('send');
            if (sendEl) sendEl.click();
          }
        }
      }
    });
  }

  // Initialize after DOM is ready. websocket.js runs after DOMContentLoaded
  // via the bundle, but the load event is late enough that calling init()
  // synchronously inside the IIFE is safe here because $id('message')
  // exists by the time the bundle executes (scripts are at the bottom of
  // index.erb). Use a defensive DOM-ready fallback for safety.
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }

  window.WsInputHandler = {
    init: init
  };

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = window.WsInputHandler;
  }
})();

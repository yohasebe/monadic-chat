/**
 * Alert & Status Message Manager for Monadic Chat
 *
 * Manages UI status messages, error notifications, and error card lifecycle.
 * - setAlert: Display status/error messages with cards for errors
 * - setStats: Update token stats display
 * - clearStatusMessage: Clear the status bar
 * - clearErrorCards: Remove all error cards from discourse
 * - deleteMessage: Delete a message by ID and notify server
 *
 * Dependencies (runtime, via window.*):
 *   createCard, detachEventListeners (cards.js)
 *   ws, mids (websocket.js / cards.js)
 *   getTranslation (utilities.js)
 *   SessionState (session_state.js)
 *
 * Extracted from utilities.js for modularity.
 */
(function() {
'use strict';

/**
 * Display a status message or create an error card.
 * For error type: creates a card with delete button.
 * Every type is told to the status bar (status-bar.js), which decides what
 * it shows: progress (work under way), warning and danger (a notice, kept
 * until closed), offline and stopped (the connection), and the results
 * success, info and secondary.
 * @param {string|Object} text - Message text or object with content property
 * @param {string} alertType - One of the types above, or error
 */
function setAlert(text, alertType) {
  if (text === undefined) text = "";
  if (alertType === undefined) alertType = "success";

  if (alertType === "error") {
    var spinner = $id('monadic-spinner');
    $hide(spinner);

    var msg = text;
    if (text["content"]) {
      msg = text["content"];
    } else if (msg === "") {
      msg = "Something went wrong.";
    }

    // Create error card with system styling
    var errorCard = createCard("system",
      "<span class='text text-warning'><i class='fa-solid fa-bars'></i></span> <span class='fw-bold fs-6 system-color'>System</span>",
      msg);

    var errorCardEl = errorCard[0] || errorCard;
    if (errorCardEl && errorCardEl.classList) {
      errorCardEl.classList.add("error-message-card");
    }

    // Add delete button handler
    var deleteBtn = errorCardEl ? errorCardEl.querySelector(".func-delete") : null;
    if (deleteBtn) {
      deleteBtn.onclick = function(e) {
        e.stopPropagation();
        if (window.MonadicTip) window.MonadicTip.hideAll();

        var card = this.closest(".card");
        var mid = card ? card.getAttribute("id") : null;

        if (card && typeof detachEventListeners === 'function') {
          detachEventListeners(card);
        }
        if (card) card.remove();

        if (mid) {
          mids.delete(mid);
        }

        window.StatusBar.say("<i class='fas fa-circle-check'></i> " + getTranslation('ui.statusBar.errorRemoved', 'Error message removed'), 'success');
        return false;
      };
    }

    var editBtn = errorCardEl ? errorCardEl.querySelector(".func-edit") : null;
    if (editBtn) {
      editBtn.disabled = true;
      editBtn.style.opacity = "0.5";
    }

    var discourse = $id('discourse');
    if (discourse && errorCardEl) discourse.appendChild(errorCardEl);
    window.StatusBar.say("<i class='fa-solid fa-circle-exclamation'></i> " + getTranslation('ui.statusBar.errorInChat', 'An error occurred: see the message in the conversation.'), 'error');
  } else {
    // Translate known status messages
    var displayText = text;

    if (typeof text === 'string') {
      if (text.includes("CALLING FUNCTIONS")) {
        displayText = "<i class='fas fa-cogs'></i> " + getTranslation('ui.messages.spinnerCallingFunctions', 'Calling functions');
      } else if (text.includes("FUNCTION CALLS COMPLETE") || text.includes("FUNCTIONS COMPLETE")) {
        displayText = "<i class='fas fa-check'></i> " + getTranslation('ui.messages.functionsComplete', 'Functions complete');
      } else if (text.includes("SEARCHING WEB")) {
        displayText = "<i class='fas fa-search'></i> " + getTranslation('ui.messages.spinnerSearchingWeb', 'Searching web');
      } else if (text.includes("SEARCHING FILES")) {
        displayText = "<i class='fas fa-file-search'></i> " + getTranslation('ui.messages.spinnerSearchingFiles', 'Searching files');
      } else if (text.includes("GENERATING IMAGE")) {
        displayText = "<i class='fas fa-image'></i> " + getTranslation('ui.messages.spinnerGeneratingImage', 'Generating image');
      } else if (text.includes("CALLING MCP TOOL")) {
        displayText = "<i class='fas fa-plug'></i> " + getTranslation('ui.messages.spinnerCallingMCP', 'Calling MCP tool');
      } else if (text.includes("PROCESSING")) {
        displayText = "<i class='fas fa-spinner'></i> " + getTranslation('ui.messages.spinnerProcessing', 'Processing');
      } else if (text.includes("THINKING")) {
        displayText = "<i class='fas fa-brain'></i> " + getTranslation('ui.messages.spinnerThinking', 'Thinking');
      } else if (/^[A-Z0-9\s.,:;!?'"()_-]+$/.test(text) && /[A-Z]/.test(text) && text.length > 10) {
        // A status written in capitals (CALLING FUNCTIONS) is shown in
        // sentence case; a message in a language without capitals is not.
        displayText = text.charAt(0) + text.slice(1).toLowerCase();
      }
    }

    window.StatusBar.say(displayText, alertType);
  }
}

/**
 * Update the stats message display.
 * @param {string} text - Stats HTML content
 */
function setStats(text) {
  if (text === undefined) text = "";
  var el = $id('stats-message');
  if (el) el.innerHTML = text;
}

/**
 * Clear the status bar's messages and notices.
 */
function clearStatusMessage() {
  window.StatusBar.clear();
}

/**
 * Remove all error cards from the discourse area.
 * Cleans up event listeners.
 */
function clearErrorCards() {
  document.querySelectorAll(".error-message-card").forEach(function(card) {
    var mid = card.getAttribute("id");
    if (typeof detachEventListeners === 'function') {
      detachEventListeners(card);
    }
    if (mid) {
      mids.delete(mid);
    }
    card.remove();
  });
}

// The error handler takes back a failed prompt only after acknowledgement.
function deleteMessage(mid) {
  window.CardDeletion.withdraw(mid);
}

// Export for browser environment
window.setAlert = setAlert;
window.setStats = setStats;
window.clearStatusMessage = clearStatusMessage;
window.clearErrorCards = clearErrorCards;
window.deleteMessage = deleteMessage;

// Support for Jest testing environment (CommonJS)
if (typeof module !== 'undefined' && module.exports) {
  module.exports = {
    setAlert,
    setStats,
    clearStatusMessage,
    clearErrorCards,
    deleteMessage
  };
}
})();

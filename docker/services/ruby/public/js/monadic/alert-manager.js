/**
 * Alert & Status Message Manager for Monadic Chat
 *
 * Manages UI status messages and errors.
 * - setAlert: Tell the status bar a message or an error
 * - setStats: Update token stats display
 * - clearStatusMessage: Clear the status bar
 *
 * Dependencies (runtime, via window.*):
 *   StatusBar (status-bar.js)
 *   getTranslation (utilities.js)
 *
 * Extracted from utilities.js for modularity.
 */
(function() {
'use strict';

/**
 * Display a status message or an error.
 * An error is a notice in the status bar, shown as text: it is given as it
 * is, not escaped. The other types are HTML told to the status bar
 * (status-bar.js), which decides what it shows: progress (work under way),
 * warning and danger (a notice, kept until closed), offline, unreachable
 * and stopped (the connection), and the results success, info and secondary.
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

    // The bar has its own icon; the rest is text, whatever is in it.
    window.StatusBar.fail(String(msg).replace(/<i\s[^<>]*><\/i>/g, '').trim());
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

// Export for browser environment
window.setAlert = setAlert;
window.setStats = setStats;
window.clearStatusMessage = clearStatusMessage;

// Support for Jest testing environment (CommonJS)
if (typeof module !== 'undefined' && module.exports) {
  module.exports = {
    setAlert,
    setStats,
    clearStatusMessage
  };
}
})();

/**
 * WebSocket HTML Message Handler for Monadic Chat
 *
 * Handles "html" WebSocket messages — the final rendered message from the server.
 * Processes assistant, user, and system roles with:
 * - Thinking/reasoning block rendering
 * - moreComing (tool call continuation) logic
 * - Auto Speech TTS triggering
 * - Spinner and UI state management
 *
 * Extracted from websocket.js to reduce the size of connect_websocket().
 */
(function() {
'use strict';

/**
 * Handle "html" WebSocket message.
 * This is the main message rendering handler that creates cards for assistant,
 * user, and system messages. Manages streaming state transitions and Auto Speech.
 * @param {Object} data - Message data with content (role, html, text, mid, lang, etc.)
 */
function handleHtml(data) {
  if (data.stopped) {
    _handleStopped(data);
    return;
  }

  window.responseStarted = false;

  // Reset completion tracking flags at start of new response
  window.setTextResponseCompleted(false);
  window.setTtsPlaybackStarted(false);

  // Reset sequence retry count for new response
  if (window.WsAudioQueue && window.WsAudioQueue.setSequenceRetryCount) {
    window.WsAudioQueue.setSequenceRetryCount(0);
  }

  // Note: We no longer reset callingFunction here as it was premature.
  // The flag will be properly reset in streaming_complete handler with appropriate delays.
  // This prevents "Ready for input" from appearing while function calls are still ongoing.

  // Check if more content is coming (tool calls in progress)
  const moreComing = data["more_coming"] === true;

  // Note: temp-card is now removed AFTER card creation in handleHtmlMessage
  // This ensures streaming content stays visible until the final card replaces it

  // Remove temp-reasoning-card as we're about to show the final HTML
  const tempReasoningCard = $id("temp-reasoning-card");
  if (tempReasoningCard) tempReasoningCard.remove();
  if (typeof window.setReasoningStreamActive === 'function') {
    window.setReasoningStreamActive(false);
  }

  // Always add message to SessionState for persistence, regardless of which handler processes it
  window.SessionState.addMessage(data["content"]);

  // Use the handler if available, otherwise use inline code
  const wsHandlers = window.wsHandlers;
  let handled = false;
  if (wsHandlers && typeof wsHandlers.handleHtmlMessage === 'function') {
    handled = wsHandlers.handleHtmlMessage(data, window.appendCard);
    if (handled) {
      if (data["content"]["role"] === "assistant") _drawReplyRecords(data["content"]);
      // moreComing handling is now done inside handleHtmlMessage
      // so cancel_query visibility is controlled there
      if (!data["more_coming"]) {
        $id('cancel_query').style.setProperty('display', 'none', 'important');
      }
    }
  }

  // Update AI User button state
  if (typeof window.updateAIUserButtonState === 'function') {
    window.updateAIUserButtonState(window.messages);
  }

  if (!handled) {
    // Fallback to inline handling
    // Note: SessionState.addMessage already called above

    // Use MarkdownRenderer when the html field is missing.
    let html;
    if (data["content"]["html"]) {
      html = data["content"]["html"];
    } else if (data["content"]["text"]) {
      // Client-side rendering with MarkdownRenderer
      html = window.MarkdownRenderer ?
        window.MarkdownRenderer.render(data["content"]["text"]) :
        data["content"]["text"];
    } else {
      console.error("Message has neither html nor text field:", data["content"]);
      html = "";
    }

    if (data["content"]["thinking"]) {
      // Use the unified thinking block renderer if available
      if (typeof renderThinkingBlock === 'function') {
        const thinkingTitle = typeof webUIi18n !== 'undefined' ?
          webUIi18n.t('ui.messages.thinkingProcess') : "Thinking Process";
        html = renderThinkingBlock(data["content"]["thinking"], thinkingTitle) + html;
      } else {
        // Fallback to old style if function not available
        html = "<div data-title='Thinking Block' class='toggle'><div class='toggle-open'>" + data["content"]["thinking"] + "</div></div>" + html;
      }
    } else if(data["content"]["reasoning_content"]) {
      // Use the unified thinking block renderer if available
      if (typeof renderThinkingBlock === 'function') {
        const reasoningTitle = typeof webUIi18n !== 'undefined' ?
          webUIi18n.t('ui.messages.reasoningProcess') : "Reasoning Process";
        html = renderThinkingBlock(data["content"]["reasoning_content"], reasoningTitle) + html;
      } else {
        // Fallback to old style if function not available
        html = "<div data-title='Thinking Block' class='toggle'><div class='toggle-open'>" + data["content"]["reasoning_content"] + "</div></div>" + html;
      }
    }

    if (data["content"]["role"] === "assistant") {
      _handleAssistantRole(data, html, moreComing);
    } else if (data["content"]["role"] === "user") {
      _handleUserRole(data);
    } else if (data["content"]["role"] === "system") {
      _handleSystemRole(data);
    } else {
      // Non-assistant messages: show "Ready for input" only if system is not busy
      $id('cancel_query').style.setProperty('display', 'none', 'important');
      if (!isSystemBusy()) {
        const readyText = typeof webUIi18n !== 'undefined' ? webUIi18n.t('ui.messages.readyForInput') : 'Ready for input';
        setAlert(`<i class='fa-solid fa-circle-check'></i> ${readyText}`, "success");
      }
    }

    // Common cleanup for all roles
    const chatEl = $id("chat");
    if (chatEl) chatEl.innerHTML = "";
    if (typeof clearToolStatus === 'function') {
      clearToolStatus();
    }
    const tempCard = $id("temp-card");
    $hide(tempCard);
    const indicator = $id("indicator");
    $hide(indicator);
    const userPanel = $id("user-panel");
    $show(userPanel);

    // Make sure message input is enabled
    const messageInput = $id("message");
    if (messageInput) messageInput.disabled = false;

    const mainPanel = window.mainPanel;
    if (window.autoScroll !== false && mainPanel && typeof isElementInViewport === 'function' && !isElementInViewport(mainPanel)) {
      mainPanel.scrollIntoView(false);
    }

    if (typeof setInputFocus === 'function') {
      setInputFocus();
    }
  }

  if (data["content"]["role"] === "assistant" && !moreComing) _showReplyStart(data["content"]["mid"]);

  _decorateVocabulary(data["content"]);
}

/**
 * Marks the app's tokens in the cards, from the paths a message came with.
 * @param {Object} content - The message
 * @private
 */
function _decorateVocabulary(content) {
  // Vocabulary: decorate ${TOKEN}s (hover = resolved path, click = open in file
  // explorer). Same setTimeout(0) ordering as the privacy walker so it runs
  // after the MarkdownRenderer pass.
  const vocabularyMap = content && content["vocabulary_map"];
  if (vocabularyMap && Object.keys(vocabularyMap).length &&
      window.WsVocabularyHandler &&
      typeof window.WsVocabularyHandler.decorateTokens === 'function') {
    setTimeout(function () {
      const discourseEl = $id('discourse');
      if (discourseEl) {
        window.WsVocabularyHandler.decorateTokens(discourseEl, vocabularyMap);
      }
    }, 0);
  }

  // Refresh the "Available Variables" panel with the per-turn resolved values
  // (e.g. ${MODEL}/${APP}/${LANG} are empty at app-load but resolve now).
  if (vocabularyMap && Object.keys(vocabularyMap).length &&
      window.VocabularyPanel &&
      typeof window.VocabularyPanel.updateValues === 'function') {
    window.VocabularyPanel.updateValues(vocabularyMap);
  }
}

/**
 * What was written of a reply the user stopped, as its card. The page took
 * input again when Cancel was pressed: only the card is added.
 * @param {Object} data - Full message data
 * @private
 */
function _handleStopped(data) {
  const content = data["content"];
  ["temp-card", "temp-reasoning-card"].forEach(id => {
    const el = $id(id);
    if (el) el.remove();
  });
  window.SessionState.addMessage(content);
  window.appendCard("assistant", window.assistantBadge(content), window.MarkdownRenderer.render(content["text"]),
    content["lang"], content["mid"], true, [], data.turn_number);
  _drawReplyRecords(content);
  _decorateVocabulary(content);
  if (typeof window.updateAIUserButtonState === 'function') window.updateAIUserButtonState(window.messages);
}

/**
 * Draws what an assistant message records of the work screen and the
 * Library (images it made, looks, files shown, edit inputs, readings) on
 * its card, whichever handler made the card.
 * @param {Object} content - The message
 * @private
 */
function _drawReplyRecords(content) {
  // What the reply made (an image placed in the chat's folder), as the
  // message records it.
  if (window.Workbench && Array.isArray(content["artifacts"])) {
    window.Workbench.drawRecord(content["mid"], content["artifacts"]);
  }
  // What the reply looked at in the work screen, as the message records it.
  if (window.Workbench && typeof window.Workbench.drawLooks === 'function' && Array.isArray(content["workbench_looks"])) {
    window.Workbench.drawLooks(content["mid"], content["workbench_looks"]);
  }
  // What the reply showed in the work screen, as the message records it.
  if (window.Workbench && typeof window.Workbench.drawShown === 'function' && Array.isArray(content["workbench_shown"])) {
    window.Workbench.drawShown(content["mid"], content["workbench_shown"]);
  }
  // The images of the work screen its image edits sent.
  if (window.Workbench && typeof window.Workbench.drawEdits === 'function' && Array.isArray(content["workbench_edit_inputs"])) {
    window.Workbench.drawEdits(content["mid"], content["workbench_edit_inputs"]);
  }
  // What it read from the Library.
  if (window.Workbench && typeof window.Workbench.drawReadings === 'function' && Array.isArray(content["library_readings"])) {
    window.Workbench.drawReadings(content["mid"], content["library_readings"]);
  }
  // The past chats it read.
  if (window.Workbench && typeof window.Workbench.drawPastChats === 'function' && Array.isArray(content["history_readings"])) {
    window.Workbench.drawPastChats(content["mid"], content["history_readings"]);
  }
  // The evaluator's text a second opinion gave in its turn (the Ask chip of
  // an offer comes in a message of its own).
  if (window.SecondOpinion && content["second_opinion_result"]) {
    window.SecondOpinion.renderResult(content["mid"], content["second_opinion_result"]);
  }
}

/**
 * Handle assistant role within the html message.
 * Manages moreComing (tool continuation) vs final message logic,
 * including Auto Speech TTS triggering.
 * @param {Object} data - Full message data
 * @param {string} html - Rendered HTML content
 * @param {boolean} moreComing - Whether more tool calls are expected
 * @private
 */
function _handleAssistantRole(data, html, moreComing) {
  window.appendCard("assistant", window.assistantBadge(data["content"]), html, data["content"]["lang"], data["content"]["mid"], true, [], data.turn_number);
  _drawReplyRecords(data["content"]);

  if (moreComing) {
    // Keep input disabled and streaming state active
    window.callingFunction = true;
    window.streamingResponse = true;
    window.responseStarted = false; // Reset for next streaming
    if (window.UIState) {
      window.UIState.set('streamingResponse', true);
      window.UIState.set('isStreaming', true);
    }

    // Re-show and reset temp-card for next streaming
    // Reset sequence tracking for new streaming session
    // This is critical - without this, fragments may be skipped as duplicates
    window._lastProcessedSequence = -1;
    window._lastProcessedIndex = -1;

    let tempCardEl = $id("temp-card");
    const discEl = $id("discourse");
    if (!tempCardEl) {
      // Create new temp-card if it doesn't exist
      tempCardEl = document.createElement('div');
      tempCardEl.id = 'temp-card';
      tempCardEl.className = 'card mt-3 streaming-card';
      tempCardEl.innerHTML = `
          <div class="card-header p-2 ps-3 d-flex justify-content-between align-items-center">
            <div class="fs-5 card-title mb-0">
              <span><i class="fas fa-robot" style="color: #DC4C64;"></i></span> <span class="fw-bold fs-6" style="color: #DC4C64;">Assistant</span>
            </div>
          </div>
          <div class="card-body role-assistant">
            <div class="card-text"></div>
          </div>`;
      if (discEl) discEl.appendChild(tempCardEl);
    } else {
      // Reset existing temp-card
      const cardText = tempCardEl.querySelector(".card-text");
      if (cardText) cardText.innerHTML = '';
      if (tempCardEl.parentNode) tempCardEl.parentNode.removeChild(tempCardEl);
      if (discEl) discEl.appendChild(tempCardEl);
    }
    $show(tempCardEl);

    // Show spinner with "Processing tools" message
    const processingToolsText = typeof webUIi18n !== 'undefined' ?
      webUIi18n.t('ui.messages.spinnerProcessingTools') : 'Processing tools';
    const spinnerEl = $id("monadic-spinner");
    if (spinnerEl) {
      const spanEl = spinnerEl.querySelector("span");
      if (spanEl) spanEl.innerHTML = `<i class="fas fa-cogs fa-pulse"></i> ${processingToolsText}`;
      $show(spinnerEl);
    }

    // Keep cancel button visible
    $id('cancel_query').style.setProperty('display', 'flex', 'important');
  } else {
    // Final message - normal completion flow
    _handleFinalAssistantMessage(data);
  }
}

/**
 * Shows a finished reply from its first line: one that is not wholly in the
 * view (the page followed it down as it was written) is scrolled to its top.
 * With auto scroll off, the view stays where it is.
 * @param {string} mid - The message's id
 * @private
 */
function _showReplyStart(mid) {
  const card = mid ? $id(mid) : null;
  const view = $id("main");
  if (!card || !view || window.autoScroll === false) return;
  const [reply, seen] = [card.getBoundingClientRect(), view.getBoundingClientRect()];
  // The bar at the top of the view covers what is under it.
  const top = seen.top + (parseFloat(getComputedStyle(view).scrollPaddingTop) || 0);
  if (reply.top < top || reply.bottom > seen.bottom) card.scrollIntoView({ block: 'start' });
}

/**
 * Handle the final assistant message (no more tool calls coming).
 * Manages spinner, streaming state reset, Auto Speech TTS, and UI restoration.
 * @param {Object} data - Full message data
 * @private
 */
function _handleFinalAssistantMessage(data) {
  // Show message input and hide spinner
  const msgEl = $id("message");
  if (msgEl) {
    $show(msgEl);
    msgEl.value = ""; // Clear the message after successful response
    msgEl.disabled = false;
  }
  // Re-enable all input controls
  ["send", "clear", "voice", "select-role"].forEach(function(id) {
    const el = $id(id);
    if (el) el.disabled = false;
  });

  // Reset streaming flag as response is done
  window.streamingResponse = false;
  if (window.UIState) {
    window.UIState.set('streamingResponse', false);
    window.UIState.set('isStreaming', false);
  }

  // Clear any pending spinner check interval
  if (window.spinnerCheckInterval) {
    clearInterval(window.spinnerCheckInterval);
    window.spinnerCheckInterval = null;
  }

  // Hide spinner unless we're calling functions or streaming
  // Note: We check callingFunction and streamingResponse directly here,
  // not isSystemBusy(), to avoid circular dependency with spinner visibility
  if (!window.callingFunction && !window.streamingResponse) {
    // Mark text response as completed
    window.setTextResponseCompleted(true);
    // Check if we can hide spinner (depends on Auto Speech mode)
    if (typeof checkAndHideSpinner === 'function') {
      checkAndHideSpinner();
    }
  }

  // If this is the first assistant message (from initiate_from_assistant), show user panel
  const finalUserPanel = $id("user-panel");
  const finalTempCard = $id("temp-card");
  if (finalUserPanel && finalUserPanel.style.display === 'none' && finalTempCard && finalTempCard.style.display !== 'none') {
    $show(finalUserPanel);
    if (typeof setInputFocus === 'function') {
      setInputFocus();
    }
  }

  $id('cancel_query').style.setProperty('display', 'none', 'important');

  // For assistant messages, don't show "Ready to start" immediately
  // Wait for streaming to complete
  const receivedText = typeof webUIi18n !== 'undefined' ?
    webUIi18n.t('ui.messages.responseReceived') : 'Response received';
  setAlert(`<i class='fa-solid fa-circle-check'></i> ${receivedText}`, "success");

  // Handle auto_speech for TTS auto-playback
  _handleAutoSpeech(data);
}

/**
 * Handle Auto Speech TTS logic after assistant message is received.
 * Manages foreground/background tab detection, suppression state,
 * and server-side TTS triggering.
 * @param {Object} data - Full message data (used for mid-based dedup)
 * @private
 */
function _handleAutoSpeech(data) {
  // Support both boolean and string values for backward compatibility
  const autoSpeechEnabled = window.params && (window.params["auto_speech"] === true || window.params["auto_speech"] === "true");
  const suppressionActive = typeof isAutoSpeechSuppressed === 'function' && isAutoSpeechSuppressed();
  const inForeground = typeof window.isForegroundTab === 'function' ? window.isForegroundTab() : !(typeof document !== 'undefined' && document.hidden);

  if (!inForeground) {
    if (typeof setAutoSpeechSuppressed === 'function') {
      setAutoSpeechSuppressed(true, { reason: 'background_tab', log: false });
    }
    window.autoSpeechActive = false;
    window.autoPlayAudio = false;
  } else if (suppressionActive) {
    window.autoSpeechActive = false;
    window.autoPlayAudio = false;
    if (typeof window.setTtsPlaybackStarted === 'function') {
      window.setTtsPlaybackStarted(true);
    }
    if (typeof checkAndHideSpinner === 'function') {
      checkAndHideSpinner();
    } else if (typeof resetAutoSpeechSpinner === 'function') {
      resetAutoSpeechSpinner();
    }
    if (typeof window.autoTTSSpinnerTimeout !== 'undefined' && window.autoTTSSpinnerTimeout) {
      clearTimeout(window.autoTTSSpinnerTimeout);
      window.autoTTSSpinnerTimeout = null;
    }
  } else if (window.autoSpeechActive || autoSpeechEnabled) {
    // Message ID check: prevent duplicate TTS for the same message (e.g., on sleep/wake reconnection)
    const currentMid = data["content"]["mid"];
    if (currentMid && window.WsAudioQueue && currentMid === window.WsAudioQueue.getLastAutoTtsMessageId()) {
      console.debug('[Auto TTS] Skipped - already played for message:', currentMid);
      // Mark TTS as "completed" (skipped) so spinner hides properly
      window.autoSpeechActive = false;
      window.autoPlayAudio = false;
      if (typeof window.setTtsPlaybackStarted === 'function') {
        window.setTtsPlaybackStarted(true);
      }
      // Hide spinner since we're skipping TTS
      if (typeof checkAndHideSpinner === 'function') {
        checkAndHideSpinner();
      }
    } else {
      // Record message ID before triggering TTS
      if (currentMid && window.WsAudioQueue && window.WsAudioQueue.setLastAutoTtsMessageId) {
        window.WsAudioQueue.setLastAutoTtsMessageId(currentMid);
      }

      // For Auto TTS, the SERVER automatically triggers TTS after streaming completes.
      // We do NOT click the Play button here to avoid duplicate audio.
      // The server will send audio messages which the client will receive and play.
      //
      // We just need to:
      // 1. Highlight the Stop button for visual feedback
      // 2. Set a timeout to hide spinner if audio doesn't arrive
      setTimeout(() => {
        const discourseCards = document.querySelectorAll("#discourse div.card");
        const lastCard = discourseCards.length > 0 ? discourseCards[discourseCards.length - 1] : null;
        if (lastCard) {
          // Early highlight for Auto TTS: provides immediate visual feedback
          const cardId = lastCard.id;
          if (cardId && typeof window.highlightStopButton === 'function') {
            window.highlightStopButton(cardId);
          }
        }

        // Set timeout to force hide spinner if audio doesn't start playing
        if (typeof scheduleAutoTtsSpinnerTimeout === 'function') {
          scheduleAutoTtsSpinnerTimeout();
        }

        // Note: window.autoSpeechActive will be reset when audio starts playing
        // See audio.play() promise handler where spinner is hidden
      }, 100);
    }
  }
}

/**
 * Handle user role within the html message (import/past messages rendering).
 * @param {Object} data - Full message data
 * @private
 */
function _handleUserRole(data) {
  if (window.CardNotice) window.CardNotice.clear();
  let content_text = data["content"]["text"].trim().replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/\n/g, "<br>").replace(/\s/g, " ");
  let images;
  if (data["content"]["images"] !== undefined) {
    images = data["content"]["images"];
  }
  // Use the appendCard helper function
  window.appendCard("user", "<span class='text-secondary'><i class='fas fa-face-smile'></i></span> <span class='fw-bold fs-6 user-color'>User</span>", "<p>" + content_text + "</p>", data["content"]["lang"], data["content"]["mid"], true, images, data.turn_number);
  if (window.SpokenCard && data["content"]["spoken"]) {
    window.SpokenCard.draw($id(data["content"]["mid"]), data["content"]["spoken"]);
    if (window.LiveConversation) window.LiveConversation.onUserSpoken(data["content"]["spoken"]);
  }
  const userMsgEl = $id("message");
  if (userMsgEl) {
    $show(userMsgEl);
    userMsgEl.disabled = false;
  }

  _resetStreamingAndShowReady();
}

/**
 * Handle system role within the html message.
 * @param {Object} data - Full message data
 * @private
 */
function _handleSystemRole(data) {
  // Use the appendCard helper function
  window.appendCard("system", "<span class='text-secondary'><i class='fas fa-bars'></i></span> <span class='fw-bold fs-6 system-color'>System</span>", data["content"]["html"], data["content"]["lang"], data["content"]["mid"], true);
  const sysMsgEl = $id("message");
  if (sysMsgEl) {
    $show(sysMsgEl);
    sysMsgEl.disabled = false;
  }

  _resetStreamingAndShowReady();
}

/**
 * Common streaming state reset and "Ready for input" display.
 * Used by user and system role handlers.
 * @private
 */
function _resetStreamingAndShowReady() {
  // Reset streaming flag as response is done
  window.streamingResponse = false;
  if (window.UIState) {
    window.UIState.set('streamingResponse', false);
    window.UIState.set('isStreaming', false);
  }

  // Clear any pending spinner check interval
  if (window.spinnerCheckInterval) {
    clearInterval(window.spinnerCheckInterval);
    window.spinnerCheckInterval = null;
  }

  // Hide spinner unless we're calling functions or streaming
  if (!window.callingFunction && !window.streamingResponse) {
    window.setTextResponseCompleted(true);
    if (typeof checkAndHideSpinner === 'function') {
      checkAndHideSpinner();
    }
  }
  $id('cancel_query').style.setProperty('display', 'none', 'important');
  // Only show "Ready for input" if system is not busy
  if (!isSystemBusy()) {
    const readyText = typeof webUIi18n !== 'undefined' ?
      webUIi18n.t('ui.messages.readyForInput') : 'Ready for input';
    setAlert(`<i class='fa-solid fa-circle-check'></i> ${readyText}`, "success");
  }
}

// Export for browser environment
window.WsHtmlHandler = {
  handleHtml
};

// Support for Jest testing environment (CommonJS)
if (typeof module !== 'undefined' && module.exports) {
  module.exports = window.WsHtmlHandler;
}
})();

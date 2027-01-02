/**
 * WebSocket Message Renderer for Monadic Chat
 *
 * Handles rendering of completed messages to the DOM:
 * - past_messages: Restore and render chat history from server
 * - edit_success: Apply edited message content with renderers
 * - display_sample: Render sample messages with formatting
 *
 * Extracted from websocket.js to reduce the size of connect_websocket().
 */
(function() {
'use strict';

/**
 * Handle "past_messages" WebSocket message.
 * Restores chat history by rendering each message as a card.
 * Syncs with SessionState and updates UI indicators.
 * @param {Object} data - Message data with content array of message objects
 */
function handlePastMessages(data) {
  const serverMessages = Array.isArray(data["content"]) ? data["content"] : [];
  // The conversation is replaced: edits waiting for an answer have nothing
  // left to put back.
  window.pendingEdits = {};
  if (window.debugWebSocket) console.log(`[Session] Rendering past_messages (count=${serverMessages.length})`);

  if (data["from_import"]) {
    if (typeof setAutoSpeechSuppressed === 'function') {
      setAutoSpeechSuppressed(true, { reason: 'past_messages import' });
    }
    window.isProcessingImport = true;
    window.skipAssistantInitiation = true;
  }

  if (typeof window !== 'undefined') {
    window.isRestoringSession = false;
    window.messagesAwaited = false;
  }

  const shouldSyncSessionState =
    window.SessionState &&
    typeof window.SessionState.clearMessages === "function" &&
    typeof window.SessionState.addMessage === "function";

  if (shouldSyncSessionState) {
    window.SessionState.clearMessages();
  }

  if (typeof mids !== "undefined" && typeof mids.clear === "function") {
    mids.clear();
  }

  var discourseEl = $id("discourse");
  if (discourseEl) discourseEl.innerHTML = '';

  var appsEl = $id("apps");
  var currentApp = appsEl ? appsEl.value : null;
  if (currentApp && window.SessionState && typeof window.SessionState.setCurrentApp === "function") {
    window.SessionState.setCurrentApp(currentApp);
  }

  var modelEl = $id("model");
  var currentModel = modelEl ? modelEl.value : null;
  if (currentApp && currentModel && window.SessionState) {
    window.SessionState.app.model = { app: currentApp, name: currentModel };
  }

  // The behavior the session's last message was sent with
  const behavior = window.sessionBehavior;
  if (behavior && behavior.app === currentApp && serverMessages.length > 0 && typeof window.fillBehaviors === "function") {
    const app = (window.apps || {})[currentApp] || {};
    window.fillBehaviors(app.behaviors, behavior.name, app.behavior);
  }
  window.sessionBehavior = null;

  const numbers = data.turn_numbers || [];
  serverMessages.forEach((msg, index) => {
    if (!msg || typeof msg !== "object") {
      return;
    }

    if (!msg.mid) {
      msg.mid = `restored-${Date.now()}-${index}`;
    }

    if (shouldSyncSessionState) {
      window.SessionState.addMessage({ ...msg });
    }

    if (index === 0 && msg.role === "system") {
      // Skip rendering system message at index 0
      if (typeof mids !== "undefined" && typeof mids.add === "function") {
        mids.add(msg.mid);
      }
      return;
    }

    switch (msg.role) {
      case "user": {
        let text = (msg.text || "").trim();
        if (text.startsWith("{") && text.endsWith("}")) {
          try {
            const json = JSON.parse(text);
            text = json.message || text;
          } catch (err) {
            console.warn('[Session] Failed to parse user message JSON', err);
          }
        }
        const safeHtml = text
          .replace(/</g, "&lt;")
          .replace(/>/g, "&gt;")
          .replace(/\n/g, "<br>")
          .replace(/\s/g, " ");
        const images = Array.isArray(msg.images) ? msg.images : [];
        const userCard = createCard(
          "user",
          "<span class='text-secondary'><i class='fas fa-face-smile'></i></span> <span class='fw-bold fs-6 user-color'>User</span>",
          `<p>${safeHtml}</p>`,
          msg.lang,
          msg.mid,
          msg.active,
          images,
          false,  // monadic parameter
          numbers[index]
        );
        window.markCardEdited(userCard, msg);
        if (window.SpokenCard) window.SpokenCard.draw(userCard, msg.spoken);
        if (userCard && typeof window.addAttachmentsToCard === 'function') {
          window.addAttachmentsToCard(userCard, msg.attachments);
        }
        if (discourseEl && userCard) {
          discourseEl.appendChild(userCard);
        }
        // What a reply that ended without its message looked at in the
        // work screen, as the user's message records it.
        if (window.Workbench && typeof window.Workbench.drawLooks === 'function' && Array.isArray(msg.workbench_looks)) {
          window.Workbench.drawLooks(msg.mid, msg.workbench_looks);
        }
        if (window.Workbench && typeof window.Workbench.drawPicture === 'function') {
          window.Workbench.drawPicture(msg.mid, msg.workbench_pictures || msg.workbench_picture);
        }
        if (window.Workbench && typeof window.Workbench.drawEdits === 'function') {
          window.Workbench.drawEdits(msg.mid, msg.workbench_edit_inputs);
        }
        if (window.Workbench && typeof window.Workbench.drawReadings === 'function') {
          window.Workbench.drawReadings(msg.mid, msg.library_readings);
        }
        if (window.Workbench && typeof window.Workbench.drawPastChats === 'function') {
          window.Workbench.drawPastChats(msg.mid, msg.history_readings);
        }
        if (window.Workbench && typeof window.Workbench.drawSelection === 'function') {
          window.Workbench.drawSelection(msg.mid, msg.workbench_selection);
        }
        break;
      }
      case "assistant": {
        // assistantBadge(content) renders the same base badge as the literal
        // default below, PLUS any markers the canon carries (interrupted,
        // tools_used) — without it, LOAD silently dropped Live Conversation
        // badges even though the flags persist in the canon.
        const badge =
          msg.badge ||
          (typeof window.assistantBadge === 'function'
            ? window.assistantBadge(msg)
            : "<span class='text-secondary'><i class='fas fa-robot'></i></span> <span class='fw-bold fs-6 assistant-color'>Assistant</span>");
        const assistantCard = createCard(
          "assistant",
          badge,
          renderMessage(msg),
          msg.lang,
          msg.mid,
          msg.active,
          Array.isArray(msg.images) ? msg.images : [],
          false,  // monadic parameter
          numbers[index]
        );
        window.markCardEdited(assistantCard, msg);
        if (discourseEl && assistantCard) {
          discourseEl.appendChild(assistantCard[0] || assistantCard);
        }
        // What the reply made, as the message records it (a message
        // without a record clears what was drawn for its id).
        if (window.Workbench) {
          window.Workbench.drawRecord(msg.mid, Array.isArray(msg.artifacts) ? msg.artifacts : []);
          if (typeof window.Workbench.drawLooks === 'function') {
            window.Workbench.drawLooks(msg.mid, Array.isArray(msg.workbench_looks) ? msg.workbench_looks : []);
          }
          if (typeof window.Workbench.drawShown === 'function') {
            window.Workbench.drawShown(msg.mid, Array.isArray(msg.workbench_shown) ? msg.workbench_shown : []);
          }
          if (typeof window.Workbench.drawEdits === 'function') {
            window.Workbench.drawEdits(msg.mid, Array.isArray(msg.workbench_edit_inputs) ? msg.workbench_edit_inputs : []);
          }
          if (typeof window.Workbench.drawReadings === 'function') {
            window.Workbench.drawReadings(msg.mid, Array.isArray(msg.library_readings) ? msg.library_readings : []);
          }
          if (typeof window.Workbench.drawPastChats === 'function') {
            window.Workbench.drawPastChats(msg.mid, msg.history_readings);
          }
        }
        // The second opinion offered on it (no Ask button) and the
        // evaluator's text given in its turn.
        if (window.SecondOpinion) window.SecondOpinion.renderMessage(msg);
        // The button the AI offered to press on it, as text (no chip).
        if (window.BrowserPress) window.BrowserPress.renderMessage(msg);
        // A tool's offer that waited for the user's agreement on it, as
        // text (no button).
        if (window.ToolOffer) window.ToolOffer.renderMessage(msg);
        if (window.MarkdownRenderer) {
          window.MarkdownRenderer.applyRenderers(assistantCard[0] || assistantCard);
        }
        // Position-aware tool badges (LC fold/merge canon carries
        // tools_used entries with `at` = paragraph index). Inserted AFTER
        // applyRenderers so post-processing cannot wipe them.
        if (typeof window.insertInlineToolBadge === 'function') {
          window.insertInlineToolBadge(assistantCard[0] || assistantCard, msg.tools_used);
        }
        break;
      }
      case "info": {
        const infoCard = createCard(
          "info",
          "<span class='text-secondary'><i class='fas fa-info-circle'></i></span> <span class='fw-bold fs-6 text-info'>Info</span>",
          renderMessage(msg),
          msg.lang,
          msg.mid,
          msg.active
        );
        if (discourseEl && infoCard) {
          discourseEl.appendChild(infoCard[0] || infoCard);
        }
        if (window.MarkdownRenderer) {
          window.MarkdownRenderer.applyRenderers(infoCard[0] || infoCard);
        }
        break;
      }
      case "system": {
        const systemCard = createCard(
          "system",
          "<span class='text-secondary'><i class='fas fa-bars'></i></span> <span class='fw-bold fs-6 text-success'>System</span>",
          renderMessage(msg),
          msg.lang,
          msg.mid,
          msg.active
        );
        window.markCardEdited(systemCard, msg);
        if (discourseEl && systemCard) {
          discourseEl.appendChild(systemCard[0] || systemCard);
        }
        if (window.MarkdownRenderer) {
          window.MarkdownRenderer.applyRenderers(systemCard[0] || systemCard);
        }
        break;
      }
      default:
        break;
    }

    if (typeof mids !== "undefined" && typeof mids.add === "function") {
      mids.add(msg.mid);
    }
  });

  if (!shouldSyncSessionState && Array.isArray(window.messages)) {
    window.messages = [...serverMessages];
  }

  setStats(formatInfo(serverMessages), "info");

  const hasConversation = serverMessages.some((m) => m.role !== "system");
  // A chat taken in (an import, a chat from the history) replaces the one
  // shown: the column goes back to its settings, to be continued from there.
  // The errors of the chat before are not this one's.
  // One shown again keeps the error that says why.
  const again = Boolean(data["again"]);
  if (data["from_import"] && !again && window.StatusBar) window.StatusBar.clearErrors();
  if (data["from_import"] && !again && typeof window.enterSettingsMode === 'function') window.enterSettingsMode();
  if (typeof window.setStartButtonMode === 'function') window.setStartButtonMode(hasConversation);

  const connectedText =
    typeof webUIi18n !== "undefined" && webUIi18n.initialized
      ? webUIi18n.t("ui.messages.connected")
      : "Connected";
  if (!again) setAlert(`<i class='fa-solid fa-circle-check'></i> ${connectedText}`, "success");
  if (data["again"] === "chat_of_another_app") setAlert(getTranslation("ui.messages.chatOfAnotherApp", "The page showed another app than this chat's, so nothing was sent. The chat is shown again; send it once more."), "error");

  // A reply the lost connection cut off is told once, when the conversation
  // is drawn again after reconnecting.
  if (window._replyInterrupted) {
    window._replyInterrupted = false;
    const interruptedText =
      typeof webUIi18n !== "undefined" && webUIi18n.initialized
        ? webUIi18n.t("ui.messages.replyInterrupted")
        : "The connection was lost before the reply was complete. Send the message again.";
    setAlert(interruptedText, "error");
  }

  if (typeof window.updateAIUserButtonState === 'function') {
    window.updateAIUserButtonState(serverMessages);
  }

  if (window.SessionState && typeof window.SessionState.clearResetFlags === "function") {
    window.SessionState.clearResetFlags();
  }
  // Clear isProcessingImport flag after import completes
  if (window.isProcessingImport) {
    window.isProcessingImport = false;
  }
  // Clear skipAssistantInitiation for non-import cases
  if (window.skipAssistantInitiation && !data["from_import"]) {
    window.skipAssistantInitiation = false;
  }
  if (data["from_import"] && typeof window.endAwaitedChat === "function") window.endAwaitedChat(false);
  // After loading past messages, set initialLoadComplete to true
  window.initialLoadComplete = true;
}

/**
 * Handle "edit_success" WebSocket message.
 * Updates the card content with edited HTML and re-applies renderers.
 * @param {Object} data - Message data with mid, html, content, images
 */
function handleEditSuccess(data) {
  // The server took the edit: nothing is to be put back.
  const taken = window.pendingEdits && window.pendingEdits[data.mid];
  if (taken) delete window.pendingEdits[data.mid];

  // Handle successful message edit
  setAlert(`<i class='fa-solid fa-circle-check'></i> ${data.content}`, "success");

  // Get the message card by mid
  var cardEl = $id(data.mid);
  if (!cardEl) {
    return;
  }

  // A text saved as it was keeps what was made from it.
  const kept = (window.messages || []).find((m) => m.mid === data.mid);
  const changed = Boolean(data.edited_at) && !(kept && kept.edited_at === data.edited_at);

  window.changeKeptMessages((list) => {
    const edited = list.find((m) => m.mid === data.mid);
    if (!edited) return;
    if (taken && typeof taken.newText === "string") edited.text = taken.newText;
    if (data.edited_at) edited.edited_at = data.edited_at;
    // What was drawn from the earlier text.
    if (changed) ["html", "content", "original_text", "thinking", "second_opinion", "second_opinion_result", "spoken"].forEach((key) => delete edited[key]);
  });
  if (changed) {
    cardEl.querySelectorAll(".second-opinion-bar, .second-opinion-result").forEach((part) => part.remove());
    // An offer made on the earlier text is withdrawn (the server has done so).
    if (window.SecondOpinion) window.SecondOpinion.closeChips();
    // What was typed is not what was said.
    if (window.SpokenCard) window.SpokenCard.draw(cardEl, null);
  }
  window.markCardEdited(cardEl, data);

  var cardTextEl = cardEl.querySelector(".card-text");
  if (!cardTextEl) return;

  // Update the HTML content
  if (data.html) {
    // Update the card with the HTML from server.
    // Server-rendered HTML bypasses the client MarkdownRenderer, so it is
    // sanitized here (DOMPurify; fails closed when unavailable).
    cardTextEl.innerHTML = typeof window.sanitizeModelHtml === 'function'
      ? window.sanitizeModelHtml(data.html)
      : window.escapeHtml(data.html);

    // Apply renderers to the updated content
    if (window.MarkdownRenderer) {
      window.MarkdownRenderer.applyRenderers(cardTextEl);
    }

    // Check if we have preserved images from before editing
    var preservedImages = cardTextEl._preservedImages || null;

    // Add images if they exist
    if (data.images && Array.isArray(data.images) && data.images.length > 0) {
      // Group mask images with their original images
      const imageMap = new Map();
      const maskImages = [];

      // First pass - identify all mask images and base images
      data.images.forEach(image => {
        if (image.is_mask || (image.title && image.title.startsWith("mask__"))) {
          // Store mask images separately with reference to their base image
          maskImages.push(image);
        } else {
          // Store base images in a map with their title as key
          imageMap.set(image.title, image);
        }
      });

      // Second pass - create HTML for each base image, with its mask if available
      let image_data = "";

      // Process regular images first
      imageMap.forEach((image, title) => {
        // Check if this image has a mask
        const maskImage = maskImages.find(mask =>
          mask.mask_for === title ||
          (mask.title && mask.title.includes(title.replace(/\.[^.]+$/, "")))
        );

        if (maskImage) {
          // This image has a mask - render as overlay
          image_data += `
            <div class="mask-overlay-container mb-3">
              <img class='base-image' alt='${window.escapeHtml(image.title)}' src='${image.data}' />
              <img class='mask-overlay' alt='${window.escapeHtml(maskImage.title)}' src='${maskImage.display_data || maskImage.data}' style="opacity: 0.6;" />
              <div class="mask-overlay-label">MASK</div>
            </div>
          `;
        } else if (image.type === 'application/pdf') {
          // PDF file
          image_data += `
            <div class="pdf-preview mb-3">
              <i class="fas fa-file-pdf text-danger"></i>
              <span class="ms-2">${window.escapeHtml(image.title)}</span>
            </div>
          `;
        } else {
          // Regular image without mask
          image_data += `
            <img class='base64-image mb-3' src='${image.data}' alt='${window.escapeHtml(image.title)}' style='max-width: 100%; height: auto;' />
          `;
        }
      });

      // Finally, add any mask images that don't have a matching base image
      maskImages.forEach(mask => {
        if (!imageMap.has(mask.mask_for)) {
          image_data += `
            <img class='base64-image mb-3' src='${mask.display_data || mask.data}' alt='${window.escapeHtml(mask.title)}' style='max-width: 100%; height: auto;' />
          `;
        }
      });

      cardTextEl.insertAdjacentHTML('beforeend', image_data);
    } else if (preservedImages && preservedImages.length > 0) {
      // If no images from server but we have preserved images, restore them
      cardTextEl.insertAdjacentHTML('beforeend', preservedImages);
    }

    // Clean up the preserved images data
    delete cardTextEl._preservedImages;

    // Update the messages array with the new images
    const messages = window.messages || [];
    const messageIndex = messages.findIndex((m) => m.mid === data.mid);
    if (messageIndex !== -1 && data.images) {
      messages[messageIndex].images = data.images;
    }

    // Apply all the required processing for assistant messages
    // Use toBool helper for defensive boolean evaluation
    const toBool = window.toBool || ((value) => {
      if (typeof value === 'boolean') return value;
      if (typeof value === 'string') return value === 'true';
      return !!value;
    });

    const p = window.params || {};

    if (toBool(p["toggle"])) {
      applyToggle(cardEl);
    }

    // Diagrams are drawn for every app (render-registry.js).
    if (window.Renderers) {
      window.Renderers.apply(cardEl);
    }

    if (typeof applyDrawIO === 'function') {
      applyDrawIO(cardEl);
    }


    if (toBool(p["abc"])) {
      applyAbc(cardEl);
    }

    formatSourceCode(cardEl);
    cleanupListCodeBlocks(cardEl);

    setCopyCodeButton(cardEl);
  }
}

/**
 * Handle "display_sample" WebSocket message.
 * Renders a sample message as a card with formatting.
 * @param {Object} data - Message data with content {mid, role, text, badge}
 */
function handleDisplaySample(data) {
  // Immediately display the sample message
  const content = data.content;
  // A user sample may be attached files with no text.
  const attachments = content && content.role === "user" && Array.isArray(content.attachments) ? content.attachments : [];
  if (!content || !content.mid || !content.role || !content.badge || typeof content.text !== "string" ||
      (!content.text && attachments.length === 0)) {
    if (content) console.error("Invalid display_sample message format:", data);
    return;
  }

  // First check if this message already exists
  if ($id(content.mid)) {
    return;
  }

  // Render text client-side using MarkdownRenderer.
  let renderedHtml;
  if (content.role === "user") {
    // User messages: simple HTML escaping and line breaks
    renderedHtml = "<p>" + content.text.replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/\n/g, "<br>").replace(/\s/g, " ") + "</p>";
  } else {
    // Assistant and system messages: use MarkdownRenderer
    renderedHtml = window.MarkdownRenderer ? window.MarkdownRenderer.render(content.text) : content.text;
  }

  // Create appropriate element based on role
  const cardElement = createCard(
    content.role,
    content.badge,
    renderedHtml,
    "en", // Default language
    content.mid,
    true, [], false, data.turn_number
  );

  if (attachments.length && typeof window.addAttachmentsToCard === 'function') {
    window.addAttachmentsToCard(cardElement[0] || cardElement, attachments);
  }

  // Append to discourse
  var discourseEl = $id("discourse");
  if (discourseEl && cardElement) {
    discourseEl.appendChild(cardElement[0] || cardElement);
  }
  // applyRenderers is called within MarkdownRenderer.render(), so no need to call again
  // But for safety, call it anyway in case render() wasn't used
  if (window.MarkdownRenderer && content.role !== "assistant" && content.role !== "system") {
    window.MarkdownRenderer.applyRenderers(cardElement[0] || cardElement);
  }

  // Add message to messages array to ensure edit functionality works correctly
  if (content.text || attachments.length) {
    const messageObj = {
      "role": content.role,
      "text": content.text,
      "mid": content.mid
    };
    if (attachments.length) messageObj.attachments = attachments;

    // Add to messages array - this ensures last message detection works correctly
    window.SessionState.addMessage(messageObj);
  }

  // Apply appropriate styling based on current settings
  // Get the last card in discourse
  var lastCard = discourseEl ? discourseEl.querySelector("div.card:last-child") : null;

  // Use toBool helper for defensive boolean evaluation
  const toBool = window.toBool || ((value) => {
    if (typeof value === 'boolean') return value;
    if (typeof value === 'string') return value === 'true';
    return !!value;
  });

  const p = window.params || {};

  if (toBool(p["toggle"])) {
    applyToggle(lastCard);
  }

  // Diagrams are drawn for every app (render-registry.js).
  if (window.Renderers) {
    window.Renderers.apply(lastCard);
  }

  if (typeof applyDrawIO === 'function') {
    applyDrawIO(lastCard);
  }


  if (toBool(p["abc"])) {
    applyAbc(lastCard);
  }

  formatSourceCode(lastCard);
  cleanupListCodeBlocks(lastCard);

  setCopyCodeButton(lastCard);

  // Scroll to bottom
  if (window.autoScroll && window.chatBottom && !isElementInViewport(window.chatBottom)) {
    window.chatBottom.scrollIntoView(false);
  }
}

// Export for browser environment
window.WsMessageRenderer = {
  handlePastMessages,
  handleEditSuccess,
  handleDisplaySample
};

// Support for Jest testing environment (CommonJS)
if (typeof module !== 'undefined' && module.exports) {
  module.exports = window.WsMessageRenderer;
}
})();

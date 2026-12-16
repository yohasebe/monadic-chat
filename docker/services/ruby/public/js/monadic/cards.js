// Use a Set for faster searching
const mids = new Set();

// escapeHtml and createCard have been extracted to card-renderer.js

// Function to attach all event listeners - uses event delegation on the card element
function attachEventListeners(card) {
  // First ensure we remove any existing listeners to prevent duplicates
  detachEventListeners(card);

  // We use a single click listener on the card for delegation
  function cardClickHandler(event) {
    // --- func-delete ---
    const deleteBtn = event.target.closest(".func-delete");
    if (deleteBtn && card.contains(deleteBtn)) {
      event.stopPropagation();

      const parentCard = deleteBtn.closest(".card");
      const mid = parentCard ? parentCard.id : null;

      if (!mid) return;

      if (parentCard.classList.contains("error-message-card")) {
        detachEventListeners(parentCard);
        parentCard.remove();
        mids.delete(mid);
      } else {
        window.CardDeletion.open(mid);
      }
      return;
    }

    // --- func-play ---
    const playBtn = event.target.closest(".func-play");
    if (playBtn && card.contains(playBtn)) {
      const currentCard = playBtn.closest('.card');

      // Tooltip cleanup
      if (window.MonadicTip) window.MonadicTip.hideAll();

      if (window.WordTable && window.WordTable.holdSpeech()) return;

      // Stop any current TTS playback
      if (typeof ttsStop === 'function') {
        ttsStop();
      }

      // Show TTS-specific spinner
      const spinner = $id("monadic-spinner");
      if (spinner) {
        const spanEl = spinner.querySelector("span");
        if (spanEl) spanEl.innerHTML = '<i class="fas fa-headphones fa-pulse"></i> Processing audio';
        $show(spinner);
      }

      const content = currentCard ? currentCard.querySelector(".card-text") : null;
      let text = '';
      try {
        text = content ? (window.ShortPaths ? window.ShortPaths.textOf(content) : content.textContent) : '';

        // Clone to process
        if (content) {
          const contentClone = content.cloneNode(true);
          contentClone.querySelectorAll("style, script").forEach(el => el.remove());
          // Paths shown by their file name are read with their whole path.
          if (window.ShortPaths) window.ShortPaths.restore(contentClone);

          const hrElement = contentClone.querySelector("hr");
          if (hrElement) {
            // Remove everything after hr
            let sibling = hrElement.nextElementSibling;
            while (sibling) {
              const next = sibling.nextElementSibling;
              sibling.remove();
              sibling = next;
            }
            hrElement.remove();
          }

          text = contentClone.textContent || "";
        }
      } catch (e) {
        console.error("Error extracting text for TTS:", e);
        text = content ? (window.ShortPaths ? window.ShortPaths.textOf(content) : content.textContent) : '';
      }

      text = removeCode(text);
      text = removeMarkdown(text);
      text = removeEmojis(text);

      const mid = currentCard ? currentCard.id : '';

      if (mid && typeof highlightStopButton === 'function') {
        highlightStopButton(mid);
      }

      const ttsProviderEl = $id("tts-provider");
      const ttsProvider = ttsProviderEl ? ttsProviderEl.value : '';
      let ttsVoice;

      const ttsFamily = window.TtsProvider.providerOf(ttsProvider);

      if (ttsFamily === "elevenlabs") {
        const el = $id("elevenlabs-tts-voice");
        ttsVoice = el ? el.value : '';
      } else if (ttsFamily === "webspeech") {
        const el = $id("webspeech-voice");
        ttsVoice = el ? el.value : '';
      } else if (ttsFamily === "gemini" && ttsProvider !== "gemini") {
        const el = $id("gemini-tts-voice");
        ttsVoice = el ? el.value : '';
      } else {
        const el = $id("tts-voice");
        ttsVoice = el ? el.value : '';
      }

      const ttsSpeedEl = $id("tts-speed");
      const ttsSpeed = ttsSpeedEl ? ttsSpeedEl.value : '';

      const elevenlabsEl = $id("elevenlabs-tts-voice");
      const geminiEl = $id("gemini-tts-voice");
      const mistralEl = $id("mistral-tts-voice");
      const grokEl = $id("grok-tts-voice");
      const convLangEl = $id("conversation-language");

      const ttsMessage = {
        message: "PLAY_TTS",
        text: text,
        tts_provider: ttsProvider,
        tts_voice: ttsVoice,
        elevenlabs_tts_voice: elevenlabsEl ? elevenlabsEl.value : '',
        gemini_tts_voice: geminiEl ? geminiEl.value : '',
        mistral_tts_voice: mistralEl ? mistralEl.value : '',
        grok_tts_voice: grokEl ? grokEl.value : '',
        tts_speed: ttsSpeed,
        conversation_language: convLangEl ? convLangEl.value : "auto",
        mid: mid
      };

      setTimeout(() => {
        // PLAY_TTS is non-idempotent (replay would re-synthesize the
        // audio at the provider). safeWsSend defaults non-listed types
        // to non-idempotent → fails fast with the "Connection lost"
        // alert when ws is not OPEN, which matches user intent: a
        // failed play button should be visible, not silently queued.
        window.safeWsSend(ttsMessage);
      }, 50);
      return;
    }

    // --- func-stop ---
    const stopBtn = event.target.closest(".func-stop");
    if (stopBtn && card.contains(stopBtn)) {
      if (window.MonadicTip) window.MonadicTip.hideAll();

      if (typeof window.setTextResponseCompleted === 'function') {
        window.setTextResponseCompleted(true);
      }
      if (typeof window.setTtsPlaybackStarted === 'function') {
        window.setTtsPlaybackStarted(true);
      }
      const spinner = $id("monadic-spinner");
      if (spinner) {
        $hide(spinner);
        const spanEl = spinner.querySelector("span");
        if (spanEl) spanEl.innerHTML = '<i class="fas fa-comment fa-pulse"></i> Starting';
      }

      ttsStop();

      if (typeof removeStopButtonHighlight === 'function') {
        removeStopButtonHighlight();
      }

      // STOP_TTS is the canonical "background side-effect cancel". If
      // the WS is down, the upstream stream isn't running anyway, so
      // silentDrop avoids alerting the user about something that
      // already isn't happening. Replaces the prior manual null-guard.
      window.safeWsSend({ message: "STOP_TTS" }, { silentDrop: true });

      if (typeof window.responseStarted !== 'undefined') {
        window.responseStarted = false;
      }
      if (typeof setAlert === 'function' && typeof window.isSystemBusy === 'function' && !window.isSystemBusy()) {
        const readyToStartText = getTranslation('ui.messages.readyToStart', 'Ready to start');
        setAlert(`<i class='fa-solid fa-circle-check'></i> ${readyToStartText}`, "success");
      }
      return;
    }

    // --- func-desk: the work screen as this turn left it ---
    const deskBtn = event.target.closest(".func-desk");
    if (deskBtn && card.contains(deskBtn)) {
      event.stopPropagation();
      if (window.Workbench && typeof window.Workbench.showTurn === 'function') {
        window.Workbench.showTurn(card.id, card.dataset.turn || null);
      }
      return;
    }

    // --- func-copy ---
    const copyBtn = event.target.closest(".func-copy");
    if (copyBtn && card.contains(copyBtn)) {
      (async function() {
        if (window.MonadicTip) window.MonadicTip.hideAll();

        const mid = card.id;
        const messageIndex = messages.findIndex((m) => m.mid === mid);
        let text = "";

        if (messageIndex !== -1) {
          const message = messages[messageIndex];
          if (message.text) {
            text = message.text;
          } else if (message.content) {
            text = message.content;
          }
        }

        if (!text) {
          const content = card.querySelector(".card-text");
          if (content) {
            const contentClone = content.cloneNode(true);
            contentClone.querySelectorAll("style, script").forEach(el => el.remove());
            if (window.ShortPaths) window.ShortPaths.restore(contentClone);
            text = contentClone.textContent;
          }
        }

        try {
          const textarea = document.createElement('textarea');
          textarea.value = text;
          textarea.style.position = 'fixed';
          textarea.style.opacity = 0;
          document.body.appendChild(textarea);
          textarea.select();

          const success = document.execCommand('copy');
          document.body.removeChild(textarea);

          if (!success) {
            throw new Error('execCommand copy failed');
          }

          const icon = copyBtn.querySelector("i");
          if (icon) {
            icon.classList.remove("fa-copy");
            icon.classList.add("fa-check", "icon-success");
            setTimeout(() => {
              icon.classList.remove("fa-check", "icon-success");
              icon.classList.add("fa-copy");
            }, 1000);
          }
        } catch (err) {
          console.error("Failed to copy text: ", err);

          try {
            if (window.electronAPI && typeof window.electronAPI.writeClipboard === 'function') {
              window.electronAPI.writeClipboard(text);
            } else if (navigator.clipboard && navigator.clipboard.writeText) {
              await navigator.clipboard.writeText(text);
            } else {
              throw new Error('No clipboard API available');
            }

            const icon = copyBtn.querySelector("i");
            if (icon) {
              icon.classList.remove("fa-copy");
              icon.classList.add("fa-check", "icon-success");
              setTimeout(() => {
                icon.classList.remove("fa-check", "icon-success");
                icon.classList.add("fa-copy");
              }, 1000);
            }
          } catch (fallbackErr) {
            console.error("All clipboard methods failed: ", fallbackErr);

            const icon = copyBtn.querySelector("i");
            if (icon) {
              icon.classList.remove("fa-copy");
              icon.classList.add("fa-xmark", "icon-success");
              setTimeout(() => {
                icon.classList.remove("fa-xmark", "icon-success");
                icon.classList.add("fa-copy");
              }, 1000);
            }
          }
        }
      })();
      return;
    }

    // --- func-edit ---
    const editBtn = event.target.closest(".func-edit");
    if (editBtn && card.contains(editBtn)) {
      if (window.MonadicTip) window.MonadicTip.hideAll();

      const mid = card.id;

      // One edit of a message at a time: the server's answer names only the
      // message, so a second one would take the first one's way back.
      if (window.pendingEdits && window.pendingEdits[mid]) {
        const fallback = 'The previous edit of this message is still being saved. Edit it again when it has been saved.';
        setAlert(typeof getTranslation === 'function' ? getTranslation('ui.messages.editStillSaving', fallback) : fallback, 'warning');
        return;
      }

      const messageIndex = messages.findIndex((m) => m.mid === mid);
      const currentMessage = messages[messageIndex];

      // Check if any message is currently being edited and handle it first
      const existingEditArea = document.querySelector(".inline-edit-textarea");
      if (existingEditArea) {
        const activeEditCard = existingEditArea.closest(".card-text");

        const cancelBtn2 = activeEditCard ? activeEditCard.querySelector(".cancel-edit") : null;
        if (cancelBtn2) {
          cancelBtn2.click();
        } else if (activeEditCard) {
          const editButton2 = activeEditCard.closest(".card") ? activeEditCard.closest(".card").querySelector(".func-edit") : null;
          cancelEditMode(activeEditCard, editButton2);
        }
      }

      if (!currentMessage || !currentMessage.text) {
        alert("The current message can't be edited");
        return;
      }

      const text = currentMessage.text;

      // Check if this is the last message
      const isLastMessage = messageIndex === messages.length - 1;
      const lastCard = document.querySelector("#discourse .card:last-child");
      const isLastDisplayedCard = lastCard === card;

      // Move-to-input flow is only for revising the user's own last prompt.
      // Assistant/system edits always use inline Save/Cancel — routing them
      // through the send pipeline starts a spinner that never clears (sample-*
      // roles bypass the API call).
      if ((isLastMessage || isLastDisplayedCard) && currentMessage.role === "user") {
        window.CardDeletion.open(mid, function() {
          const messageInput = $id("message");
          if (messageInput) {
            messageInput.value = text;
            messageInput.focus();
          }
          const selectRole = $id("select-role");
          if (selectRole) selectRole.value = "user";
          if (Array.isArray(currentMessage.images) && window.Workbench && window.Workbench.putDataFiles) {
            window.Workbench.putDataFiles(currentMessage.images.filter((image) =>
              !(image.is_mask || (image.title && image.title.startsWith("mask__")))));
          }
        });
        return;
      }

      // Create an inline editing textarea
      const cardTextEl = card.querySelector(".card-text");
      const editArea = document.createElement('textarea');
      editArea.className = 'form-control inline-edit-textarea';
      editArea.value = text;
      editArea.textContent = text;

      // Style the textarea
      Object.assign(editArea.style, {
        width: '100%',
        minHeight: '100px',
        marginBottom: '10px',
        whiteSpace: 'pre-wrap',
        fontFamily: 'inherit',
        fontSize: '1em',
        color: '#333',
        lineHeight: '1.8',
        padding: '0.375rem 0.75rem',
        border: '1px solid #ced4da',
        borderRadius: '0.25rem',
        overflowY: 'auto'
      });

      // Store original content
      const originalContent = cardTextEl.innerHTML;
      cardTextEl._originalContent = originalContent;

      // Replace the rendered Markdown blocks with the textarea. Strip every
      // top-level text-rendering element so multi-paragraph / list / header
      // / table responses do not leave leftover HTML below the textarea.
      // Non-text elements (images, audio players, etc.) are preserved so
      // edits keep their visual context.
      const renderedSelector = ':scope > p, :scope > ul, :scope > ol, :scope > h1, :scope > h2, :scope > h3, :scope > h4, :scope > h5, :scope > h6, :scope > blockquote, :scope > pre, :scope > hr, :scope > table, :scope > div.markdown-block';
      const renderedBlocks = cardTextEl.querySelectorAll(renderedSelector);
      if (renderedBlocks.length > 0) {
        renderedBlocks[0].replaceWith(editArea);
        for (let i = 1; i < renderedBlocks.length; i++) {
          renderedBlocks[i].remove();
        }
      } else {
        cardTextEl.prepend(editArea);
      }

      // Update the global edit session tracker
      activeEditSession = {
        cardText: cardTextEl,
        editButton: editBtn,
        mid: mid,
        messageIndex: messageIndex
      };

      // Create save and cancel buttons
      const buttonRow = document.createElement('div');
      buttonRow.className = 'd-flex justify-content-end';
      buttonRow.innerHTML = `
        <button class="btn btn-sm btn-secondary me-2 cancel-edit">
          <i class="fas fa-times"></i> Cancel
        </button>
        <button class="btn btn-sm btn-primary save-edit">
          <i class="fas fa-check"></i> Save
        </button>
      `;

      cardTextEl.appendChild(buttonRow);

      editArea.focus();

      // Auto-resize the textarea
      const autoResize = function(textarea) {
        textarea.style.height = 'auto';
        textarea.style.height = (textarea.scrollHeight) + 'px';
      };

      editArea.addEventListener('input', function() {
        autoResize(this);
      });

      // Trigger initial resize
      autoResize(editArea);

      // Handle cancel button
      const cancelEditBtn = cardTextEl.querySelector('.cancel-edit');
      if (cancelEditBtn) {
        cancelEditBtn.addEventListener('click', function(e) {
          e.stopPropagation();
          cancelEditMode(cardTextEl, editBtn);
        });
      }

      // Handle save button
      const saveEditBtn = cardTextEl.querySelector('.save-edit');
      if (saveEditBtn) {
        saveEditBtn.addEventListener('click', function(e) {
          e.stopPropagation();

          const newText = editArea.value;

          // Kept until the server takes the edit, so a refused edit puts the
          // card and the message back as they were.
          window.pendingEdits = window.pendingEdits || {};
          window.pendingEdits[mid] = { html: cardTextEl._originalContent, text: currentMessage.text };

          // Update message in the messages array
          currentMessage.text = newText;

          // For user messages, we can update the display directly
          if (currentMessage.role === "user") {
            const displayText = newText.replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/\n/g, "<br>");

            // Preserve existing images/PDFs
            const existingImages = cardTextEl.querySelectorAll('.pdf-preview, .base64-image, .image-container, .mask-overlay-container');
            const detachedImages = Array.from(existingImages).map(el => { el.remove(); return el; });

            cardTextEl.innerHTML = "<p>" + displayText + "</p>";

            detachedImages.forEach(el => cardTextEl.appendChild(el));

            const editIcon = editBtn.querySelector("i");
            if (editIcon) {
              editIcon.classList.remove("fa-check", "icon-success");
              editIcon.classList.add("fa-pen-to-square");
            }
          } else if (currentMessage.role === "assistant") {
            const displayText = newText.replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/\n/g, "<br>");

            const existingImages = cardTextEl.querySelectorAll('.pdf-preview, .base64-image, .image-container, .mask-overlay-container');
            const detachedImages = Array.from(existingImages).map(el => { el.remove(); return el; });

            cardTextEl.innerHTML = "<p>" + displayText + "</p>";

            detachedImages.forEach(el => cardTextEl.appendChild(el));
          } else if (currentMessage.role === "system") {
            const displayText = newText.replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/\n/g, "<br>");

            const existingImages = cardTextEl.querySelectorAll('.pdf-preview, .base64-image, .image-container, .mask-overlay-container');
            const detachedImages = Array.from(existingImages).map(el => { el.remove(); return el; });

            cardTextEl.innerHTML = displayText;

            detachedImages.forEach(el => cardTextEl.appendChild(el));

            const editIcon = editBtn.querySelector("i");
            if (editIcon) {
              editIcon.classList.remove("fa-check", "icon-success");
              editIcon.classList.add("fa-pen-to-square");
            }
          }

          // Clean up
          delete cardTextEl._originalContent;

          cleanupCardTextListeners(cardTextEl);

          const editMessage = {
            "message": "EDIT",
            "mid": mid,
            "content": newText,
            "role": currentMessage.role
          };

          if (currentMessage.images && Array.isArray(currentMessage.images) && currentMessage.images.length > 0) {
            editMessage.images = [...currentMessage.images];
          }

          window.safeWsSend(editMessage);

          const editIcon = editBtn.querySelector("i");
          if (editIcon) {
            editIcon.classList.remove("fa-check", "icon-success");
            editIcon.classList.add("fa-pen-to-square");
          }
        });
      }

      // Change the icon to indicate edit mode
      const editIcon = editBtn.querySelector("i");
      if (editIcon) {
        editIcon.classList.remove("fa-pen-to-square");
        editIcon.classList.add("fa-check", "icon-success");
      }
      return;
    }
  }

  card.addEventListener("click", cardClickHandler);
  card._cardClickHandler = cardClickHandler;

  // Tooltip handlers via mouseenter/mouseleave delegation
  function tooltipEnterHandler(event) {
    const target = event.target.closest(".func-play, .func-stop, .func-copy, .func-delete, .func-edit, .func-desk, .status, .card-turn-badge");
    if (target && card.contains(target)) {
      const tip = window.MonadicTip && window.MonadicTip.get(target);
      if (tip) tip.show('hover');
      const icon = target.querySelector("i");
      if (icon) icon.classList.add("icon-active");
    }
  }

  function tooltipLeaveHandler(event) {
    const target = event.target.closest(".func-play, .func-stop, .func-copy, .func-delete, .func-edit, .func-desk, .status, .card-turn-badge");
    if (target && card.contains(target)) {
      const tip = window.MonadicTip && window.MonadicTip.get(target);
      if (tip) tip.hide();

      if (event.type === "mouseleave") {
        const icon = target.querySelector("i");
        if (icon) icon.classList.remove("icon-active");
      }

      // For iOS devices
      const isIOS = /iPad|iPhone|iPod/.test(navigator.userAgent) ||
                    (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);

      if (isIOS && (event.type === "click" || event.type === "touchend")) {
        const isPlayButton = target.classList.contains("func-play");
        const isStopButton = target.classList.contains("func-stop");

        if (isPlayButton || isStopButton) {
          const icon = target.querySelector("i");
          setTimeout(() => {
            if (icon) icon.classList.remove("icon-active");
          }, 500);
        }
      }
    }
  }

  card.addEventListener("mouseenter", tooltipEnterHandler, true);
  card.addEventListener("mouseleave", tooltipLeaveHandler, true);
  card.addEventListener("touchend", tooltipLeaveHandler, true);
  card._tooltipEnterHandler = tooltipEnterHandler;
  card._tooltipLeaveHandler = tooltipLeaveHandler;
}

  // No duplicate click handler for .func-delete needed

/**
 * Update turn numbers after removing a whole turn.
 * @param {number} deletedTurn - The turn number that was deleted (1-indexed)
 */
function updateCardTurnNumbers(deletedTurn) {
  if (!deletedTurn || deletedTurn < 1) return;

  const turnLabelText = typeof webUIi18n !== "undefined"
    ? webUIi18n.t("ui.messages.contextTurnLabel")
    : "Turn";

  // Find all cards with turn badges that have turn > deletedTurn
  document.querySelectorAll('#discourse .card[data-turn]').forEach(function(cardEl) {
    const currentTurn = parseInt(cardEl.getAttribute('data-turn'), 10);

    if (currentTurn > deletedTurn) {
      const newTurn = currentTurn - 1;
      cardEl.setAttribute('data-turn', newTurn);

      const badge = cardEl.querySelector('.card-turn-badge');
      if (badge) {
        badge.setAttribute('data-turn', newTurn);
        const tip = window.MonadicTip && window.MonadicTip.get(badge);
        if (tip) tip.setText(`${turnLabelText} ${newTurn}`);
        else badge.setAttribute('title', `${turnLabelText} ${newTurn}`);
        badge.textContent = `T${newTurn}`;
      }
    }
  });
}

/**
 * Get the turn number of an assistant card by its mid
 * @param {string} mid - The message ID
 * @returns {number|null} The turn number or null if not found
 */
function getCardTurnNumber(mid) {
  const cardEl = $id(mid);
  if (!cardEl) return null;

  const turn = cardEl.getAttribute('data-turn');
  return turn ? parseInt(turn, 10) : null;
}

// Expose these functions globally so they can be called from other scripts
// Note: createCard and escapeHtml are now exported from card-renderer.js
window.attachEventListeners = attachEventListeners;
window.detachEventListeners = detachEventListeners;
window.cancelEditMode = cancelEditMode;
window.cleanupCardTextListeners = cleanupCardTextListeners;
window.updateCardTurnNumbers = updateCardTurnNumbers;
window.getCardTurnNumber = getCardTurnNumber;
// The server chooses the scopes and the cards in each scope.
window.CardDeletion = (function() {
  let pending = null;
  let confirmation = null;
  let waitingPrompt = null;
  let sequence = 0;

  function notice(reason) {
    if (reason === "busy") {
      setAlert(getTranslation("ui.deleteBusy", "Wait for the reply to finish or end Live Conversation."), "warning");
    } else {
      setAlert(getTranslation("ui.deleteFailed", "Could not confirm deletion. Check the conversation and try again."), "warning");
    }
  }

  function cancel(disconnected = false) {
    if (pending) clearTimeout(pending.timer);
    const dialog = $id("deleteConfirmation");
    if (dialog && dialog.open) window.MonadicDialog.of(dialog).close("cancel");
    if (disconnected && (pending || confirmation)) notice();
    waitingPrompt = pending = confirmation = null;
  }

  function send(payload, onDone) {
    payload.request = String(++sequence);
    pending = { payload, onDone, timer: setTimeout(() => cancel(true), 15000) };
    const result = window.safeWsSend(payload, { silentDrop: true, allowReconnect: false });
    if (!result || !result.sent) cancel(true);
  }

  function open(mid, onDone) {
    if (pending) return;
    send({ message: "DELETE_PLAN", mid }, onDone);
  }

  // Only a pending plan can be abandoned. An apply already sent must
  // still reconcile the cards with its acknowledgement.
  function cancelWithdrawal() {
    waitingPrompt = null;
    if (pending && pending.withdrawal && pending.payload.message === "DELETE_PLAN") cancel();
  }

  function withdraw(mid) {
    waitingPrompt = mid;
    withdrawWhenReady();
  }

  function withdrawWhenReady() {
    if (!waitingPrompt || pending || confirmation) return;
    const mid = waitingPrompt;
    waitingPrompt = null;
    if (!messages.some((m) => m.mid === mid && m.role === "user")) return;
    open(mid, () => {});
    if (pending) pending.withdrawal = true;
  }

  function apply(option, keepDrawn) {
    const { mid, plan, onDone } = confirmation;
    confirmation = null;
    send({ message: "DELETE_APPLY", mid, plan, scope: option.scope, keep_drawn: keepDrawn }, onDone);
  }

  function installationNotice(mid) {
    const text = getTranslation("ui.installMayRemain", "Packages the AI tried to install may still be in the environment.");
    const card = Array.from(document.querySelectorAll("#discourse .error-message-card")).find((el) => el.dataset.failedMid === mid);
    const body = card && card.querySelector(".error-message");
    if (!body) return setAlert(text, "warning");
    const note = document.createElement("div");
    note.textContent = text;
    body.appendChild(note);
  }

  function show(data, onDone) {
    const { mid, options } = data;
    const card = $id(mid);
    if (!card || !options.length) return notice();
    confirmation = { mid, plan: data.plan, onDone };
    // Moving the last prompt to the input and removing a failed send
    // can only remove that one message.
    if (onDone) {
      const single = options.find((o) => o.scope === "message");
      if (!single) {
        confirmation = null;
        return notice();
      }
      if (single.installed) {
        confirmation.onDone = () => {
          onDone();
          installationNotice(mid);
        };
      }
      apply(single, false);
      return;
    }

    const dialog = $id("deleteConfirmation");
    const radios = dialog.querySelectorAll('input[name="deleteScope"]');
    const restricted = options.length === 1 && options[0].scope === "below";
    const label = dialog.querySelector('label[for="deleteScopeBelow"]');
    label.textContent = restricted ? getTranslation("ui.deleteFromTurn", "This turn and all following turns")
      : getTranslation("ui.deleteScopeBelow", "This message and all after it");
    radios.forEach((radio) => {
      radio.disabled = !options.some((o) => o.scope === radio.value);
      radio.checked = radio.value === options[0].scope;
      $toggle(radio.parentElement, !radio.disabled);
    });
    const box = $id("deleteTakeBackDrawn");
    box.checked = true;
    function chosen() {
      const checked = dialog.querySelector('input[name="deleteScope"]:checked');
      return checked && options.find((o) => o.scope === checked.value);
    }
    function describe() {
      const option = chosen();
      const first = $id(option.from);
      const body = first && first.querySelector(".card-body");
      const text = body ? body.textContent.trim() : "";
      $id("messageToDelete").textContent = text.length > 100 ? text.slice(0, 100) + "…" : text;
      $id("deleteCount").textContent = getTranslation("ui.deleteCount", "Messages to delete") + " (" + option.count + ")";
      $toggle($id("deleteRestricted"), restricted);
      $toggle($id("deleteAttempt"), option.installed && !restricted);
      $toggle($id("deleteRemains"), option.installed);
      $toggle($id("deleteDrawnChoice"), option.drawn);
    }
    $id("deleteScope").onchange = describe;
    describe();
    $id("deleteConfirmButton").onclick = function() {
      const option = chosen();
      if (!confirmation || !option || pending) return;
      apply(option, option.drawn && !box.checked);
      window.MonadicDialog.of(dialog).close("done");
    };
    window.MonadicDialog.of(dialog).open(card.querySelector(".func-delete"));
    dialog.onclose = () => {
      if (!dialog.open) confirmation = null;
      withdrawWhenReady();
    };
  }

  function remove(ids) {
    const gone = new Set(ids);
    const turns = new Set();
    if (activeEditSession && gone.has(activeEditSession.mid)) {
      cancelEditMode(activeEditSession.cardText, activeEditSession.editButton);
      activeEditSession = null;
    }
    for (const mid of gone) {
      const card = $id(mid);
      if (card) {
        turns.add(getCardTurnNumber(mid));
        detachEventListeners(card);
        card.remove();
      }
      mids.delete(mid);
    }
    const list = messages;
    let write = 0;
    for (const message of list) {
      if (!gone.has(message.mid)) list[write++] = message;
    }
    list.length = write;
    // A suffix has no later turns to renumber.
    if (turns.size === 1) {
      const [turn] = turns;
      if (turn && !document.querySelector('#discourse .card[data-turn="' + turn + '"]')) updateCardTurnNumbers(turn);
    }
  }

  function receive(data) {
    if (!pending || data.request !== pending.payload.request || data.mid !== pending.payload.mid) return;
    const { payload, onDone, timer } = pending;
    clearTimeout(timer);
    pending = null;
    try {
      complete(data, payload, onDone);
    } finally {
      withdrawWhenReady();
    }
  }

  function complete(data, payload, onDone) {
    if (!data.ok) {
      if (data.reason === "changed" && payload.message === "DELETE_APPLY" && !onDone) return open(data.mid);
      return notice(data.reason);
    }
    if (data.type === "delete_plan") return show(data, onDone);
    remove(data.mids);
    if (onDone) onDone();
  }

  return { open, receive, cancel, notice, withdraw, cancelWithdrawal };
})();

// Global variable to track active edit state
let activeEditSession = null;

// Helper function to cancel edit mode for a card
function cancelEditMode(cardTextEl, editButton) {
  if (cardTextEl) {
    try {
      // Restore original content if available
      const storedContent = cardTextEl._originalContent;
      if (storedContent) {
        cardTextEl.innerHTML = storedContent;
      } else {
        // _originalContent is normally set by the edit-mode entry
        // path; the only way it can be missing is if the card was
        // rebuilt between edit-start and cancel (e.g., a streaming
        // update overwrote the DOM). The previous code attempted a
        // server-side REFRESH here, but no `when "REFRESH"` case
        // exists in websocket.rb and the message would fall through
        // to handle_ws_streaming, which calls
        // `session[:parameters].merge!(obj)` and pushes the literal
        // string "REFRESH" into session[:messages] as a user turn —
        // visibly polluting the conversation. Logging-and-leaving
        // is strictly safer; the user can reload if the cell really
        // is stale.
        try {
          console.warn('[cancelEditMode] _originalContent unavailable; leaving cell content unchanged.');
        } catch (_) { /* console may be absent in some test envs */ }
      }

      // Clean up data attribute
      delete cardTextEl._originalContent;

      // Reset edit button icon if provided
      if (editButton) {
        const icon = editButton.querySelector("i");
        if (icon) {
          icon.classList.remove("fa-check", "fa-spinner", "fa-spin", "icon-active");
          icon.classList.add("fa-pen-to-square");
        }
      }

      // Clean up any edit-specific event listeners
      cleanupCardTextListeners(cardTextEl);

      // Clear the global edit session reference
      if (activeEditSession &&
          activeEditSession.cardText &&
          activeEditSession.cardText === cardTextEl) {
        activeEditSession = null;
      }
    } catch (err) {
      console.error("Error during edit mode cancellation:", err);
      try {
        cardTextEl.querySelectorAll('.inline-edit-textarea, .cancel-edit, .save-edit').forEach(el => el.remove());
        if (editButton) {
          const icon = editButton.querySelector("i");
          if (icon) {
            icon.classList.remove("fa-check", "fa-spinner", "fa-spin", "icon-active");
            icon.classList.add("fa-pen-to-square");
          }
        }
      } catch (e) {
        console.error("Failed to reset UI after error:", e);
      }

      activeEditSession = null;
    }
  }
}

// Helper function to clean up edit-specific event listeners
function cleanupCardTextListeners(cardTextEl) {
  if (cardTextEl) {
    // Remove the buttons and textarea elements (their event listeners are GC'd)
    cardTextEl.querySelectorAll('.cancel-edit, .save-edit').forEach(function(el) {
      // Clone and replace to remove all event listeners
      const clone = el.cloneNode(true);
      if (el.parentNode) el.parentNode.replaceChild(clone, el);
    });

    cardTextEl.querySelectorAll('.inline-edit-textarea').forEach(function(el) {
      const clone = el.cloneNode(true);
      if (el.parentNode) el.parentNode.replaceChild(clone, el);
    });
  }
}

// Function to remove all event listeners - helps prevent memory leaks
function detachEventListeners(card) {
  if (card) {
    // Remove the click handler
    if (card._cardClickHandler) {
      card.removeEventListener("click", card._cardClickHandler);
      delete card._cardClickHandler;
    }

    // Remove tooltip handlers
    if (card._tooltipEnterHandler) {
      card.removeEventListener("mouseenter", card._tooltipEnterHandler, true);
      delete card._tooltipEnterHandler;
    }
    if (card._tooltipLeaveHandler) {
      card.removeEventListener("mouseleave", card._tooltipLeaveHandler, true);
      card.removeEventListener("touchend", card._tooltipLeaveHandler, true);
      delete card._tooltipLeaveHandler;
    }

    // Clean up card text edit button events
    const cardTextEl = card.querySelector(".card-text");
    if (cardTextEl) {
      cleanupCardTextListeners(cardTextEl);
      delete cardTextEl._originalContent;
    }

    // Remove any lingering tooltip effects
    try {
      if (window.MonadicTip) window.MonadicTip.disposeWithin(card);
    } catch (e) {
      /* nothing more to let go */
    }
  }
}

// Support for Jest testing environment (CommonJS)
if (typeof module !== 'undefined' && module.exports) {
  module.exports = {
    attachEventListeners,
    detachEventListeners,
    cancelEditMode,
    cleanupCardTextListeners,
    updateCardTurnNumbers,
    getCardTurnNumber
  };
}

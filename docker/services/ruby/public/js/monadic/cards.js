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

      window.CardDeletion.open(mid);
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
      if (window.BackgroundReply && window.BackgroundReply.stopSpeech) window.BackgroundReply.stopSpeech();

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
        setAlert(typeof getTranslation === 'function' ? getTranslation('ui.messages.editStillSaving', fallback) : fallback, 'info');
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
          window.CardDeletion.putIntoInput({ text, images: currentMessage.images });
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

      if (currentMessage.role === "assistant" && window.WorkbenchTerminal && window.WorkbenchTerminal.ranIn(mid)) {
        const note = document.createElement('p');
        note.className = 'inline-edit-note text-muted';
        note.textContent = getTranslation('ui.editDropsRuns', 'Changing the text also removes what this reply ran in the Terminal.');
        cardTextEl.appendChild(note);
      }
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
          if (!newText.trim()) {
            editArea.focus();
            return;
          }

          // Kept until the server takes the edit, so a refused edit puts the
          // card and the message back as they were.
          window.pendingEdits = window.pendingEdits || {};
          window.pendingEdits[mid] = { html: cardTextEl._originalContent, text: currentMessage.text, newText };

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

// The server groups the surviving messages again, including orphan replies.
function updateCardTurnNumbers(numbers) {
  if (!numbers) return;
  const label = typeof webUIi18n !== "undefined" ? webUIi18n.t("ui.messages.contextTurnLabel") : "Turn";
  document.querySelectorAll('#discourse .card[data-turn]').forEach((card) => {
    const number = numbers[card.id];
    if (!Number.isInteger(number) || card.dataset.turn === String(number)) return;
    card.dataset.turn = number;
    const badge = card.querySelector('.card-turn-badge');
    if (!badge) return;
    badge.dataset.turn = number;
    badge.textContent = `T${number}`;
    const tip = window.MonadicTip && window.MonadicTip.get(badge);
    if (tip) tip.setText(`${label} ${number}`);
    else badge.title = `${label} ${number}`;
  });
  if (window.Workbench && window.Workbench.updateTurnNumber) window.Workbench.updateTurnNumber(numbers);
}

// Keep longer notices beside the composer without changing its focus.
window.CardNotice = (function() {
  function clear() {
    const box = $id("card-notice");
    if (!box) return;
    box.hidden = true;
    box.querySelector('[role="status"]').textContent = "";
  }

  function show(text) {
    const box = $id("card-notice");
    if (!box) return;
    box.querySelector("button").onclick = clear;
    box.hidden = false;
    box.querySelector('[role="status"]').textContent = text;
  }

  return { show, clear };
})();

// Changes every list of the chat's messages the page keeps (the one shown,
// the one a hidden tab reads, and what a reload starts from).
window.changeKeptMessages = function(change) {
  const state = window.SessionState;
  const lists = [messages, state && state.conversation && state.conversation.messages, window.__cachedMessages];
  new Set(lists.filter(Array.isArray)).forEach(change);
  if (state && typeof state.save === "function") state.save();
};

// Expose these functions globally so they can be called from other scripts
// Note: createCard and escapeHtml are now exported from card-renderer.js
window.attachEventListeners = attachEventListeners;
window.detachEventListeners = detachEventListeners;
window.cancelEditMode = cancelEditMode;
window.cleanupCardTextListeners = cleanupCardTextListeners;
window.updateCardTurnNumbers = updateCardTurnNumbers;
// The server chooses the scopes and the cards in each scope.
window.CardDeletion = (function() {
  let pending = null;
  let confirmation = null;
  let waitingPrompt = null;
  let sequence = 0;
  // A request to remove something that was sent and whose answer did not
  // come in time, until the chat is given anew.
  let unsure = null;

  function notice(reason) {
    if (reason === "busy") {
      setAlert(getTranslation("ui.deleteBusy", "Wait for the reply to finish or end Live Conversation."), "info");
    } else {
      setAlert(getTranslation("ui.deleteFailed", "Could not confirm deletion. Check the conversation and try again."), "warning");
    }
  }

  function cancel(disconnected = false) {
    if (pending) clearTimeout(pending.timer);
    // The server may have deleted it without the page hearing of it: the
    // words are given back rather than lost.
    const unheard = disconnected && pending && pending.payload.message === "DELETE_APPLY" && !pending.payload.withdraw &&
      (pending.putBack || pending.onDone);
    const dialog = $id("deleteConfirmation");
    if (dialog && dialog.open) window.MonadicDialog.of(dialog).close("cancel");
    if (disconnected && (pending || confirmation)) notice();
    const lost = disconnected && pending && pending.sent && pending.payload.message === "DELETE_APPLY" && pending;
    if (!disconnected) unsure = null;
    waitingPrompt = pending = confirmation = null;
    if (unheard) unheard();
    if (lost) unsure = { request: lost.payload.request, erasing: lost.erasing || [], answered: false };
    if (unsure) reload();
  }

  // Asks for the chat as the server has it, now or on the next connection:
  // the server takes one request at a time, so what it was doing is done.
  function reload() {
    const result = window.safeWsSend({ message: "LOAD" }, { silentDrop: true, allowReconnect: false });
    if (!result || !result.sent) window.initialLoadComplete = false;
  }

  // The chat is given anew. Returns what is left to do once it is drawn:
  // after a request whose answer did not come, nothing the page keeps of
  // what it removed stays.
  function reloaded() {
    const asked = unsure;
    const waiting = asked && waitingPrompt;
    cancel();
    return (list) => {
      if (!asked) return;
      if (waiting) withdraw(waiting.mid, waiting.requestId);
      const cards = new Set(list.map((message) => message.mid));
      window.changeKeptMessages((kept) => {
        for (let i = kept.length - 1; i >= 0; i--) if (kept[i].mid && !cards.has(kept[i].mid)) kept.splice(i, 1);
      });
      const gone = list.filter((message) => message.text_erased);
      if (gone.length) erase(gone);
      // Only what this request was to remove tells that it was done.
      const erased = new Set(gone.map((message) => message.mid));
      if (!asked.answered && asked.erasing.length && asked.erasing.every((mid) => erased.has(mid))) unsaved();
    };
  }

  function unsaved() {
    setAlert(getTranslation("ui.eraseUnsaved", "The text was removed here, but the saved chat may still have it. Saving is tried again when you send the next message."), "warning");
  }

  // erasing: the messages whose texts it removes.
  function send(payload, onDone, putBack, erasing) {
    payload.request = String(++sequence);
    const asked = pending = { payload, onDone, putBack, erasing, timer: setTimeout(() => cancel(true), 15000) };
    const result = window.safeWsSend(payload, { silentDrop: true, allowReconnect: false });
    asked.sent = Boolean(result && result.sent);
    if (!asked.sent) cancel(true);
  }

  function open(mid, onDone) {
    if (pending || unsure) return;
    send({ message: "DELETE_PLAN", mid }, onDone);
  }

  // Only a pending plan can be abandoned. An apply already sent must
  // still reconcile the cards with its acknowledgement.
  function cancelWithdrawal() {
    waitingPrompt = null;
    if (pending && pending.withdrawal && pending.payload.message === "DELETE_PLAN") cancel();
  }

  function withdraw(mid, requestId) {
    waitingPrompt = { mid, requestId };
    withdrawWhenReady();
  }

  // Puts a deleted message of the user back into the input, after what is
  // already written there. A draft for another role is left alone: the
  // message is shown to be copied instead.
  function putIntoInput(message) {
    const input = $id("message");
    if (!input) return;
    const role = $id("select-role");
    if (role && role.value !== "user") {
      if (input.value) return window.CardNotice.show(message.text);
      role.value = "user";
      $dispatch(role, "change");
    }
    input.value = input.value ? input.value + "\n\n" + message.text : message.text;
    $dispatch(input, "input");
    input.focus();
    if (Array.isArray(message.images) && window.Workbench && window.Workbench.putDataFiles) {
      window.Workbench.putDataFiles(message.images.filter((image) =>
        !(image.is_mask || (image.title && image.title.startsWith("mask__")))));
    }
  }

  function withdrawWhenReady() {
    if (!waitingPrompt || pending || confirmation || unsure) return;
    const { mid, requestId } = waitingPrompt;
    waitingPrompt = null;
    if (!messages.some((m) => m.mid === mid && m.role === "user")) return;
    send({ message: "DELETE_PLAN", mid, withdraw: true, request_id: requestId }, () => {});
    if (pending) pending.withdrawal = true;
  }

  function apply(option, keepDrawn) {
    const { mid, plan, onDone, withdrawal, putBack } = confirmation;
    confirmation = null;
    send({ message: "DELETE_APPLY", mid, plan, action: option.action, scope: option.scope, keep_drawn: keepDrawn, ...withdrawal }, onDone, putBack, option.mids);
  }

  function installationNotice(mid) {
    const text = getTranslation("ui.installMayRemain", "Packages the AI tried to install may still be in the environment.");
    if (!window.StatusBar.addToError(mid, text)) window.CardNotice.show(text);
  }

  function clearOwn() {
    const list = $id("deleteOwn");
    if (window.MonadicTip) window.MonadicTip.disposeWithin(list);
    list.replaceChildren();
    return list;
  }

  async function copyOwn(text, button) {
    let ok = false;
    try {
      if (window.electronAPI && typeof window.electronAPI.writeClipboard === "function") {
        ok = (await window.electronAPI.writeClipboard(text)) !== false;
      } else {
        await navigator.clipboard.writeText(text);
        ok = true;
      }
    } catch (_) { /* said by the icon */ }
    button.firstElementChild.className = "fas " + (ok ? "fa-check" : "fa-xmark");
  }

  // The user's own messages the range holds, a line each: the whole text
  // when pointed at, and a button to copy it (a single one is on its card,
  // and named above).
  function listOwn(option) {
    const list = clearOwn();
    for (const mid of option.own || []) {
      const message = messages.find((m) => m.mid === mid);
      if (!message) continue;
      const card = $id(mid);
      const turn = card && card.dataset.turn;
      const line = document.createElement("li");
      const number = line.appendChild(document.createElement("span"));
      number.className = "delete-own-turn";
      number.textContent = turn ? "T" + turn : "";
      const text = line.appendChild(document.createElement("span"));
      text.className = "delete-own-text";
      text.tabIndex = 0;
      text.textContent = message.text;
      text.title = message.text;
      const copy = line.appendChild(document.createElement("button"));
      copy.type = "button";
      copy.className = "btn btn-sm btn-tool btn-icon";
      copy.setAttribute("aria-label", getTranslation("ui.deleteOwnCopy", "Copy") + (turn ? " T" + turn : ""));
      copy.appendChild(document.createElement("i")).className = "fas fa-copy";
      copy.onclick = () => copyOwn(message.text, copy);
      list.appendChild(line);
      if (window.MonadicTip) window.MonadicTip.attach(text, { delay: { show: 200, hide: 0 } });
    }
    $toggle($id("deleteOwnChoice"), list.children.length > 1);
  }

  function show(data, onDone, payload) {
    const { mid } = data;
    let options = data.options;
    const card = $id(mid);
    if (!card || !options.length) return notice();
    confirmation = { mid, plan: data.plan, onDone };
    if (payload.withdraw) confirmation.withdrawal = { withdraw: true, request_id: payload.request_id };
    // Moving the last prompt to the input and removing a failed send
    // can only remove that one message.
    if (onDone) {
      const single = options.find((o) => o.action === "delete" && o.scope === "message");
      // Only a message nothing follows: a reply may have come meanwhile.
      if (!single || (!payload.withdraw && single.prompt !== mid)) {
        confirmation = null;
        return notice();
      }
      if (single.installed) {
        confirmation.onDone = () => {
          onDone();
          installationNotice(mid);
        };
      }
      // What it brings back into use is said, and asked, first.
      if (!single.revived) {
        apply(single, false);
        return;
      }
      options = [single];
    }

    const dialog = $id("deleteConfirmation");
    const radios = dialog.querySelectorAll('input[name="deleteScope"]');
    const nameOf = (o) => `${o.action}:${o.scope}`;
    // The end of the chat is taken back as a rule; from a message before
    // it, the text alone is removed unless asked otherwise.
    const first = options.find((o) => o.action === "delete" && o.scope !== "below") || options[0];
    radios.forEach((radio) => {
      radio.disabled = !options.some((o) => nameOf(o) === radio.value);
      radio.checked = radio.value === nameOf(first);
      $toggle(radio.parentElement, !radio.disabled);
    });
    $id("eraseTurnLabel").textContent = options.some((o) => o.rest)
      ? getTranslation("ui.eraseRest", "Remove the remaining text of this turn")
      : getTranslation("ui.eraseTurn", "Remove the texts of this turn (your message and the reply)");
    const box = $id("deleteTakeBackDrawn");
    box.checked = true;
    const input = $id("message");
    const role = $id("select-role");
    const usable = !onDone && Boolean(input) && !input.disabled && (!input.checkVisibility || input.checkVisibility()) &&
      (!role || role.value === "user");
    const putBack = $id("deletePutBack");
    putBack.checked = usable && !input.value;
    $toggle($id("deletePutBackAfter"), usable && Boolean(input.value));
    function chosen() {
      const checked = dialog.querySelector('input[name="deleteScope"]:checked');
      return checked && options.find((o) => nameOf(o) === checked.value);
    }
    function describe() {
      const option = chosen();
      const erase = option.action === "erase";
      const from = $id(option.from);
      const body = from && from.querySelector(".card-body");
      $id("messageToDelete").textContent = body ? body.textContent.trim().slice(0, 300) : "";
      $toggle($id("eraseWhat"), erase);
      $toggle($id("deleteCount"), !erase);
      $id("deleteConfirmWord").textContent = erase ? getTranslation("ui.eraseConfirm", "Remove text") : getTranslation("ui.deleteConfirm", "Delete");
      $id("deleteCount").textContent = getTranslation("ui.deleteCount", "Messages to delete") + " (" + option.count + ")";
      $toggle($id("deleteAttempt"), option.installed);
      $toggle($id("deleteRemains"), option.installed);
      $toggle($id("deleteDrawnChoice"), Boolean(option.drawn));
      const prompt = usable && option.prompt && messages.find((m) => m.mid === option.prompt);
      $toggle($id("deletePutBackChoice"), Boolean(prompt));
      $id("deletePutBackLabel").textContent = (option.own || []).length > 1
        ? getTranslation("ui.deletePutBack", "Put the first of them back into the input")
        : getTranslation("ui.deletePutBackOne", "Put your message back into the input");
      $toggle($id("deletePutBackWords"), Boolean(prompt && [prompt.images, prompt.attachments].some((list) => Array.isArray(list) && list.length)));
      listOwn(option);
      $id("deleteRevivedList").replaceChildren(...(option.revived || []).map((words) => {
        const line = document.createElement("li");
        line.textContent = words;
        return line;
      }));
      $toggle($id("deleteRevived"), Boolean(option.revived));
    }
    $id("deleteScope").onchange = describe;
    describe();
    $id("deleteConfirmButton").onclick = function() {
      const option = chosen();
      if (!confirmation || !option || pending) return;
      if (usable && option.prompt && putBack.checked) {
        const prompt = messages.find((m) => m.mid === option.prompt);
        const kept = prompt && { text: prompt.text };
        if (kept) confirmation.putBack = () => putIntoInput(kept);
      }
      apply(option, option.drawn && !box.checked);
      window.MonadicDialog.of(dialog).close("done");
    };
    window.MonadicDialog.of(dialog).open(card.querySelector(".func-delete"));
    dialog.onclose = () => {
      if (!dialog.open) {
        confirmation = null;
        // Nothing of the messages stays in the closed dialog.
        clearOwn();
        $id("deleteRevivedList").replaceChildren();
        $id("messageToDelete").textContent = "";
      }
      withdrawWhenReady();
    };
  }

  function remove(ids) {
    const gone = new Set(ids);
    if (activeEditSession && gone.has(activeEditSession.mid)) {
      cancelEditMode(activeEditSession.cardText, activeEditSession.editButton);
      activeEditSession = null;
    }
    for (const mid of gone) {
      const card = $id(mid);
      if (card) {
        detachEventListeners(card);
        card.remove();
      }
      mids.delete(mid);
    }
    window.changeKeptMessages((list) => {
      let write = 0;
      for (const message of list) {
        if (!gone.has(message.mid)) list[write++] = message;
      }
      list.length = write;
    });
  }

  // The texts are gone on the server: nothing the page keeps of them stays.
  function erase(cards) {
    const gone = new Map(cards.map((card) => [card.mid, card]));
    if (activeEditSession && gone.has(activeEditSession.mid)) {
      cancelEditMode(activeEditSession.cardText, activeEditSession.editButton);
      activeEditSession = null;
    }
    if (typeof ttsStop === "function") ttsStop();
    ["SecondOpinion", "BrowserPress", "CodeRunConsent", "HistoryConsent"].forEach((name) => {
      if (window[name] && window[name].closeChips) window[name].closeChips();
    });
    window.changeKeptMessages((list) => {
      list.forEach((message, index) => {
        if (gone.has(message.mid)) list[index] = { ...gone.get(message.mid) };
      });
    });
    for (const mid of gone.keys()) {
      if (window.pendingEdits) delete window.pendingEdits[mid];
      const card = $id(mid);
      const title = card && card.querySelector(".card-title");
      const message = messages.find((m) => m.mid === mid);
      if (title && message && message.role === "assistant" && typeof window.assistantBadge === "function") {
        if (window.MonadicTip) window.MonadicTip.disposeWithin(title);
        title.innerHTML = window.assistantBadge(message);
      }
      window.markCardErased(card);
    }
  }

  function receive(data) {
    // Too late to act on: the chat is on its way as it is now.
    if (unsure && data.request === unsure.request) {
      unsure.answered = true;
      if (data.unsaved) unsaved();
      return;
    }
    if (!pending || data.request !== pending.payload.request || data.mid !== pending.payload.mid) return;
    const { payload, onDone, putBack, timer } = pending;
    clearTimeout(timer);
    pending = null;
    try {
      complete(data, payload, onDone, putBack);
    } finally {
      withdrawWhenReady();
    }
  }

  function complete(data, payload, onDone, putBack) {
    if (!data.ok) {
      if (data.reason === "changed" && payload.message === "DELETE_APPLY" && !onDone) return open(data.mid);
      // A message that is no longer as it failed stays, without a word.
      if (payload.withdraw && data.reason === "changed") return;
      return notice(data.reason);
    }
    if (data.type === "delete_plan") return show(data, onDone, payload);
    // The list of chats shows how each begins.
    if (window.HistoryPanel) window.HistoryPanel.refreshSoon();
    if (data.unsaved) unsaved();
    if (data.erased) return erase(data.erased);
    remove(data.mids);
    updateCardTurnNumbers(data.turn_numbers);
    if (onDone) onDone();
    if (putBack) putBack();
  }

  return { open, receive, cancel, reloaded, notice, withdraw, cancelWithdrawal, putIntoInput };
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
        cardTextEl.querySelectorAll('.inline-edit-textarea, .inline-edit-note, .cancel-edit, .save-edit').forEach(el => el.remove());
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
    updateCardTurnNumbers
  };
}

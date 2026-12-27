/**
 * WebSocket message handlers for Monadic Chat
 * 
 * This module contains extractable handler functions for different types of WebSocket messages.
 * These functions can be tested independently, making the codebase more maintainable.
 */

/**
 * Renders a thinking block with unified design across all providers
 * Uses Bootstrap card style matching the temp-reasoning-card for consistency
 * @param {string} thinkingContent - The thinking/reasoning content to display
 * @param {string} title - Optional custom title (defaults to "Thinking Process")
 * @returns {string} - HTML string for the thinking block
 */
// Cached markdown-it instance for thinking content. `html: false` keeps any
// raw HTML in the model's trace escaped (XSS-safe); `breaks: true` because
// reasoning traces use loose single newlines as paragraph-ish breaks.
let _thinkingMd = null;

/**
 * Renders a model's thinking trace as Markdown when markdown-it is available
 * (it is loaded globally by index.erb for message rendering); falls back to
 * escaped text with <br> line breaks otherwise, so the panel never shows
 * raw literal markdown markers like **bold** or `- ` lists as plain strings.
 * @param {string} thinkingContent
 * @returns {string} HTML
 */
function renderThinkingMarkdown(thinkingContent) {
  const text = String(thinkingContent == null ? '' : thinkingContent);
  try {
    if (typeof markdownit === 'function') {
      if (!_thinkingMd) {
        _thinkingMd = markdownit({ html: false, breaks: true, linkify: true });
      }
      return _thinkingMd.render(text);
    }
  } catch (_) {
    // fall through to the escaped-text fallback
  }
  return window.escapeHtml(text).replace(/\n/g, '<br>');
}

function renderThinkingBlock(thinkingContent, title = null) {
  // Use translated title if not provided
  if (!title && typeof webUIi18n !== 'undefined') {
    title = webUIi18n.t('ui.messages.thinkingProcess');
  } else if (!title) {
    title = "Thinking Process";
  }
  const blockId = 'thinking-' + Math.random().toString(36).substr(2, 9);

  // Use Bootstrap card style with subtle, blended design.
  // The header carries no inline onclick: DOMPurify strips inline handlers,
  // so expansion is driven by the delegated click listener registered at
  // the bottom of this file (data-thinking-block marks the target).
  return `
    <div class="card mt-3 thinking-block" id="${blockId}">
      <div class="card-header p-2 ps-3 thinking-block-header" style="cursor: pointer;">
        <div class="fs-6 card-title mb-0 text-muted d-flex align-items-center">
          <i class="fas fa-chevron-right thinking-block-icon me-2"></i>
          <i class="fas fa-brain me-2"></i>
          <span>${title}</span>
        </div>
      </div>
      <div class="card-body thinking-block-content">
        <div class="thinking-block-inner">
          <div class="card-text">${renderThinkingMarkdown(thinkingContent)}</div>
        </div>
      </div>
    </div>
  `;
}

/**
 * Toggles the visibility of a thinking block
 * @param {string} blockId - The ID of the thinking block to toggle
 */
function toggleThinkingBlock(blockId) {
  const block = $id(blockId);
  if (!block) return;
  // The open/close animation and the chevron rotation are both driven by CSS
  // off the `.expanded` class (grid-template-rows 0fr <-> 1fr). No height
  // measurement, so the panel animates smoothly to its natural height.
  block.classList.toggle('expanded');
}

// Make toggleThinkingBlock globally accessible
window.toggleThinkingBlock = toggleThinkingBlock;

// Event delegation for thinking-block headers (replaces the inline onclick
// that DOMPurify strips from sanitized card HTML). Toggles the closest
// .thinking-block directly, so no block-id round-trip is needed. The flag
// guard keeps repeated module evaluation (e.g. Jest resetModules) from
// stacking duplicate listeners that would toggle twice per click.
if (typeof document !== 'undefined' && document.addEventListener &&
    typeof window !== 'undefined' && !window.__thinkingBlockDelegationInstalled) {
  window.__thinkingBlockDelegationInstalled = true;
  document.addEventListener('click', function(event) {
    var header = event.target && typeof event.target.closest === 'function'
      ? event.target.closest('.thinking-block-header')
      : null;
    if (!header) return;
    var block = header.closest('.thinking-block');
    if (block) {
      block.classList.toggle('expanded');
    }
  });
}

// HTML escaping delegates to the canonical window.escapeHtml (text-utils.js).
// NOTE: never re-declare a top-level `function escapeHtml` here — in classic
// scripts that declaration IS window.escapeHtml, so a delegating wrapper
// overwrites the canonical implementation with itself and recurses infinitely
// (RangeError: Maximum call stack size exceeded on every render).

/**
 * Handles combined fragment with audio messages (optimized for auto_speech)
 * @param {Object} data - Parsed message data containing fragment and audio
 * @param {Function} processAudio - Function to process audio data
 * @returns {boolean} - Whether the message was handled
 */
function handleFragmentWithAudio(data, processAudio) {
  if (data && data.type === 'fragment_with_audio') {
    try {
      const inForeground = typeof window !== 'undefined' && typeof window.isForegroundTab === 'function' ? window.isForegroundTab() : !(typeof document !== 'undefined' && document.hidden);
      // Check for auto_speech flag
      const isAutoSpeech = data.auto_speech === true;
      const suppressionActive = (typeof window !== 'undefined') &&
        typeof window.isAutoSpeechSuppressed === 'function' &&
        window.isAutoSpeechSuppressed();

      // First process the fragment part
      if (data.fragment) {
        if (!inForeground) {
          // Skip streaming fragment rendering in background tabs
        } else if (typeof window.handleFragmentMessage === 'function') {
          window.handleFragmentMessage(data.fragment);
        } else {
          // Fallback direct processing if global handler not available
          if (data.fragment.type === 'fragment') {
            const text = data.fragment.content || '';
            // Create or clear the temp-card for streaming
            if (!$id("temp-card")) {
              // Create a new temporary card for streaming text
              const discourse = $id("discourse");
              if (discourse) {
                discourse.insertAdjacentHTML('beforeend', `
                  <div id="temp-card" class="card mt-3 streaming-card">
                    <div class="card-header p-2 ps-3 d-flex justify-content-between align-items-center">
                      <div class="fs-5 card-title mb-0">
                        <span class="card-role-icon"><i class="fas fa-robot"></i></span> <span class="fw-bold fs-6 assistant-color">Assistant</span>
                      </div>
                    </div>
                    <div class="card-body role-assistant">
                      <div class="card-text"></div>
                    </div>
                  </div>
                `);
              }
            } else if (data.fragment.start === true || data.fragment.is_first === true) {
              // If this is marked as the first fragment of a streaming response, clear the existing content
              const existingText = document.querySelector("#temp-card .card-text");
              if (existingText) existingText.innerHTML = '';
            }

            // Add text to the temporary card
            const tempTextEl = document.querySelector("#temp-card .card-text");
            if (tempTextEl) {
              // Use DocumentFragment for efficient DOM manipulation while preserving newlines
              const docFrag = document.createDocumentFragment();
              const lines = text.split('\n');

              lines.forEach((line, index) => {
                // Add line break for all lines except the first
                if (index > 0) {
                  docFrag.appendChild(document.createElement('br'));
                }
                // Add text node for each line (automatically escapes HTML)
                if (line) {
                  docFrag.appendChild(document.createTextNode(line));
                }
              });

              // Append all at once for better performance
              tempTextEl.appendChild(docFrag);
            } else {
              // Basic fallback - append to some container if available
              const streamingContainer = $id('streaming-container');
              if (streamingContainer) {
                streamingContainer.textContent += text;
              }
            }
          }
        }
      }
      
      // Check if this is a Web Speech API message
      if (data.audio && data.audio.type === 'web_speech') {
        if (!inForeground) {
          return true;
        }
        if (suppressionActive) {
          if (window.speechSynthesis) {
            try {
              window.speechSynthesis.cancel();
            } catch (cancelErr) {
              console.warn('[Auto TTS] Failed to cancel Web Speech synthesis during suppression:', cancelErr);
            }
          }
          return true;
        }

        const speechClosed = window.WordTable && typeof window.WordTable.isTainted === 'function' && window.WordTable.isTainted();
        if (window.speechSynthesis && isAutoSpeech && !speechClosed) {
          try {
            // Get text from data
            const text = data.audio.content || '';
            
            // Use the browser's Web Speech API directly
            const utterance = new SpeechSynthesisUtterance(text);
            
            // Get voice settings from UI
            const voiceElement = $id('webspeech-voice');
            if (voiceElement && voiceElement.value) {
              // Find the matching voice object
              const selectedVoice = window.speechSynthesis.getVoices().find(v => 
                v.name === voiceElement.value);
              
              if (selectedVoice) {
                utterance.voice = selectedVoice;
              }
            }
            
            // Get speed setting
            const speedElement = $id('tts-speed');
            if (speedElement && speedElement.value) {
              utterance.rate = parseFloat(speedElement.value) || 1.0;
            }
            
            // Speak the text
            window.speechSynthesis.speak(utterance);
          } catch (e) {
            console.error("Error using Web Speech API in fragment_with_audio:", e);
          }
        }
      }
      // Process regular audio data
      else if (data.audio && typeof processAudio === 'function') {
        // Not shown, or held in the background by the desktop app.
        if (!inForeground || (window.BackgroundReply && window.BackgroundReply.isHeld())) {
          return true;
        }
        // The audio processing might vary between environments
        try {
          if (suppressionActive) {
            // Ensure any queued audio is cleared so playback cannot start later
            if (typeof clearAudioQueue === 'function') {
              clearAudioQueue();
            }
            if (typeof window.resetAudioVariables === 'function') {
              window.resetAudioVariables();
            }
            window.autoSpeechActive = false;
            window.autoPlayAudio = false;
            return true;
          }

          // Extract audio content
          if (data.audio.content && typeof data.audio.content === 'string') {
            const audioData = Uint8Array.from(atob(data.audio.content), c => c.charCodeAt(0));
            
            // Set flag to ensure audio auto-play is triggered
            window.autoPlayAudio = true;
            
            // Set auto-speech flag if present in original message
            if (isAutoSpeech) {
              window.autoSpeechActive = true;
            }
            
            // Add to audio queue instead of processing immediately
            const sequenceId = data.sequence_id || data.audio.sequence_id || Date.now().toString();
            const mimeType = data.audio.mime_type || null;
            
            if (typeof addToAudioQueue === 'function') {
              addToAudioQueue(audioData, sequenceId, mimeType);
            } else {
              // Fallback to direct processing if queue not available
              processAudio(audioData);
              
              // Immediately ensure audio is playing on standard browsers
              if (!window.firefoxAudioMode && !window.basicAudioMode && window.audio) {
                if (window.audio.paused) {
                  window.audio.play().catch(err => console.error("Error auto-playing audio:", err));
                }
              }
              
              // For iOS devices, ensure auto-playback
              if (window.isIOS && !window.isIOSAudioPlaying && window.iosAudioElement) {
                window.iosAudioElement.play().catch(err => console.error("Error auto-playing iOS audio:", err));
              }
            }
          }
        } catch (audioError) {
          console.error('Error processing audio in combined message:', audioError);
        }
      }
      
      return true;
    } catch (e) {
      console.error('Error handling fragment_with_audio message:', e);
      return false;
    }
  }
  return false;
}

/**
 * Handles token verification messages
 * @param {Object} data - Parsed message data
 * @returns {boolean} - Whether the message was handled
 */
function handleTokenVerification(data) {
  if (data && data.type === 'token_verified') {
    const aiUserPromptEl = $id('ai-user-initial-prompt');
    if (aiUserPromptEl) aiUserPromptEl.value = data.ai_user_initial_prompt;
    
    // Don't show "Ready for input" immediately after token verification
    // The actual ready state will be set when processing is complete
    // Keep showing the current processing status (e.g., "Verifying token")
    
    return true;
  }
  return false;
}

/**
 * Handles error messages
 * @param {Object} data - Parsed message data
 * @returns {boolean} - Whether the message was handled
 */
function handleErrorMessage(data) {
  if (data && data.type === 'error') {
    if (window.WsAudioQueue && window.WsAudioQueue.answerOver) window.WsAudioQueue.answerOver();
    // First enable all basic controls
    ['send', 'clear', 'voice'].forEach(id => {
      const el = $id(id);
      if (el) el.disabled = false;
    });
    const messageEl = $id('message');
    if (messageEl) {
      $show(messageEl);
      messageEl.disabled = false;
    }

    // On error, set both flags to true to ensure spinner hides
    if (typeof window.setTextResponseCompleted === 'function') {
      window.setTextResponseCompleted(true);
    }
    if (typeof window.setTtsPlaybackStarted === 'function') {
      window.setTtsPlaybackStarted(true);
    }
    if (typeof window.checkAndHideSpinner === 'function') {
      window.checkAndHideSpinner();
    } else {
      const spinnerEl = $id('monadic-spinner');
      $hide(spinnerEl);
    }

    // Special handling for AI User errors
    const isAIUserError = data.content && data.content.toString().includes("AI User error");
    if (isAIUserError) {
      // Explicitly re-enable the AI User button
      const aiUserEl = $id('ai_user');
      if (aiUserEl) aiUserEl.disabled = false;
    }

    // Create error card with System header (same as system_info)
    // Properly escape the content to prevent XSS
    let errorContent = data.content;
    if (typeof errorContent === 'object' && errorContent !== null) {
      // Extract error message from object
      errorContent = errorContent.message || errorContent.error || JSON.stringify(errorContent);
    }

    const errorSpan = document.createElement('span');
    errorSpan.textContent = errorContent;
    const errorDivHtml = `<div class="error-message"><i class="fas fa-exclamation-circle"></i> ${errorSpan.outerHTML}</div>`;

    const errorElement = createCard("system",
      "<span class='text-success'><i class='fas fa-database'></i></span> <span class='fw-bold fs-6 text-success'>System</span>",
      errorDivHtml,
      "en",
      null,
      true,
      []
    );
    const discourseEl = $id("discourse");
    if (discourseEl && errorElement) {
      errorElement.classList.add("error-message-card");
      if (data.failed_mid) errorElement.dataset.failedMid = data.failed_mid;
      discourseEl.appendChild(errorElement);
    }
    
    // Don't call setAlert here as we've already created the error card
    // This prevents duplicate error messages
    
    // Auto-scroll if enabled
    if (autoScroll) {
      const chatBottom = $id('chat-bottom');
      if (chatBottom && !isElementInViewport(chatBottom)) {
        chatBottom.scrollIntoView(false);
      }
    }
    
    return true;
  }
  return false;
}

/**
 * Handles audio messages
 * @param {Object} data - Parsed message data
 * @param {Function} processAudio - Function to process audio data
 * @returns {boolean} - Whether the message was handled
 */
// Track processed audio messages to prevent duplicates
const processedAudioIds = new Set();
const MAX_PROCESSED_IDS = 100; // Limit size to prevent memory issues

function handleAudioMessage(data, processAudio) {
  if (data && data.type === 'audio') {
    try {
      if (typeof window.isForegroundTab === 'function' && !window.isForegroundTab()) {
        return true;
      }
      // Check if this is a finishing marker (no audio to process)
      if (data.finished === true) {
        return true;
      }

      // Check if content is a valid string
      if (typeof data.content !== 'string') {
        // Non-string content is unexpected - log error but return true to prevent fallback
        // Returning true indicates "handled" (skipped) to avoid duplicate processing in fallback
        console.error('[handleAudioMessage] Invalid content format:', typeof data.content);
        return true;
      }

      // Empty string content is valid for finished markers, skip silently
      if (data.content === '') {
        return true;
      }

      // Generate unique ID for this audio message to prevent duplicate processing
      const audioId = data.sequence_id || data.t_index ||
                      (data.content ? data.content.substring(0, 50) : Date.now().toString());

      // Check if we've already processed this exact audio
      if (processedAudioIds.has(audioId)) {
        console.debug('[handleAudioMessage] Skipping duplicate audio:', audioId);
        return true;
      }

      // Mark as processed
      processedAudioIds.add(audioId);

      // Clean up old IDs to prevent memory bloat
      if (processedAudioIds.size > MAX_PROCESSED_IDS) {
        const idsArray = Array.from(processedAudioIds);
        for (let i = 0; i < idsArray.length - MAX_PROCESSED_IDS / 2; i++) {
          processedAudioIds.delete(idsArray[i]);
        }
      }

      // Process audio data
      const audioData = Uint8Array.from(atob(data.content), c => c.charCodeAt(0));

      // Skip if decoded data is empty
      if (!audioData || audioData.length === 0) {
        return true;
      }

      // Add to audio queue if available
      const sequenceId = data.sequence_id || data.t_index || Date.now().toString();
      
      // Check if this is a segmented TTS playback
      if (data.is_segment) {
        // For segmented playback, use global audio queue to ensure proper sequencing
        if (typeof window.addToGlobalAudioQueue === 'function') {
          window.addToGlobalAudioQueue({
            data: audioData,
            sequenceId: sequenceId,
            segmentIndex: data.segment_index,
            totalSegments: data.total_segments,
            mimeType: data.mime_type // Pass MIME type if available
          });
        } else if (typeof addToAudioQueue === 'function') {
          addToAudioQueue(audioData, sequenceId, data.mime_type);
        } else if (typeof processAudio === 'function') {
          // Fallback to direct processing
          processAudio(audioData);
        }
      } else {
        // Normal audio processing. A speech sent part by part (OpenAI) says
        // whether more parts come, and the speed to play them at.
        if (typeof data.parts_pending === 'boolean') window._ttsPartsPending = data.parts_pending;
        if (typeof addToAudioQueue === 'function') {
          addToAudioQueue(audioData, sequenceId, data.mime_type, { playbackRate: data.playback_rate, replyContinues: data.reply_continues });
        } else if (typeof processAudio === 'function') {
          // Fallback to direct processing
          processAudio(audioData);
        }
      }
      
      return true;
    } catch (e) {
      console.error('Error processing audio:', e);
      return false;
    }
  }
  return false;
}

/**
 * Handles HTML messages (assistant responses)
 * @param {Object} data - Parsed message data
 * @param {Function} createCardFunc - Function to create UI cards
 * @returns {boolean} - Whether the message was handled
 */
function handleHtmlMessage(data, createCardFunc) {
  if (data && data.type === 'html' && data.content) {
    // Check if more content is coming (tool calls in progress)
    const moreComing = data.more_coming === true;

    // Note: We do NOT hide temp-card here. Instead, we remove it AFTER creating the final card.
    // This ensures the user sees streaming content until the final card replaces it.

    // Note: Message is already added to window.messages via SessionState.addMessage
    // in websocket.js before this handler is called - no need to push here

    // Use MarkdownRenderer when the html field is missing.
    let html;
    if (data.content.html) {
      html = data.content.html;
    } else if (data.content.text) {
      // Client-side rendering with MarkdownRenderer
      html = window.MarkdownRenderer ?
        window.MarkdownRenderer.render(data.content.text) :
        data.content.text;
    } else {
      console.error("Message has neither html nor text field:", data.content);
      html = "";
    }
    let finalHtml = html;
    
    // Handle thinking content if present with unified design
    if (data.content.thinking) {
      const thinkingTitle = typeof webUIi18n !== 'undefined' ? 
        webUIi18n.t('ui.messages.thinkingProcess') : "Thinking Process";
      finalHtml = renderThinkingBlock(data.content.thinking, thinkingTitle) + html;
    } else if (data.content.reasoning_content) {
      const reasoningTitle = typeof webUIi18n !== 'undefined' ? 
        webUIi18n.t('ui.messages.reasoningProcess') : "Reasoning Process";
      finalHtml = renderThinkingBlock(data.content.reasoning_content, reasoningTitle) + html;
    }
    
    if (data.content.role === 'assistant') {
      // Create card if function is provided
      if (typeof createCardFunc === 'function') {
        createCardFunc('assistant',
                     window.assistantBadge(data.content),
                     finalHtml,
                     data.content.lang,
                     data.content.mid,
                     true,
                     [],  // images
                     data.turn_number);
        if (typeof window.insertInlineToolBadge === 'function') {
          window.insertInlineToolBadge($id(data.content.mid), data.content.tools_used);
        }

        // Remove temp-card AFTER the final card is created
        // This ensures smooth transition from streaming display to final card
        // (moreComing block will create a new temp-card if needed)
        const tempCard = $id('temp-card');
        if (tempCard) tempCard.remove();
      }

      // Note: Auto TTS highlighting is handled in processSequentialAudio()
      // when the first audio segment arrives, not here during card creation

      // UI Updates — ensure user panel is visible (hidden during initiate_from_assistant)
      const userPanelEl = $id('user-panel');
      $show(userPanelEl);
      const msgEl = $id('message');
      if (msgEl) {
        $show(msgEl);
        msgEl.value = '';
        msgEl.disabled = false;
      }
      ['send', 'clear', 'voice'].forEach(id => {
        const el = $id(id);
        if (el) el.disabled = false;
      });
      const selectRoleEl = $id('select-role');
      if (selectRoleEl) selectRoleEl.disabled = false;

      // Check if we should hide spinner - hide if not calling function OR if streaming is complete
      if (!window.callingFunction || window.streamingResponse) {
        // Mark text response as completed and check if we can hide spinner
        if (typeof window.setTextResponseCompleted === 'function') {
          window.setTextResponseCompleted(true);
        }
        if (typeof window.checkAndHideSpinner === 'function') {
          window.checkAndHideSpinner();
        } else {
          // Fallback if function not available
          const spinnerEl = $id('monadic-spinner');
          $hide(spinnerEl);
        }
        const cancelEl = $id('cancel_query');
        $hide(cancelEl);

        // Reset streaming flag
        if (window.streamingResponse) {
          window.streamingResponse = false;
        }

        // Clear tool execution progress display
        if (typeof window.clearToolStatus === 'function') {
          window.clearToolStatus();
        }

        // Clear the "Connected" status and show "Ready for input"
        // Only update if system is not busy
        if (typeof setAlert === 'function' && typeof window.isSystemBusy === 'function' && !window.isSystemBusy()) {
          const readyMsg = typeof webUIi18n !== 'undefined' ? webUIi18n.t('ui.messages.readyForInput') : 'Ready for input';
          setAlert(`<i class='fa-solid fa-circle-check'></i> ${readyMsg}`, "success");
        }
      } else {
        // Keep spinner visible but update message
        const spinnerSpan = document.querySelector('#monadic-spinner span');
        if (spinnerSpan) spinnerSpan.innerHTML = '<i class="fas fa-cogs fa-pulse"></i> Processing tools';
      }

      // If more content is coming (tool calls in progress), prepare for next streaming
      console.log('[handleHtmlMessage] moreComing:', moreComing, 'data.more_coming:', data.more_coming);
      if (moreComing) {
        console.log('[handleHtmlMessage] Preparing temp-card for next streaming');
        // Reset streaming state for next response
        window.callingFunction = true;
        window.streamingResponse = true;
        window.responseStarted = false;
        if (window.UIState) {
          window.UIState.set('streamingResponse', true);
          window.UIState.set('isStreaming', true);
        }

        // Reset fragment tracking to accept new fragments
        window._lastProcessedSequence = -1;
        window._lastProcessedIndex = -1;

        // Remove any existing temp-card to avoid duplicates
        const existingTempCard = $id('temp-card');
        if (existingTempCard) existingTempCard.remove();

        // Create new temp-card for next streaming
        const discourseForTemp = $id('discourse');
        if (discourseForTemp) {
          discourseForTemp.insertAdjacentHTML('beforeend', `
            <div id="temp-card" class="card mt-3 streaming-card">
              <div class="card-header p-2 ps-3 d-flex justify-content-between align-items-center">
                <div class="fs-5 card-title mb-0">
                  <span class="card-role-icon"><i class="fas fa-robot"></i></span> <span class="fw-bold fs-6 assistant-color">Assistant</span>
                </div>
              </div>
              <div class="card-body role-assistant">
                <div class="card-text"></div>
              </div>
            </div>
          `);
          const newTempCard = $id('temp-card');
          $show(newTempCard);
        }
        console.log('[handleHtmlMessage] temp-card created and shown, length:', $id('temp-card') ? 1 : 0);

        // Show processing indicator
        const processingToolsText = typeof webUIi18n !== 'undefined'
          ? webUIi18n.t('ui.messages.spinnerProcessingTools')
          : 'Processing tools';
        const spinnerSpanEl = document.querySelector('#monadic-spinner span');
        if (spinnerSpanEl) spinnerSpanEl.innerHTML = `<i class="fas fa-cogs fa-pulse"></i> ${processingToolsText}`;
        const spinnerForMore = $id('monadic-spinner');
        $show(spinnerForMore);
        $id('cancel_query').style.setProperty('display', 'flex', 'important');
      }

      return true;
    }
    return false;
  }
  return false;
}

/**
 * Handles sample message success confirmations
 * @param {Object} data - Parsed message data
 * @returns {boolean} - Whether the message was handled
 */
function handleSampleSuccess(data) {
  if (data && data.type === 'sample_success') {
    // Clear any pending timeout to prevent error message
    if (window.currentSampleTimeout) {
      clearTimeout(window.currentSampleTimeout);
      window.currentSampleTimeout = null;
    }
    
    // Hide UI elements
    if (typeof window.checkAndHideSpinner === 'function') {
      window.checkAndHideSpinner();
    } else {
      const spinnerEl = $id("monadic-spinner");
      $hide(spinnerEl);
    }
    const cancelEl = $id('cancel_query');
    $hide(cancelEl);
    
    // Show success alert
    const roleText = data.role === "user" ? "User" : 
                    data.role === "assistant" ? "Assistant" : "System";
    
    if (typeof setAlert === 'function') {
      setAlert(`<i class='fas fa-check-circle'></i> Sample ${roleText} message added`, "success");
    }
    
    return true;
  }
  return false;
}

/**
 * Handles speech-to-text (STT) messages
 * @param {Object} data - Parsed message data
 * @returns {boolean} - Whether the message was handled
 */
function handleSTTMessage(data) {
  if (data && data.type === 'stt') {
    // Speech-to-speech turns are completed SERVER-side: the STS bridge has
    // already appended the user message to the session and is generating the
    // assistant reply. Here the transcript is display feedback only — writing
    // it into the textarea and easy-submitting would send it a SECOND time
    // through the ordinary chat pipeline, where a realtime-only model fails
    // with a 404. Derived via the gate (single-point rule).
    const stsMode = !!(window.SttGate && typeof window.SttGate.isStsModelSelected === 'function'
      && window.SttGate.isStsModelSelected());

    // Update message input with transcribed text.
    // Skip the append when the caller (Realtime STT path in
    // ws-session-handler.js#handleSTT) has already written the final
    // transcript into the textarea — without this guard the value
    // would receive the same content twice. The flag is opt-in so the
    // legacy batch path is unaffected.
    if (!data._alreadyAppended && !stsMode) {
      const msgEl = $id('message');
      if (msgEl) msgEl.value = (msgEl.value || '') + ' ' + data.content;
    }

    // Update p-value display if logprob is available
    if (data.logprob !== undefined) {
      const pValueEl = $id('asr-p-value');
      if (pValueEl) pValueEl.textContent = 'Last Speech-to-Text p-value: ' + data.logprob;
    }

    // Re-enable controls
    ['send', 'clear', 'voice'].forEach(id => {
      const el = $id(id);
      if (el) el.disabled = false;
    });

    // Hide the spinner now that speech recognition is complete
    // Use checkAndHideSpinner to respect Auto Speech mode
    if (typeof window.checkAndHideSpinner === 'function') {
      window.checkAndHideSpinner();
    } else {
      const spinnerEl = $id('monadic-spinner');
      $hide(spinnerEl);
    }

    // Nothing is left to cancel, unless the server is replying to the turn.
    if (!stsMode) $hide($id('cancel_query'));

    // Auto submit if enabled — never in STS mode, where the server has
    // already taken the turn (see stsMode above).
    const easySubmitEl = $id('check-easy-submit');
    if (easySubmitEl && easySubmitEl.checked && !stsMode) {
      const sendEl = $id('send');
      if (sendEl) sendEl.click();
    }

    // Show success alert if function is available
    if (typeof setAlert === 'function') {
      const voiceMsg = typeof webUIi18n !== 'undefined' ? webUIi18n.t('ui.messages.voiceRecognitionFinished') : 'Voice recognition finished';
      setAlert(`<i class="fa-solid fa-circle-check"></i> ${voiceMsg}`, 'secondary');
    }

    // Make sure amplitude chart is hidden
    const amplitudeEl = $id('amplitude');
    $hide(amplitudeEl);

    // Set focus back to input field if function is available
    if (typeof setInputFocus === 'function') {
      setInputFocus();
    }

    return true;
  }
  return false;
}

/**
 * Handles cancel messages
 * @param {Object} data - Parsed message data
 * @returns {boolean} - Whether the message was handled
 */
function handleCancelMessage(data) {
  if (data && data.type === 'cancel') {
    // A reply the server stopped (Reset, another app, an import) leaves its
    // "responding" status behind unless it is replaced here; a reply the
    // user cancelled has set its own status already.
    if (window.responseStarted || window.streamingResponse || window.callingFunction) {
      if (typeof setAlert === 'function') {
        const canceledText = typeof webUIi18n !== 'undefined' ? webUIi18n.t('ui.messages.operationCanceled') : 'Operation canceled';
        setAlert(`<i class='fa-solid fa-ban' style='color: #ffc107;'></i> ${canceledText}`, 'info');
      }
    }
    // What is kept of it came as a card of its own.
    $hide($id('temp-card'));
    restoreInput();
    return true;
  }
  return false;
}

/**
 * A reply cut off by a lost connection: nothing more comes for it, so the
 * page takes input again. The message sent stays in the conversation.
 */
function endInterruptedReply() {
  if (typeof clearToolStatus === 'function') clearToolStatus();
  $hide($id('temp-card'));
  restoreInput();
  // No speech comes for it either.
  if (window.spinnerCheckInterval) {
    clearInterval(window.spinnerCheckInterval);
    window.spinnerCheckInterval = null;
  }
  $hide($id('monadic-spinner'));
}

// The controls, status and flags back to taking input, after a reply ended
// without finishing.
function restoreInput() {
  const msgEl = $id('message');
  if (msgEl) {
    msgEl.setAttribute('placeholder', typeof webUIi18n !== 'undefined' ? webUIi18n.t('ui.messagePlaceholder') : 'Type your message...');
    msgEl.disabled = false;
    $show(msgEl);
  }

  // Re-enable all controls - include AI user button explicitly
  ['send', 'clear', 'voice', 'ai_user'].forEach(id => {
    const el = $id(id);
    if (el) el.disabled = false;
  });
  const selectRoleEl = $id('select-role');
  if (selectRoleEl) selectRoleEl.disabled = false;
  const aiUserProviderEl = $id('ai_user_provider');
  if (aiUserProviderEl) aiUserProviderEl.disabled = false;

  // Hide cancel button. It is shown with !important, so plain hiding
  // would leave it on screen.
  const cancelEl = $id('cancel_query');
  if (cancelEl) cancelEl.style.setProperty('display', 'none', 'important');
  $hide($id('indicator'));

  // Reset any flags that might be in an inconsistent state
  if (window.responseStarted !== undefined) {
    window.responseStarted = false;
  }
  if (window.callingFunction !== undefined) {
    window.callingFunction = false;
  }
  if (window.streamingResponse !== undefined) {
    window.streamingResponse = false;
  }
  if (typeof window.setReasoningStreamActive === 'function') {
    window.setReasoningStreamActive(false);
  }
  
  // Use checkAndHideSpinner to respect Auto Speech mode (after the flags:
  // while they say a reply runs, it keeps "Thinking" shown)
  if (typeof window.checkAndHideSpinner === 'function') {
    window.checkAndHideSpinner();
  } else {
    const spinnerEl = $id('monadic-spinner');
    $hide(spinnerEl);
  }
  
  // Set focus back to input field if function is available
  if (typeof setInputFocus === 'function') {
    setInputFocus({ preventScroll: true });
  }
}

// Helper function to clear processed audio IDs (call when starting new TTS)
function clearProcessedAudioIds() {
  if (typeof processedAudioIds !== 'undefined') {
    processedAudioIds.clear();
  }
}

// Check if an audio ID has already been processed
function isAudioProcessed(audioId) {
  if (typeof processedAudioIds !== 'undefined') {
    return processedAudioIds.has(audioId);
  }
  return false;
}

// Mark an audio ID as processed
function markAudioProcessed(audioId) {
  if (typeof processedAudioIds !== 'undefined') {
    processedAudioIds.add(audioId);
    // Clean up old IDs to prevent memory bloat
    if (processedAudioIds.size > MAX_PROCESSED_IDS) {
      const idsArray = Array.from(processedAudioIds);
      for (let i = 0; i < idsArray.length - MAX_PROCESSED_IDS / 2; i++) {
        processedAudioIds.delete(idsArray[i]);
      }
    }
  }
}

function canPlayAudioInForeground() {
  return typeof window.isForegroundTab === "function" ? window.isForegroundTab() : !(typeof document !== "undefined" && document.hidden);
}

// Export handlers for browser environments
window.wsHandlers = {
  handleFragmentWithAudio,
  handleTokenVerification,
  handleErrorMessage,
  handleAudioMessage,
  handleHtmlMessage,
  handleSampleSuccess,
  handleSTTMessage,
  handleCancelMessage,
  endInterruptedReply,
  clearProcessedAudioIds,
  isAudioProcessed,
  markAudioProcessed,
  renderThinkingBlock,
  renderThinkingMarkdown
};

// Support for Jest testing environment (CommonJS)
if (typeof module !== 'undefined' && module.exports) {
  module.exports = window.wsHandlers;
}

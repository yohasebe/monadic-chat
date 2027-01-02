/**
 * live-conversation.js
 *
 * UI and capture driver for Live Conversation — the dedicated speech-to-speech
 * app family. An app declares `speech_to_speech true` in MDSL; this module
 * then replaces the text-input panel with Start/Stop controls and runs a
 * continuous microphone stream. Turn detection, response creation and
 * barge-in all happen upstream (server VAD); the client's whole job is:
 *
 *   Start  → STS_START {greet} + stream AUDIO_CHUNK until Stop
 *   Stop   → STS_STOP + release the mic + unlock cards
 *   render → user temp-card for live transcripts; status line from
 *            sts_vad / sts_session / audio-delta activity
 *
 * Cards themselves arrive on the ordinary paths (stt/user html/fragment/html)
 * and are content-final per turn; this module only locks their edit controls
 * while a conversation is active.
 */
(function() {
  "use strict";

  // Capture sample rate. Providers differ (OpenAI/xAI: 24000, Gemini Live:
  // 16000) — each Live Conversation app declares sts_input_rate in MDSL and
  // setAppMode picks it up; 24000 remains the default.
  const DEFAULT_REALTIME_RATE = 24000;
  let captureRate = DEFAULT_REALTIME_RATE;

  let lcMode = false;        // current app is a speech-to-speech app
  let active = false;        // a conversation is running (Start pressed)
  let capture = null;        // { stream, audioCtx, workletNode, source, silentGain }
  // The conversation being started or running: the name its notices from
  // the server carry, and the Start message, sent or not yet.
  let span = null;           // { name, start, sent }
  // The conversations stopped and not yet said to be so by the server
  // (name → Start message), and whether the cards wait to be drawn again
  // from the folded messages.
  const ended = new Map();
  const ENDED_KEPT = 8;
  let reloadDue = false;
  let userTempEl = null;     // live user-transcript card
  let assistantTalking = false;
  // Set while a conversation that opens with the assistant's greeting waits
  // for it: the status says "listening" only once the greeting was heard,
  // or did not come.
  let greetingTimer = null;
  const GREETING_WAIT_MS = 8000;

  // Test seam: capture is hardware-bound (getUserMedia + AudioWorklet), so
  // tests replace the factory rather than faking half the Web Audio API.
  let captureFactory = defaultCaptureFactory;

  // UI surface that a realtime session does not consume. The same set is
  // hidden by CSS (.lc-app rules in monadic.css); this JS enforcement exists
  // because the two files can skew — a cached stylesheet against fresh
  // markup can leave the AI User row operable. Inline style wins over
  // any stylesheet state.
  const HIDDEN_IN_LC = [
    'ai-user-row', 'ai-status-panel', 'auto-speech-form', 'easy-submit-form',
    'voice-panel', 'speech-settings', 'reasoning-effort-container',
    'thinking-display-container', 'model_parameters',
    'context-size-col', 'max-tokens-col', 'config-limits-toggle', 'show-all-models-form'
  ];

  function t(key, fallback) {
    return (typeof webUIi18n !== 'undefined') ? (webUIi18n.t(key) || fallback) : fallback;
  }

  // ── Panel ──────────────────────────────────────────────────────────
  // Injected INSIDE #user-panel so its visibility follows the existing
  // session lifecycle ($show/$hide of the panel); CSS hides the sibling
  // input rows while body.lc-app is set.
  function ensurePanel() {
    if ($id('lc-panel')) return;
    const userPanel = $id('user-panel');
    if (!userPanel) return;

    // A shared small button (buttons.css) with a hue of its own: this
    // button opens a LIVE audio channel, not a typed submit — btn-lc
    // (violet, defined in monadic.css) keeps it apart from the blue.
    const panel = document.createElement('div');
    panel.id = 'lc-panel';
    panel.className = 'py-3';
    panel.innerHTML =
      '<div id="lc-instruction" class="text-secondary mb-3" style="display:none !important;"></div>' +
      // The gap spaces the controls on a line and between lines alike, so a
      // control that wraps starts at the row's left edge.
      '<div id="lc-controls-row" class="d-flex align-items-center flex-wrap mb-3" style="gap: 0.5rem 1.25rem;"></div>' +
      '<div class="d-flex align-items-center mt-1">' +
      '<span class="me-3"><i class="fas fa-tower-broadcast me-1"></i><span id="lc-app-label"></span></span>' +
      '<button id="lc-toggle" class="btn btn-sm btn-lc" type="button">' +
      '<span id="lc-toggle-label"></span>' +
      '<i id="lc-action-icon" class="fas fa-play ms-1"></i></button>' +
      '<canvas id="lc-wave" class="ms-3" width="150" height="28" aria-hidden="true" hidden></canvas>' +
      '<div id="lc-status" class="text-secondary small ms-3"></div>' +
      '</div>';
    userPanel.prepend(panel);

    $on($id('lc-toggle'), 'click', function() {
      if (active) { stopConversation(); } else { startConversation(); }
    });
    renderControls();
  }

  // ── Voice / speed controls (LC-specific, NOT part of HIDDEN_IN_LC) ──
  // Voice lists come from model_spec (SSOT: sts_voices / sts_voice); the
  // selector writes params.sts_voice and the change applies from the next
  // Start (the bridge pins voice at creation). sts_speed exists only for
  // providers whose spec marks sts_speed_capability (OpenAI) — it is never
  // offered, let alone sent, for others.
  function ensureVoiceControls() {
    const panel = $id('lc-panel');
    const controlsRow = $id('lc-controls-row');
    if (!panel || !controlsRow || $id('lc-voice-select')) return;
    // The voice/speed/websearch/cardview row lives in #lc-controls-row,
    // ABOVE the Start/Stop button (layout request).
    controlsRow.innerHTML =
      '<span id="lc-voice-wrap" class="d-inline-flex align-items-center">' +
      '<label for="lc-voice-select" class="text-secondary text-nowrap me-2" id="lc-voice-label"></label>' +
      '<select id="lc-voice-select" class="form-select form-select-sm" style="max-width: 160px;"></select>' +
      '</span>' +
      // NO d-flex here: Bootstrap's .d-flex is `display:flex !important`
      // and would beat the inline `display:none` used to hide this wrap on
      // xAI/Gemini (the same trap as the AI User row). Visibility is
      // driven exclusively by renderVoiceControls via setProperty.
      '<span id="lc-speed-wrap" class="text-secondary align-items-center" style="display:none !important;">' +
      '<label for="lc-speed-range" class="text-secondary me-2" id="lc-speed-label"></label>' +
      '<input type="range" id="lc-speed-range" min="0.25" max="1.5" step="0.05" value="1.0" style="width: 90px;">' +
      '<span id="lc-speed-value" class="text-secondary small ms-1">1.0</span>' +
      '</span>' +
      '<span id="lc-cardview-wrap" class="text-secondary d-inline-flex align-items-center">' +
      '<input type="checkbox" id="lc-cardview-toggle" class="form-check-input mt-0 me-1">' +
      '<label for="lc-cardview-toggle" class="text-secondary text-nowrap" id="lc-cardview-label"></label>' +
      '</span>' +
      '<span id="lc-tools-wrap" class="text-secondary align-items-center" style="display:none !important;">' +
      '<input type="checkbox" id="lc-tools-toggle" class="form-check-input mt-0 me-1">' +
      '<label for="lc-tools-toggle" class="text-secondary text-nowrap" id="lc-tools-label"></label>' +
      '</span>' +
      // Turn-detection selector: ONE folded control — separate
      // type/eagerness controls would show eagerness for a mode that does
      // not use it. Capability-gated to OpenAI (semantic_vad + eagerness
      // support). Labels name WHAT is judged, never API terms.
      '<span id="lc-turn-wrap" class="text-secondary align-items-center" style="display:none !important;">' +
      // text-nowrap: this label is the longest in the row, and without it the
      // label itself breaks mid-word ("ターン / 判定") once the row fills up.
      // The row already wraps as a whole (flex-wrap), so the control moves to
      // the next line instead — which reads correctly.
      '<label for="lc-turn-select" class="text-secondary text-nowrap me-2" id="lc-turn-label"></label>' +
      '<select id="lc-turn-select" class="form-select form-select-sm" style="max-width: 200px;">' +
      '<option value="" id="lc-turn-opt-silence"></option>' +
      '<option value="low" id="lc-turn-opt-low"></option>' +
      '<option value="medium" id="lc-turn-opt-medium"></option>' +
      '<option value="high" id="lc-turn-opt-high"></option>' +
      '</select>' +
      '</span>';

    $id('lc-app-label').textContent = currentAppDisplayName();

    $id('lc-voice-label').textContent = t('ui.messages.lcVoice', 'Voice');
    $id('lc-speed-label').textContent = t('ui.messages.lcSpeed', 'Speed');
    // The label names the SCOPE of the setting ("while talking"), not just
    // the mode: the toggle only governs the in-conversation display, and a
    // bare "Card view" reads as broken once the session has ended, where
    // cards are the only display there is.
    $id('lc-cardview-label').textContent = t('ui.messages.lcCardView', 'Cards while talking');
    $id('lc-tools-label').textContent = t('ui.messages.lcTools', 'Tools');
    // What the switch lets the assistant do, on the control itself.
    $id('lc-tools-wrap').title = t('ui.messages.lcToolsHint',
      "Lets the assistant check the time, run Python code, search the Library, the web, Wikipedia and Monadic Chat's manual, " +
      'read and write files of the shared folder, and make diagrams, music examples and images during the conversation.');
    $id('lc-turn-label').textContent = t('ui.messages.lcTurnDetection', 'Turn detection');
    $id('lc-turn-opt-silence').textContent = t('ui.messages.lcTurnSilence', 'By silence (default)');
    $id('lc-turn-opt-low').textContent = t('ui.messages.lcTurnLow', 'By meaning — patient');
    $id('lc-turn-opt-medium').textContent = t('ui.messages.lcTurnMedium', 'By meaning — balanced');
    $id('lc-turn-opt-high').textContent = t('ui.messages.lcTurnHigh', 'By meaning — quick');

    $on($id('lc-voice-select'), 'change', function() {
      if (typeof params !== 'undefined') {
        params['sts_voice'] = $id('lc-voice-select').value;
        // Remember the choice per provider as a saved setting (same
        // pattern as the TTS voice) — the voice sets are disjoint
        // (10/26/30), so a shared key would fall back to the default on
        // every provider switch.
        const modelElNow = $id('model');
        const specNow = (window.modelSpec && modelElNow && modelElNow.value)
          ? (window.modelSpec[modelElNow.value] || {}) : {};
        if (typeof saveSetting === 'function' && specNow.sts_provider) {
          saveSetting('lc-voice-' + specNow.sts_provider, params['sts_voice']);
        }
        if (typeof window.broadcastParamsUpdate === 'function') window.broadcastParamsUpdate('sts_voice_change');
      }
    });
    // Re-render when the model select is (re)built: at setAppMode time the
    // async dropdown may not hold the LC model yet, leaving the voice
    // selector empty (bug: OpenAI/Gemini never populated on first load).
    const modelEl = $id('model');
    if (modelEl) $on(modelEl, 'change', renderVoiceControls);
    $on($id('lc-cardview-toggle'), 'change', function() {
      if (typeof params !== 'undefined') {
        params['sts_card_view'] = $id('lc-cardview-toggle').checked;
        if (typeof window.broadcastParamsUpdate === 'function') window.broadcastParamsUpdate('sts_card_view_toggle');
      }
      applyViewMode();
    });
    $on($id('lc-tools-toggle'), 'change', function() {
      if (typeof params !== 'undefined') {
        params['sts_tools'] = $id('lc-tools-toggle').checked;
        if (typeof window.broadcastParamsUpdate === 'function') window.broadcastParamsUpdate('sts_tools_toggle');
      }
    });
    $on($id('lc-turn-select'), 'change', function() {
      if (typeof params !== 'undefined') {
        const v = $id('lc-turn-select').value;
        // One folded control drives BOTH wire keys; the silence
        // choice removes them so the MDSL default applies again.
        if (v === '') {
          delete params['sts_vad_type'];
          delete params['sts_vad_eagerness'];
        } else {
          params['sts_vad_type'] = 'semantic_vad';
          params['sts_vad_eagerness'] = v;
        }
        // Remember like the voice (a setting per provider).
        const modelElNow = $id('model');
        const specNow = (window.modelSpec && modelElNow && modelElNow.value)
          ? (window.modelSpec[modelElNow.value] || {}) : {};
        if (typeof saveSetting === 'function' && specNow.sts_provider) {
          saveSetting('lc-turn-' + specNow.sts_provider, v);
        }
        if (typeof window.broadcastParamsUpdate === 'function') window.broadcastParamsUpdate('sts_vad_turn_change');
      }
    });
    $on($id('lc-speed-range'), 'change', function() {
      const v = parseFloat($id('lc-speed-range').value);
      $id('lc-speed-value').textContent = String(v);
      if (typeof params !== 'undefined') {
        params['sts_speed'] = String(v);
        if (typeof window.broadcastParamsUpdate === 'function') window.broadcastParamsUpdate('sts_speed_change');
      }
    });
  }

  function renderVoiceControls() {
    const modelEl = $id('model');
    const model = modelEl ? modelEl.value : null;
    const spec = (window.modelSpec && model) ? (window.modelSpec[model] || {}) : {};
    const sel = $id('lc-voice-select');
    if (!sel) return;

    const appLabel = $id('lc-app-label');
    if (appLabel) appLabel.textContent = currentAppDisplayName();

    const voices = Array.isArray(spec.sts_voices) ? spec.sts_voices : [];
    // Resolve the voice in order — session param, the remembered
    // setting for THIS provider (only if the value is still offered by the
    // current model: model changes and retired voices must not resurrect
    // it), then the model_spec default.
    // EVERY candidate is checked against the current model's voice list,
    // the session param included: switching provider leaves the previous
    // provider's voice in params (the lists share no names — 10/26/30
    // distinct ids), and an unchecked param would win over this provider's
    // remembered voice and then be rejected server-side anyway.
    const offered = function(v) { return !!v && voices.indexOf(v) !== -1; };
    let current = '';
    const fromParams = (typeof params !== 'undefined' && params['sts_voice']) || '';
    if (offered(fromParams)) current = fromParams;
    if (!current && typeof savedSetting === 'function' && spec.sts_provider) {
      const remembered = savedSetting('lc-voice-' + spec.sts_provider);
      if (offered(remembered)) current = remembered;
    }
    if (!current) current = spec.sts_voice || voices[0] || '';
    // Realign the session param ONLY when we overrode a value this provider
    // cannot use — Start sends params.sts_voice, so leaving the foreign
    // value there would make the UI show one voice and the session speak
    // another. Writing it unconditionally would be worse: the default would
    // stick into params on first render and no remembered setting could ever
    // win again (caught by the restore spec).
    if (typeof params !== 'undefined' && fromParams && !offered(fromParams) && current) {
      params['sts_voice'] = current;
    }
    sel.replaceChildren();
    voices.forEach(function(v) {
      const opt = document.createElement('option');
      opt.value = v;
      opt.textContent = v;
      if (v === current) opt.selected = true;
      sel.appendChild(opt);
    });

    const wrap = $id('lc-speed-wrap');
    const speedCapable = spec.sts_speed_capability === true;
    if (wrap) {
      if (speedCapable) {
        wrap.style.removeProperty('display');
        // inline-flex, not flex: the sibling cardview wrap is a plain inline
        // span, and a block-level flex next to it shifts the baseline
        // (the checkboxes end up vertically misaligned).
        wrap.style.setProperty('display', 'inline-flex');
      } else {
        // 'important' is load-bearing: without it, an important stylesheet
        // declaration could resurrect the control on non-capable providers.
        wrap.style.setProperty('display', 'none', 'important');
      }
    }
    if (speedCapable) {
      const s = (typeof params !== 'undefined' && params['sts_speed']) || '1.0';
      $id('lc-speed-range').value = s;
      $id('lc-speed-value').textContent = s;
    }

    // Tools toggle (function calling wave 1): capability-gated, default
    // OFF. Available on all three providers — the shared search_web tool
    // covers web search everywhere, so there is no separate native search
    // toggle.
    const toolsWrap = $id('lc-tools-wrap');
    if (toolsWrap) {
      const toolsCapable = spec.sts_tools_capability === true;
      if (toolsCapable) {
        toolsWrap.style.removeProperty('display');
        toolsWrap.style.setProperty('display', 'inline-flex'); // see lc-speed-wrap
        // On unless it was turned off.
        if (typeof params !== 'undefined' && typeof params['sts_tools'] === 'undefined') params['sts_tools'] = true;
        $id('lc-tools-toggle').checked =
          typeof params !== 'undefined' &&
          (params['sts_tools'] === true || params['sts_tools'] === 'true');
      } else {
        toolsWrap.style.setProperty('display', 'none', 'important');
      }
    }

    // Turn-detection selector: capability-gated to providers whose
    // semantic mode is supported (OpenAI only). Restore order: session
    // params (validated) → remembered setting (validated) → silence default.
    const turnWrap = $id('lc-turn-wrap');
    if (turnWrap) {
      const turnCapable = spec.sts_semantic_vad_capability === true;
      if (turnCapable) {
        turnWrap.style.removeProperty('display');
        turnWrap.style.setProperty('display', 'inline-flex'); // see lc-speed-wrap
        const CHOICES = ['', 'low', 'medium', 'high'];
        const pType = (typeof params !== 'undefined' && params['sts_vad_type']) || '';
        const pEager = (typeof params !== 'undefined' && params['sts_vad_eagerness']) || '';
        let choice = '';
        if (pType === 'semantic_vad' && CHOICES.indexOf(pEager) > 0) {
          choice = pEager;
        } else if (!pType && typeof savedSetting === 'function' && spec.sts_provider) {
          const remembered = savedSetting('lc-turn-' + spec.sts_provider);
          if (remembered !== null && remembered !== undefined &&
              CHOICES.indexOf(remembered) !== -1) {
            choice = remembered;
          }
        }
        $id('lc-turn-select').value = choice;
        // Restoring the setting fires no `change`, so without this the
        // params the bridge reads stay empty and the session falls back to
        // the MDSL default — the selector would show "by meaning" while the
        // wire carries server_vad. Write the restored choice through.
        if (typeof params !== 'undefined') {
          if (choice === '') {
            delete params['sts_vad_type'];
            delete params['sts_vad_eagerness'];
          } else {
            params['sts_vad_type'] = 'semantic_vad';
            params['sts_vad_eagerness'] = choice;
          }
        }
      } else {
        // A provider without the capability must not carry a stale semantic
        // choice into its session either.
        if (typeof params !== 'undefined') {
          delete params['sts_vad_type'];
          delete params['sts_vad_eagerness'];
        }
        turnWrap.style.setProperty('display', 'none', 'important');
      }
    }

    const cv = $id('lc-cardview-toggle');
    if (cv) {
      cv.checked = typeof params !== 'undefined' &&
        (params['sts_card_view'] === true || params['sts_card_view'] === 'true');
    }
  }

  // ── Live view (non-card, default during active conversation) ──────
  // A pure DISPLAY alternative to the card stream: #discourse is hidden
  // and two zones show the previous partner utterance and the in-flight
  // one. Canon and card accumulation are UNCHANGED — Stop always
  // returns to the normal (merged) card list. All display switches use
  // setProperty('important') because Bootstrap utilities beat plain
  // inline styles (the d-flex trap).
  let livePrev = { role: null, text: '', badges: [], segments: [] };
  let liveCurrent = { role: null, text: '', badges: [], segments: [] };
  // Text of the last FINAL user transcript (stt). Partials are cumulative
  // prefixes of their eventual final, so a partial that is a prefix of this
  // is a late re-stream of an already-finalized utterance — display-only
  // noise (the whole partial stream can lag the response).
  let lastUserFinal = '';

  function cardViewEnabled() {
    return typeof params !== 'undefined' &&
      (params['sts_card_view'] === true || params['sts_card_view'] === 'true');
  }

  function liveViewWanted() {
    return lcMode && active && !cardViewEnabled();
  }

  function ensureLiveView() {
    if ($id('lc-liveview')) return;
    const discourse = $id('discourse');
    if (!discourse || !discourse.parentNode) return;
    const lv = document.createElement('div');
    lv.id = 'lc-liveview';
    lv.style.setProperty('display', 'none', 'important');
    lv.innerHTML =
      '<div id="lc-live-prev" class="lc-live-zone lc-live-prev">' +
      '<div class="lc-live-role"></div><div class="lc-live-text"></div></div>' +
      '<div id="lc-live-current" class="lc-live-zone">' +
      '<div class="lc-live-role"></div><div class="lc-live-text"></div></div>';
    discourse.parentNode.insertBefore(lv, discourse);
  }

  // Whether the view on the screen is the live one.
  let liveShown = false;

  // The params can be replaced while a conversation runs (a reset's come
  // after its Start): what arrives is drawn in the view they name now.
  function followView() {
    if (active && liveShown !== liveViewWanted()) applyViewMode();
  }

  function applyViewMode() {
    const discourse = $id('discourse');
    ensureLiveView();
    const lv = $id('lc-liveview');
    const box = $id('lc-cardview-toggle');
    if (box) box.checked = cardViewEnabled();
    if (!discourse || !lv) return;
    liveShown = liveViewWanted();
    if (liveViewWanted()) {
      discourse.style.setProperty('display', 'none', 'important');
      lv.style.removeProperty('display');
      renderLiveView();
    } else {
      lv.style.setProperty('display', 'none', 'important');
      discourse.style.removeProperty('display');
    }
  }

  // A zone's role, shown as a card shows it: the same icon, name and color.
  function renderRole(roleEl, role) {
    roleEl.replaceChildren();
    if (!role) return;
    const user = role === 'user';
    const icon = document.createElement('i');
    icon.className = 'fas ' + (user ? 'fa-face-smile' : 'fa-robot');
    const name = document.createElement('span');
    name.className = 'fw-bold ' + (user ? 'user-color' : 'assistant-color');
    name.textContent = user ? 'User' : 'Assistant';
    roleEl.append(icon, name);
  }

  // Tool badges in the live view: the same semantics as the folded
  // card — a tool-bridged exchange accumulates as ONE text with "\n\n"
  // paragraph breaks, and each tool badge anchors at the paragraph boundary
  // where the call happened. Calls awaiting their answer's first fragment
  // sit in liveToolPending; the boundary is only fixed then, because the
  // bridge utterance keeps growing until the answer response starts.
  // Badges live ON the zone entry so promotion to prev carries them along.
  let liveToolPending = []; // [{name, status}]

  // Whether the app shows how the user spoke in place of the words
  // recognized in it.
  function showsWave() {
    return !!(currentAppConfig && currentAppConfig.user_speech_display === 'waveform' && window.SpokenCard);
  }

  // The utterance whose card came: its wave goes on the zone that has it.
  function onUserSpoken(spoken) {
    const entry = [liveCurrent, livePrev].find((zone) => zone.role === 'user');
    if (!entry) return;
    entry.spoken = spoken;
    if (liveViewWanted()) renderLiveView();
  }

  function renderZone(zone, entry, highlightChar) {
    const roleEl = zone.querySelector('.lc-live-role');
    const textEl = zone.querySelector('.lc-live-text');
    if (roleEl) renderRole(roleEl, entry.role);
    // The zone takes the colors of its role's card.
    if (entry.role) { zone.dataset.role = entry.role; } else { delete zone.dataset.role; }
    if (textEl && entry.role === 'user' && showsWave()) {
      textEl.replaceChildren(window.SpokenCard.wave(entry.spoken));
      return;
    }
    if (textEl) {
      // Paragraph split: same "\n\n" semantics as the folded card.
      // The CURRENT zone may also carry the speech-highlight span.
      const paras = String(entry.text || '').split('\n\n');
      textEl.replaceChildren();
      let offset = 0;
      paras.forEach(function(para) {
        if (highlightChar !== null && highlightChar !== undefined) {
          appendParagraphWithHighlight(textEl, para, offset, highlightChar);
        } else {
          const p = document.createElement('p');
          p.textContent = para;
          textEl.appendChild(p);
        }
        offset += para.length + 2;
      });
      // Inline badges at the paragraph boundary — same helper as the card.
      if (entry.role === 'assistant' && Array.isArray(entry.badges) && entry.badges.length > 0 &&
          typeof window.insertInlineToolBadge === 'function') {
        window.insertInlineToolBadge(textEl, entry.badges);
      }
    }
  }

  function renderLiveView() {
    const prev = $id('lc-live-prev');
    const cur = $id('lc-live-current');
    // Shown once there are words in it: an empty one reads as the user's
    // turn to speak, while the conversation is still being opened.
    const lv = $id('lc-liveview');
    if (lv) lv.style.setProperty('display', liveCurrent.role ? 'block' : 'none');
    let prevEntry = livePrev;
    // Zone invariant: never show one utterance in both zones — a
    // same-role prev whose text is a prefix of (or equal to) the current
    // zone's text is a stale copy, so the prev zone stays empty.
    if (prevEntry.role && prevEntry.role === liveCurrent.role &&
        liveCurrent.text.startsWith(prevEntry.text)) {
      prevEntry = { role: null, text: '', badges: [], segments: [] };
    }
    if (prev) renderZone(prev, prevEntry);
    if (cur) renderZone(cur, liveCurrent,
      liveCurrent.role === 'assistant' ? lastHighlightChar : null);
  }

  // Replace semantics (each stt_partial / stt carries the whole utterance
  // so far); a role change promotes the finished side to prev.
  // isFinal marks the completed transcript (stt) vs a streaming partial.
  function liveSet(role, text, isFinal) {
    // Late-duplicate guard: a partial that is a prefix of the last FINAL
    // transcript is a re-stream of that same (already shown) utterance.
    // Acting on it would promote the in-flight assistant zone for no reason
    // (the original resume-swap bug: assistant text lost its beginning).
    if (role === 'user' && !isFinal && liveCurrent.role === 'assistant' &&
        lastUserFinal && text && lastUserFinal.startsWith(text)) {
      return;
    }
    if (liveCurrent.role && liveCurrent.role !== role) livePromote();
    liveCurrent = { role: role, text: text, badges: [], segments: [],
                    final: role === 'user' ? !!isFinal : true };
    if (role === 'user' && isFinal) lastUserFinal = text;
    // A new current zone starts with a fresh segment map; the assistant
    // zone that was just promoted KEEPS its map (segments live on the
    // zone), so a resume-swap can restore the highlight afterwards.
    lastHighlightChar = null;
    highlightSegmentId = null;
    if (liveViewWanted()) renderLiveView();
  }

  // Append semantics for assistant streaming fragments; is_first starts a
  // fresh accumulation (barge-in / new response) — EXCEPT the first
  // fragment of a tool's ANSWER, which continues the same accumulation as
  // a new paragraph (mirroring the server-side fold). The server marks
  // that fragment with tool_break: is_first is turn-scoped upstream,
  // so a tool continuation — same turn, new response — carries is_first on
  // NO provider, and inferring the boundary here goes wrong (badge at the
  // bottom, bridge and answer run together).
  //
  // segmentId marks the upstream response this text belongs to;
  // each zone carries its own segment map (`segments`) recording where
  // each segment starts in the zone text, so the speech highlight survives
  // the zone being promoted to prev and swapped back.
  let lastHighlightChar = null; // freeze target during silence / barge-in
  let highlightSegmentId = null; // segment the floor above belongs to

  function noteSegment(zone, segmentId, startChar) {
    if (!segmentId || !zone) return;
    if (!Array.isArray(zone.segments)) zone.segments = [];
    const last = zone.segments[zone.segments.length - 1];
    if (!last || last.id !== segmentId) {
      zone.segments.push({ id: segmentId, startChar: startChar });
    }
  }

  function liveAppend(role, delta, isFirst, segmentId, toolBreak) {
    if (isFirst || (toolBreak && role === 'assistant')) {
      // The tool-continuation zone can also sit in PREV — on
      // Gemini the late user-final arrives between the call and the answer
      // and promotes the badge-only zone out of current. Pull it back so
      // the answer continues in the zone that holds the badges.
      let zone = null;
      if (role === 'assistant' && (liveToolPending.length > 0 || toolBreak)) {
        if (liveCurrent.role === 'assistant' &&
            (liveCurrent.text.trim() !== '' || liveCurrent.badges.length > 0)) {
          zone = liveCurrent;
        } else if (livePrev.role === 'assistant' && livePrev.badges.length > 0 &&
                   livePrev.text.trim() === '') {
          zone = livePrev;
          livePrev = liveCurrent.role ? liveCurrent
            : { role: null, text: '', badges: [], segments: [] };
          liveCurrent = zone;
        }
      }
      if (zone) {
        // Tool-bridged continuation: anchor each pending call
        // at the boundary (= the bridge paragraph count) and keep
        // accumulating instead of resetting — otherwise the live view would
        // show only the answer while the card shows the folded whole.
        const hasText = zone.text.trim() !== '';
        const at = hasText ? zone.text.split('\n\n').length : 0;
        liveToolPending.forEach(function(p) {
          // A badge drawn when the call STARTED already sits at this
          // boundary — update its status rather than adding a second badge.
          // Its `at` was fixed when the call started, but the
          // paragraph count only settles now — refresh the position too.
          const existing = p.call_id &&
            zone.badges.find(function(b) { return b.call_id === p.call_id; });
          if (existing) {
            existing.status = p.status;
            existing.at = at;
          } else {
            zone.badges.push({ name: p.name, status: p.status, at: at, call_id: p.call_id });
          }
        });
        liveToolPending = [];
        noteSegment(zone, segmentId, hasText ? zone.text.length + 2 : 0);
        zone.text = hasText ? zone.text + '\n\n' + delta : delta;
      } else {
        // Not the tool's answer (user barged in first, or an unrelated
        // response): the anchor is lost, discard the pending calls.
        liveToolPending = [];
        if (liveCurrent.role && liveCurrent.role !== role) livePromote();
        lastHighlightChar = null; // a new response starts a new highlight
        highlightSegmentId = null;
        liveCurrent = { role: role, text: delta, badges: [], segments: [] };
        noteSegment(liveCurrent, segmentId, 0);
      }
    } else if (liveCurrent.role === role) {
      noteSegment(liveCurrent, segmentId, liveCurrent.text.length);
      liveCurrent.text += delta;
    } else if (livePrev.role === role && livePrev.text !== '') {
      if (liveCurrent.role === 'user' && !liveCurrent.final) {
        // The partial stream of the CURRENT turn is still arriving (it lags
        // the response). Moving a NON-FINAL user zone to
        // prev would (a) put a partial in the final-only prev slot and
        // (b) ping-pong on every fragment/partial pair. Instead the
        // response keeps accumulating in prev and the user's transcript
        // stays in current until its stt (final) lands.
        noteSegment(livePrev, segmentId, livePrev.text.length);
        livePrev.text += delta;
      } else {
        // Resume-swap: a LATE stt_partial for a FINALIZED utterance briefly
        // promotes the in-flight assistant stream to prev (restarting here
        // would lose the assistant text's beginning). The response is still in
        // flight — swap prev back into current and keep accumulating instead
        // of restarting from this fragment. The interleaved user text moves
        // to prev, so nothing is lost. The zone brings its segment map with
        // it, so a new segment starting here anchors at the RESUMED
        // text's end — not at 0, which mapped the highlight onto text that
        // was already spoken.
        const base = livePrev.text.length;
        const resumed = { role: role, text: livePrev.text + delta,
                          badges: livePrev.badges || [],
                          segments: livePrev.segments || [] };
        livePrev = { role: liveCurrent.role, text: liveCurrent.text,
                     badges: liveCurrent.badges || [],
                     segments: liveCurrent.segments || [] };
        liveCurrent = resumed;
        noteSegment(liveCurrent, segmentId, base);
      }
    } else {
      if (liveCurrent.role) livePromote();
      liveCurrent = { role: role, text: delta, badges: [], segments: [] };
      noteSegment(liveCurrent, segmentId, 0);
    }
    if (liveViewWanted()) renderLiveView();
  }

  function livePromote() {
    if (liveCurrent.role) livePrev = liveCurrent;
    liveCurrent = { role: null, text: '', badges: [], segments: [] };
  }

  function liveReset() {
    livePrev = { role: null, text: '', badges: [], segments: [] };
    liveCurrent = { role: null, text: '', badges: [], segments: [] };
    liveToolPending = [];
    lastUserFinal = '';
    lastHighlightChar = null;
    highlightSegmentId = null;
  }

  function renderControls() {
    const label = $id('lc-toggle-label');
    const btn = $id('lc-toggle');
    if (!label || !btn) return;
    // The button carries only the ACTION (start/stop label + trailing
    // action icon); the app identity (tower + name) is the plain-text
    // lc-app-label next to it (layout request).
    const action = $id('lc-action-icon');
    if (active) {
      label.textContent = t('ui.messages.lcStop', 'End live conversation');
      btn.classList.add('btn-lc-live');
      if (action) action.className = 'fas fa-stop ms-2';
    } else {
      label.textContent = t('ui.messages.lcStart', 'Start live conversation');
      btn.classList.remove('btn-lc-live');
      if (action) action.className = 'fas fa-play ms-2';
    }
  }

  // ── The wave: how loud the microphone was, newest at the right ──────
  // Each bar is one chunk of sound given to the conversation; where the
  // sound does not reach it the bars are dots.
  const WAVE_BARS = 25;
  let wave = [];

  function drawWave() {
    const canvas = $id('lc-wave');
    if (!canvas) return;
    canvas.hidden = !active;
    const context = active ? canvas.getContext('2d') : null;
    if (!context) return;
    const step = canvas.width / WAVE_BARS;
    context.clearRect(0, 0, canvas.width, canvas.height);
    context.fillStyle = getComputedStyle(canvas).color;
    for (let i = 0; i < WAVE_BARS; i++) {
      const height = 3 + (wave[i] || 0) * (canvas.height - 3);
      context.fillRect(i * step, (canvas.height - height) / 2, step / 2, height);
    }
  }

  // A chunk's loudness (0 to 1) as the ear takes it: speech near a
  // microphone (about -50 to -14 dB) fills the height.
  function waveOf(rms) {
    return rms > 0 ? Math.min(1, Math.max(0, (20 * Math.log10(rms) + 50) / 36)) : 0;
  }

  function addToWave(rms) {
    wave = wave.concat(waveOf(rms)).slice(-WAVE_BARS);
    drawWave();
  }

  function resetWave() {
    wave = new Array(WAVE_BARS).fill(0);
    drawWave();
  }

  // busy: the line says what is being waited for, and turns while it is.
  function setStatus(text, busy) {
    const el = $id('lc-status');
    if (!el) return;
    el.textContent = text || '';
    if (!busy || !text) return;
    const turning = document.createElement('i');
    turning.className = 'fas fa-spinner fa-spin me-2';
    turning.setAttribute('aria-hidden', 'true');
    el.prepend(turning);
  }

  // ── App-mode switch ────────────────────────────────────────────────
  let currentAppConfig = null;

  function currentAppDisplayName() {
    return (currentAppConfig && (currentAppConfig.display_name || currentAppConfig.app_name)) ||
      'Live Conversation';
  }

  function setAppMode(appConfig) {
    const on = !!(appConfig && (appConfig.speech_to_speech === true || appConfig.speech_to_speech === 'true'));
    if (lcMode && !on && active) stopConversation();
    lcMode = on;
    if (on) currentAppConfig = appConfig;
    const rate = parseInt(appConfig && appConfig.sts_input_rate, 10);
    captureRate = (Number.isFinite(rate) && rate > 0) ? rate : DEFAULT_REALTIME_RATE;
    const idleSec = parseInt(appConfig && appConfig.sts_idle_stop_seconds, 10);
    idleStopMs = Number.isFinite(idleSec) && idleSec >= 0 ? idleSec * 1000 : DEFAULT_IDLE_STOP_MS;
    document.body.classList.toggle('lc-app', on);
    HIDDEN_IN_LC.forEach(function(id) {
      const el = $id(id);
      if (!el) return;
      if (on) {
        // 'important' is load-bearing: Bootstrap utility classes like
        // .d-flex are `display: flex !important`, and an important
        // stylesheet declaration beats a normal inline style — a plain
        // `style.display = 'none'` left the AI User row visible.
        el.style.setProperty('display', 'none', 'important');
      } else if (el.style.getPropertyValue('display') === 'none' &&
                 el.style.getPropertyPriority('display') === 'important') {
        // Restore ONLY what LC itself hid (none!important is LC's
        // signature). setAppMode(off) runs at the end of EVERY loadParams,
        // and an unconditional removeProperty would strip hides that other
        // code has just applied — e.g. loadParams' own $hide of
        // #model_parameters in ordinary apps.
        el.style.removeProperty('display');
      }
    });
    if (on) {
      ensurePanel();
      renderInstruction();
      ensureVoiceControls();
      renderVoiceControls();
      // Hiding the toggles is not enough: a checked auto-speech carried over
      // from another app would TTS the assistant card on top of the realtime
      // audio (double speech), and easy-submit belongs to the typed pipeline.
      ['check-auto-speech', 'check-easy-submit'].forEach(function(id) {
        const el = $id(id);
        if (el && el.checked) {
          el.checked = false;
          $dispatch(el, 'change');
        }
      });
    }
    applyViewMode();
  }

  // ── Panel instruction ──────────────────────────────────────────────
  // Client-only usage note pinned ABOVE the Start button (a discourse
  // card would be invisible in the session-start flow).
  // Shown only while the conversation is empty; never part of the canon.
  function renderInstruction() {
    const el = $id('lc-instruction');
    if (!el) return;
    const show = lcMode && !active && (window.messages || []).length === 0;
    if (show) {
      el.textContent = t('ui.messages.lcIntro',
        'Press "Start live conversation" to begin. Speaking then continues hands-free — ' +
        'turns are detected automatically. Press "End live conversation" to finish. ' +
        'Headphones are recommended.');
      el.style.removeProperty('display');
    } else {
      el.style.setProperty('display', 'none', 'important');
    }
  }

  // ── Idle auto-stop ─────────────────────────────────────────────────
  // With no speech in either direction for this long, the conversation
  // ends by itself — both a courtesy (the user walked away) and a cost
  // guard (xAI bills idle session minutes too). MDSL can override via
  // sts_idle_stop_seconds; 0 disables.
  const DEFAULT_IDLE_STOP_MS = 180000;
  let idleStopMs = DEFAULT_IDLE_STOP_MS;
  let lastActivityAt = 0;
  let idleTimer = null;

  function noteActivity() {
    lastActivityAt = Date.now();
  }

  function startIdleWatch() {
    stopIdleWatch();
    if (!idleStopMs) return;
    noteActivity();
    idleTimer = setInterval(function() {
      if (!active) return;
      if (Date.now() - lastActivityAt < idleStopMs) return;
      stopConversation();
      if (typeof setAlert === 'function') {
        setAlert("<i class='fas fa-hourglass-end'></i> " +
          t('ui.messages.lcIdleStopped', 'No speech for a while — the live conversation ended.'),
          'warning');
      }
    }, 10000);
  }

  function stopIdleWatch() {
    if (idleTimer) { clearInterval(idleTimer); idleTimer = null; }
  }

  // ── Capture ────────────────────────────────────────────────────────
  async function defaultCaptureFactory(onChunk, targetRate) {
    const stream = await navigator.mediaDevices.getUserMedia({
      audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true }
    });
    const AudioCtor = window.AudioContext || window.webkitAudioContext;
    const audioCtx = new AudioCtor();
    await audioCtx.audioWorklet.addModule('/js/monadic/audio-pcm-encoder-worklet.js');
    const source = audioCtx.createMediaStreamSource(stream);
    const workletNode = new AudioWorkletNode(audioCtx, 'pcm-encoder', {
      processorOptions: { targetRate: targetRate || DEFAULT_REALTIME_RATE, frameMs: 100 }
    });
    const silentGain = audioCtx.createGain();
    silentGain.gain.value = 0;
    source.connect(workletNode);
    workletNode.connect(silentGain);
    silentGain.connect(audioCtx.destination);
    workletNode.port.onmessage = function(event) {
      const buf = event.data;
      if (buf && buf.byteLength) onChunk(buf);
    };
    return {
      stop() {
        try { workletNode.port.onmessage = null; } catch (_) { /* noop */ }
        try { source.disconnect(); } catch (_) { /* noop */ }
        try { workletNode.disconnect(); } catch (_) { /* noop */ }
        try { silentGain.disconnect(); } catch (_) { /* noop */ }
        try { if (audioCtx.state !== 'closed') audioCtx.close(); } catch (_) { /* noop */ }
        try { stream.getTracks().forEach(tr => tr.stop()); } catch (_) { /* noop */ }
      }
    };
  }

  // ── Echo gate ──────────────────────────────────────────────────────
  // With speakers (no headphones) the assistant's own voice leaks into the
  // mic; browser AEC does not reliably cancel WebAudio output, so the
  // upstream VAD hears the leak as user speech and answers itself — a
  // self-talk cascade ("a" cards, overlapping responses). While assistant audio is actually audible (playback state,
  // not delta-arrival state), quiet chunks are dropped; direct speech is
  // louder than leakage and passes, so barge-in still works.
  // Diagnostic override from the console: window.LC_ECHO_GATE_RMS
  // (0 disables).
  const DEFAULT_ECHO_GATE_RMS = 0.015;
  let gatedChunks = 0;

  function chunkRms(buf) {
    const samples = new Int16Array(buf);
    if (samples.length === 0) return 0;
    let sum = 0;
    for (let i = 0; i < samples.length; i++) {
      const s = samples[i] / 32768;
      sum += s * s;
    }
    return Math.sqrt(sum / samples.length);
  }

  function echoGateBlocks(buf) {
    const threshold = (typeof window.LC_ECHO_GATE_RMS === 'number')
      ? window.LC_ECHO_GATE_RMS : DEFAULT_ECHO_GATE_RMS;
    if (threshold <= 0) return false;
    const sts = window.WsStsPlayback;
    if (!sts || typeof sts.isPlaying !== 'function' || !sts.isPlaying()) return false;
    if (chunkRms(buf) >= threshold) return false;
    gatedChunks += 1;
    if (gatedChunks % 50 === 1) {
      console.debug('[LiveConversation] echo gate dropped ' + gatedChunks + ' quiet chunks during playback');
    }
    return true;
  }

  function bufToBase64(buf) {
    const bytes = new Uint8Array(buf);
    const CHUNK = 0x8000;
    let binary = '';
    for (let i = 0; i < bytes.length; i += CHUNK) {
      binary += String.fromCharCode.apply(null, bytes.subarray(i, i + CHUNK));
    }
    return btoa(binary);
  }

  // ── Session lifecycle ──────────────────────────────────────────────
  async function startConversation() {
    if (active || !lcMode) return;
    if (typeof window.asksForGoneApp === 'function' && window.asksForGoneApp()) return;
    // An additional system prompt over the limit starts no conversation:
    // the settings view says so beside the field.
    const own = window.OwnInstructions;
    if (own && own.tooLong()) {
      own.render();
      return;
    }
    const chatModel = window.SttGate.selectedChatModel();

    // The greet flag carries only the toggle state. Whether this is a FRESH
    // conversation (greeting) or a resume (silent seeding) is decided
    // server-side against the canonical session[:messages] — the client-side
    // messages array can be stale and would silently suppress the greeting
    // on a genuinely fresh conversation.
    const initiateEl = $id('initiate-from-assistant');
    const greet = !!(initiateEl && initiateEl.checked);
    // The Start message as it is at the press, the additional system
    // prompt included: the conversation has that text until it is stopped.
    const start = { message: 'STS_START', chat_model: chatModel, app_name: window.SttGate.shownApp(), greet: greet, span: newSpanName() };
    if (own) own.intoParams(start);
    const mine = { name: start.span, start: start, sent: false };
    span = mine;

    active = true;
    resetWave();
    renderControls();
    setStatus(t('ui.messages.lcConnecting', 'Connecting…'), true);
    lockCards(true);
    liveReset();
    applyViewMode();
    // The answer's player is made now, on the user's press, so it is ready
    // (and allowed to sound) when the first audio comes.
    if (window.WsStsPlayback && typeof window.WsStsPlayback.prepare === 'function') window.WsStsPlayback.prepare(24000);

    let cap;
    try {
      cap = await captureFactory(function(buf) {
        // Guard against a Stop that landed while capture was starting up:
        // orphaned worklet callbacks must not stream into a stopped bridge.
        // No audio goes before the Start does: the server opens the
        // conversation on the Start, not on audio.
        if (!active || span !== mine || !mine.sent) return;
        const blocked = echoGateBlocks(buf);
        addToWave(blocked ? 0 : chunkRms(buf));
        if (blocked) return;
        window.safeWsSend({
          message: 'AUDIO_CHUNK',
          content: bufToBase64(buf),
          app_name: start.app_name,
          chat_model: chatModel
        });
      }, captureRate);
    } catch (err) {
      // No silent degradation: without the mic there is no conversation.
      console.error('[LiveConversation] capture failed:', err);
      if (span !== mine) return;
      span = null;
      active = false;
      resetWave();
      renderControls();
      lockCards(false);
      setStatus('');
      reloadFolded();
      if (typeof setAlert === 'function') {
        setAlert(`<i class='fas fa-circle-exclamation'></i> ${t('ui.messages.lcMicFailed', 'Microphone access failed. Check permissions and try again.')}`, 'error');
      }
      return;
    }

    // Stop (or RESET) can land during the await above; getUserMedia's
    // permission prompt is arbitrarily long. In that case the capture we
    // just built is an orphan: release it and do NOT open the bridge.
    // A conversation started since is another one, with its own capture.
    if (!active || span !== mine) {
      try { cap.stop(); } catch (_) { /* noop */ }
      return;
    }
    capture = cap;

    renderInstruction();
    startIdleWatch();
    startHighlightWatch();
    // The server reads the switches from the parameters it was last sent:
    // without them the conversation does not start.
    const told = typeof window.broadcastParamsUpdate === 'function' && window.broadcastParamsUpdate('sts_start') === true;
    const went = told && window.safeWsSend(start);
    if (went === true || (went && went.sent === true)) {
      mine.sent = true;
    } else {
      // The Start did not go: nothing is running, and nothing was sent with.
      endLocally();
      reloadFolded();
    }
  }

  // Stop-time consolidation folded VAD-split fragments into alternating
  // turns: the discourse is drawn again from the canon. An edit already in
  // progress must not be wiped by that (the canon is merged either way;
  // the next reload shows the folded form).
  function reloadFolded() {
    if (!reloadDue) return;
    reloadDue = false;
    if (document.querySelector('.inline-edit-textarea')) return;
    const uiLanguage = savedSetting('ui-language') || 'en';
    window.safeWsSend({ message: 'LOAD', ui_language: uiLanguage });
  }

  function newSpanName() {
    return Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 10);
  }

  // The user's Stop: the server is told, when it was told of the Start.
  function stopConversation() {
    const mine = active ? span : null;
    if (active && !mine) {
      try { window.safeWsSend({ message: 'STS_STOP' }); } catch (_) { /* socket may be gone */ }
    } else if (mine && mine.sent) {
      ended.set(mine.name, mine.start);
      if (ended.size > ENDED_KEPT) ended.delete(ended.keys().next().value);
      try { window.safeWsSend({ message: 'STS_STOP', span: mine.name }); } catch (_) { /* socket may be gone */ }
    }
    endLocally();
    // A start given up before it was sent has no answer to wait for: what
    // waited for this conversation to end is drawn now.
    if (mine && !mine.sent) reloadFolded();
  }

  // The conversation ends on the page: the microphone, the player and the
  // locks. The server is not told (it said so, or was never told).
  function endLocally() {
    // A question about running code goes with the conversation.
    clearCodeAsk();
    if (!active) return;
    active = false;
    span = null;
    stopIdleWatch();
    stopHighlightWatch();
    if (capture) { try { capture.stop(); } catch (_) { /* noop */ } capture = null; }
    const sts = window.WsStsPlayback;
    if (sts && typeof sts.stopAll === 'function') sts.stopAll();
    removeUserTemp();
    removeAbsorbedTempCard();
    resetStreamingIndicators();
    assistantTalking = false;
    greetingOver();
    resetWave();
    renderControls();
    setStatus('');
    lockCards(false);
    applyViewMode(); // always returns to the normal (merged) card list
  }

  // ── Card locking ───────────────────────────────────────────────────
  // Content is final per turn; what Stop unlocks is editability. The lock is
  // a body class so CSS can disable every card's edit/delete controls at
  // once without touching individual cards.
  function lockCards(on) {
    document.body.classList.toggle('lc-locked', on);
  }

  // ── Live user transcript (temp card) ───────────────────────────────
  // The ordinary partial display lives on the text input's overlay, which
  // this app does not have — so partials get a temp card, symmetric with the
  // assistant's streaming temp-card, replaced by the server-rendered user
  // card when the turn's transcription completes.
  function ensureUserTemp() {
    if (userTempEl && userTempEl.isConnected) return userTempEl;
    if (liveViewWanted()) return null; // live view renders user speech itself
    if (showsWave()) return null; // its words are not shown
    const discourse = $id('discourse');
    if (!discourse) return null;
    userTempEl = document.createElement('div');
    userTempEl.id = 'lc-user-temp';
    userTempEl.className = 'card mt-3 lc-user-temp';
    userTempEl.innerHTML =
      '<div class="card-header p-2 ps-3">' +
      '<span class="text-secondary"><i class="fas fa-face-smile"></i></span> ' +
      '<span class="fw-bold fs-6 user-color">User</span></div>' +
      '<div class="card-body"><div class="card-text lc-user-temp-text"></div></div>';
    discourse.appendChild(userTempEl);
    return userTempEl;
  }

  function removeUserTemp() {
    if (userTempEl) { try { userTempEl.remove(); } catch (_) { /* noop */ } userTempEl = null; }
  }

  // Ghost suppression: a streaming temp-card whose content was
  // already folded into a finalized card must not linger as a display-only
  // duplicate. A merged:false Stop skips the LOAD re-render that would
  // otherwise clear it, so Stop itself removes it. Containment is checked
  // against the card BODY (the temp-card header's "Assistant" label is not
  // part of the streamed text). A temp-card with genuinely un-absorbed
  // content (an unfinished response) stays — hiding it would lose text.
  function removeAbsorbedTempCard() {
    const temp = $id('temp-card');
    if (!temp) return;
    const tempBody = temp.querySelector('.card-text');
    const tempText = ((tempBody ? tempBody.textContent : '') || '').trim();
    if (!tempText) { temp.remove(); return; } // empty streaming shell
    const discourse = $id('discourse');
    if (!discourse) return;
    const absorbed = Array.prototype.some.call(
      discourse.querySelectorAll('.card:not(#temp-card) .card-text'),
      function(el) { return (el.textContent || '').includes(tempText); }
    );
    if (absorbed) temp.remove();
  }

  // Streaming-indicator reset: assistant text arrives as "fragment"
  // messages, and the typed pipeline's fragment path sets the RESPONDING
  // alert plus responseStarted/streamingResponse — flags only its own
  // completion path clears. Stop (user, server-side, or mirrored) IS the
  // end of the response cycle here, so clear them or the status corner
  // stays "RESPONDING" after the conversation ended. The READY alert fires
  // only when RESPONDING was actually up, so a silent Start→Stop does not
  // manufacture a status change.
  function resetStreamingIndicators() {
    const wasResponding = window.responseStarted === true;
    window.responseStarted = false;
    window.streamingResponse = false;
    if (window.UIState) {
      window.UIState.set('streamingResponse', false);
      window.UIState.set('isStreaming', false);
    }
    if (wasResponding && typeof setAlert === 'function') {
      const readyText = t('ui.messages.readyForInput', 'Ready for input');
      setAlert(`<i class='fa-solid fa-circle-check'></i> ${readyText}`, 'success');
    }
  }

  // ── Inbound message hooks (wired from websocket.js) ────────────────
  function onSttPartial(data) {
    if (!lcMode || !active) return;
    followView();
    noteActivity();
    if (liveViewWanted()) {
      // Empty carries no bubble: the server sends blank stt when it
      // suppresses a hallucinated transcript, and a blank must neither
      // promote the assistant zone nor draw an empty You bubble.
      const text = (data && data.content) || '';
      if (text.trim() !== '') liveSet('user', text, false);
      return;
    }
    const el = ensureUserTemp();
    if (!el) return;
    const textEl = el.querySelector('.lc-user-temp-text');
    if (textEl) textEl.textContent = (data && data.content) || '';
    scrollLatestIntoView();
  }

  function onStt(data) {
    if (!lcMode) return;
    followView();
    if (liveViewWanted()) {
      // Same empty-guard as onSttPartial (hallucination-suppressed blank).
      const text = (data && data.content) || '';
      if (text.trim() !== '') liveSet('user', text, true);
      return;
    }
    // The finalized user card arrives from the server as html; the live
    // preview has served its purpose.
    removeUserTemp();
    if (active) setStatus(t('ui.messages.lcListening', 'Listening…'));
  }

  function onStsVad(data) {
    if (!lcMode || !active) return;
    noteActivity();
    if (data.event === 'speech_started') {
      if (window.Workbench && typeof window.Workbench.speechStarted === 'function') window.Workbench.speechStarted();
      setStatus(t('ui.messages.lcUserSpeaking', 'You are speaking…'));
    } else if (data.event === 'speech_stopped' && !assistantTalking) {
      setStatus(t('ui.messages.lcListening', 'Listening…'));
    }
  }

  // Why the server ended the conversation by itself, where it is no error.
  function tellWhyStopped(reason) {
    const text = reason === 'idle'
      ? t('ui.messages.lcIdleStopped', 'No speech for a while — the live conversation ended.')
      : reason === 'time_limit'
        ? t('ui.messages.lcTimeLimitStopped', 'The live conversation reached its time limit and ended.')
        : null;
    if (text && typeof setAlert === 'function') {
      setAlert("<i class='fas fa-hourglass-end'></i> " + text, 'warning');
    }
  }

  function onStsSession(data) {
    if (!lcMode) return;
    // A notice that names a conversation is of that one: the one running,
    // or one stopped and not yet answered. Any other is not acted on.
    const was = data.span && ended.has(data.span) ? ended.get(data.span) : null;
    if (data.span && !was && (!span || data.span !== span.name)) return;
    switch (data.state) {
      case 'accepted': {
        // The server took the Start: the chat has the text it went with.
        const taken = was || (span && span.start);
        if (taken && window.OwnInstructions) window.OwnInstructions.sentWith(taken);
        return;
      }
      default:
        break;
    }
    if (was) {
      // What the server says of a conversation stopped here: its folded
      // messages are drawn, now or once the one running has stopped.
      if (data.state === 'stopped') {
        ended.delete(data.span);
        if (data.merged) reloadDue = true;
        if (!active) reloadFolded();
      }
      return;
    }
    switch (data.state) {
      case 'started':
        if (!active) break;
        if (data.greeting) {
          awaitGreeting();
        } else {
          setStatus(t('ui.messages.lcListening', 'Listening…'));
        }
        break;
      case 'reconnecting':
        if (active) setStatus(t('ui.messages.lcReconnecting', 'Reconnecting…'));
        break;
      case 'stopped':
        // Server-side stop (error give-up, teardown). Mirror locally so the
        // mic is not left streaming into a dead bridge.
        endLocally();
        tellWhyStopped(data.reason);
        if (data.merged) reloadDue = true;
        reloadFolded();
        break;
      default:
        break;
    }
  }

  // ── The question about running code (live_code_run: ask, closed) ────
  // Asked when the AI calls ask_to_run_code in a chat not allowed to run
  // code; shown under the conversation's controls. Only these buttons
  // answer it, with the question's id; the server keeps what it means.
  const CODE_ASK_CLOSED_MS = 4000;
  let codeAsk = null;
  let codeAskTimer = null;

  function codeAskBox() {
    ensurePanel();
    let box = $id('lc-code-ask');
    const panel = $id('lc-panel');
    if (!box && panel) {
      box = document.createElement('div');
      box.id = 'lc-code-ask';
      box.className = 'lc-code-ask';
      box.hidden = true;
      panel.append(box);
    }
    return box;
  }

  function clearCodeAsk() {
    if (codeAskTimer !== null) { clearTimeout(codeAskTimer); codeAskTimer = null; }
    codeAsk = null;
    const box = $id('lc-code-ask');
    if (box) { box.hidden = true; box.replaceChildren(); }
  }

  function textDiv(className, text) {
    const div = document.createElement('div');
    div.className = className;
    div.textContent = text;
    return div;
  }

  function answerCodeAsk(offerId, answer) {
    if (!codeAsk || codeAsk !== offerId) return;
    const box = $id('lc-code-ask');
    if (box) box.querySelectorAll('button').forEach(function(button) { button.disabled = true; });
    window.safeWsSend({ message: 'CODE_RUN_LIVE', offer_id: offerId, answer: answer });
  }

  function onCodeRun(data) {
    if (!data || typeof data.offer_id !== 'string') return;
    if (data.event === 'ask') {
      const box = codeAskBox();
      if (!box) return;
      clearCodeAsk();
      codeAsk = data.offer_id;
      const allow = document.createElement('button');
      allow.type = 'button';
      allow.className = 'btn btn-sm btn-primary';
      allow.textContent = t('ui.liveCodeRun.allow', 'Allow in this conversation');
      const skip = document.createElement('button');
      skip.type = 'button';
      skip.className = 'btn btn-sm btn-secondary';
      skip.textContent = t('ui.liveCodeRun.skip', 'Not now');
      const choices = document.createElement('div');
      choices.className = 'offer-choices';
      choices.append(allow, skip);
      box.replaceChildren(
        textDiv('lc-code-ask-question', t('ui.liveCodeRun.question', 'Allow the AI to run code and commands in this conversation?')),
        textDiv('lc-code-ask-text', t('ui.liveCodeRun.scope', 'This also holds in typed Chat. You will not be asked again for each run. Answering aloud does not allow it.') + ' ' + t('ui.aptShared', 'Packages installed with apt affect other chats in this Python container and remain after you delete the chat.')),
        choices);
      box.hidden = false;
      const id = data.offer_id;
      allow.addEventListener('click', function() { answerCodeAsk(id, 'allow'); });
      skip.addEventListener('click', function() { answerCodeAsk(id, 'decline'); });
    } else if (data.event === 'closed' && data.offer_id === codeAsk) {
      const box = $id('lc-code-ask');
      const word = { allowed: ['allowed', 'You allowed running code in this conversation.'],
                     declined: ['declined', 'Running code was set aside.'] }[data.state] ||
                   ['expired', 'The question about running code closed.'];
      clearCodeAsk();
      if (!box) return;
      box.replaceChildren(textDiv('lc-code-ask-text', t('ui.liveCodeRun.' + word[0], word[1])));
      box.hidden = false;
      codeAskTimer = setTimeout(function() {
        codeAskTimer = null;
        if (!codeAsk) { box.hidden = true; box.replaceChildren(); }
      }, CODE_ASK_CLOSED_MS);
    }
  }

  // ── Ordering + auto-scroll invariant ───────────────────────────────
  // Called by appendCard whenever a finalized card lands while in LC mode.
  // Invariant: streaming surfaces stay below every finalized card — the
  // assistant temp-card (current response) and, below it, the live user
  // transcript (an interrupting utterance is always newer than the
  // response it interrupts).
  function onCardAppended() {
    followView();
    const discourse = $id('discourse');
    if (!discourse) return;
    const temp = $id('temp-card');
    if (temp && temp.parentElement === discourse && temp.style.display !== 'none') {
      discourse.appendChild(temp);
    }
    if (userTempEl && userTempEl.parentElement === discourse) {
      discourse.appendChild(userTempEl);
    }
    scrollLatestIntoView();
  }

  // The typed pipeline's auto-scroll anchors on #chat-bottom INSIDE the
  // streaming temp-card, so card-only updates (most of LC's traffic: user
  // cards, finalized assistant cards, merges) never scrolled — the newest
  // card drifted out of view. Anchor on the last discourse element instead,
  // honoring the same auto-scroll toggle.
  function scrollLatestIntoView() {
    if (window.autoScroll === false) return;
    const discourse = $id('discourse');
    const last = discourse && discourse.lastElementChild;
    if (!last) return;
    if (typeof isElementInViewport === 'function' && isElementInViewport(last)) return;
    if (typeof last.scrollIntoView === 'function') last.scrollIntoView(false);
  }

  // In-place card text refresh: a barge-in freezes the interrupted card at
  // the transcript received so far, but the late transcript.done carries
  // the fuller text of what was actually generated (audio deltas run ahead
  // of transcript deltas). Position is preserved — re-sending html would
  // move the card to the bottom.
  function onCardText(data) {
    // Only the STS bridge emits this type; outside LC mode it is noise.
    if (!lcMode) return;
    if (!data || !data.mid) return;
    const text = String(data.content || '');
    const card = $id(data.mid);
    if (!card) return;
    const body = card.querySelector('.card-text');
    if (!body) return;
    if (data.spoken && window.SpokenCard) window.SpokenCard.draw(card, data.spoken);
    const hasTools = Array.isArray(data.tools_used) && data.tools_used.length > 0;
    const shown = Array.isArray(data.workbench_shown) ? data.workbench_shown : null;
    // The text before the lines the card keeps under it (the files shown on
    // the work screen, what it read from the Library).
    const notes = [...body.querySelectorAll(':scope > .workbench-shown-note, :scope > .workbench-look-note, :scope > .workbench-reading-note')];
    const noteChars = notes.reduce((n, el) => n + el.textContent.length, 0);
    const written = body.textContent.slice(0, body.textContent.length - noteChars);
    const grows = text.length > written.trim().length;
    // Mirror the server's grow-only rule as a client-side belt — for the
    // TEXT only. A badge-carrying update is processed even without growth
    // (a suppressed unspoken continuation can arrive as tools_used
    // alone, and the badge must still render).
    // The files the turn showed on the work screen, under its text (drawn
    // again after the text is).
    const drawShown = () => {
      if (shown && window.Workbench && typeof window.Workbench.drawShown === 'function') window.Workbench.drawShown(data.mid, shown);
      if (Array.isArray(data.library_readings) && window.Workbench && typeof window.Workbench.drawReadings === 'function') {
        window.Workbench.drawReadings(data.mid, data.library_readings);
      }
    };
    if (!grows && !hasTools) {
      drawShown();
      return;
    }
    if (grows) {
      // Paragraph split: folded text joins utterances with "\n\n" —
      // render each as its own paragraph so position-aware tool badges can
      // sit at the boundary. textContent is inherently injection-safe.
      const paraEls = text.split('\n\n').map(function(para) {
        const p = document.createElement('p');
        p.textContent = para;
        return p;
      });
      body.replaceChildren.apply(body, paraEls);
      drawShown();
      // Mirror into the live view's assistant zone (interrupted card refresh).
      if (livePrev.role === 'assistant') { livePrev.text = text; }
      if (liveCurrent.role === 'assistant') {
        liveCurrent.text = text;
        // Positioned tool entries from the fold double as the live zone's
        // badges — keeps the live view correct even when onToolCall
        // anchoring missed (e.g. live view toggled on mid-exchange).
        if (Array.isArray(data.tools_used)) {
          liveCurrent.badges = data.tools_used.filter(function(tool) {
            return tool && typeof tool.at === 'number';
          });
        }
      }
      if (liveViewWanted()) renderLiveView();
    } else if (hasTools) {
      // No text growth, but the badge set may have changed (suppressed
      // continuation) — keep the live zone's badges in sync too.
      if (liveCurrent.role === 'assistant') {
        liveCurrent.badges = data.tools_used.filter(function(tool) {
          return tool && typeof tool.at === 'number';
        });
        if (liveViewWanted()) renderLiveView();
      }
    }

    // Tools used this turn: badges in the card's text, at the paragraph
    // where the tool ran (insertInlineToolBadge).
    if (hasTools) {
      // Display layer only; canon stays plain.
      // Clear the previous inline badges first: the server re-sends the
      // UNION of tools_used on every fold, and only the growth path rebuilds
      // the body — a badge-only update (suppressed continuation) would
      // otherwise append the same badge again on each arrival.
      if (typeof window.insertInlineToolBadge === 'function') {
        body.querySelectorAll(':scope > .lc-tools-badge').forEach(function(el) { el.remove(); });
        window.insertInlineToolBadge(card, data.tools_used);
      }
    }

    // Duplicate suppression: the temp-card accumulates the same
    // continuation fragments that were just folded into this card — when
    // its content is contained in the folded text, it must not linger as
    // a second, identical card (so Stop does not leave two identical cards).
    const temp = $id('temp-card');
    if (temp) {
      const tempBody = temp.querySelector('.card-text');
      const tempText = ((tempBody ? tempBody.textContent : temp.textContent) || '').trim();
      if (tempText && text.includes(tempText)) temp.remove();
    }
  }

  // Assistant streaming hook (called from websocket.js on each fragment).
  // is_first marks the first fragment of a response so accumulation restarts
  // — except the first fragment of a tool's ANSWER, which liveAppend folds
  // into the same zone as a new paragraph (see liveAppend).
  function onAssistantFragment(data) {
    followView();
    if (!liveViewWanted()) return;
    liveAppend('assistant', (data && data.content) || '', !!(data && data.is_first),
               data && data.segment_id, !!(data && data.tool_break));
  }

  // ── Speech highlight ────────────────────────────────────────────────
  // Driven ONLY by the playback clock (WsStsPlayback.getPlaybackPosition) —
  // provider timing is never consulted. A SEGMENT is one upstream response
  // (a tool-bridged turn is two: bridge, silence, answer); the silence
  // between segments covers no playback range, so the highlight cannot
  // advance through it. Within a segment the position maps linearly onto
  // the segment's characters and the sentence containing that character is
  // marked. Live view only; card view never highlights.
  let highlightTimer = null;

  function startHighlightWatch() {
    stopHighlightWatch();
    highlightTimer = setInterval(tickHighlight, 250);
  }

  function stopHighlightWatch() {
    if (highlightTimer) { clearInterval(highlightTimer); highlightTimer = null; }
  }

  // Split `text` into sentence ranges [start, end). Delimiters follow the
  // transcript conventions of all three providers; a paragraph break also
  // ends a sentence (so a sentence never spans paragraphs).
  function sentenceRanges(text) {
    const ranges = [];
    const re = /[^。！？!?\n]+[。！？!?]?|[^\n]/g;
    let m;
    while ((m = re.exec(text)) !== null) {
      if (m[0].length > 0 && m[0].trim().length > 0) ranges.push([m.index, m.index + m[0].length]);
    }
    if (ranges.length === 0 && text.length > 0) ranges.push([0, text.length]);
    return ranges;
  }

  // Map a playback position onto a character offset in the current zone.
  function highlightCharFor(pos) {
    if (!pos || liveCurrent.role !== 'assistant') return null;
    const text = liveCurrent.text;
    if (!text) return null;
    const segs = liveCurrent.segments || [];
    let segIndex = -1;
    for (let i = segs.length - 1; i >= 0; i--) {
      if (segs[i].id === pos.segmentId) { segIndex = i; break; }
    }
    if (segIndex < 0) return null; // audio for text we have not seen — freeze
    const start = segs[segIndex].startChar;
    const end = segIndex + 1 < segs.length
      ? segs[segIndex + 1].startChar : text.length;
    const span = Math.max(end - start, 1);
    const fraction = pos.total > 0 ? Math.min(Math.max(pos.offset / pos.total, 0), 1) : 0;
    return Math.min(start + Math.floor(fraction * span), end - 1);
  }

  function tickHighlight() {
    if (!liveViewWanted() || liveCurrent.role !== 'assistant') return;
    const pb = window.WsStsPlayback;
    if (!pb || typeof pb.getPlaybackPosition !== 'function') return;
    const pos = pb.getPlaybackPosition();
    const char = pos ? highlightCharFor(pos) : null;
    // pos null (silence / barge-in): keep the last position — freeze.
    //
    // Monotonic within a segment: `total` is the audio SCHEDULED so far, and
    // deltas arrive several times faster than playback, so early in a
    // response the denominator is far too small and the fraction too large.
    // As more audio lands, total grows and a raw fraction would move the
    // highlight BACKWARD — visible as a jump back over text already spoken.
    // Speech only moves forward, so the highlight only moves forward too;
    // the reset points (new response / new zone) clear the floor.
    if (char !== null) {
      const seg = pos && pos.segmentId;
      if (seg !== highlightSegmentId) {
        highlightSegmentId = seg;
        lastHighlightChar = char;
      } else {
        lastHighlightChar = lastHighlightChar === null
          ? char : Math.max(lastHighlightChar, char);
      }
    }
    if (lastHighlightChar === null) return;
    renderLiveView();
  }

  // Wrap the sentence containing `charPos` in a .lc-speaking span during
  // paragraph construction (called from renderZone for the CURRENT zone).
  function appendParagraphWithHighlight(body, para, paraStart, charPos) {
    const ranges = sentenceRanges(para);
    let target = null;
    for (let i = 0; i < ranges.length; i++) {
      const s = paraStart + ranges[i][0];
      const e = paraStart + ranges[i][1];
      if (charPos >= s && charPos < e) { target = [ranges[i][0], ranges[i][1]]; break; }
    }
    const p = document.createElement('p');
    if (!target) {
      p.textContent = para;
    } else {
      p.appendChild(document.createTextNode(para.slice(0, target[0])));
      const span = document.createElement('span');
      span.className = 'lc-speaking';
      span.textContent = para.slice(target[0], target[1]);
      p.appendChild(span);
      p.appendChild(document.createTextNode(para.slice(target[1])));
    }
    body.appendChild(p);
  }

  // Find a tool badge by call_id in either zone (promotion can move it).
  function findToolBadge(callId) {
    if (!callId) return null;
    const zones = [liveCurrent, livePrev];
    for (let i = 0; i < zones.length; i++) {
      const badge = zones[i].badges &&
        zones[i].badges.find(function(b) { return b.call_id === callId; });
      if (badge) return badge;
    }
    return null;
  }

  // Tool-use visibility: running → status line + an immediate
  // badge (spinning) at the current paragraph boundary; done/error → update
  // THAT badge (spin off, red on error). The call_id correlates the two —
  // a name alone is ambiguous when one response repeats a tool. The badge's
  // `at` equals the anchor the answer's is_first would compute (the bridge
  // utterance does not grow between the call and the answer), so the
  // anchoring path only flips its status, never adds a second badge.
  // liveToolPending (the fold-continuation decision) is a separate concern
  // and unchanged.
  function onToolCall(data) {
    if (!lcMode || !active) return;
    noteActivity();
    const name = (data && data.name) || '';
    if (!name) return;
    const callId = (data && data.call_id) || '';
    if (data.status === 'running') {
      liveToolPending.push({ name: name, status: 'done', call_id: callId });
      if (callId && !findToolBadge(callId)) {
        // Gemini finalizes the user turn only when the model starts
        // answering, so during the call the current zone is still USER —
        // there is no assistant zone to hold the badge (OpenAI/xAI open one
        // with a bridge utterance). Open an empty assistant zone for the
        // badge alone; the answer continues into this same zone.
        if (liveCurrent.role !== 'assistant') {
          if (liveCurrent.role) livePromote();
          liveCurrent = { role: 'assistant', text: '', badges: [] };
        }
        liveCurrent.badges.push({
          name: name, status: 'running', call_id: callId,
          at: liveCurrent.text.trim() !== '' ? liveCurrent.text.split('\n\n').length : 0
        });
      }
      setStatus(t('ui.messages.lcToolUsing', 'Using {tool}…').replace('{tool}', name));
    } else {
      const newStatus = data.status === 'error' ? 'error' : 'done';
      const entry = (callId && liveToolPending.find(function(p) { return p.call_id === callId; })) ||
        liveToolPending.find(function(p) { return p.name === name; });
      if (entry) entry.status = newStatus;
      // The badge may live in either zone (promotion can have moved it).
      const badge = findToolBadge(callId);
      if (badge) badge.status = newStatus;
    }
    if (liveViewWanted()) renderLiveView();
  }

  function awaitGreeting() {
    greetingOver();
    greetingTimer = setTimeout(function() {
      greetingTimer = null;
      if (active && !assistantTalking) setStatus(t('ui.messages.lcListening', 'Listening…'));
    }, GREETING_WAIT_MS);
  }

  function greetingOver() {
    if (greetingTimer !== null) { clearTimeout(greetingTimer); greetingTimer = null; }
  }

  function onAssistantAudio() {
    if (!lcMode || !active) return;
    greetingOver();
    noteActivity();
    assistantTalking = true;
    setStatus(t('ui.messages.lcAssistantSpeaking', 'Assistant is speaking…'));
  }

  function onAssistantAudioEnd() {
    if (!lcMode) return;
    assistantTalking = false;
    if (active) setStatus(t('ui.messages.lcListening', 'Listening…'));
  }

  const ns = {
    setAppMode: setAppMode,
    startConversation: startConversation,
    stopConversation: stopConversation,
    onSttPartial: onSttPartial,
    onStt: onStt,
    onStsVad: onStsVad,
    onStsSession: onStsSession,
    onCardText: onCardText,
    onCardAppended: onCardAppended,
    onUserSpoken: onUserSpoken,
    onAssistantFragment: onAssistantFragment,
    onToolCall: onToolCall,
    onCodeRun: onCodeRun,
    refreshControls: renderVoiceControls,
    onAssistantAudio: onAssistantAudio,
    onAssistantAudioEnd: onAssistantAudioEnd,
    isActive: function() { return active; },
    isLcMode: function() { return lcMode; },
    // Test seams
    _setCaptureFactory: function(fn) { captureFactory = fn || defaultCaptureFactory; },
    _reset: function() {
      if (capture) { try { capture.stop(); } catch (_) { /* noop */ } }
      capture = null; active = false; lcMode = false; assistantTalking = false; span = null; ended.clear(); reloadDue = false;
      clearCodeAsk();
      stopIdleWatch();
      stopHighlightWatch();
      removeUserTemp();
      idleStopMs = DEFAULT_IDLE_STOP_MS;
      liveReset();
      applyViewMode(); // restore discourse on teardown paths too
      document.body.classList.remove('lc-app', 'lc-locked');
    },
    // Speech-highlight test seams
    _tickHighlight: tickHighlight,
    _highlightCharFor: highlightCharFor,
    _liveSegments: function() { return liveCurrent.segments || []; }
  };

  window.LiveConversation = ns;

  // Support for Jest testing environment (CommonJS)
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = ns;
  }
})();

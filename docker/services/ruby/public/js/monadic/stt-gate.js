/**
 * STT capability gate for Monadic Chat.
 *
 * Extracted from recording.js so the same function is reachable from
 * both the bundle (via window.SttGate) and Jest (via require). Before
 * this split, recording.js could not be required directly under jsdom
 * because it attaches DOM listeners at top level, so the test file
 * duplicated the function body and the two had to be hand-kept in
 * sync. The standalone module removes that drift risk.
 *
 * The server streams to OpenAI and to Google (RealtimeSttWire). A model of
 * another provider must ALWAYS use the batch path — never realtime, not
 * even via the debug back door, which is for OpenAI models only. Which provider owns a model comes from its
 * `stt_provider` declaration in model_spec.js, the same source the Ruby
 * batch router reads.
 *
 * Decision policy (single source of truth):
 *   0. If the selected STT model is of a provider the server does not
 *      stream to, return false immediately.
 *   1. If the selected STT model declares
 *      `supports_realtime_streaming: true` in model_spec.js, streaming
 *      is on.
 *   2. Otherwise the `localStorage.stt_realtime` debug back door (`'1'`
 *      to force on) decides. This exists for development against
 *      future OpenAI streaming models before their spec entry lands.
 *   3. If checks fail or the surrounding env is incomplete
 *      (no #stt-model element, no window.modelSpec, localStorage
 *      access throws), the gate returns false — batch STT is always
 *      a safe fallback.
 */
(function() {
'use strict';

// Provider-routing prefixes for NON-OpenAI STT models. Used only for models
// that carry no `stt_provider` declaration in model_spec.js — a user-defined
// model, or a provider variant selected before its catalog entry lands. Kept
// in step with the Ruby fallback (`ModelSpec.stt_provider_from_name`) by
// test/frontend/stt-gate-prefix-parity.test.js.
const NON_OPENAI_STT_PREFIXES = ['gemini-', 'scribe', 'cohere-transcribe', 'voxtral', 'xai-stt', 'muse-voice-transcribe'];

// A declaration in model_spec.js wins over the model's name; see the STT
// metadata section there for why the name alone cannot decide this.
function isOpenAiSttModel(model) {
  if (!model) return false;
  const spec = (typeof window !== 'undefined' && window.modelSpec) ? window.modelSpec[model] : null;
  const declared = spec && spec.stt_provider;
  if (typeof declared === 'string' && declared) return declared === 'openai';
  return !NON_OPENAI_STT_PREFIXES.some(function(prefix) { return model.indexOf(prefix) === 0; });
}

function isRealtimeSttEnabled() {
  const sttModelEl = (typeof $id === 'function') ? $id('stt-model') : document.getElementById('stt-model');
  const model = sttModelEl ? sttModelEl.value : '';
  const spec = (typeof window !== 'undefined' && window.modelSpec && window.modelSpec[model]) || {};
  const openAi = isOpenAiSttModel(model);
  if (!openAi && spec.stt_provider !== 'gemini') return false;
  if (spec.supports_realtime_streaming) return true;
  if (!openAi) return false;
  try { return localStorage.getItem('stt_realtime') === '1'; }
  catch (_) { return false; }
}

// The sample rate the recording is sent at: the one the transcription model
// takes, or the usual one while the chat model listens itself.
function streamingInputRate(sttModel) {
  const spec = (typeof window !== 'undefined' && window.modelSpec && window.modelSpec[sttModel]) || {};
  return (!isStsModelSelected() && spec.stt_input_rate) || 24000;
}

// The chat model selected on the page. Sent with each audio message: the
// server chooses between transcription and speech-to-speech by it.
function selectedChatModel() {
  const modelEl = (typeof $id === 'function') ? $id('model') : document.getElementById('model');
  return modelEl ? modelEl.value : '';
}

// The app shown on the page. Sent with what begins or feeds a live
// conversation: the server refuses it for a chat of another app.
function shownApp() {
  const appsEl = document.getElementById('apps');
  return appsEl ? appsEl.value : '';
}

// ─── Speech-to-speech session gate ───
//
// True when the selected CHAT model runs a speech-to-speech session
// (`supports_speech_to_speech` in model_spec.js). Distinct from
// isRealtimeSttEnabled(), which gates on the STT model: an STS session
// streams AUDIO_CHUNK regardless of which STT model is selected, because
// the server routes those chunks to the STS bridge based on the chat
// model (websocket.rb route_audio_mode) and never consults the STT
// setting. Gating streaming on the STT model alone left STS unreachable
// for anyone whose STT model happened to be a batch one — the recording
// path sent a one-shot AUDIO, the transcript went through the ordinary
// chat pipeline, and the realtime-only model failed at request time.
function isStsModelSelected() {
  const model = selectedChatModel();
  if (!model) return false;
  return !!(typeof window !== 'undefined' && window.modelSpec
    && window.modelSpec[model]
    && window.modelSpec[model].supports_speech_to_speech);
}

// ─── STT select empty state ───
//
// Every #stt-model option ships disabled and is enabled per verified
// API key by three different handlers (ws-connection-handler.js for
// OpenAI, ws-app-data-handlers.js for Gemini/ElevenLabs, monadic.js
// for Mistral/Cohere/xAI). When NO key is present the select used to
// display the first disabled OpenAI option as if it were usable. A
// hidden placeholder option (value="") now owns that state, and a
// MutationObserver keeps it in sync with option enablement so no
// enable/disable call site needs to know about it.

// Whether the selector offers a model to transcribe with: one enabled by a
// key. Voice input has nothing to send to without one (a live conversation
// does not use the selector; see isStsModelSelected).
function isSttModelAvailable() {
  const sel = (typeof $id === 'function') ? $id('stt-model')
    : (typeof document !== 'undefined' ? document.getElementById('stt-model') : null);
  if (!sel) return false;
  return Array.from(sel.options).some(function(o) { return !o.disabled && o.value !== ''; });
}

function updateSttEmptyState() {
  const sel = (typeof $id === 'function') ? $id('stt-model')
    : (typeof document !== 'undefined' ? document.getElementById('stt-model') : null);
  if (!sel) return;
  const enabled = Array.from(sel.options).filter(function(o) {
    return !o.disabled && o.value !== '';
  });
  if (enabled.length === 0) {
    // Nothing usable — show the placeholder instead of a random
    // disabled model name. Only when a placeholder option exists:
    // setting value='' with no matching option would leave the select
    // blank (selectedIndex -1), the very defect this code prevents.
    const placeholder = Array.from(sel.options).find(function(o) {
      return o.value === '';
    });
    if (placeholder) sel.value = '';
    return;
  }
  // The model the user chose, once its key enables it; until then, and
  // without a choice, the first enabled one. The keys are confirmed one
  // after another, so the selection is decided anew each time.
  const chosen = typeof savedSetting === 'function' ? savedSetting('stt-model') : null;
  const target = (enabled.find(function(o) { return o.value === chosen; }) || enabled[0]).value;
  if (sel.value === target) return;
  sel.value = target;
  choosing = true;
  try {
    if (typeof $dispatch === 'function') {
      $dispatch(sel, 'change');
    } else {
      sel.dispatchEvent(new Event('change', { bubbles: true }));
    }
  } finally {
    choosing = false;
  }
}

// Whether the change under way is the page's own, not the user's choice
// (it is not saved).
let choosing = false;
function isSttChosenByPage() {
  return choosing;
}

function initSttEmptyStateObserver() {
  const sel = (typeof $id === 'function') ? $id('stt-model')
    : (typeof document !== 'undefined' ? document.getElementById('stt-model') : null);
  if (!sel || typeof MutationObserver === 'undefined') return;
  updateSttEmptyState();
  const observer = new MutationObserver(function() { updateSttEmptyState(); });
  observer.observe(sel, { attributes: true, subtree: true, attributeFilter: ['disabled'] });
}

if (typeof document !== 'undefined') {
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', initSttEmptyStateObserver);
  } else {
    initSttEmptyStateObserver();
  }
}

const SttGate = { isRealtimeSttEnabled, streamingInputRate, selectedChatModel, isStsModelSelected, isSttModelAvailable, updateSttEmptyState, isSttChosenByPage, initSttEmptyStateObserver, shownApp };

if (typeof window !== 'undefined') {
  window.SttGate = SttGate;
}
if (typeof module !== 'undefined' && module.exports) {
  module.exports = SttGate;
}
})();

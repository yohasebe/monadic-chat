/**
 * Show Thinking ⇄ Reasoning Effort link.
 *
 * Some models (OpenAI gpt-5.x family, and any spec whose reasoning_effort
 * enumeration includes "none") produce NO reasoning at all while the effort
 * is "none". Turning the "Show Thinking" toggle ON in that state is a silent
 * contradiction: the user asked to see the model's thinking, but the model
 * is configured not to think, so the panel never appears and nothing
 * explains why.
 *
 * This module resolves the contradiction in the direction the user
 * expressed intent: switching Show Thinking ON while effort is "none" bumps
 * the effort to the model's lowest thinking level (the first non-"none"
 * entry of the spec's own enumeration, so the order stays SSOT-driven).
 * Switching Show Thinking OFF never touches the effort — reasoning affects
 * answer quality, not just display, so hiding the panel must not silently
 * degrade the model.
 *
 * Standalone module (same pattern as stt-gate.js) so the decision logic is
 * unit-testable via require() without dragging in monadic.js.
 */
(function () {
'use strict';

// Decide the effort value to switch to when Show Thinking turns ON.
// Returns the replacement effort string, or null when no change is needed
// (model doesn't declare reasoning_effort, its enumeration has no "none",
// or the current value is already a thinking level).
function effortBumpForThinking(spec, currentEffort) {
  if (!spec || !Array.isArray(spec.reasoning_effort)) return null;
  const options = spec.reasoning_effort[0];
  if (!Array.isArray(options) || !options.includes('none')) return null;
  if (currentEffort !== 'none') return null;
  const firstThinking = options.find(function (o) { return o !== 'none'; });
  return firstThinking || null;
}

// True when the model's declared enumeration includes "none" and the current
// effort IS "none" — i.e. the model will produce no reasoning, so a checked
// Show Thinking toggle would be a silent contradiction.
function effortSuppressesThinking(spec, currentEffort) {
  if (!spec || !Array.isArray(spec.reasoning_effort)) return false;
  const options = spec.reasoning_effort[0];
  if (!Array.isArray(options) || !options.includes('none')) return false;
  return currentEffort === 'none';
}

// How the Show Thinking toggle starts. What the app or the user set is kept.
// With nothing set, the thinking is shown, except with Ollama, where the
// toggle also decides whether the model thinks at all and thinking is slow.
function showThinkingAtStart(setting, provider) {
  if (setting !== undefined && setting !== null) return setting !== false && setting !== 'false';
  return provider !== 'Ollama';
}

function getEl(id) {
  return (typeof $id === 'function') ? $id(id) : document.getElementById(id);
}

// What the app or the user set for the app shown, or how it starts without.
function wantsThinking(settings, apps) {
  const app = (apps || {})[settings.app_name] || {};
  const provider = typeof window.getProviderFromGroup === 'function' ? window.getProviderFromGroup(app.group || settings.group) : undefined;
  return showThinkingAtStart(settings.show_thinking ?? app.show_thinking, provider);
}

// Shows the toggle for a model that thinks, as wanted. It is off while the
// model gives no thinking to show: with the effort at "none", and with a
// provider that returns none of it (hides_thinking), where it cannot be
// turned on and says why. What is wanted stays (settings.show_thinking), for
// another effort or model. Live Conversation has no thinking to show.
function setShowThinking(spec, wanted) {
  const toggle = getEl('show-thinking');
  const container = getEl('thinking-display-container');
  if (!toggle || !container) return;
  const thinks = !!(spec && (spec.supports_thinking || spec.reasoning_effort));
  if (!document.body.classList.contains('lc-app')) container.style.display = thinks ? '' : 'none';
  const withheld = !!(spec && spec.hides_thinking);
  const effort = getEl('reasoning-effort');
  toggle.disabled = withheld;
  toggle.checked = wanted && !withheld && !effortSuppressesThinking(spec, effort && effort.value);
  if (withheld) {
    const key = 'ui.showThinkingUnavailable';
    const text = typeof webUIi18n !== 'undefined' ? webUIi18n.t(key) : key;
    container.dataset.i18nTitle = key;
    container.title = text === key ? "This provider does not return the model's thinking." : text;
  } else {
    delete container.dataset.i18nTitle;
    container.removeAttribute('title');
  }
}

// Wire both directions of the link. Idempotent: safe to call more than once.
//  - Show Thinking turned ON while effort is "none"  → bump effort to the
//    model's lowest thinking level (user intent: see the reasoning).
//  - Effort changed → the toggle is off at "none", and as wanted otherwise.
// What the user chose is told to the server at once, with the effort that
// goes with it. Turning Show Thinking OFF never touches the effort: reasoning
// affects answer quality, not just display.
function wireShowThinkingEffortLink() {
  const specOfModel = function () {
    const modelEl = getEl('model');
    return modelEl && window.modelSpec ? window.modelSpec[modelEl.value] : null;
  };
  const settings = function () { return typeof params !== 'undefined' && params ? params : {}; };

  const toggle = getEl('show-thinking');
  if (toggle && !toggle._mcEffortLinkWired) {
    toggle._mcEffortLinkWired = true;
    toggle.addEventListener('change', function () {
      settings().show_thinking = toggle.checked;
      const effortEl = getEl('reasoning-effort');
      const bump = toggle.checked && effortEl ? effortBumpForThinking(specOfModel(), effortEl.value) : null;
      if (bump) {
        effortEl.value = bump;
        // Like a user's choice: the settings and the model's label follow, and the server is told.
        effortEl.dispatchEvent(new Event('change', { bubbles: true }));
      } else if (typeof window.broadcastParamsUpdate === 'function') {
        window.broadcastParamsUpdate('show_thinking_toggle');
      }
    });
  }

  const effort = getEl('reasoning-effort');
  if (effort && !effort._mcEffortLinkWired) {
    effort._mcEffortLinkWired = true;
    effort.addEventListener('change', function () {
      setShowThinking(specOfModel(), wantsThinking(settings(), window.apps));
    });
  }
}

const ThinkingEffortLink = {
  effortBumpForThinking,
  effortSuppressesThinking,
  showThinkingAtStart,
  wantsThinking,
  setShowThinking,
  wireShowThinkingEffortLink
};

if (typeof window !== 'undefined') {
  window.ThinkingEffortLink = ThinkingEffortLink;
  if (typeof document !== 'undefined') {
    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', wireShowThinkingEffortLink);
    } else {
      wireShowThinkingEffortLink();
    }
  }
}
if (typeof module !== 'undefined' && module.exports) {
  module.exports = ThinkingEffortLink;
}
})();

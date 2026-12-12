/**
 * Saved Settings for Monadic Chat
 *
 * Display and speech preferences (theme, layout, TTS provider and voice,
 * languages) kept in this browser for the next visit, in the storage of
 * this page's own origin. A page served from another port cannot read or
 * write it.
 *
 * A mark that should last only as long as the window does (the intentional
 * stop) is kept for the session instead.
 */
(function() {
'use strict';

// Saved settings are told apart from the page's other storage by this
// prefix, so that they can be carried over a reset of the Web UI.
var PREFIX = 'setting:';

function store(kind) {
  try {
    return window[kind] || null;
  } catch (_) {
    return null;
  }
}

/**
 * Save a setting for the next visit.
 * @param {string} name - Setting name
 * @param {string} value - Setting value
 */
function saveSetting(name, value) {
  try {
    store('localStorage').setItem(PREFIX + name, value == null ? "" : String(value));
  } catch (err) {
    console.warn('Failed to save setting "' + name + '":', err && err.message);
  }
}

/**
 * The saved value of a setting.
 * @param {string} name - Setting name
 * @returns {string|null} The value, or null when nothing is saved
 */
function savedSetting(name) {
  try {
    var value = store('localStorage').getItem(PREFIX + name);
    return value === "" ? null : value;
  } catch (err) {
    console.warn('Failed to read setting "' + name + '":', err && err.message);
    return null;
  }
}

/**
 * Forget a saved setting.
 * @param {string} name - Setting name
 */
function forgetSetting(name) {
  try {
    store('localStorage').removeItem(PREFIX + name);
  } catch (err) {
    console.warn('Failed to forget setting "' + name + '":', err && err.message);
  }
}

/**
 * Every saved setting, as JSON, for the desktop app to carry over a reset
 * of the Web UI (which clears the page's storage).
 * @returns {string}
 */
function savedSettingsSnapshot() {
  var all = {};
  try {
    var storage = store('localStorage');
    for (var i = 0; i < storage.length; i++) {
      var key = storage.key(i);
      if (key && key.indexOf(PREFIX) === 0) all[key.slice(PREFIX.length)] = storage.getItem(key);
    }
  } catch (_) { /* what was read so far */ }
  return JSON.stringify(all);
}

/**
 * Put back the settings of a snapshot.
 * @param {string} snapshot - What savedSettingsSnapshot returned
 */
function restoreSavedSettings(snapshot) {
  var all;
  try { all = JSON.parse(snapshot); } catch (_) { return; }
  if (!all || typeof all !== 'object' || Array.isArray(all)) return;
  Object.keys(all).forEach(function(name) {
    if (typeof all[name] === 'string') saveSetting(name, all[name]);
  });
}

/**
 * Keep a mark until this window closes.
 * @param {string} name - Mark name
 */
function markForSession(name) {
  try { store('sessionStorage').setItem(name, 'true'); } catch (_) { /* the mark is not kept */ }
}

/**
 * Whether a mark was kept in this window.
 * @param {string} name - Mark name
 * @returns {boolean}
 */
function markedForSession(name) {
  try { return store('sessionStorage').getItem(name) === 'true'; } catch (_) { return false; }
}

/**
 * Drop a mark.
 * @param {string} name - Mark name
 */
function forgetForSession(name) {
  try { store('sessionStorage').removeItem(name); } catch (_) { /* nothing to drop */ }
}

/**
 * Whether the server was stopped on purpose, so that reconnecting stays
 * quiet until it is back.
 * @returns {boolean}
 */
function stoppedOnPurpose() {
  return markedForSession('silent_reconnect');
}

/**
 * Load saved values and apply them to form elements.
 * Handles TTS provider, voice, speed, and ASR language settings.
 */
function applySavedSettings() {
  var properties = ["tts-provider", "tts-voice", "elevenlabs-tts-voice", "mistral-tts-voice", "grok-tts-voice", "webspeech-voice", "tts-speed", "asr-lang"];
  properties.forEach(function(property) {
    var value = savedSetting(property);
    var el = $id(property);
    var savedValue = value;
    if (value && property === "tts-provider" && window.TtsProvider) {
      // A value saved by an earlier version stands for its successor; one
      // no longer offered falls back to the default below
      var saved = window.TtsProvider.choice(value);
      value = saved ? saved.id : null;
    }
    if (value) {
      if (el && el.querySelector('option[value="' + value + '"]')) {
        el.value = value;
        if (property === "tts-provider" && savedValue !== value && window.TtsProvider) {
          window.TtsProvider.noteRetired(savedValue, el);
        }
        $dispatch(el, "change");
      } else if (property === "elevenlabs-tts-voice") {
        // Handle when voices load later
      } else if (property === "webspeech-voice") {
        window.savedWebspeechVoice = value;
      }
    } else if (property === "tts-provider") {
      if (el) {
        el.value = "openai-audio";
        $dispatch(el, "change");
      }
    }
  });
}

// Export for browser environment
window.saveSetting = saveSetting;
window.savedSetting = savedSetting;
window.forgetSetting = forgetSetting;
window.savedSettingsSnapshot = savedSettingsSnapshot;
window.restoreSavedSettings = restoreSavedSettings;
window.markForSession = markForSession;
window.markedForSession = markedForSession;
window.forgetForSession = forgetForSession;
window.stoppedOnPurpose = stoppedOnPurpose;
window.applySavedSettings = applySavedSettings;

// Support for Jest testing environment (CommonJS)
if (typeof module !== 'undefined' && module.exports) {
  module.exports = { saveSetting, savedSetting, forgetSetting, savedSettingsSnapshot, restoreSavedSettings, markForSession, markedForSession, forgetForSession, stoppedOnPurpose, applySavedSettings };
}
})();

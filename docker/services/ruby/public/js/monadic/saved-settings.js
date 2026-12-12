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
// prefix, so that a reset of the Web UI and the
// cleanup of a full storage leave them.
var PREFIX = 'setting:';

function store(kind) {
  try {
    return window[kind] || null;
  } catch (_) {
    return null;
  }
}

// Earlier versions kept the settings in cookies, which a page served from
// another port can write. Those are not read; they are removed.
var OLD_COOKIES = [
  'theme-preference', 'layout-mode-preference', 'menu-hidden-preference', 'side-pane-preference',
  'ui-language', 'conversation-language', 'user-changed-conversation-language',
  'tts-provider', 'tts-voice', 'tts-voice-openai-4o', 'tts-speed', 'elevenlabs-tts-voice',
  'gemini-tts-voice', 'mistral-tts-voice', 'grok-tts-voice', 'webspeech-voice', 'stt-model', 'asr-lang',
  'ai_user_provider', 'show-all-models', 'work-screen-auto-switch', 'silent_reconnect', 'ignore_screen_warning'
];
var OLD_COOKIE_PREFIXES = ['lc-voice-', 'lc-turn-'];

function removeOldCookies() {
  try {
    document.cookie.split(';').forEach(function(pair) {
      var name = pair.trim().split('=')[0];
      var old = OLD_COOKIES.indexOf(name) !== -1 ||
        OLD_COOKIE_PREFIXES.some(function(prefix) { return name.indexOf(prefix) === 0; });
      if (old) document.cookie = name + '=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT';
    });
  } catch (_) { /* they stay, unread */ }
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
 * Whether a key of the page's storage holds a saved setting.
 * @param {string} key - A key of localStorage
 * @returns {boolean}
 */
function isSavedSettingKey(key) {
  return typeof key === 'string' && key.indexOf(PREFIX) === 0;
}

/**
 * Reset the page's storage: everything but the saved settings goes, and
 * the marks of the session with it. The keys are listed first, so that
 * nothing is removed when they cannot be.
 * @returns {boolean} Whether the storage was reset
 */
function resetPageStorage() {
  try {
    var storage = store('localStorage');
    var others = [];
    for (var i = 0; i < storage.length; i++) {
      var key = storage.key(i);
      if (!isSavedSettingKey(key)) others.push(key);
    }
    others.forEach(function(key) { storage.removeItem(key); });
    store('sessionStorage').clear();
    return true;
  } catch (_) {
    return false;
  }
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

removeOldCookies();

// Export for browser environment
window.saveSetting = saveSetting;
window.savedSetting = savedSetting;
window.forgetSetting = forgetSetting;
window.isSavedSettingKey = isSavedSettingKey;
window.resetPageStorage = resetPageStorage;
window.markForSession = markForSession;
window.markedForSession = markedForSession;
window.forgetForSession = forgetForSession;
window.stoppedOnPurpose = stoppedOnPurpose;
window.applySavedSettings = applySavedSettings;

// Support for Jest testing environment (CommonJS)
if (typeof module !== 'undefined' && module.exports) {
  module.exports = { saveSetting, savedSetting, forgetSetting, isSavedSettingKey, resetPageStorage, markForSession, markedForSession, forgetForSession, stoppedOnPurpose, applySavedSettings };
}
})();

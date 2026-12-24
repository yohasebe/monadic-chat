// The user's own instructions for a chat: the field in the settings view
// of an app that takes them (its allow_own_instructions setting), shown
// there as the additional system prompt. The field starts closed under its
// button, open in a chat that has a text. The field's text goes with each
// message; the server settles it as the message is accepted, so a change
// counts from the next message. A Live conversation takes it as it is
// started and has it until it is stopped.
(function () {
  'use strict';

  const KEY = 'own_instructions';
  const SETTING = 'allow_own_instructions';
  // In characters (code points), as the server counts them.
  const LIMIT = 8000;

  // app: the app shown. sent: the text the chat's last message went with;
  // before: the one before that message, taken back when it is not
  // accepted. kept: what the server said of a chat being taken in ({ app,
  // text }), until the app it is of is shown.
  // live: the app is a Live conversation's (its speech_to_speech setting).
  const state = { app: null, allowed: false, live: false, sent: '', before: '', kept: null };

  function t(key, fallback) {
    try {
      if (typeof webUIi18n !== 'undefined') {
        const v = webUIi18n.t(key);
        if (v && v !== key) return v;
      }
    } catch (_) { /* fall back */ }
    return fallback;
  }

  function field() { return $id('own-instructions'); }

  function length(text) { return Array.from(String(text)).length; }

  // The field's text, or '' in an app that does not take it.
  function value() {
    const el = field();
    return state.allowed && el ? el.value : '';
  }

  function tooLong() { return length(value()) > LIMIT; }

  // A text of blanks only is no text, as the server takes it.
  function same(a, b) { return a === b || (!a.trim() && !b.trim()); }

  // Whether the field holds a text no message has gone with yet.
  function pending() { return state.allowed && !same(value(), state.sent); }

  function started() {
    return typeof window !== 'undefined' && typeof window.MainTabs !== 'undefined' &&
      typeof window.MainTabs.mode === 'function' && window.MainTabs.mode() === 'active';
  }

  // Shows or closes the field, and its button says which.
  function open(on) {
    const box = $id('own-instructions-box');
    if (box) box.classList.toggle('show', on);
    const button = $id('own-instructions-toggle');
    if (button) button.setAttribute('aria-expanded', on ? 'true' : 'false');
  }

  function render() {
    const box = $id('own-instructions-box');
    if (!box) return;
    $toggle($id('own-instructions-toggle'), state.allowed);
    $toggle($id('own-instructions-set'), !!value().trim());
    // What keeps a message from being sent is not left out of sight.
    if (tooLong()) open(true);
    const label = document.querySelector('#prompt-toggle-assistant span');
    if (label) {
      // The key too, so that a change of language keeps the name.
      label.setAttribute('data-i18n', state.allowed ? 'ui.ownInstructions.appPrompt' : 'ui.initialPromptAssistant');
      label.textContent = state.allowed
        ? t('ui.ownInstructions.appPrompt', 'App system prompt')
        : t('ui.initialPromptAssistant', 'Initial Prompt for AI Assistant');
    }
    const prompt = $id('initial-prompt');
    if (prompt) prompt.readOnly = state.allowed;
    const count = $id('own-instructions-count');
    if (count) {
      count.textContent = length(value()).toLocaleString('en-US') + ' / ' + LIMIT.toLocaleString('en-US');
      count.classList.toggle('text-danger', tooLong());
      count.classList.toggle('text-secondary', !tooLong());
    }
    const note = $id('own-instructions-note');
    if (note) {
      const over = tooLong();
      $toggle(note, over || (started() && pending()));
      note.classList.toggle('text-danger', over);
      note.classList.toggle('text-secondary', !over);
      note.textContent = over
        ? (state.live
          ? t('ui.ownInstructions.tooLongLive', 'Shorten the text to 8,000 characters or fewer to start a live conversation.')
          : t('ui.ownInstructions.tooLong', 'Shorten the text to 8,000 characters or fewer to send a message.'))
        : state.live
          ? t('ui.ownInstructions.pendingLive', 'Used from the next time you start a live conversation.')
          : t('ui.ownInstructions.pending', 'Used from the next message.');
    }
  }

  // The field or what the chat has changed: drawn again, and the page told.
  function changed() {
    render();
    if (typeof document !== 'undefined') document.dispatchEvent(new CustomEvent('own-instructions-change'));
  }

  function put(text) {
    const el = field();
    if (el) el.value = text;
    state.sent = text;
    state.before = text;
    open(!!text.trim());
  }

  // The app shown (its name, and its settings as the server sent them):
  // whether its chats take the field. Another app's chat begins with an
  // empty field, or with the text of the chat being taken in.
  function appChanged(name, settings) {
    const allowed = !!settings && [true, 'true'].includes(settings[SETTING]);
    if (name !== state.app) {
      const kept = state.kept && state.kept.app === name ? state.kept.text : '';
      state.kept = null;
      state.app = name;
      state.allowed = allowed;
      put(allowed ? kept : '');
    }
    state.allowed = allowed;
    state.live = !!settings && [true, 'true'].includes(settings.speech_to_speech);
    changed();
  }

  // What the server says a chat's next message would go with (its
  // parameters). replace: the chat is another one (taken from the history
  // or a file), so the field takes its text; otherwise (the same chat,
  // after a reconnection) a text being typed stays.
  function fromServer(params, replace) {
    const app = params ? params.app_name : null;
    const text = params && typeof params[KEY] === 'string' ? params[KEY] : '';
    if (app !== state.app) {
      state.kept = { app: app, text: text };
      return;
    }
    if (replace || !pending()) put(state.allowed ? text : '');
    else { state.sent = text; state.before = text; }
    changed();
  }

  // A new chat: nothing is carried into it.
  function reset() {
    state.kept = null;
    put('');
    changed();
  }

  // params as a message or a chat's start sends them: with the field's
  // text in an app that takes it (an empty text takes the chat's
  // instructions away), and without the key anywhere else.
  function intoParams(params) {
    if (!params) return params;
    if (state.allowed) params[KEY] = value();
    else delete params[KEY];
    return params;
  }

  // The message went: the field's text is the one the chat has now.
  function sentWith(params) {
    if (state.allowed && params && typeof params[KEY] === 'string') {
      state.before = state.sent;
      state.sent = params[KEY];
    }
    changed();
  }

  // The server did not accept it: the chat has what it had before.
  function notAccepted() {
    state.sent = state.before;
    changed();
  }

  function init() {
    $on(field(), 'input', changed);
    render();
  }

  if (typeof document !== 'undefined') {
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
    else init();
  }

  const api = {
    KEY: KEY, LIMIT: LIMIT,
    appChanged: appChanged, fromServer: fromServer, reset: reset, intoParams: intoParams, sentWith: sentWith,
    notAccepted: notAccepted,
    value: value, pending: pending, tooLong: tooLong, render: render, isAllowed: () => state.allowed
  };
  if (typeof module !== 'undefined' && module.exports) module.exports = Object.assign({ init: init, _state: state }, api);
  if (typeof window !== 'undefined') window.OwnInstructions = api;
})();

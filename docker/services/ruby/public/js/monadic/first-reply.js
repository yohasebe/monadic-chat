// The first reply of a chat that begins with the assistant: asked for only
// once nothing waits to be decided in the Anonymize panel, with the
// additional system prompt as the field has it then.
(function () {
  'use strict';

  // Whether the chat holds more than the system prompt it begins with.
  function begun(messages) {
    const [first, ...rest] = messages || [];
    return rest.length > 0 || (!!first && first.role !== 'system');
  }

  // steps.fresh(): whether nothing was said in the chat yet. steps.stay(view):
  // the message box stays, with the settings view shown when view is
  // 'settings'. steps.begin(): the page shows that a reply is being made.
  // steps.send(): the request goes. Returns what was done.
  function request(steps) {
    if (!steps.fresh()) return 'gone';
    const words = typeof window !== 'undefined' ? window.WordTable : null;
    if (words && words.holdSend(() => request(steps))) {
      steps.stay();
      return 'held';
    }
    const own = typeof window !== 'undefined' ? window.OwnInstructions : null;
    if (own && own.tooLong()) {
      steps.stay('settings');
      return 'too_long';
    }
    steps.begin();
    steps.send();
    return 'asked';
  }

  const api = { begun: begun, request: request };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  if (typeof window !== 'undefined') window.FirstReply = api;
})();

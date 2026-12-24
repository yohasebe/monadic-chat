/**
 * The status line's whole text, when the line (#status-message in the top
 * bar) cannot show it: under the bar, until the line says something else or
 * the notice is closed. It follows the line itself, whoever writes to it.
 */
(function () {
  'use strict';

  // What a line hidden on a narrow screen would show whole; a longer text
  // (a sentence, not a state) is shown in the notice there.
  const HIDDEN_ROOM = 250;

  let closed = null;

  function cut(line) {
    const room = Math.max(line.clientWidth, line.clientWidth < 1 ? HIDDEN_ROOM : 0);
    return line.scrollWidth > room + 1;
  }

  function update() {
    const line = $id('status-message');
    const notice = $id('status-notice');
    const text = $id('status-notice-text');
    if (!line || !notice || !text) return;
    if (closed !== null && closed !== line.innerHTML) closed = null;
    const on = closed === null && line.textContent.trim() !== '' && cut(line);
    text.replaceChildren(...(on ? Array.from(line.childNodes, (node) => node.cloneNode(true)) : []));
    notice.hidden = !on;
  }

  function close() {
    const line = $id('status-message');
    closed = line ? line.innerHTML : null;
    update();
  }

  function init() {
    const line = $id('status-message');
    if (!line) return;
    $on($id('status-notice-close'), 'click', close);
    new MutationObserver(update).observe(line, { childList: true, characterData: true, subtree: true });
    window.addEventListener('resize', update);
    if (document.fonts && document.fonts.ready) document.fonts.ready.then(update);
    update();
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();
})();

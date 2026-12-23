// A button of the work screen's browser the AI offered to press
// (lib/monadic/browser_press.rb): the chip on its reply. Pressing the chip
// sends the user's next message with the offer's id (browser_press_accept);
// the send handler takes it with takeAccept. The chip names the button by
// the text the server sent, which is what the AI presses.
(function () {
  // The offer the next message accepts: { id, draft }, or null.
  let pending = null;

  function t(key, fallback, vars) {
    const text = (typeof getTranslation === 'function')
      ? getTranslation('ui.browserPress.' + key, fallback)
      : fallback;
    return String(text).replace(/\{(\w+)\}/g, function (all, name) {
      return vars && Object.prototype.hasOwnProperty.call(vars, name) ? String(vars[name]) : all;
    });
  }

  function closeChips() {
    document.querySelectorAll('.browser-press-ask').forEach(function (button) { button.disabled = true; });
  }

  function accept(data) {
    const box = $id('message');
    const send = $id('send');
    if (!box || !send) return;
    closeChips();
    const role = $id('select-role');
    if (role && role.value !== 'user') {
      role.value = 'user';
      $dispatch(role, 'change');
    }
    const message = t('message', 'Confirmed: press "{text}".', { text: data.text });
    pending = { id: data.offer_id, draft: box.value, text: message };
    box.value = message;
    send.click();
  }

  // The chip on the reply data.mid (the server's browser_press_offer).
  function renderOffer(data, tries) {
    if (!data || !data.mid || !data.offer_id || typeof data.text !== 'string') return;
    const card = $id(String(data.mid));
    const body = card && card.querySelector('.card-body');
    if (!body) {
      // The card is drawn after the message that brought it.
      if ((tries || 0) < 10) setTimeout(function () { renderOffer(data, (tries || 0) + 1); }, 100);
      return;
    }
    let bar = body.querySelector('.browser-press-bar');
    if (!bar) {
      bar = document.createElement('div');
      bar.className = 'browser-press-bar';
      body.appendChild(bar);
    }
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'btn btn-sm btn-primary browser-press-ask';
    const icon = document.createElement('i');
    icon.className = 'fas fa-hand-pointer';
    icon.setAttribute('aria-hidden', 'true');
    button.append(icon, ' ' + t('ask', 'Allow this'));
    const skip = document.createElement('button');
    skip.type = 'button';
    skip.className = 'btn btn-sm btn-secondary browser-press-ask browser-press-skip';
    skip.textContent = t('skip', 'Set aside');
    const choices = document.createElement('div');
    choices.className = 'offer-choices';
    choices.append(button, skip);
    const detail = document.createElement('div');
    detail.className = 'browser-press-detail';
    detail.textContent = t('detail', 'The AI would press "{text}" on the page in the work screen\'s browser.', { text: data.text });
    bar.replaceChildren(detail, choices);
    $on(button, 'click', function (event) {
      event.preventDefault();
      if (button.disabled) return;
      accept(data);
    });
    // Set aside: this offer only is closed, on the server too; nothing is
    // pressed and no reply is asked for.
    $on(skip, 'click', function (event) {
      event.preventDefault();
      if (skip.disabled) return;
      closeChips();
      if (typeof window.safeWsSend === 'function') {
        window.safeWsSend({ message: 'OFFER_DECLINE', kind: 'browser_press', offer_id: data.offer_id });
      }
      renderState(data.mid, { text: data.text, state: 'declined' });
    });
  }

  // The offer's state on a kept reply ({ text, state }), without a chip.
  function renderState(mid, offer) {
    if (!offer || typeof offer.text !== 'string') return;
    const fallbacks = {
      offered: 'The AI offered to press "{text}".',
      accepted: 'You let the AI press "{text}".',
      declined: 'The AI did not press "{text}".'
    };
    if (!fallbacks[offer.state]) return;
    const card = $id(String(mid));
    const body = card && card.querySelector('.card-body');
    if (!body) return;
    let bar = body.querySelector('.browser-press-bar');
    if (!bar) {
      bar = document.createElement('div');
      bar.className = 'browser-press-bar';
      body.appendChild(bar);
    }
    const detail = document.createElement('div');
    detail.className = 'browser-press-detail';
    detail.textContent = t(offer.state, fallbacks[offer.state], { text: offer.text }) +
      (typeof offer.host === 'string' && offer.host ? ' (' + offer.host + ')' : '');
    bar.replaceChildren(detail);
  }

  function renderMessage(message) {
    if (message && message.mid && message.browser_press) renderState(message.mid, message.browser_press);
  }

  // The offer the message being sent (its text) accepts, once: only the
  // message the chip wrote.
  function takeAccept(sending) {
    const taken = pending;
    pending = null;
    if (!taken || taken.text !== sending) return null;
    return { id: taken.id, draft: taken.draft };
  }

  const api = { renderOffer, renderState, renderMessage, takeAccept, closeChips };
  if (typeof window !== 'undefined') window.BrowserPress = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();

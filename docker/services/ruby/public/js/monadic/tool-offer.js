// A tool that costs, which the AI offered to run (lib/monadic/consent/
// tool_offers.rb): the button on its reply. Pressing the button sends the
// user's next message with the offer's id (tool_offer_accept); the send
// handler takes it with takeAccept. One part for every kind of offer: a
// kind has its icon and its words (ui.toolOffer.<kind>.*), filled with what
// the server sent (subject: what it is about; to: where it goes; model: the
// model there; about: what the user asked of it, when they did).
//
// The id goes with the one message the button wrote: a message with other
// text takes no id, and a message that could not be sent gives the draft
// and the button back.
(function () {
  // The kinds drawn, with their icon and the words used when no translation
  // is loaded.
  const KINDS = {
    music_critique: {
      icon: 'fa-music',
      ask: 'Ask {to} for a critique of "{subject}"',
      message: 'Ask {to} for a critique of "{subject}".',
      detail: 'The recording is sent to {to} ({model}), which uses its API beyond this reply. Nothing is sent unless you agree.',
      about: 'Asked about: {about}',
      offered: 'The AI offered to ask {to} for a critique of "{subject}".',
      accepted: 'You asked {to} for a critique of "{subject}".',
      declined: '{to} was not asked for a critique of "{subject}".'
    }
  };
  const STATES = ['offered', 'accepted', 'declined'];

  // The offer the next message accepts ({ id, draft, text, button }), or
  // null.
  let pending = null;

  function text(value) {
    return typeof value === 'string' && value !== '';
  }

  // The names a kind's button and its line fill in.
  function needs(kind) {
    const names = (KINDS[kind].ask + KINDS[kind].detail).match(/\{(\w+)\}/g) || [];
    return names.map(function (name) { return name.slice(1, -1); });
  }

  function known(data) {
    return !!data && typeof data.kind === 'string' && Object.prototype.hasOwnProperty.call(KINDS, data.kind) &&
      needs(data.kind).every(function (name) { return text(data[name]); }) &&
      (data.about === undefined || text(data.about));
  }

  function t(kind, key, vars) {
    const fallback = KINDS[kind][key];
    const text = (typeof getTranslation === 'function')
      ? getTranslation('ui.toolOffer.' + kind + '.' + key, fallback)
      : fallback;
    return String(text).replace(/\{(\w+)\}/g, function (all, name) {
      return Object.prototype.hasOwnProperty.call(vars, name) ? String(vars[name]) : all;
    });
  }

  function closeChips() {
    document.querySelectorAll('.tool-offer-ask').forEach(function (button) { button.disabled = true; });
  }

  function accept(data, button) {
    const box = $id('message');
    const send = $id('send');
    if (!box || !send) return;
    closeChips();
    const role = $id('select-role');
    if (role && role.value !== 'user') {
      role.value = 'user';
      $dispatch(role, 'change');
    }
    const message = t(data.kind, 'message', data);
    pending = { id: data.offer_id, draft: box.value, text: message, button: button };
    box.value = message;
    send.click();
  }

  function barOf(mid) {
    const card = $id(String(mid));
    const body = card && card.querySelector('.card-body');
    if (!body) return null;
    let bar = body.querySelector('.tool-offer-bar');
    if (!bar) {
      bar = document.createElement('div');
      bar.className = 'tool-offer-bar';
      body.appendChild(bar);
    }
    return bar;
  }

  function line(text) {
    const detail = document.createElement('div');
    detail.className = 'tool-offer-detail';
    detail.textContent = text;
    return detail;
  }

  // The button on the reply data.mid (the server's tool_offer).
  function renderOffer(data, tries) {
    if (!known(data) || !data.mid || typeof data.offer_id !== 'string' || data.offer_id === '') return;
    const bar = barOf(data.mid);
    if (!bar) {
      // The card is drawn after the message that brought it.
      if ((tries || 0) < 10) setTimeout(function () { renderOffer(data, (tries || 0) + 1); }, 100);
      return;
    }
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'btn btn-primary tool-offer-ask';
    const icon = document.createElement('i');
    icon.className = 'fas ' + KINDS[data.kind].icon;
    icon.setAttribute('aria-hidden', 'true');
    button.append(icon, ' ' + t(data.kind, 'ask', data));
    const detail = line(t(data.kind, 'detail', data));
    detail.id = 'tool-offer-detail-' + String(data.mid);
    button.setAttribute('aria-describedby', detail.id);
    const lines = [button, detail];
    if (text(data.about)) lines.push(line(t(data.kind, 'about', data)));
    bar.replaceChildren.apply(bar, lines);
    $on(button, 'click', function (event) {
      event.preventDefault();
      if (button.disabled) return;
      accept(data, button);
    });
  }

  // The offer's state on a kept reply ({ kind, subject, to, state }),
  // without a button.
  function renderState(mid, offer) {
    if (!known(offer) || STATES.indexOf(offer.state) < 0) return;
    const bar = barOf(mid);
    if (bar) bar.replaceChildren(line(t(offer.kind, offer.state, offer)));
  }

  function renderMessage(message) {
    if (message && message.mid && message.tool_offer) renderState(message.mid, message.tool_offer);
  }

  // The offer the message being sent (its text) accepts, once: only the
  // message the button wrote. unsent gives the draft and the button back
  // when that message could not be sent.
  function takeAccept(sending) {
    const taken = pending;
    pending = null;
    if (!taken || taken.text !== sending) return null;
    return {
      id: taken.id,
      draft: taken.draft,
      unsent: function () {
        const box = $id('message');
        if (box) box.value = taken.draft || '';
        if (taken.button && taken.button.isConnected) {
          taken.button.disabled = false;
          taken.button.focus();
        }
      }
    };
  }

  const api = { renderOffer, renderState, renderMessage, takeAccept, closeChips, KINDS };
  if (typeof window !== 'undefined') window.ToolOffer = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();

// A tool that costs, which the AI offered to run (lib/monadic/consent/
// tool_offers.rb): the button on its reply. Pressing the button sends the
// user's next message with the offer's id (tool_offer_accept); the send
// handler takes it with takeAccept. One part for every kind of offer: a
// kind has its icon and its words (ui.toolOffer.<kind>.*), filled with what
// the server sent (subject: what it is about; to: where it goes; model: the
// model there; about: what the user asked of it, when they did; voice,
// characters, requests: of a text read aloud).
//
// The id goes with the one message the button wrote: a message with other
// text takes no id, and a message that could not be sent, or that the
// server did not take (an answer was still running), gives the draft and
// the button back.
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
    },
    image_creation: {
      icon: 'fa-image',
      ask: 'Have {to} make an image ({subject})',
      message: 'Have {to} make the image.',
      detail: 'The description below is sent to {to} ({model}), which makes one image in a request of its own. Nothing is sent unless you agree.',
      about: 'Description: {about}',
      offered: 'The AI offered to have {to} make an image ({subject}).',
      accepted: 'You had {to} make an image ({subject}).',
      declined: '{to} was not asked to make an image ({subject}).'
    },
    speech_file: {
      icon: 'fa-volume-up',
      ask: 'Have {to} read "{subject}" aloud',
      message: 'Have {to} read "{subject}" aloud.',
      detail: 'The text of the file ({characters} characters) is sent to {to} ({model}) in at most {requests} requests and read in the voice {voice} into one audio file. Nothing is sent unless you agree.',
      offered: 'The AI offered to have {to} read "{subject}" aloud.',
      accepted: 'You had {to} read "{subject}" aloud.',
      declined: '{to} was not asked to read "{subject}" aloud.'
    }
  };
  const STATES = ['offered', 'accepted', 'declined'];

  // The offer the next message accepts ({ id, draft, text, data }), or
  // null.
  let pending = null;
  // The offer the last message sent accepted ({ draft, data }), until
  // another message is sent.
  let last = null;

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
    const message = t(data.kind, 'message', data);
    pending = { id: data.offer_id, draft: box.value, text: message, data: data };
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
    if (text(data.about)) {
      const about = line(t(data.kind, 'about', data));
      about.id = detail.id + '-about';
      button.setAttribute('aria-describedby', detail.id + ' ' + about.id);
      lines.push(about);
    }
    bar.replaceChildren.apply(bar, lines);
    $on(button, 'click', function (event) {
      event.preventDefault();
      if (button.disabled) return;
      accept(data);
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

  // The draft and the button of offer, back as they were before it was
  // pressed.
  function giveBack(offer) {
    const box = $id('message');
    if (box) box.value = offer.draft || '';
    renderOffer(offer.data);
    const button = barOf(offer.data.mid) && barOf(offer.data.mid).querySelector('.tool-offer-ask');
    if (button) button.focus();
  }

  // The offer the message being sent (its text) accepts, once: only the
  // message the button wrote. sent keeps the offer until the server says
  // what became of it (settled) or did not take the message (reopen).
  function takeAccept(sending) {
    const taken = pending;
    pending = null;
    last = null;
    if (!taken || taken.text !== sending) return null;
    return {
      id: taken.id,
      draft: taken.draft,
      sent: function () { last = taken; }
    };
  }

  // The server took a message and says what became of the offer on the
  // reply data.mid ({ mid, state, kind, subject, to, ... }): the reply
  // shows it, without a button.
  function settled(data) {
    if (!data || !data.mid) return;
    if (last && last.data.mid === data.mid) last = null;
    renderState(data.mid, data);
  }

  // What the user is told when a button of a reply was pressed while the
  // page was not connected: the offer was of the connection that is gone.
  function notConnected() {
    const fallback = 'Not sent: the page was not connected. Ask the AI again.';
    return (typeof getTranslation === 'function') ? getTranslation('ui.toolOffer.notConnected', fallback) : fallback;
  }

  // The server did not take the last message (an answer was still
  // running): the offer it accepted is still open, so its draft and its
  // button are back. Whether there was one.
  function reopen() {
    const offer = last;
    last = null;
    if (!offer) return false;
    giveBack(offer);
    return true;
  }

  const api = { renderOffer, renderState, renderMessage, takeAccept, closeChips, reopen, settled, notConnected, KINDS };
  if (typeof window !== 'undefined') window.ToolOffer = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();

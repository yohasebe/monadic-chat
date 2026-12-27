// What the AI asked the user to allow for the rest of the chat
// (lib/monadic/consent/chat_grant.rb): the chip on its reply, for running
// code (CodeRunConsent) and for the past chats (HistoryConsent). Pressing
// Allow sends the user's next message with the offer's id (code_run_accept,
// history_accept); the send handler takes it with takeAccept. Set aside
// closes the offer on the server; nothing is done and no reply is asked for.
(function () {
  function t(key, fallback) {
    return (typeof getTranslation === 'function') ? getTranslation('ui.' + key, fallback) : fallback;
  }

  // kind: the server's name of it (OFFER_DECLINE); name: of its classes and
  // texts; icon; texts: its English texts; more: said after the detail.
  function chipOf({ kind, name, keys, icon, texts, more }) {
    // The offer the next message accepts: { id, draft, text }, or null.
    let pending = null;

    const said = (key) => t(`${keys}.${key}`, texts[key]);

    function closeChips() {
      document.querySelectorAll(`.${name}-ask`).forEach(function (button) { button.disabled = true; });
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
      const message = said('message');
      pending = { id: data.offer_id, draft: box.value, text: message };
      box.value = message;
      send.click();
    }

    function bar(body) {
      let found = body.querySelector(`[data-consent="${name}"]`);
      if (!found) {
        found = document.createElement('div');
        found.className = `${name}-bar code-run-bar`;
        found.dataset.consent = name;
        body.appendChild(found);
      }
      return found;
    }

    function detail(text) {
      const node = document.createElement('div');
      node.className = `${name}-detail code-run-detail`;
      node.textContent = text;
      return node;
    }

    // The chip on the reply data.mid (the server's code_run_offer).
    function renderOffer(data, tries) {
      if (!data || !data.mid || !data.offer_id) return;
      const card = $id(String(data.mid));
      const body = card && card.querySelector('.card-body');
      if (!body) {
        // The card is drawn after the message that brought it.
        if ((tries || 0) < 10) setTimeout(function () { renderOffer(data, (tries || 0) + 1); }, 100);
        return;
      }
      const button = document.createElement('button');
      button.type = 'button';
      button.className = `btn btn-sm btn-primary ${name}-ask`;
      const drawn = document.createElement('i');
      drawn.className = icon;
      drawn.setAttribute('aria-hidden', 'true');
      button.append(drawn, ' ' + said('ask'));
      const skip = document.createElement('button');
      skip.type = 'button';
      skip.className = `btn btn-sm btn-secondary ${name}-ask ${name}-skip`;
      skip.textContent = said('skip');
      const choices = document.createElement('div');
      choices.className = 'offer-choices';
      choices.append(button, skip);
      bar(body).replaceChildren(detail(said('detail') + (more ? ' ' + more() : '')), choices);
      $on(button, 'click', function (event) {
        event.preventDefault();
        if (button.disabled) return;
        accept(data);
      });
      $on(skip, 'click', function (event) {
        event.preventDefault();
        if (skip.disabled) return;
        closeChips();
        if (typeof window.safeWsSend === 'function') {
          window.safeWsSend({ message: 'OFFER_DECLINE', kind: kind, offer_id: data.offer_id });
        }
        bar(body).replaceChildren(detail(said('declined')));
      });
    }

    // The offer the message being sent (its text) accepts, once: only the
    // message the chip wrote.
    function takeAccept(sending) {
      const taken = pending;
      pending = null;
      if (!taken || taken.text !== sending) return null;
      return { id: taken.id, draft: taken.draft };
    }

    return { renderOffer, takeAccept, closeChips };
  }

  const codeRun = chipOf({
    kind: 'code_run', name: 'code-run', keys: 'codeRun', icon: 'fas fa-terminal',
    texts: {
      ask: 'Allow this', skip: 'Set aside', message: 'Confirmed: run code in this chat.',
      detail: 'The AI asks to run code and commands in this chat. They run in the Python container, where they can read and change the shared folder, install packages and reach the network. Allowed once, it runs them for the rest of this chat.',
      declined: 'The AI does not run code in this chat until you allow it.'
    },
    more: () => t('aptShared', 'Packages installed with apt affect other chats in this Python container and remain after you delete the chat.')
  });
  const pastChats = chipOf({
    kind: 'history', name: 'past-chats', keys: 'pastChats', icon: 'fas fa-clock-rotate-left',
    texts: {
      ask: 'Allow this', skip: 'Set aside', message: 'Confirmed: look in my past chats.',
      detail: 'The AI asks to search and read your past chats in this chat. What it finds goes to the AI provider you are using now, which may not be the one the chat was with. Allowed once, it does so for the rest of this chat.',
      declined: 'The AI does not look in your past chats until you allow it.'
    }
  });
  if (typeof window !== 'undefined') {
    window.CodeRunConsent = codeRun;
    window.HistoryConsent = pastChats;
  }
  if (typeof module !== 'undefined' && module.exports) module.exports = { ...codeRun, pastChats };
})();

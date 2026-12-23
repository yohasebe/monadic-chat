// Running code in the chat, which the AI asked the user to allow
// (lib/monadic/code_run_consent.rb): the chip on its reply. Pressing Allow
// sends the user's next message with the offer's id (code_run_accept); the
// send handler takes it with takeAccept. Set aside closes the offer on the
// server; nothing runs and no reply is asked for.
(function () {
  // The offer the next message accepts: { id, draft, text }, or null.
  let pending = null;

  function t(key, fallback) {
    return (typeof getTranslation === 'function') ? getTranslation('ui.' + key, fallback) : fallback;
  }

  function closeChips() {
    document.querySelectorAll('.code-run-ask').forEach(function (button) { button.disabled = true; });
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
    const message = t('codeRun.message', 'Confirmed: run code in this chat.');
    pending = { id: data.offer_id, draft: box.value, text: message };
    box.value = message;
    send.click();
  }

  function bar(body) {
    let found = body.querySelector('.code-run-bar');
    if (!found) {
      found = document.createElement('div');
      found.className = 'code-run-bar';
      body.appendChild(found);
    }
    return found;
  }

  function detail(text) {
    const node = document.createElement('div');
    node.className = 'code-run-detail';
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
    button.className = 'btn btn-sm btn-primary code-run-ask';
    const icon = document.createElement('i');
    icon.className = 'fas fa-terminal';
    icon.setAttribute('aria-hidden', 'true');
    button.append(icon, ' ' + t('codeRun.ask', 'Allow this'));
    const skip = document.createElement('button');
    skip.type = 'button';
    skip.className = 'btn btn-sm btn-secondary code-run-ask code-run-skip';
    skip.textContent = t('codeRun.skip', 'Set aside');
    const choices = document.createElement('div');
    choices.className = 'offer-choices';
    choices.append(button, skip);
    bar(body).replaceChildren(detail(t('codeRun.detail', 'The AI asks to run code and commands in this chat. They run in the Python container, where they can read and change the shared folder, install packages and reach the network. Allowed once, it runs them for the rest of this chat.') + ' ' +
      t('aptShared', 'Packages installed with apt affect other chats in this Python container and remain after you delete the chat.')), choices);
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
        window.safeWsSend({ message: 'OFFER_DECLINE', kind: 'code_run', offer_id: data.offer_id });
      }
      bar(body).replaceChildren(detail(t('codeRun.declined', 'The AI does not run code in this chat until you allow it.')));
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

  const api = { renderOffer, takeAccept, closeChips };
  if (typeof window !== 'undefined') window.CodeRunConsent = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();

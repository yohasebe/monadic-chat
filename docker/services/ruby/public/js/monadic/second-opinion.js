// A second opinion on a reply (lib/monadic/second_opinion.rb): the Ask
// chip the AI's offer puts on its reply, the offer's state on a kept reply,
// and the evaluator's text in its own panel.
//
// Pressing Ask sends the user's next message with the offer's id
// (second_opinion_accept); the send handler takes it with takeAccept.
// The evaluator's text is not changed: it is drawn as Markdown through the
// sanitizer the replies use, headed by the provider and model.
(function () {
  // The offer the next message accepts: { id, draft }, or null.
  let pending = null;

  function t(key, fallback, vars) {
    const text = (typeof getTranslation === 'function')
      ? getTranslation('ui.secondOpinion.' + key, fallback)
      : fallback;
    return String(text).replace(/\{(\w+)\}/g, function (all, name) {
      return vars && Object.prototype.hasOwnProperty.call(vars, name) ? String(vars[name]) : all;
    });
  }

  // The card's area for the second opinion, made when asked for.
  function area(mid, make) {
    const card = $id(String(mid));
    if (!card) return null;
    let bar = card.querySelector('.second-opinion-bar');
    if (!bar && make) {
      const body = card.querySelector('.card-body');
      if (!body) return null;
      bar = document.createElement('div');
      bar.className = 'second-opinion-bar';
      body.appendChild(bar);
    }
    return bar;
  }

  // What the offer sends, as the server counted it.
  function sendsText(sends) {
    if (!sends) return '';
    let text = t('sends', 'Sends this reply, your message before it and {n} earlier messages ({chars} characters).',
      { n: sends.earlier || 0, chars: sends.characters || 0 });
    if (sends.cut) text += ' ' + t('cut', 'Long texts are cut.');
    return text;
  }

  function closeChips() {
    document.querySelectorAll('.second-opinion-ask').forEach(function (button) { button.disabled = true; });
  }

  function ask(data) {
    const box = $id('message');
    const send = $id('send');
    if (!box || !send) return;
    closeChips();
    const role = $id('select-role');
    if (role && role.value !== 'user') {
      role.value = 'user';
      $dispatch(role, 'change');
    }
    const message = t('message', 'Confirmed: a second opinion from {provider}.', { provider: data.provider });
    pending = { id: data.offer_id, draft: box.value, text: message };
    box.value = message;
    send.click();
  }

  // An element with its class and its text (never markup).
  function node(tag, className, text) {
    const el = document.createElement(tag);
    if (className) el.className = className;
    if (text != null) el.textContent = String(text);
    return el;
  }

  // The Ask chip on the reply data.mid (the server's second_opinion_offer).
  function renderOffer(data, tries) {
    if (!data || !data.mid || !data.offer_id) return;
    const bar = area(data.mid, true);
    if (!bar) {
      // The card is drawn after the message that brought it.
      if ((tries || 0) < 10) setTimeout(function () { renderOffer(data, (tries || 0) + 1); }, 100);
      return;
    }
    const vars = { provider: data.provider, model: data.model };
    const button = node('button', 'btn btn-sm btn-primary second-opinion-ask');
    button.type = 'button';
    button.append(node('i', 'fas fa-paper-plane'), ' ' + t('ask', 'Send as shown'));
    const skip = node('button', 'btn btn-sm btn-secondary second-opinion-ask second-opinion-skip', t('skip', 'Set aside'));
    skip.type = 'button';
    const choices = node('div', 'offer-choices');
    choices.append(button, skip);
    const parts = [node('div', 'second-opinion-detail', t('lead', 'A second opinion from {provider} ({model})', vars))];
    if (data.focus) {
      const focus = node('div', 'second-opinion-detail');
      focus.append(node('strong', null, t('focus', 'Focus') + ':'), ' ' + data.focus);
      parts.push(focus);
    }
    parts.push(node('div', 'second-opinion-detail', sendsText(data.sends)), choices);
    bar.replaceChildren(...parts);
    $on(button, 'click', function (event) {
      event.preventDefault();
      if (button.disabled) return;
      ask(data);
    });
    // Set aside: this offer only is closed, on the server too; nothing is
    // sent and no reply is asked for.
    $on(skip, 'click', function (event) {
      event.preventDefault();
      if (skip.disabled) return;
      closeChips();
      if (typeof window.safeWsSend === 'function') {
        window.safeWsSend({ message: 'OFFER_DECLINE', kind: 'second_opinion', offer_id: data.offer_id });
      }
      renderState(data.mid, { provider: data.provider, model: data.model, state: 'declined' });
    });
  }

  // The offer's state on a kept reply ({ provider, model, focus, state }),
  // without a button.
  function renderState(mid, offer) {
    if (!offer || !offer.state) return;
    const bar = area(mid, true);
    if (!bar) return;
    const fallbacks = {
      offered: '{provider} ({model}) was offered for a second opinion.',
      accepted: 'A second opinion from {provider} ({model}) was asked for.',
      declined: 'The second opinion from {provider} ({model}) was not asked for.'
    };
    if (!fallbacks[offer.state]) return;
    bar.replaceChildren(node('div', 'second-opinion-detail',
      t(offer.state, fallbacks[offer.state], { provider: offer.provider, model: offer.model })));
  }

  // The evaluator's text on the reply of its turn ({ provider, model,
  // validity, text }), its text unchanged.
  function renderResult(mid, result) {
    if (!result || typeof result.text !== 'string') return;
    const card = $id(String(mid));
    const body = card && card.querySelector('.card-body');
    if (!body) return;
    const prior = body.querySelector('.second-opinion-result');
    if (prior) prior.remove();
    const panel = document.createElement('div');
    panel.className = 'second-opinion-result';
    const header = node('div', 'second-opinion-header');
    header.append(node('i', 'fas fa-user-doctor'),
      ' ' + t('result', 'Second opinion: {provider} ({model})', { provider: result.provider, model: result.model }));
    if (result.validity) {
      header.append(' ', node('span', 'mc-badge second-opinion-validity', t('validity', 'Validity') + ': ' + result.validity));
    }
    panel.append(header, node('div', 'second-opinion-text'));
    const target = panel.querySelector('.second-opinion-text');
    // Drawn as the replies are: Markdown, then the sanitizer (no HTML of the
    // evaluator's own runs). Without both, the text as it came.
    if (window.MarkdownRenderer && typeof window.MarkdownRenderer.render === 'function' &&
        typeof window.sanitizeModelHtml === 'function') {
      target.innerHTML = window.sanitizeModelHtml(window.MarkdownRenderer.render(result.text));
      target.classList.add('second-opinion-text--markdown');
    } else {
      target.textContent = result.text;
    }
    body.appendChild(panel);
  }

  // What a kept message shows of its second opinion.
  function renderMessage(message) {
    if (!message || !message.mid) return;
    if (message.second_opinion) renderState(message.mid, message.second_opinion);
    if (message.second_opinion_result) renderResult(message.mid, message.second_opinion_result);
  }

  // The offer the message being sent (its text) accepts, once: only the
  // message the chip wrote.
  function takeAccept(sending) {
    const taken = pending;
    pending = null;
    if (!taken || taken.text !== sending) return null;
    return { id: taken.id, draft: taken.draft };
  }

  const api = { renderOffer, renderState, renderResult, renderMessage, takeAccept, closeChips, sendsText };
  if (typeof window !== 'undefined') window.SecondOpinion = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();

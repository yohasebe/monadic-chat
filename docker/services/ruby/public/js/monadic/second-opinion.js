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

  function esc(value) {
    return String(value == null ? '' : value)
      .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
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
    pending = { id: data.offer_id, draft: box.value };
    box.value = t('message', 'Ask {provider} for a second opinion.', { provider: data.provider });
    send.click();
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
    let html = '<button type="button" class="btn btn-primary second-opinion-ask">' +
      '<i class="fas fa-user-doctor"></i> ' + esc(t('ask', 'Ask {provider} ({model}) for a second opinion', vars)) +
      '</button>';
    if (data.focus) {
      html += '<div class="second-opinion-detail"><strong>' + esc(t('focus', 'Focus')) + ':</strong> ' + esc(data.focus) + '</div>';
    }
    html += '<div class="second-opinion-detail">' + esc(sendsText(data.sends)) + '</div>';
    bar.innerHTML = html;
    const button = bar.querySelector('.second-opinion-ask');
    $on(button, 'click', function (event) {
      event.preventDefault();
      if (button.disabled) return;
      ask(data);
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
    bar.innerHTML = '<div class="second-opinion-detail">' +
      esc(t(offer.state, fallbacks[offer.state], { provider: offer.provider, model: offer.model })) + '</div>';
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
    let header = esc(t('result', 'Second opinion: {provider} ({model})', { provider: result.provider, model: result.model }));
    if (result.validity) header += ' <span class="mc-badge second-opinion-validity">' + esc(t('validity', 'Validity')) + ': ' + esc(result.validity) + '</span>';
    panel.innerHTML = '<div class="second-opinion-header"><i class="fas fa-user-doctor"></i> ' + header + '</div>' +
      '<div class="second-opinion-text"></div>';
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

  // The offer the message being sent accepts, once.
  function takeAccept() {
    const taken = pending;
    pending = null;
    return taken;
  }

  const api = { renderOffer, renderState, renderResult, renderMessage, takeAccept, closeChips, sendsText };
  if (typeof window !== 'undefined') window.SecondOpinion = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();

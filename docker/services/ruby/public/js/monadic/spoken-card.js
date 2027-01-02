/**
 * What stands on a user's card in place of the words recognized in their
 * speech, for an app that asks for it (`user_speech_display "waveform"`):
 * the wave and the length of the utterance, and a button for the words.
 * The words stay in the card's .card-text, so that copying, editing and
 * text that comes later work on them as on any card.
 */
(function() {
  const TOP = 9; // the highest level the server gives

  function t(key, fallback) {
    const text = (typeof webUIi18n !== 'undefined') ? webUIi18n.t(key) : null;
    return text && text !== key ? text : fallback;
  }

  // The wave and the length; where no level is known, that it was spoken.
  function wave(spoken) {
    const row = document.createElement('div');
    row.className = 'spoken-wave';
    const icon = document.createElement('i');
    icon.className = 'fas fa-microphone';
    icon.setAttribute('aria-hidden', 'true');
    row.append(icon);
    const levels = spoken && Array.isArray(spoken.levels) ? spoken.levels : [];
    const said = t('ui.messages.spokenAloud', 'Spoken');
    if (!levels.length) {
      row.append(said);
      return row;
    }
    const bars = document.createElement('span');
    bars.className = 'spoken-bars';
    // Bars and gaps of 2px each; both the row and they narrow with the card.
    bars.style.width = `${levels.length * 4 - 2}px`;
    bars.setAttribute('role', 'img');
    bars.setAttribute('aria-label', said);
    levels.forEach((level) => {
      const bar = document.createElement('i');
      bar.style.height = `${2 + Math.min(TOP, Math.max(0, Number(level) || 0)) / TOP * 16}px`;
      bars.append(bar);
    });
    const length = document.createElement('span');
    length.textContent = t('ui.messages.spokenSeconds', '{seconds} s')
      .replace('{seconds}', Math.max(1, Math.round(Number(spoken.seconds) || 0)));
    row.append(bars, length);
    return row;
  }

  function button(card) {
    const el = document.createElement('button');
    el.type = 'button';
    el.className = 'btn btn-link spoken-text-button';
    el.title = t('ui.messages.spokenTextNote', 'Recognized automatically; it can differ from what was said');
    const name = () => {
      const open = card.classList.contains('spoken-open');
      el.textContent = open ? t('ui.messages.spokenHideText', 'Hide text') : t('ui.messages.spokenShowText', 'Show text');
      el.setAttribute('aria-expanded', String(open));
    };
    el.addEventListener('click', () => { card.classList.toggle('spoken-open'); name(); });
    name();
    return el;
  }

  // Puts the wave on a card, or takes it off when there is none.
  function draw(card, spoken) {
    const text = card && card.querySelector('.card-text');
    if (!text) return;
    const before = card.querySelector('.spoken-row');
    if (before) before.remove();
    card.classList.toggle('spoken', !!spoken);
    if (!spoken) return;
    const row = document.createElement('div');
    row.className = 'spoken-row';
    row.append(wave(spoken), button(card));
    text.before(row);
  }

  window.SpokenCard = { draw, wave };
})();

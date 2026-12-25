/**
 * menu-panels.js
 *
 * The header's menus (Session Controls, Conversation Language, Theme) and
 * the Speech button by the message box, all shown with RowMenu.
 *
 * A menu's items stand for controls kept in #menu-panels, which is not
 * shown: an item presses its button, or chooses its option. The Speech
 * button names the settings it shows (data-menu-panel, by id); they are
 * moved into the panel while it is open and back to their places when it
 * closes, so that each setting is in the page once.
 */
(function() {
  'use strict';

  function open(button) {
    const parts = button.dataset.menuPanel.split(' ').map((id) => $id(id)).filter(Boolean);
    const body = document.createElement('div');
    body.setAttribute('role', 'dialog');
    body.setAttribute('aria-label', button.title || button.textContent.trim());
    const places = parts.map((part) => {
      const place = document.createComment('menu-panel');
      part.replaceWith(place);
      body.appendChild(part);
      return place;
    });
    window.RowMenu.openPanel(button, body, () => {
      parts.forEach((part, i) => places[i].replaceWith(part));
    });
  }

  // The header names the language chosen.
  function showLanguage() {
    const select = $id('conversation-language');
    const name = $id('header-language-name');
    const option = select && select.selectedOptions[0];
    if (name) name.textContent = option ? option.dataset.native || option.textContent.trim() : '';
  }

  // The item that stands for a button of #menu-panels.
  function itemOf(id, more) {
    const control = $id(id);
    if (!control || control.hidden) return null;
    const icon = control.querySelector('i');
    return Object.assign({
      label: control.textContent.trim(),
      icon: icon ? icon.className : '',
      disabled: control.disabled,
      action: () => control.click()
    }, more);
  }

  // A language can be looked for by its own name, by its English name and by
  // its name in the page's language.
  function languageItems() {
    const select = $id('conversation-language');
    let names = null;
    try {
      names = new Intl.DisplayNames([document.documentElement.lang || 'en'], { type: 'language' });
    } catch (_) { /* the names shown are enough */ }
    const named = (code) => { try { return names ? names.of(code) : ''; } catch (_) { return ''; } };
    return Array.from(select ? select.options : []).map((option) => ({
      label: option.textContent.trim(),
      checked: option.selected,
      words: [option.value === 'auto' ? '' : named(option.value)],
      action: () => {
        select.value = option.value;
        select.dispatchEvent(new Event('change', { bubbles: true }));
      }
    }));
  }

  const MENUS = {
    'header-session': () => [itemOf('load'), itemOf('save'), itemOf('export-pdf'), 'divider',
      itemOf('reset', { danger: true, note: getTranslation('ui.resetDescription',
        'Clears the conversation and returns the parameters to their defaults. The app stays.') }),
      itemOf('reset-all', { danger: true, note: getTranslation('ui.resetAllDescription',
        'Reloads the page without a chosen app. Saved settings and the history stay.') })],
    'header-language': languageItems,
    'header-theme': () => ['theme-system', 'theme-light', 'theme-dark'].map((id) =>
      itemOf(id, { checked: $id(id).getAttribute('aria-pressed') === 'true' }))
  };

  const OPTIONS = {
    'header-language': () => ({ search: {
      label: getTranslation('ui.searchLanguages', 'Search languages'),
      none: getTranslation('ui.noLanguageFound', 'No language found')
    } })
  };

  function init() {
    Object.keys(MENUS).forEach((id) => {
      $on($id(id), 'click', () => window.RowMenu.open($id(id), MENUS[id]().filter(Boolean),
        OPTIONS[id] && OPTIONS[id]()));
    });
    document.querySelectorAll('[data-menu-panel]').forEach((button) => {
      button.addEventListener('click', () => {
        // Pressed again, it closes: the parts are back before they are looked for.
        if (button.getAttribute('aria-expanded') === 'true') window.RowMenu.close(true);
        else { window.RowMenu.close(false); open(button); }
      });
    });
    $on($id('conversation-language'), 'change', showLanguage);
    showLanguage();
  }

  window.MenuPanels = { showLanguage: showLanguage };
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();

  if (typeof module !== 'undefined' && module.exports) module.exports = window.MenuPanels;
})();

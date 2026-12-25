/**
 * app-tools.js
 *
 * The desktop app's own controls in the status bar (the page's zoom and the
 * console) and Reset All in the header's Session menu. They act through the
 * app's bridge (electronAPI) and are not shown in another browser.
 */
(function() {
  'use strict';

  function init() {
    const app = window.electronAPI;
    if (!app || typeof app.zoomReset !== 'function') return;
    const press = (id, act) => $on($id(id), 'click', act);
    press('app-zoom-out', () => app.zoomOut());
    press('app-zoom-reset', () => app.zoomReset());
    press('app-zoom-in', () => app.zoomIn());
    press('app-console', () => app.focusMainWindow());
    press('reset-all', () => {
      const question = getTranslation('ui.resetAllConfirm',
        'Reset the page and return to choosing an app? Saved settings and the history stay.');
      if (window.confirm(question)) app.resetWebUI();
    });
    ['app-tools', 'reset-all'].forEach((id) => { const el = $id(id); if (el) el.hidden = false; });
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();
})();

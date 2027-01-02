// Gives the start window's page its language (index.html).
// Initialize i18n for message re-translation (guarded)
(function(){
  try {
    if (typeof window.i18n === 'undefined' && typeof I18n !== 'undefined') {
      window.i18n = new I18n();
    }
    // Set initial language from cookie
    const m = document.cookie && document.cookie.match(/ui-language=([^;]+)/);
    if (m && m[1] && window.i18n && typeof window.i18n.setLanguage === 'function') {
      window.i18n.setLanguage(m[1]);
    }
  } catch (e) {
    console.warn('i18n init skipped:', e && e.message);
  }
})();

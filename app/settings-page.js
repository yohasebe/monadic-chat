// The script of the settings window's page (settings.html).
// ─── State Management ───
let settingsDirty = false;
let settingsInitialSnapshot = '';
let dirtyListenersAttached = false;
let initialLanguage = 'en';
let closingAfterSave = false;

// The heading shows the chosen category's icon and name.
function setContentTitle(item) {
  document.getElementById('content-title-text').textContent = item.querySelector('span').textContent;
  const icon = item.querySelector('i');
  if (icon) document.getElementById('content-title-icon').className = icon.className;
}

// Actions tab state
let actionDockerStatus = 'Stopped';
let actionMetRequirements = false;

// Per-container build options snapshots from main process
// (~/monadic/log/{python,privacy,extractor}_build_options.txt). The
// recomputeRebuildBadges() helper diffs the live form values against
// these to flip the "rebuild needed" badges in real time.
let buildOptionsSnapshots = {};

const takeSettingsSnapshot = () => {
  const form = document.getElementById('settings-form');
  const obj = {};
  form.querySelectorAll('input, select, textarea').forEach(el => {
    if (!el.id) return;
    obj[el.id] = el.type === 'checkbox' ? !!el.checked : el.value;
  });
  return JSON.stringify(obj);
};

// ─── Dialog Accessibility Helper ───
function setupDialogAccessibility(dialogId, onDismiss) {
  const dialog = document.getElementById(dialogId);
  if (!dialog) return;
  // Focus the last button (primary action) by default
  const buttons = dialog.querySelectorAll('button');
  if (buttons.length) buttons[buttons.length - 1].focus();
  // Escape key dismisses dialog
  const escHandler = (e) => {
    if (e.key === 'Escape') {
      e.preventDefault();
      document.removeEventListener('keydown', escHandler);
      onDismiss();
    }
  };
  document.addEventListener('keydown', escHandler);
  // Focus trap: cycle through focusable elements within dialog
  const focusable = dialog.querySelectorAll('button');
  if (focusable.length > 1) {
    const first = focusable[0];
    const last = focusable[focusable.length - 1];
    dialog.addEventListener('keydown', (e) => {
      if (e.key !== 'Tab') return;
      if (e.shiftKey && document.activeElement === first) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault();
        first.focus();
      }
    });
  }
}

// ─── Extractor master toggle handler ───
document.addEventListener('change', (ev) => {
  if (ev.target && ev.target.id === 'install-extractor-service') {
    syncExtractorLangsEnabled();
    updateActionButtons();
  }
});

// ─── Name finder language helpers ───
// Presidio-supported languages exposed in the UI. English is required
// and always included (the checkbox is checked + disabled in markup).
// Other languages are opt-in. All language models are baked into the
// container image; the selection here is applied at runtime on Save
// (no rebuild involved).
const PRIVACY_OPT_LANGS = ['de', 'es', 'fr', 'it', 'ja', 'nl', 'pt', 'zh'];

function collectPrivacyLangs() {
  const langs = ['en'];  // English is mandatory
  PRIVACY_OPT_LANGS.forEach(code => {
    const el = document.getElementById('privacy-lang-' + code);
    if (el && el.checked) langs.push(code);
  });
  return langs.join(',');
}

function applyPrivacyLangs(value) {
  const tokens = String(value || 'en').split(',').map(s => s.trim()).filter(Boolean);
  PRIVACY_OPT_LANGS.forEach(code => {
    const el = document.getElementById('privacy-lang-' + code);
    if (el) el.checked = tokens.includes(code);
  });
}

// ─── Extractor Service (Library Quality Pack) helpers ───
// RapidOCR-supported languages exposed in the UI. English is included
// by default whenever the pack is installed.
const EXTRACTOR_OCR_LANGS = ['en', 'ja', 'zh', 'ko'];

function collectExtractorLangs() {
  const langs = [];
  EXTRACTOR_OCR_LANGS.forEach(code => {
    const el = document.getElementById('extractor-lang-' + code);
    if (el && el.checked) langs.push(code);
  });
  // Defense in depth: the HTML pins extractor-lang-en as `checked
  // disabled`, but if the env file is hand-edited to drop 'en' we
  // still re-insert it so the build never produces an EN-less
  // OCR pack — RapidOCR's other-language models lean on Latin as
  // the foundational layer.
  if (!langs.includes('en')) langs.unshift('en');
  return langs.join(',');
}

function applyExtractorLangs(value) {
  const tokens = String(value || 'en,ja,zh,ko').split(',').map(s => s.trim()).filter(Boolean);
  EXTRACTOR_OCR_LANGS.forEach(code => {
    // English is hardcoded as `checked disabled` in the HTML; do not
    // overwrite its state from saved env, which could otherwise flip
    // the visual to unchecked when 'en' was missing from a hand-edited
    // EXTRACTOR_LANGS string.
    if (code === 'en') return;
    const el = document.getElementById('extractor-lang-' + code);
    if (el) el.checked = tokens.includes(code);
  });
}

function syncExtractorLangsEnabled() {
  const master = document.getElementById('install-extractor-service');
  const enabled = !!(master && master.checked);
  EXTRACTOR_OCR_LANGS.forEach(code => {
    // Skip 'en' — it stays disabled+checked permanently to mirror the
    // Privacy "always-installed" pattern. Toggling its disabled state
    // here would flicker the visual when the master is enabled.
    if (code === 'en') return;
    const el = document.getElementById('extractor-lang-' + code);
    if (el) el.disabled = !enabled;
  });
  const wrapper = document.getElementById('extractor-langs-extra');
  if (wrapper) wrapper.style.opacity = enabled ? '1' : '0.5';
}

// ─── Container State Badge ───
// Each Install Options section title carries a [data-container] badge
// whose appearance reflects the build state of that container, derived
// from a diff between the live form values and the build options
// snapshot recorded by docker/monadic.sh. Possible states (one badge
// per section, color & label vary):
//   in-sync         — image matches the saved options
//   rebuild-needed  — image exists but Build now would differ
//   not-built       — image has not been built yet
//   disabled        — master toggle off (Extractor only; Privacy has no
//                     master toggle since English is always installed)
// Master toggles do NOT affect the build itself (they are runtime
// flags), so toggling them leaves the in-sync/rebuild-needed verdict
// unchanged unless the master is off (then the section is disabled).
function recomputeRebuildBadges() {
  const $val = id => document.getElementById(id);

  const pythonState = (() => {
    const prev = buildOptionsSnapshots.python_service;
    if (!prev) return 'not-built';
    const pyKeys = {
      INSTALL_LATEX: 'install-latex',
      PYOPT_NLTK: 'pyopt-nltk',
      PYOPT_SPACY: 'pyopt-spacy',
      PYOPT_GENSIM: 'pyopt-gensim',
      PYOPT_LIBROSA: 'pyopt-librosa',
      PYOPT_MEDIAPIPE: 'pyopt-mediapipe',
      PYOPT_TRANSFORMERS: 'pyopt-transformers',
      PYOPT_PLOTLY_STATIC: 'pyopt-plotly-static',
      PYOPT_JUPYTERLAB: 'pyopt-jupyterlab',
      IMGOPT_IMAGEMAGICK: 'imgopt-imagemagick'
    };
    const diff = Object.entries(pyKeys).some(([envKey, id]) => {
      const el = $val(id);
      if (!el) return false;
      const cur = el.checked ? 'true' : 'false';
      return prev[envKey] !== undefined && String(prev[envKey]) !== cur;
    });
    return diff ? 'rebuild-needed' : 'in-sync';
  })();

  const privacyState = (() => {
    // All language models are baked into the image and PRIVACY_LANGS
    // is applied at runtime, so once built the section is always
    // in sync — language toggles never require a rebuild.
    const prev = buildOptionsSnapshots.privacy_service;
    return prev ? 'in-sync' : 'not-built';
  })();

  const extractorState = (() => {
    if (!$val('install-extractor-service')?.checked) return 'disabled';
    // OCR languages/backend are runtime settings; like Privacy, the
    // only meaningful states are built vs not built.
    const prev = buildOptionsSnapshots.extractor_service;
    return prev ? 'in-sync' : 'not-built';
  })();

  const states = {
    python_service: pythonState,
    privacy_service: privacyState,
    extractor_service: extractorState
  };
  document.querySelectorAll('label[data-container]').forEach(el => {
    const c = el.getAttribute('data-container');
    el.setAttribute('data-state', states[c] || 'in-sync');
  });
}

// ─── Actions Tab Logic ───
function updateActionButtons() {
  const s = actionDockerStatus;
  const met = actionMetRequirements;
  const buildable = s === 'Stopped' || s === 'Uninstalled';
  const extractorOn = !!(document.getElementById('install-extractor-service') || {}).checked;
  const jupyterOn = !!(document.getElementById('pyopt-jupyterlab') || {}).checked;
  const rules = {
    'action-start': s === 'Stopped',
    'action-stop': ['Running', 'Ready', 'Starting', 'Building'].includes(s),
    'action-restart': s === 'Running' || s === 'Ready',
    'action-build': buildable,
    'action-build-ruby': buildable,
    'action-build-python': buildable,
    'action-build-user': buildable,
    'action-build-privacy': buildable,
    'action-build-extractor': buildable && extractorOn,
    'action-open-jupyter': (s === 'Running' || s === 'Ready') && met && jupyterOn,
    'action-stop-jupyter': (s === 'Running' || s === 'Ready') && met && jupyterOn,
    'action-import-db': s === 'Stopped' && met,
    'action-export-db': s === 'Stopped' && met,
  };
  for (const [id, enabled] of Object.entries(rules)) {
    const btn = document.getElementById(id);
    if (btn) btn.disabled = !enabled;
  }
  const statusEl = document.getElementById('action-status-text');
  if (statusEl) statusEl.textContent = s;
}

const actionCommandMap = {
  'action-start': 'start',
  'action-stop': 'stop',
  'action-restart': 'restart',
  'action-build': 'build',
  'action-build-ruby': 'build_ruby_container',
  'action-build-python': 'build_python_container',
  'action-build-user': 'build_user_containers',
  'action-build-privacy': 'build_privacy_container',
  'action-build-extractor': 'build_extractor_container',
  'action-open-jupyter': 'open-jupyter',
  'action-stop-jupyter': 'stop-jupyter',
  'action-import-db': 'import-db',
  'action-export-db': 'export-db',
};

function executeAction(command) {
  const isDirty = (takeSettingsSnapshot() !== settingsInitialSnapshot);
  if (isDirty) {
    showActionConfirmDialog(async () => {
      closingAfterSave = true;
      let saved = false;
      try {
        saved = await saveSettingsFromForm();
      } finally {
        closingAfterSave = false;
      }
      if (!saved) return; // stay open; the Save button shows the failure state
      window.electronAPI.sendCommand(command);
      window.electronAPI.confirmCloseSettings();
    });
  } else {
    window.electronAPI.sendCommand(command);
    window.electronAPI.confirmCloseSettings();
  }
}

function showActionConfirmDialog(onConfirm) {
  const dialogHTML = `
    <div id="actionConfirmDialog" role="dialog" aria-modal="true" aria-labelledby="actionConfirmDialogTitle" style="position: fixed; top: 0; left: 0; width: 100%; height: 100%;
        background-color: rgba(0,0,0,0.5); z-index: 3000; display: flex; align-items: center;
        justify-content: center;">
      <div class="confirm-dialog-box" style="border-radius: 10px; box-shadow: 0 8px 32px rgba(0,0,0,0.2);
          padding: 24px; max-width: 420px; font-family: var(--font-sans, 'Inter', sans-serif);">
        <h3 id="actionConfirmDialogTitle" class="confirm-dialog-text" style="margin-top: 0; font-size: 16px; font-weight: 600;">${settingsI18n.t('settings.messages.unsavedTitle')}</h3>
        <p class="confirm-dialog-text" style="margin-bottom: 20px; font-weight: normal; font-size: 14px;">
          ${settingsI18n.t('settings.messages.actionConfirmMessage') || 'Save settings and execute?'}
        </p>
        <div style="text-align: right; display: flex; gap: 8px; justify-content: flex-end;">
          <button id="actionConfirmCancel" type="button" class="btn btn-sm btn-secondary">${settingsI18n.t('settings.buttons.close') || 'Cancel'}</button>
          <button id="actionConfirmOk" type="button" class="btn btn-sm btn-primary">${settingsI18n.t('settings.messages.actionSaveAndExecute') || 'Save & Execute'}</button>
        </div>
      </div>
    </div>`;
  document.body.insertAdjacentHTML('beforeend', dialogHTML);
  document.getElementById('actionConfirmCancel').addEventListener('click', () => {
    document.getElementById('actionConfirmDialog')?.remove();
  });
  document.getElementById('actionConfirmOk').addEventListener('click', () => {
    document.getElementById('actionConfirmDialog')?.remove();
    onConfirm();
  });
  setupDialogAccessibility('actionConfirmDialog', () => {
    document.getElementById('actionConfirmCancel')?.click();
  });
}

// ─── Help Data ───
// The state the server gives of its help data, with the one action
// the state allows; followed while an installation runs.
const helpDataText = (key) => settingsI18n.t('settings.helpData.' + key);
const HELP_DATA_ACTIONS = { not_installed: 'install', update_available: 'update', legacy: 'reinstall', failed: 'retry' };
let helpDataTimer = null;
let helpDataAsking = false;

function showHelpData(shown) {
  const group = document.getElementById('help-data');
  const status = document.getElementById('help-data-status');
  const button = document.getElementById('help-data-install');
  group.dataset.state = shown.state;
  let text = helpDataText(shown.state);
  if (shown.stage) {
    text += ' ' + helpDataText(shown.stage);
    if (shown.total !== undefined) text += `: ${shown.processed} / ${shown.total}`;
  }
  status.removeAttribute('data-i18n');
  status.textContent = text;
  const action = HELP_DATA_ACTIONS[shown.state];
  button.hidden = !action;
  button.disabled = !action || helpDataAsking;
  button.textContent = action ? helpDataText(action) : '';
}

async function refreshHelpData() {
  clearTimeout(helpDataTimer);
  const shown = (await window.electronAPI.helpDataStatus()) || { state: 'unavailable' };
  showHelpData(shown);
  // Followed while an installation runs, and until a server that is
  // starting can be asked, as long as the group is in view.
  const next = { installing: 1000, unavailable: 3000 }[shown.state];
  if (next && document.getElementById('help-data').offsetParent) helpDataTimer = setTimeout(refreshHelpData, next);
}

function helpDataNotice(key) {
  const notice = document.getElementById('help-data-notice');
  notice.textContent = key ? helpDataText(key) : '';
  notice.hidden = !key;
}

document.getElementById('help-data-install').addEventListener('click', async () => {
  if (helpDataAsking) return;
  helpDataAsking = true;
  document.getElementById('help-data-install').disabled = true;
  helpDataNotice(null);
  const result = await window.electronAPI.helpDataInstall();
  helpDataAsking = false;
  if (result !== 'started') helpDataNotice(result === 'busy' ? 'busy' : 'startFailed');
  refreshHelpData();
});
document.getElementById('help-data-refresh').addEventListener('click', () => {
  helpDataNotice(null);
  refreshHelpData();
});
document.querySelector('#category-list li[data-category="actions"]').addEventListener('click', refreshHelpData);

// ─── Category Switching ───
document.querySelectorAll('#category-list li').forEach(item => {
  item.addEventListener('click', () => {
    const previous = document.querySelector('#category-list li.active');
    previous.classList.remove('active');
    previous.querySelector('.category-button')?.removeAttribute('aria-current');
    item.classList.add('active');
    item.querySelector('.category-button')?.setAttribute('aria-current', 'true');
    document.querySelectorAll('.settings-panel').forEach(p => p.classList.remove('active'));
    document.getElementById(`panel-${item.dataset.category}`).classList.add('active');
    setContentTitle(item);
  });
});

// The API key fields of providers that are not offered (sent with the
// settings): hidden, and left out of what is saved so the stored keys
// stay as they are.
let hiddenApiKeys = [];

// A key or reference as it is used: without the spaces and the pair of
// quotation marks a copy can bring along (1Password copies a reference
// as "op://...").
const keyText = (value) => value.trim().replace(/^(["'])(.*)\1$/, '$2').replace(/^“(.*)”$/, '$1').trim();

// ─── Save Handler ───
// Collects the form, saves via IPC invoke, and reflects the result on
// the Save button. Returns true only when the env file write succeeded,
// so close-and-save flows can refuse to close on failure.
async function saveSettingsFromForm() {
  document.querySelectorAll('#panel-api-keys .api-key-field input').forEach(input => { input.value = keyText(input.value); });
  const previousBrowserMode = document.getElementById('browser-mode').getAttribute('data-previous-value') || 'internal';

  const data = {
    OPENAI_API_KEY: document.getElementById('openai-api-key').value,
    ANTHROPIC_API_KEY: document.getElementById('anthropic-api-key').value,
    COHERE_API_KEY: document.getElementById('cohere-api-key').value,
    GEMINI_API_KEY: document.getElementById('gemini-api-key').value,
    MISTRAL_API_KEY: document.getElementById('mistral-api-key').value,
    XAI_API_KEY: document.getElementById('xai-api-key').value,
    DEEPSEEK_API_KEY: document.getElementById('deepseek-api-key').value,
    META_API_KEY: document.getElementById('meta-api-key').value,
    ELEVENLABS_API_KEY: document.getElementById('elevenlabs-api-key').value,
    TAVILY_API_KEY: document.getElementById('tavily-api-key').value,
    ROUGE_THEME: document.getElementById('rouge-theme').value,
    TTS_DICT_PATH: document.getElementById('tts-dict-path').value,
    EXTRA_LOGGING: document.getElementById('extra-logging').checked,
    LIBRARY_IN_CHATS: document.getElementById('library-in-chats').checked,
    HISTORY_IN_CHATS: document.getElementById('history-in-chats').checked,
    WEB_SEARCH_IN_CHATS: document.getElementById('web-search-in-chats').checked,
    WIKIPEDIA_IN_CHATS: document.getElementById('wikipedia-in-chats').checked,
    SECOND_OPINION_IN_CHATS: document.getElementById('second-opinion-in-chats').checked,
    BROWSER_MODE: document.getElementById('browser-mode').value,
    MCP_SERVER_ENABLED: document.getElementById('mcp-server-enabled').checked,
    MCP_SERVER_PORT: document.getElementById('mcp-server-port').value,
    MCP_SERVER_TOKEN: document.getElementById('mcp-server-token').value.trim(),
    UI_LANGUAGE: document.getElementById('ui-language').value,
    AUTO_TTS_MAX_BYTES: document.getElementById('auto-tts-max-bytes').value,
    OPEN_AT_LOGIN: document.getElementById('open-at-login').checked,
    MENU_BAR_MODE: document.getElementById('menu-bar-mode').checked,
    BACKGROUND_REPLY_NOTIFICATIONS: document.getElementById('background-reply-notifications').checked,
    // Install Options
    INSTALL_LATEX: document.getElementById('install-latex').checked,
    PYOPT_NLTK: document.getElementById('pyopt-nltk').checked,
    PYOPT_SPACY: document.getElementById('pyopt-spacy').checked,
    PYOPT_GENSIM: document.getElementById('pyopt-gensim').checked,
    PYOPT_LIBROSA: document.getElementById('pyopt-librosa').checked,
    PYOPT_MEDIAPIPE: document.getElementById('pyopt-mediapipe').checked,
    PYOPT_TRANSFORMERS: document.getElementById('pyopt-transformers').checked,
    PYOPT_PLOTLY_STATIC: document.getElementById('pyopt-plotly-static').checked,
    PYOPT_JUPYTERLAB: document.getElementById('pyopt-jupyterlab').checked,
    IMGOPT_IMAGEMAGICK: document.getElementById('imgopt-imagemagick').checked,
    EXTRACTOR_SERVICE: document.getElementById('install-extractor-service').checked,
    EXTRACTOR_LANGS: collectExtractorLangs(),
    PRIVACY_LANGS: collectPrivacyLangs()
  };
  hiddenApiKeys.forEach(key => { delete data[key]; });

  const saveBtn = document.getElementById('save-settings-btn');
  const saveIcon = saveBtn.querySelector('i');
  saveBtn.disabled = true;
  let saveResult;
  try {
    saveResult = await window.electronAPI.saveSettings(data);
  } catch (error) {
    saveResult = { success: false };
  } finally {
    saveBtn.disabled = false;
  }

  if (!saveResult || !saveResult.success) {
    // Nothing was written — keep the dirty state so the user can retry
    saveBtn.classList.add('save-failed');
    saveIcon.className = 'fas fa-triangle-exclamation';
    setTimeout(() => {
      saveBtn.classList.remove('save-failed');
      saveIcon.className = 'fas fa-save';
    }, 2500);
    return false;
  }

  // Show save confirmation on the button itself (icon + color only)
  saveBtn.classList.add('saved');
  saveIcon.className = 'fas fa-check';
  setTimeout(() => {
    saveBtn.classList.remove('saved');
    saveIcon.className = 'fas fa-save';
  }, 1500);

  settingsInitialSnapshot = takeSettingsSnapshot();
  settingsDirty = false;

  // Update previous values so consecutive saves compare correctly
  document.getElementById('browser-mode').setAttribute('data-previous-value', data.BROWSER_MODE);

  // A browser mode change takes effect when the window reopens
  if (!closingAfterSave) {
    if (data.BROWSER_MODE !== previousBrowserMode) {
      window.electronAPI.closeSettings();
    }
  }

  return true;
}

document.getElementById('settings-form').addEventListener('submit', (event) => {
  event.preventDefault();
  saveSettingsFromForm();
});

// ─── Unsaved Changes Dialog ───
function showUnsavedDialog(onSave) {
  const dialogHTML = `
    <div id="unsavedDialog" role="dialog" aria-modal="true" aria-labelledby="unsavedDialogTitle" style="position: fixed; top: 0; left: 0; width: 100%; height: 100%;
        background-color: rgba(0,0,0,0.5); z-index: 3000; display: flex; align-items: center;
        justify-content: center;">
      <div class="confirm-dialog-box" style="border-radius: 10px; box-shadow: 0 8px 32px rgba(0,0,0,0.2);
          padding: 24px; max-width: 420px; font-family: var(--font-sans, 'Inter', sans-serif);">
        <h3 id="unsavedDialogTitle" class="confirm-dialog-text" style="margin-top: 0; font-size: 16px; font-weight: 600;">${settingsI18n.t('settings.messages.unsavedTitle') || 'Unsaved Changes'}</h3>
        <p class="confirm-dialog-text" style="margin-bottom: 20px; font-weight: normal; font-size: 14px;">
          ${settingsI18n.t('settings.messages.unsavedMessage') || 'You have unsaved changes. Save before closing?'}
        </p>
        <div style="text-align: right; display: flex; gap: 8px; justify-content: flex-end;">
          <button id="unsavedDiscard" type="button" class="btn btn-sm btn-secondary">${settingsI18n.t('settings.buttons.close') || 'Close'}</button>
          <button id="unsavedSave" type="button" class="btn btn-sm btn-primary">${settingsI18n.t('settings.messages.saveAndClose') || 'Save and Close'}</button>
        </div>
      </div>
    </div>`;
  document.body.insertAdjacentHTML('beforeend', dialogHTML);
  document.getElementById('unsavedDiscard').addEventListener('click', () => {
    // Revert language if it was changed without saving
    const currentLanguage = document.getElementById('ui-language').value;
    if (currentLanguage !== initialLanguage) {
      settingsI18n.setLanguage(initialLanguage);
      window.electronAPI.changeUILanguage(initialLanguage);
    }
    document.getElementById('unsavedDialog')?.remove();
    window.electronAPI.confirmCloseSettings();
  });
  document.getElementById('unsavedSave').addEventListener('click', async () => {
    closingAfterSave = true;
    let saved = false;
    try {
      saved = (await onSave?.()) !== false;
    } finally {
      closingAfterSave = false;
      document.getElementById('unsavedDialog')?.remove();
    }
    if (saved) {
      window.electronAPI.confirmCloseSettings();
    }
    // On failure the window stays open; the Save button shows the
    // red failure state so the user can retry or discard explicitly
  });
  // Accessibility: focus trap, Escape key dismiss
  setupDialogAccessibility('unsavedDialog', () => {
    document.getElementById('unsavedDiscard')?.click();
  });
}

// ─── Load Settings from Main Process ───
window.electronAPI.onLoadSettings((_event, data) => {
  // Clean up any stale dialogs from previous session
  document.getElementById('unsavedDialog')?.remove();

  document.getElementById('openai-api-key').value = data.OPENAI_API_KEY || '';
  document.getElementById('anthropic-api-key').value = data.ANTHROPIC_API_KEY || '';
  document.getElementById('cohere-api-key').value = data.COHERE_API_KEY || '';
  document.getElementById('gemini-api-key').value = data.GEMINI_API_KEY || '';
  document.getElementById('mistral-api-key').value = data.MISTRAL_API_KEY || '';
  document.getElementById('xai-api-key').value = data.XAI_API_KEY || '';
  document.getElementById('deepseek-api-key').value = data.DEEPSEEK_API_KEY || '';
  document.getElementById('meta-api-key').value = data.META_API_KEY || '';
  document.getElementById('elevenlabs-api-key').value = data.ELEVENLABS_API_KEY || '';
  document.getElementById('tavily-api-key').value = data.TAVILY_API_KEY || '';
  hiddenApiKeys = Array.isArray(data._HIDDEN_API_KEYS) ? data._HIDDEN_API_KEYS : [];
  document.querySelectorAll('#panel-api-keys .setting-group').forEach(group => {
    const label = group.querySelector('label');
    group.style.display = label && hiddenApiKeys.includes(label.textContent.trim()) ? 'none' : '';
  });
  document.getElementById('rouge-theme').value = data.ROUGE_THEME || 'github:light';
  document.getElementById('tts-dict-path').value = data.TTS_DICT_PATH || '';
  document.getElementById('auto-tts-max-bytes').value = data.AUTO_TTS_MAX_BYTES || '400';
  document.getElementById('extra-logging').checked = data.EXTRA_LOGGING == "true" || false;
  // On unless turned off.
  document.getElementById('library-in-chats').checked = window.settingValues.onUnlessFalse(data.LIBRARY_IN_CHATS);
  document.getElementById('history-in-chats').checked = window.settingValues.offUnlessTrue(data.HISTORY_IN_CHATS);
  document.getElementById('web-search-in-chats').checked = window.settingValues.onUnlessFalse(data.WEB_SEARCH_IN_CHATS);
  document.getElementById('wikipedia-in-chats').checked = window.settingValues.onUnlessFalse(data.WIKIPEDIA_IN_CHATS);
  document.getElementById('second-opinion-in-chats').checked = window.settingValues.onUnlessFalse(data.SECOND_OPINION_IN_CHATS);
  document.getElementById('mcp-server-enabled').checked = data.MCP_SERVER_ENABLED == "true" || false;
  document.getElementById('mcp-server-port').value = data.MCP_SERVER_PORT || '3100';
  document.getElementById('mcp-server-token').value = data.MCP_SERVER_TOKEN || '';
  document.getElementById('open-at-login').checked = data.OPEN_AT_LOGIN == "true" || false;
  document.getElementById('menu-bar-mode').checked = data.MENU_BAR_MODE == "true" || false;
  // On unless turned off.
  document.getElementById('background-reply-notifications').checked = window.settingValues.onUnlessFalse(data.BACKGROUND_REPLY_NOTIFICATIONS);
  // Install Options
  document.getElementById('install-latex').checked = data.INSTALL_LATEX == "true" || false;
  document.getElementById('pyopt-nltk').checked = data.PYOPT_NLTK == "true" || false;
  document.getElementById('pyopt-spacy').checked = data.PYOPT_SPACY == "true" || false;
  document.getElementById('pyopt-gensim').checked = data.PYOPT_GENSIM == "true" || false;
  document.getElementById('pyopt-librosa').checked = data.PYOPT_LIBROSA == "true" || false;
  document.getElementById('pyopt-mediapipe').checked = data.PYOPT_MEDIAPIPE == "true" || false;
  document.getElementById('pyopt-transformers').checked = data.PYOPT_TRANSFORMERS == "true" || false;
  document.getElementById('pyopt-plotly-static').checked = data.PYOPT_PLOTLY_STATIC == "true" || false;
  document.getElementById('pyopt-jupyterlab').checked = data.PYOPT_JUPYTERLAB == "true" || false;
  document.getElementById('imgopt-imagemagick').checked = data.IMGOPT_IMAGEMAGICK == "true" || false;
  // Extractor Service: master flag + OCR-language extras (default en,ja,zh,ko)
  document.getElementById('install-extractor-service').checked = data.EXTRACTOR_SERVICE == "true" || false;
  applyExtractorLangs(data.EXTRACTOR_LANGS || 'en,ja,zh,ko');
  applyPrivacyLangs(data.PRIVACY_LANGS || 'en');
  syncExtractorLangsEnabled();

  // Pending-rebuild badges. Compare live form values against the build
  // options snapshot recorded by docker/monadic.sh after each build, so
  // that any toggle (or Save without rebuilding) is reflected on the
  // section badge in real time without reopening Settings.
  buildOptionsSnapshots = data._BUILD_OPTIONS_SNAPSHOTS || {};
  recomputeRebuildBadges();
  document.getElementById('ui-language').value = data.UI_LANGUAGE || 'en';

  // Sync UI language and track initial value for discard revert
  initialLanguage = data.UI_LANGUAGE || 'en';
  settingsI18n.setLanguage(initialLanguage);
  const activeItem = document.querySelector('#category-list li.active');
  if (activeItem) setContentTitle(activeItem);


  // Browser mode
  const browserModeValue = data.BROWSER_MODE || 'internal';
  const browserModeSelect = document.getElementById('browser-mode');
  const browserValueExists = Array.from(browserModeSelect.options).some(opt => opt.value === browserModeValue);
  browserModeSelect.value = browserValueExists ? browserModeValue : 'internal';
  browserModeSelect.setAttribute('data-previous-value', browserModeSelect.value);

  // Actions tab status
  actionDockerStatus = data.DOCKER_STATUS || 'Stopped';
  actionMetRequirements = data.MET_REQUIREMENTS === 'true';
  updateActionButtons();

  // Track dirty state. Also recompute the per-container "rebuild
  // needed" badges on every change so any toggle (master, language,
  // Python options) is reflected immediately without reopening the
  // panel. Recompute is a cheap pure-DOM read; safe to run for any
  // input, not just Install Options ones.
  settingsDirty = false;
  if (!dirtyListenersAttached) {
    const formEl = document.getElementById('settings-form');
    formEl.querySelectorAll('input, select, textarea').forEach(el => {
      el.addEventListener('change', () => { settingsDirty = true; recomputeRebuildBadges(); });
      el.addEventListener('input', () => { settingsDirty = true; });
    });
    dirtyListenersAttached = true;
  }
  settingsInitialSnapshot = takeSettingsSnapshot();

  // Display app version
  if (data.APP_VERSION) {
    document.getElementById('app-version').textContent = data.APP_VERSION;
  }

  // Hide loading overlay
  document.getElementById('loading-overlay').style.display = 'none';
});

// ─── Platform Guards ───
const platform = window.electronAPI?.platform || '';
if (platform === 'linux') {
  document.getElementById('open-at-login-group').style.display = 'none';
}
if (platform !== 'darwin') {
  document.getElementById('menu-bar-mode-group').style.display = 'none';
}

// ─── Request Settings ───
window.electronAPI.requestSettings();

// ─── Action Button Click Handlers ───
document.querySelectorAll('#panel-actions .action-btn').forEach(btn => {
  btn.addEventListener('click', () => {
    const command = actionCommandMap[btn.id];
    if (command) executeAction(command);
  });
});

// ─── Real-time Status Updates ───
window.electronAPI.onUpdateStatusIndicator((_event, status) => {
  actionDockerStatus = status;
  updateActionButtons();
});

// ─── Native Window Close Handler ───
window.electronAPI.onAttemptCloseSettings(() => {
  const isDirtyNow = (takeSettingsSnapshot() !== settingsInitialSnapshot);
  if (isDirtyNow) {
    showUnsavedDialog(() => saveSettingsFromForm());
  } else {
    window.electronAPI.confirmCloseSettings();
  }
});

// ─── Language Change ───
document.getElementById('ui-language').addEventListener('change', (event) => {
  const language = event.target.value;
  settingsI18n.setLanguage(language);
  window.electronAPI.changeUILanguage(language);
  // Update content title to match new language
  const activeItem = document.querySelector('#category-list li.active');
  if (activeItem) setContentTitle(activeItem);
});

// ─── TTS Dict File Picker ───
document.getElementById('select-tts-dict').addEventListener('click', async () => {
  const filePath = await window.electronAPI.selectTTSDict();
  if (filePath) {
    document.getElementById('tts-dict-path').value = filePath;
  }
});

// ─── Keyboard Shortcuts (cut/copy/paste/select-all) ───
// Note: copy/cut on password fields is a no-op by Chromium security design
document.querySelectorAll('input').forEach(input => {
  input.addEventListener('keydown', (e) => {
    if (e.ctrlKey || e.metaKey) {
      switch (e.key.toLowerCase()) {
        case 'a':
          e.preventDefault();
          e.target.select();
          break;
        case 'c':
          e.preventDefault();
          document.execCommand('copy');
          break;
        case 'x':
          e.preventDefault();
          document.execCommand('cut');
          break;
        case 'v':
          e.preventDefault();
          navigator.clipboard.readText().then(text => {
            const start = e.target.selectionStart;
            const end = e.target.selectionEnd;
            e.target.value = e.target.value.slice(0, start) + text + e.target.value.slice(end);
            e.target.setSelectionRange(start + text.length, start + text.length);
          });
          break;
      }
    }
  });
});

// ─── Check for Updates ───
document.getElementById('check-for-updates-btn').addEventListener('click', () => {
  window.electronAPI.checkForUpdates();
});

// ─── Save Button ───
document.getElementById('save-settings-btn').addEventListener('click', () => {
  document.getElementById('settings-form').dispatchEvent(new Event('submit', { cancelable: true }));
});

// ─── Close Button ───
document.getElementById('close-settings-btn').addEventListener('click', () => {
  const isDirtyNow = (takeSettingsSnapshot() !== settingsInitialSnapshot);
  if (isDirtyNow) {
    showUnsavedDialog(() => saveSettingsFromForm());
  } else {
    window.electronAPI.confirmCloseSettings();
  }
});

// ─── About Panel Links (open in external browser) ───
document.getElementById('link-homepage').addEventListener('click', (e) => {
  e.preventDefault();
  window.electronAPI.openExternal('https://yohasebe.github.io/monadic-chat/#/?id=monadic-chat');
});
document.getElementById('link-github').addEventListener('click', (e) => {
  e.preventDefault();
  window.electronAPI.openExternal('https://github.com/yohasebe/monadic-chat');
});

// ─── API Key Visibility Toggles ───
// ─── API key check ───
// Each key row gets a Check button. The main process sends the key to
// its provider and answers with status codes and default model ids
// only; everything is shown with textContent.
const KEY_CHECK_STATUSES = ['accepted', 'rejected', 'forbidden', 'rateLimited', 'serviceError', 'timeout',
  'unreachable', 'unexpected', 'invalidInput', 'badReference', 'opFailed', 'busy', 'unsupported'];
const KEY_CHECK_RESULTS = ['listed', 'notListed', 'notCheckable', 'unknown'];
const keyCheckText = (key) => settingsI18n.t('settings.keyCheck.' + key);

function renderKeyCheck(container, answer) {
  const status = KEY_CHECK_STATUSES.includes(answer.status) ? answer.status : 'unexpected';
  const line = document.createElement('p');
  let text = (status === 'accepted' ? '✓ ' : '✗ ') + keyCheckText('status.' + status);
  if (status === 'opFailed') {
    const reason = ['opMissing', 'notSignedIn', 'cancelled', 'notFound', 'timeout', 'failed'].includes(answer.reason) ? answer.reason : 'failed';
    text += ' (' + keyCheckText('op.' + reason) + ')';
  }
  line.textContent = text;
  container.appendChild(line);
  if (answer.defaultsUnavailable) {
    const note = document.createElement('p');
    note.textContent = keyCheckText('defaultsUnavailable');
    container.appendChild(note);
  }
  const models = Array.isArray(answer.models) ? answer.models : [];
  if (models.length === 0) return;
  const heading = document.createElement('p');
  heading.textContent = keyCheckText('heading');
  container.appendChild(heading);
  const table = document.createElement('table');
  table.className = 'key-check-models';
  models.forEach(row => {
    const tr = document.createElement('tr');
    const category = document.createElement('td');
    const label = keyCheckText('categories.' + row.category);
    category.textContent = label.startsWith('settings.') ? String(row.category) : label;
    const model = document.createElement('td');
    const code = document.createElement('code');
    code.textContent = String(row.model);
    model.appendChild(code);
    if (row.source === 'env' && row.envName) {
      model.appendChild(document.createTextNode(' (' + keyCheckText('envSource').replace('{name}', String(row.envName)) + ')'));
    }
    const result = document.createElement('td');
    const value = KEY_CHECK_RESULTS.includes(row.result) ? row.result : 'unknown';
    result.textContent = (value === 'listed' ? '✓ ' : value === 'notListed' ? '✗ ' : '– ') + keyCheckText('result.' + value);
    tr.append(category, model, result);
    table.appendChild(tr);
  });
  container.appendChild(table);
}

document.querySelectorAll('#panel-api-keys .api-key-field input').forEach(input => {
  const group = input.closest('.setting-group');
  const envKey = group.querySelector('label').textContent.trim();
  const row = document.createElement('div');
  row.className = 'key-check-row';
  const button = document.createElement('button');
  button.type = 'button';
  button.className = 'btn btn-sm btn-secondary key-check-btn';
  button.setAttribute('data-i18n', 'settings.keyCheck.check');
  button.textContent = keyCheckText('check');
  button.title = keyCheckText('checkHint');
  button.setAttribute('aria-description', keyCheckText('checkHint'));
  const result = document.createElement('div');
  result.className = 'key-check-result';
  result.setAttribute('aria-live', 'polite');
  row.appendChild(button);
  group.append(row, result);

  // A result belongs to the text it was checked with.
  let checkId = 0;
  input.addEventListener('input', () => {
    checkId++;
    result.replaceChildren();
  });
  input.addEventListener('change', () => { input.value = keyText(input.value); });
  button.addEventListener('click', async () => {
    const mine = ++checkId;
    input.value = keyText(input.value);
    button.disabled = true;
    button.textContent = keyCheckText('checking');
    result.replaceChildren();
    let answer;
    try {
      answer = await window.electronAPI.checkApiKey(envKey, input.value);
    } catch (_) {
      answer = null;
    }
    button.disabled = false;
    button.textContent = keyCheckText('check');
    if (mine !== checkId) return;
    renderKeyCheck(result, answer || { status: 'unexpected' });
  });
});

// Beside the name of each setting that has an explanation: a button that
// shows it. The browser opens, places and closes it (popover).
document.querySelectorAll('.setting-info').forEach((info, index) => {
  const names = Array.from(info.closest('.setting-group').querySelectorAll('label'))
    .filter((label) => label.compareDocumentPosition(info) & Node.DOCUMENT_POSITION_FOLLOWING);
  const name = names[names.length - 1];
  info.id = `setting-info-${index}`;
  name.id = name.id || `setting-name-${index}`;
  const button = document.createElement('button');
  button.type = 'button';
  button.className = 'info-btn';
  button.setAttribute('popovertarget', info.id);
  button.setAttribute('aria-labelledby', `setting-info-word-${index} ${name.id}`);
  button.innerHTML = '<i class="fas fa-info-circle" aria-hidden="true"></i>'
    + `<span id="setting-info-word-${index}" data-i18n="settings.buttons.explanation" hidden>Explanation</span>`;
  // Moving on with the keyboard closes it: it could cover what comes next.
  button.addEventListener('keydown', (e) => { if (e.key === 'Tab') info.hidePopover(); });
  name.after(button);
});

// The button says for a moment that the copy was made, then is itself again.
const sayCopied = (button) => {
  const label = settingsI18n.t('settings.labels.mcpServerTokenCopy') || 'Copy';
  button.textContent = settingsI18n.t('settings.labels.mcpServerTokenCopied') || 'Copied';
  clearTimeout(button.saidCopied);
  button.saidCopied = setTimeout(() => { button.textContent = label; }, 1500);
};

// The MCP server's token: a new one of 64 hexadecimal characters, and
// a copy of what the field holds (a hidden field copies nothing by
// itself).
document.getElementById('mcp-server-token-generate').addEventListener('click', () => {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  document.getElementById('mcp-server-token').value = Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('');
});
document.getElementById('mcp-server-token-copy').addEventListener('click', () => {
  const value = document.getElementById('mcp-server-token').value.trim();
  if (value) navigator.clipboard.writeText(value).then(() => sayCopied(document.getElementById('mcp-server-token-copy')));
});

document.querySelectorAll('.toggle-api-key-visibility').forEach(button => {
  // Named for screen readers; aria-pressed tells whether the key shows.
  button.setAttribute('aria-label', settingsI18n.t('settings.buttons.showApiKeys') || 'Show API Keys');
  button.addEventListener('click', () => {
    const targetId = button.getAttribute('data-target');
    const input = document.getElementById(targetId);
    const icon = button.querySelector('i');
    const show = input.type === 'password';
    input.type = show ? 'text' : 'password';
    icon.className = show ? 'fas fa-eye-slash' : 'fas fa-eye';
    button.setAttribute('aria-pressed', String(show));
  });
});

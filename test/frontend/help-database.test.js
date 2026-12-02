const fs = require('fs');
const path = require('path');

const ruby = path.resolve(__dirname, '../../docker/services/ruby');
const source = fs.readFileSync(path.join(ruby, 'public/js/monadic/help-database.js'), 'utf8');
const template = fs.readFileSync(path.join(ruby, 'views/_help_database_panel.erb'), 'utf8');
const $ = id => document.getElementById(id);
const flush = async () => { for (let i = 0; i < 8; i++) await Promise.resolve(); };

function mount() {
  document.body.innerHTML = template;
  window.eval(fs.readFileSync(path.join(ruby, 'public/js/monadic/dom-helpers.js'), 'utf8'));
  window.eval(source);
}

describe('Help data panel', () => {
  beforeEach(() => {
    jest.useFakeTimers();
    jest.spyOn(document, 'readyState', 'get').mockReturnValue('complete');
    window.webUIi18n = { t: key => key.replace('ui.helpData.', '') };
    window.monadicFetch = {
      getJson: jest.fn().mockResolvedValue({ state: 'not_installed', searchable: false }),
      postJson: jest.fn().mockResolvedValue({ accepted: true, state: 'installing' })
    };
  });

  afterEach(() => {
    jest.clearAllTimers();
    jest.useRealTimers();
    jest.restoreAllMocks();
    document.body.innerHTML = '';
  });

  test.each([
    ['not_installed', 'install'], ['update_available', 'update'], ['legacy', 'reinstall'],
    ['failed', 'retry'], ['installed', null], ['installing', null], ['unavailable', null]
  ])('renders %s with the appropriate action', async (state, action) => {
    window.monadicFetch.getJson.mockResolvedValue({ state, reason: state === 'failed' ? 'Count mismatch' : '' });
    mount();
    await flush();
    expect($('help-database-panel').hidden).toBe(false);
    expect($('help-database-status').textContent).toBe(state);
    expect($('help-database-install').hidden).toBe(!action);
    expect($('help-database-install').disabled).toBe(!action);
    if (action) expect($('help-database-install').textContent).toBe(action);
    if (state === 'failed') expect($('help-database-reason').textContent).toBe('Count mismatch');
    expect(window.monadicFetch.postJson).not.toHaveBeenCalled();
  });

  test.each(['validating', 'preparing', 'loading', 'verifying'])('shows %s progress', async stage => {
    window.monadicFetch.getJson.mockResolvedValue({ state: 'installing', progress: { stage, processed: 2, total: 5 } });
    mount();
    await flush();
    expect($('help-database-progress').textContent).toBe(stage === 'loading' ? 'loading: 2 / 5' : stage);
    expect($('help-database-install').disabled).toBe(true);
  });

  test('is shown and read on load, whatever app is selected and without an API key', async () => {
    mount();
    await flush();
    expect($('help-database-panel').hidden).toBe(false);
    expect(window.monadicFetch.getJson).toHaveBeenCalledWith('/help/database/status');
    expect($('help-database-install').disabled).toBe(false);
  });

  test('reads the status again only while it installs or on Refresh', async () => {
    window.monadicFetch.getJson.mockResolvedValue({ state: 'installed' });
    mount();
    await flush();
    await jest.advanceTimersByTimeAsync(60000);
    expect(window.monadicFetch.getJson).toHaveBeenCalledTimes(1);
    $('help-database-refresh').click();
    await flush();
    expect(window.monadicFetch.getJson).toHaveBeenCalledTimes(2);
  });

  test('uses the real translations and preserves status on a language change', async () => {
    mount();
    window.eval(fs.readFileSync(path.join(ruby, 'public/js/monadic/dom-helpers.js'), 'utf8'));
    window.eval(fs.readFileSync(path.join(ruby, 'public/js/i18n/translations.js'), 'utf8'));
    await window.i18nReady;
    await flush();
    expect($('help-database-status').textContent).toBe('Help data is not installed.');
    window.webUIi18n.setLanguage('ja');
    expect($('help-database-status').textContent).toBe(window.webUIi18n.t('ui.helpData.not_installed'));
    expect($('help-database-install').textContent).toBe(window.webUIi18n.t('ui.helpData.install'));
    expect($('help-database-status').textContent).not.toBe(window.webUIi18n.t('ui.helpData.checking'));
  });

  test('starts only on click, deduplicates clicks, and polls through completion', async () => {
    mount();
    await flush();
    let accept;
    window.monadicFetch.postJson.mockImplementation(() => new Promise(resolve => { accept = resolve; }));
    $('help-database-install').click();
    $('help-database-install').click();
    expect(window.monadicFetch.postJson).toHaveBeenCalledTimes(1);
    expect(window.monadicFetch.postJson).toHaveBeenCalledWith('/help/database/install');
    expect($('help-database-install').disabled).toBe(true);
    window.monadicFetch.getJson.mockResolvedValue({ state: 'installing', progress: { stage: 'loading', processed: 4, total: 5 } });
    accept({ accepted: true });
    await flush();
    expect($('help-database-progress').textContent).toBe('loading: 4 / 5');
    window.monadicFetch.getJson.mockResolvedValue({ state: 'installed', searchable: true });
    await jest.advanceTimersByTimeAsync(500);
    expect($('help-database-status').textContent).toBe('installed');
    expect($('help-database-install').hidden).toBe(true);
  });

  test('handles retryable busy without automatically sending another POST', async () => {
    mount();
    await flush();
    window.monadicFetch.postJson.mockRejectedValue({ status: 409, body: { state: 'busy', retryable: true } });
    $('help-database-install').click();
    await flush();
    expect($('help-database-notice').textContent).toBe('busy');
    expect($('help-database-install').disabled).toBe(false);
    await jest.advanceTimersByTimeAsync(5000);
    expect(window.monadicFetch.postJson).toHaveBeenCalledTimes(1);
  });

  test('recovers from a connection error on refresh', async () => {
    window.monadicFetch.getJson.mockRejectedValue(new Error('offline'));
    mount();
    await flush();
    expect($('help-database-status').textContent).toBe('unavailable');
    expect($('help-database-install').hidden).toBe(true);
    window.monadicFetch.getJson.mockResolvedValue({ state: 'not_installed' });
    $('help-database-refresh').click();
    await flush();
    expect($('help-database-install').disabled).toBe(false);
  });

  test('shows start errors and permits a user retry', async () => {
    mount();
    await flush();
    window.monadicFetch.postJson.mockRejectedValue(new Error('offline'));
    $('help-database-install').click();
    await flush();
    expect($('help-database-notice').textContent).toBe('startFailed');
    expect($('help-database-install').disabled).toBe(false);
  });

  test('renders failure reasons as text', async () => {
    const reason = '<img src=x onerror=alert(1)>';
    window.monadicFetch.getJson.mockResolvedValue({ state: 'failed', reason });
    mount();
    await flush();
    expect($('help-database-reason').textContent).toBe(reason);
    expect($('help-database-reason').querySelector('img')).toBeNull();
  });

  test('discards a stale status response', async () => {
    let oldResponse;
    window.monadicFetch.getJson.mockImplementationOnce(() => new Promise(resolve => { oldResponse = resolve; }));
    mount();
    window.monadicFetch.getJson.mockResolvedValue({ state: 'installed' });
    $('help-database-refresh').click();
    await flush();
    oldResponse({ state: 'failed' });
    await flush();
    expect($('help-database-status').textContent).toBe('installed');
  });
});

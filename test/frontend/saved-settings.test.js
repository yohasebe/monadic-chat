/**
 * Tests for saved-settings.js
 */

require('../../docker/services/ruby/public/js/monadic/dom-helpers.js');

const settings = require('../../docker/services/ruby/public/js/monadic/saved-settings.js');

describe('saved settings', () => {
  beforeEach(() => {
    localStorage.clear();
    sessionStorage.clear();
    document.cookie.split(';').forEach((c) => {
      document.cookie = c.trim().split('=')[0] + '=;expires=Thu, 01 Jan 1970 00:00:00 GMT;path=/';
    });
  });

  it('gives back what was saved, and null when nothing was', () => {
    settings.saveSetting('tts-voice', 'alloy');

    expect(settings.savedSetting('tts-voice')).toBe('alloy');
    expect(settings.savedSetting('tts-speed')).toBeNull();
  });

  it('keeps each setting apart', () => {
    settings.saveSetting('a', '1');
    settings.saveSetting('b', '2');
    settings.saveSetting('a', '3');

    expect([settings.savedSetting('a'), settings.savedSetting('b')]).toEqual(['3', '2']);
  });

  it('takes an empty or missing value as nothing saved', () => {
    settings.saveSetting('a', '');
    settings.saveSetting('b', null);

    expect([settings.savedSetting('a'), settings.savedSetting('b')]).toEqual([null, null]);
  });

  it('forgets a setting', () => {
    settings.saveSetting('a', '1');
    settings.forgetSetting('a');

    expect(settings.savedSetting('a')).toBeNull();
  });

  it('writes no cookie and reads none', () => {
    document.cookie = 'theme-preference=dark; path=/';
    settings.saveSetting('tts-voice', 'alloy');

    expect(document.cookie).toBe('theme-preference=dark');
    expect(settings.savedSetting('theme-preference')).toBeNull();
  });

  it('removes the cookies earlier versions kept settings in, without reading them, and no other cookie', () => {
    ['theme-preference=dark', 'tts-voice=alloy', 'lc-voice-openai=cedar', 'lc-turn-xai=auto', 'monadic.session=abc', 'other=1']
      .forEach((pair) => { document.cookie = pair + '; path=/'; });
    jest.isolateModules(() => { require('../../docker/services/ruby/public/js/monadic/saved-settings.js'); });

    expect(document.cookie.split('; ').sort()).toEqual(['monadic.session=abc', 'other=1']);
    expect(localStorage.length).toBe(0);
  });

  it('keeps its values apart from the page\'s other storage', () => {
    localStorage.setItem('tts-voice', 'not a setting');
    settings.saveSetting('tts-voice', 'alloy');

    expect(localStorage.getItem('tts-voice')).toBe('not a setting');
    expect(settings.savedSetting('tts-voice')).toBe('alloy');
  });

  it('works without storage: nothing is saved, nothing throws', () => {
    const denied = () => { throw new Error('denied'); };
    const spies = ['getItem', 'setItem', 'removeItem'].map((name) => jest.spyOn(Storage.prototype, name).mockImplementation(denied));
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
    try {
      settings.saveSetting('a', '1');
      settings.forgetSetting('a');
      settings.markForSession('silent_reconnect');

      expect(settings.savedSetting('a')).toBeNull();
      expect(settings.stoppedOnPurpose()).toBe(false);
    } finally {
      spies.forEach((spy) => spy.mockRestore());
      warn.mockRestore();
    }
  });

  describe('a reset of the Web UI', () => {
    it('removes the rest of the page\'s storage and the marks of the session, and leaves the settings', () => {
      settings.saveSetting('theme-preference', 'dark');
      settings.saveSetting('tts-voice', 'alloy');
      localStorage.setItem('monadic-side-pane-width', '52');
      localStorage.setItem('monadicState', '{}');
      settings.markForSession('silent_reconnect');

      expect(settings.resetPageStorage()).toBe(true);
      expect(Object.keys(localStorage).sort()).toEqual(['setting:theme-preference', 'setting:tts-voice']);
      expect(settings.savedSetting('theme-preference')).toBe('dark');
      expect(sessionStorage.length).toBe(0);
    });

    it('removes nothing, and says so, when the storage cannot be listed', () => {
      settings.saveSetting('theme-preference', 'dark');
      localStorage.setItem('monadicState', '{}');
      const spy = jest.spyOn(Storage.prototype, 'key').mockImplementation(() => { throw new Error('denied'); });
      try {
        expect(settings.resetPageStorage()).toBe(false);
      } finally {
        spy.mockRestore();
      }

      expect(localStorage.length).toBe(2);
    });

    it('tells a setting\'s key from any other', () => {
      expect(['setting:tts-voice', 'tts-voice', 'monadicState', '', null, undefined, 7].map(settings.isSavedSettingKey))
        .toEqual([true, false, false, false, false, false, false]);
    });
  });

  describe('a mark for the session', () => {
    it('lasts as long as the session storage, and can be dropped', () => {
      expect(settings.stoppedOnPurpose()).toBe(false);
      settings.markForSession('silent_reconnect');
      expect(settings.stoppedOnPurpose()).toBe(true);
      expect(localStorage.length).toBe(0);
      settings.forgetForSession('silent_reconnect');
      expect(settings.stoppedOnPurpose()).toBe(false);
    });

    it('is what the desktop app sets when the server is stopped', () => {
      sessionStorage.setItem('silent_reconnect', 'true');

      expect(settings.stoppedOnPurpose()).toBe(true);
    });
  });

  describe('applySavedSettings', () => {
    it('does not throw when the form is not there', () => {
      expect(() => settings.applySavedSettings()).not.toThrow();
    });

    it('puts a saved voice into its select', () => {
      document.body.innerHTML = '<select id="tts-voice"><option value="alloy">a</option><option value="echo">e</option></select>';
      settings.saveSetting('tts-voice', 'echo');
      settings.applySavedSettings();

      expect(document.getElementById('tts-voice').value).toBe('echo');
    });
  });

  it('offers its functions to the page', () => {
    ['saveSetting', 'savedSetting', 'forgetSetting', 'isSavedSettingKey', 'resetPageStorage',
      'markForSession', 'markedForSession', 'forgetForSession', 'stoppedOnPurpose', 'applySavedSettings']
      .forEach((name) => expect(typeof window[name]).toBe('function'));
  });
});

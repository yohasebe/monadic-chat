require('../../docker/services/ruby/public/js/monadic/model_spec');
require('../../docker/services/ruby/public/js/monadic/tts-provider');
/**
 * @jest-environment jsdom
 */

/**
 * Tests for ws-app-data-handlers.js
 *
 * Tests the extracted WebSocket message handlers for:
 * - handleElevenLabsVoices: Populate ElevenLabs TTS voice selector
 * - handleGeminiVoices: Populate Gemini TTS voice selector
 * - handleMistralVoices: Populate Mistral TTS voice selector
 * - handleAppsMessage: Build app selector and classify apps
 * - handleParametersMessage: Load session parameters
 */

/**
 * Helper: create a <select> element with given id and append to document.body
 */
function createDOMSelect(id) {
  const el = document.createElement('select');
  el.id = id;
  document.body.appendChild(el);
  return el;
}

/**
 * Helper: create a generic DOM element with given id and tag
 */
function createDOMElement(id, tag = 'div') {
  const el = document.createElement(tag);
  el.id = id;
  document.body.appendChild(el);
  return el;
}

/**
 * Helper: create an <option> element with given id (for enable/disable tracking)
 */
function createDOMOption(id) {
  const el = document.createElement('option');
  el.id = id;
  document.body.appendChild(el);
  return el;
}

beforeEach(() => {
  // Clear DOM
  document.body.innerHTML = '';

  // Mock savedSetting
  global.savedSetting = jest.fn().mockReturnValue(null);
  window.appAwaitingSettings = null;
  window.settingsAwaitingPage = null;
  window.sessionBehavior = null;
});

afterEach(() => {
  jest.restoreAllMocks();
});

// Load the module
const handlers = require('../../docker/services/ruby/public/js/monadic/ws-app-data-handlers');

beforeEach(() => {
  window.hasAppOf = ({ app_name }) => !!(window.apps || {})[app_name];
});

describe('ws-app-data-handlers', () => {
  describe('handleElevenLabsVoices', () => {
    let voiceSelect;

    beforeEach(() => {
      voiceSelect = createDOMSelect('elevenlabs-tts-voice');
      createDOMSelect('tts-provider');
      // TTS provider options, found by the provider of their value
      ['elevenlabs-flash', 'elevenlabs-multilingual', 'elevenlabs-v3', 'elevenlabs-v4', 'elevenlabs-v4-turbo'].forEach(value => {
        const option = createDOMOption(`${value}-provider-option`);
        option.value = value;
        document.getElementById('tts-provider').appendChild(option);
      });
      // STT options
      createDOMOption('elevenlabs-stt-scribe-v3');
      createDOMOption('elevenlabs-stt-scribe-v2');
      createDOMOption('elevenlabs-stt-scribe');
    });

    it('populates voice selector with voices', () => {
      const data = {
        content: [
          { voice_id: 'v1', name: 'Rachel' },
          { voice_id: 'v2', name: 'Drew' }
        ]
      };

      handlers.handleElevenLabsVoices(data);

      expect(voiceSelect.options.length).toBe(2);
      expect(voiceSelect.options[0].value).toBe('v1');
      expect(voiceSelect.options[0].textContent).toBe('Rachel');
      expect(voiceSelect.options[1].value).toBe('v2');
      expect(voiceSelect.options[1].textContent).toBe('Drew');
    });

    it('enables TTS and STT options when voices are available', () => {
      const data = {
        content: [{ voice_id: 'v1', name: 'Rachel' }]
      };

      handlers.handleElevenLabsVoices(data);

      expect(document.getElementById('elevenlabs-flash-provider-option').disabled).toBe(false);
      expect(document.getElementById('elevenlabs-multilingual-provider-option').disabled).toBe(false);
      expect(document.getElementById('elevenlabs-v3-provider-option').disabled).toBe(false);
      expect(document.getElementById('elevenlabs-v4-turbo-provider-option').disabled).toBe(false);
      expect(document.getElementById('elevenlabs-stt-scribe-v3').disabled).toBe(false);
      expect(document.getElementById('elevenlabs-stt-scribe-v2').disabled).toBe(false);
      expect(document.getElementById('elevenlabs-stt-scribe').disabled).toBe(false);
    });

    it('disables all options when no voices', () => {
      const data = { content: [] };

      handlers.handleElevenLabsVoices(data);

      expect(document.getElementById('elevenlabs-flash-provider-option').disabled).toBe(true);
      expect(document.getElementById('elevenlabs-multilingual-provider-option').disabled).toBe(true);
      expect(document.getElementById('elevenlabs-v3-provider-option').disabled).toBe(true);
      expect(document.getElementById('elevenlabs-v4-provider-option').disabled).toBe(true);
      expect(document.getElementById('elevenlabs-stt-scribe-v3').disabled).toBe(true);
      expect(document.getElementById('elevenlabs-stt-scribe-v2').disabled).toBe(true);
    });

    it('restores saved voice from cookie', () => {
      global.savedSetting = jest.fn((name) => {
        if (name === 'elevenlabs-tts-voice') return 'v2';
        return null;
      });

      const data = {
        content: [
          { voice_id: 'v1', name: 'Rachel' },
          { voice_id: 'v2', name: 'Drew' }
        ]
      };

      handlers.handleElevenLabsVoices(data);

      expect(voiceSelect.value).toBe('v2');
    });

    it('restores saved provider from cookie', () => {
      global.savedSetting = jest.fn((name) => {
        if (name === 'tts-provider') return 'elevenlabs-flash';
        return null;
      });

      // Add the option to the provider select so .value can be set
      const providerSelect = document.getElementById('tts-provider');
      const opt = document.createElement('option');
      opt.value = 'elevenlabs-flash';
      providerSelect.appendChild(opt);

      const data = {
        content: [{ voice_id: 'v1', name: 'Rachel' }]
      };

      handlers.handleElevenLabsVoices(data);

      expect(providerSelect.value).toBe('elevenlabs-flash');
    });

    it('does not restore non-elevenlabs provider', () => {
      global.savedSetting = jest.fn((name) => {
        if (name === 'tts-provider') return 'openai-tts-4o';
        return null;
      });

      const data = {
        content: [{ voice_id: 'v1', name: 'Rachel' }]
      };

      // Add an option so we can check it wasn't changed
      const providerSelect = document.getElementById('tts-provider');
      const opt = document.createElement('option');
      opt.value = '';
      opt.selected = true;
      providerSelect.appendChild(opt);

      handlers.handleElevenLabsVoices(data);

      // Should not try to set a non-elevenlabs provider
      expect(providerSelect.value).toBe('');
    });
  });

  describe('handleGeminiVoices', () => {
    let voiceSelect;

    beforeEach(() => {
      voiceSelect = createDOMSelect('gemini-tts-voice');
      createDOMSelect('tts-provider');
      ['gemini-flash', 'gemini-flash-lite'].forEach(value => {
        const option = createDOMOption(`${value}-provider-option`);
        option.value = value;
        document.getElementById('tts-provider').appendChild(option);
      });
      createDOMOption('gemini-stt-flash');
      createDOMOption('gemini-stt-transcribe');
      createDOMOption('gemini-stt-transcribe-live');
    });

    it('populates voice selector with voices', () => {
      const data = {
        content: [
          { voice_id: 'Aoede', name: 'Aoede' },
          { voice_id: 'Charon', name: 'Charon' }
        ]
      };

      handlers.handleGeminiVoices(data);

      expect(voiceSelect.options.length).toBe(2);
      expect(voiceSelect.options[0].value).toBe('Aoede');
      expect(voiceSelect.options[1].value).toBe('Charon');
    });

    it('enables provider and STT options when voices are available', () => {
      const data = {
        content: [{ voice_id: 'Aoede', name: 'Aoede' }]
      };

      handlers.handleGeminiVoices(data);

      expect(document.getElementById('gemini-flash-provider-option').disabled).toBe(false);
      expect(document.getElementById('gemini-flash-lite-provider-option').disabled).toBe(false);
      expect(document.getElementById('gemini-stt-flash').disabled).toBe(false);
      expect(document.getElementById('gemini-stt-transcribe').disabled).toBe(false);
      expect(document.getElementById('gemini-stt-transcribe-live').disabled).toBe(false);
    });

    it('disables all options when no voices', () => {
      const data = { content: [] };

      handlers.handleGeminiVoices(data);

      expect(document.getElementById('gemini-flash-provider-option').disabled).toBe(true);
      expect(document.getElementById('gemini-flash-lite-provider-option').disabled).toBe(true);
      expect(document.getElementById('gemini-stt-flash').disabled).toBe(true);
      expect(document.getElementById('gemini-stt-transcribe').disabled).toBe(true);
      expect(document.getElementById('gemini-stt-transcribe-live').disabled).toBe(true);
    });

    it('restores saved voice from cookie', () => {
      global.savedSetting = jest.fn((name) => {
        if (name === 'gemini-tts-voice') return 'Charon';
        return null;
      });

      const data = {
        content: [
          { voice_id: 'Aoede', name: 'Aoede' },
          { voice_id: 'Charon', name: 'Charon' }
        ]
      };

      handlers.handleGeminiVoices(data);

      expect(voiceSelect.value).toBe('Charon');
    });

    it('restores saved gemini provider from cookie', () => {
      global.savedSetting = jest.fn((name) => {
        if (name === 'tts-provider') return 'gemini-flash';
        return null;
      });

      // Add the option to the provider select so .value can be set
      const providerSelect = document.getElementById('tts-provider');
      const opt = document.createElement('option');
      opt.value = 'gemini-flash';
      providerSelect.appendChild(opt);

      const data = {
        content: [{ voice_id: 'Aoede', name: 'Aoede' }]
      };

      handlers.handleGeminiVoices(data);

      expect(providerSelect.value).toBe('gemini-flash');
    });

    it('does not restore non-gemini provider', () => {
      global.savedSetting = jest.fn((name) => {
        if (name === 'tts-provider') return 'openai-tts-4o';
        return null;
      });

      const data = { content: [{ voice_id: 'Aoede', name: 'Aoede' }] };

      const providerSelect = document.getElementById('tts-provider');
      const opt = document.createElement('option');
      opt.value = '';
      opt.selected = true;
      providerSelect.appendChild(opt);

      handlers.handleGeminiVoices(data);

      expect(providerSelect.value).toBe('');
    });
  });

  describe('normalizeGroupId', () => {
    it('converts group name to lowercase hyphenated id', () => {
      expect(handlers.normalizeGroupId('OpenAI')).toBe('openai');
      expect(handlers.normalizeGroupId('xAI')).toBe('xai');
      expect(handlers.normalizeGroupId('Deep Seek')).toBe('deep-seek');
      expect(handlers.normalizeGroupId('Extra!')).toBe('extra-');
    });

    it('handles empty string', () => {
      expect(handlers.normalizeGroupId('')).toBe('');
    });
  });

  describe('handleAppsMessage', () => {
    beforeEach(() => {
      // Create DOM elements needed by the handler
      createDOMElement('monadic-version-number');
      createDOMSelect('apps');
      createDOMElement('custom-apps-dropdown');
      createDOMElement('base-app-title');
      createDOMElement('base-app-icon');
      createDOMElement('base-app-desc');
      createDOMElement('websearch-badge');
      createDOMElement('tools-badge');
      createDOMElement('math-badge');
      createDOMElement('show-all-models', 'input');
      document.getElementById('show-all-models').type = 'checkbox';
      createDOMSelect('model');
      createDOMElement('model-selected');
      const startBtn = createDOMElement('start', 'button');
      startBtn.focus = jest.fn();

      // Set up window globals
      window.apps = {};
      window.originalParams = {};
      window.stop_apps_trigger = false;
      window.appsMessageCount = 0;
      window.logTL = jest.fn();
      window.loadedApp = null;
      window.lastApp = null;
      window.isRestoringSession = false;
      window.isImporting = false;
      window.initialAppLoaded = false;
      window.pendingParameters = null;
      window.defaultApp = 'ChatOpenAI';
      window.setBaseAppDescription = jest.fn();
      window.updateAppBadges = jest.fn();
      window.proceedWithAppChange = jest.fn();
      window.updateAvailableProviders = jest.fn();
      window.loadParams = jest.fn();

      global.resetParams = jest.fn();
      global.normalizeGroupId = handlers.normalizeGroupId;
    });

    describe('when apps are already loaded', () => {
      beforeEach(() => {
        jest.useFakeTimers();
        window.apps = { ChatOpenAI: { app_name: 'ChatOpenAI', display_name: 'Chat', description: 'd' } };
        const select = document.getElementById('apps');
        const option = document.createElement('option');
        option.value = 'ChatOpenAI';
        select.appendChild(option);
        select.value = 'ChatOpenAI';
      });

      afterEach(() => {
        jest.useRealTimers();
      });

      describe('and the server sends its list and settings again', () => {
        const answer = (content) => {
          handlers.handleAppsMessage({ version: '1', docker: true, content: window.apps });
          handlers.handleParametersMessage({ content });
          jest.advanceTimersByTime(200);
        };

        beforeEach(() => {
          window.initialAppLoaded = true;
          window.settingsInSync = false;
          window.broadcastParamsUpdate = jest.fn();
        });

        afterEach(() => {
          ['broadcastParamsUpdate', 'showsSettings', 'settingsInSync', 'sessionAppGone'].forEach((name) => delete window[name]);
        });

        it('leaves the app as it is when the page shows those settings already', () => {
          window.showsSettings = jest.fn(() => true);
          answer({ app_name: 'ChatOpenAI', model: 'same' });
          expect(window.proceedWithAppChange).not.toHaveBeenCalled();
          expect(window.loadParams).not.toHaveBeenCalled();
          expect(window.broadcastParamsUpdate).not.toHaveBeenCalled();
          expect(window.settingsInSync).toBe(true);
        });

        it("shows the session's settings when they are others", () => {
          window.showsSettings = jest.fn(() => false);
          const settings = { app_name: 'ChatOpenAI' };
          answer(settings);
          expect(window.proceedWithAppChange.mock.calls).toEqual([['ChatOpenAI', { settings }]]);
          expect(window.broadcastParamsUpdate).not.toHaveBeenCalled();
        });

        it('tells the server of the app shown when the session has none', () => {
          answer({ ui_language: 'en' });
          expect(window.proceedWithAppChange).not.toHaveBeenCalled();
          expect(window.broadcastParamsUpdate).toHaveBeenCalledTimes(1);
        });

        it("tells the server nothing when the session's app is not there any more", () => {
          answer({ app_name: 'GoneApp' });
          expect(window.proceedWithAppChange).not.toHaveBeenCalled();
          expect(window.broadcastParamsUpdate).not.toHaveBeenCalled();
          expect(window.settingsInSync).toBe(false);
          expect(window.sessionAppGone).toBe(true);
        });
      });

      // The imported parameters that follow select the app; re-selecting the
      // one shown now would move the tab off the imported chat.
      it('does not re-select the current app for an import', () => {
        handlers.handleAppsMessage({ version: '1', docker: true, content: window.apps, from_import: true });
        jest.advanceTimersByTime(200);
        expect(window.proceedWithAppChange).not.toHaveBeenCalled();
      });
    });

    it('sets version string with Docker indicator', () => {
      const data = {
        version: '1.0.0-beta.8',
        docker: true,
        content: {}
      };

      handlers.handleAppsMessage(data);

      expect(document.getElementById('monadic-version-number').innerHTML).toBe('1.0.0-beta.8 (Docker)');
    });

    it('sets version string with Local indicator', () => {
      const data = {
        version: '1.0.0-beta.8',
        docker: false,
        content: {}
      };

      handlers.handleAppsMessage(data);

      expect(document.getElementById('monadic-version-number').innerHTML).toBe('1.0.0-beta.8 (Local)');
    });

    it('increments appsMessageCount', () => {
      window.appsMessageCount = 0;
      const data = { version: '1.0.0', docker: true, content: {} };

      handlers.handleAppsMessage(data);

      expect(window.appsMessageCount).toBe(1);
    });

    it('updates existing app data on update path', () => {
      // Pre-populate apps to trigger update path
      window.apps = { ChatOpenAI: { app_name: 'ChatOpenAI', description: 'Old desc', group: 'OpenAI' } };

      // Set current selection
      const appsSelect = document.getElementById('apps');
      const opt = document.createElement('option');
      opt.value = 'ChatOpenAI';
      opt.textContent = 'Chat';
      appsSelect.appendChild(opt);
      appsSelect.value = 'ChatOpenAI';

      const data = {
        version: '1.0.0',
        docker: true,
        content: {
          ChatOpenAI: { app_name: 'ChatOpenAI', description: 'New desc', group: 'OpenAI' }
        }
      };

      handlers.handleAppsMessage(data);

      expect(window.apps.ChatOpenAI.description).toBe('New desc');
    });

    it('classifies apps into OpenAI and special groups on initial load', () => {
      const data = {
        version: '1.0.0',
        docker: true,
        content: {
          ChatOpenAI: { app_name: 'ChatOpenAI', display_name: 'Chat', group: 'OpenAI', icon: '💬' },
          ChatClaude: { app_name: 'ChatClaude', display_name: 'Chat', group: 'Anthropic', icon: '💬' }
        }
      };

      handlers.handleAppsMessage(data);

      // Both apps should be cached
      expect(window.apps.ChatOpenAI).toBeDefined();
      expect(window.apps.ChatClaude).toBeDefined();
      // #apps dropdown should have options (group separators + options)
      const appsSelect = document.getElementById('apps');
      expect(appsSelect.options.length).toBeGreaterThan(0);
    });

    // No path that assigns #apps.value fires 'change', and the
    // viewer's own fallbacks all miss when the app list arrives late
    // (server restart + hard reload) — leaving an empty frame. The handler
    // must notify the viewer explicitly at the end of APPS processing with
    // the settled value. This pins the NORMAL initial load (no session
    // restore; the browser's auto-selection makes shouldSetApp false, the
    // exact path the shouldSetApp-scoped fix missed).
    it('notifies the Workflow Viewer with the settled app after APPS processing', () => {
      window.WorkflowViewer = { loadApp: jest.fn() };
      const data = {
        version: '1.0.0',
        docker: true,
        content: {
          ChatOpenAI: { app_name: 'ChatOpenAI', display_name: 'Chat', group: 'OpenAI', icon: '💬' }
        }
      };

      handlers.handleAppsMessage(data);

      expect(document.getElementById('apps').value).toBe('ChatOpenAI');
      expect(window.WorkflowViewer.loadApp).toHaveBeenCalledWith('ChatOpenAI');
      // Pin the BRANCH, not just the outcome: window.lastApp is assigned
      // only inside the shouldSetApp block, so its absence proves the
      // notification fired on the path where that block is skipped — the
      // one a shouldSetApp-scoped notification cannot reach.
      expect(window.lastApp).toBeFalsy();
      delete window.WorkflowViewer;
    });

    it('still processes APPS when WorkflowViewer is absent', () => {
      const data = {
        version: '1.0.0',
        docker: true,
        content: {
          ChatOpenAI: { app_name: 'ChatOpenAI', display_name: 'Chat', group: 'OpenAI', icon: '💬' }
        }
      };
      expect(() => handlers.handleAppsMessage(data)).not.toThrow();
      expect(document.getElementById('apps').value).toBe('ChatOpenAI');
    });

    it('skips apps with missing display name', () => {
      const data = {
        version: '1.0.0',
        docker: true,
        content: {
          ChatOpenAI: { app_name: 'ChatOpenAI', display_name: 'Chat', group: 'OpenAI', icon: '💬' },
          BadApp: { app_name: undefined, display_name: undefined, group: 'OpenAI' }
        }
      };

      handlers.handleAppsMessage(data);

      expect(window.apps.ChatOpenAI).toBeDefined();
      expect(window.apps.BadApp).toBeUndefined();
    });

    it('sets originalParams from Chat app', () => {
      window.apps = {};
      const data = {
        version: '1.0.0',
        docker: true,
        content: {
          ChatOpenAI: { app_name: 'ChatOpenAI', display_name: 'Chat', group: 'OpenAI', icon: '💬' }
        }
      };

      handlers.handleAppsMessage(data);

      // originalParams should be set (either from Chat or first app)
      expect(window.originalParams).toBeDefined();
    });
  });

  describe('handleParametersMessage', () => {
    beforeEach(() => {
      // Create DOM elements
      const appsSelect = createDOMSelect('apps');
      // Pre-populate with an option so DOM-ready guard passes
      const opt = document.createElement('option');
      opt.value = 'ChatOpenAI';
      opt.textContent = 'Chat';
      opt.selected = true;
      appsSelect.appendChild(opt);

      createDOMSelect('model');
      createDOMElement('model-selected');
      createDOMElement('base-app-title');
      createDOMElement('base-app-icon');
      createDOMElement('base-app-desc');
      createDOMElement('tools-badge');
      createDOMElement('show-all-models', 'input');
      document.getElementById('show-all-models').type = 'checkbox';
      const startBtn = createDOMElement('start', 'button');
      startBtn.focus = jest.fn();

      window.apps = { ChatOpenAI: { app_name: 'ChatOpenAI', group: 'OpenAI', display_name: 'Chat', icon: '💬' } };
      window.loadedApp = null;
      window.logTL = jest.fn();
      window.initialAppLoaded = false;
      window.isProcessingImport = false;
      window.skipAssistantInitiation = false;
      window.suppressParamBroadcastCount = 0;
      window.defaultApp = 'ChatOpenAI';
      window.loadParams = jest.fn();
      window.proceedWithAppChange = jest.fn();
      window.setBaseAppDescription = jest.fn();
      window.updateAppBadges = jest.fn();

      global.params = {};
      global.setAutoSpeechSuppressed = jest.fn();
      global.getModelsForApp = jest.fn().mockReturnValue(['gpt-4o', 'gpt-4o-mini']);
      // Provided by model_utils.js in the bundle (loads before this module —
      // pinned in bundle-order.test.js); stubbed here like getModelsForApp.
      global.appOffersSpeechToSpeech = jest.fn().mockReturnValue(false);
      global.listModels = jest.fn().mockReturnValue('<option value="gpt-4o">gpt-4o</option>');
      global.getDefaultModelForApp = jest.fn().mockReturnValue('gpt-4o');
      global.getProviderFromGroup = jest.fn().mockReturnValue('OpenAI');
      global.modelSpec = { 'gpt-4o': {} };
    });

    it('returns "skip" for empty content', () => {
      const result = handlers.handleParametersMessage({ content: {} });
      expect(result).toBe('skip');
    });

    it('returns "skip" for null content', () => {
      const result = handlers.handleParametersMessage({ content: null });
      expect(result).toBe('skip');
    });

    it('handles fromParamUpdate by assigning to params', () => {
      global.params = { model: 'old-model' };
      const data = {
        content: { model: 'new-model', app_name: 'ChatOpenAI' },
        from_param_update: true
      };

      const result = handlers.handleParametersMessage(data);

      expect(result).toBe('param_update');
      expect(global.params.model).toBe('new-model');
    });

    it('does not take an answer about another app', () => {
      global.params = { app_name: 'OtherApp', model: 'its-model' };
      handlers.handleParametersMessage({ content: { model: 'new-model', app_name: 'ChatOpenAI' }, from_param_update: true });
      expect(global.params).toEqual({ app_name: 'OtherApp', model: 'its-model' });
    });

    it('sets isProcessingImport on import', () => {
      const data = {
        content: { app_name: 'ChatOpenAI', model: 'gpt-4o' },
        from_import: true
      };

      handlers.handleParametersMessage(data);

      expect(window.isProcessingImport).toBe(true);
      expect(window.skipAssistantInitiation).toBe(true);
      expect(global.setAutoSpeechSuppressed).toHaveBeenCalledWith(true, { reason: 'parameters import' });
    });

    it("shows a chat taken in with its own settings, and with its prompt only where that is shown read-only", () => {
      window.apps = { ReadOnlyApp: { allow_own_instructions: true }, PlainApp: {} };
      const kept = { model: 'chat-model', reasoning_effort: 'high', behavior: 'iteration' };
      const prompts = { initial_prompt: 'saved with the chat', ai_user_initial_prompt: 'saved too' };
      [['ReadOnlyApp', { initial_prompt: 'saved with the chat' }], ['PlainApp', {}]].forEach(([app_name, prompt]) => {
        window.proceedWithAppChange = jest.fn();
        handlers.handleParametersMessage({ content: { app_name, ...kept, ...prompts }, from_import: true });
        expect(window.proceedWithAppChange.mock.calls).toEqual([[app_name, { settings: { app_name, ...kept, ...prompt } }]]);
        expect(window.sessionBehavior).toEqual({ app: app_name, name: 'iteration' });
      });
    });

    it('stores pending parameters when apps not loaded', () => {
      window.apps = {};
      const data = {
        content: { app_name: 'ChatOpenAI', model: 'gpt-4o' }
      };

      const result = handlers.handleParametersMessage(data);

      expect(result).toBe('pending');
      expect(window.pendingParameters).toEqual(data);
    });

    // Going on in the app shown asks first while sessionAppGone is set.
    describe('of a chat that is only shown', () => {
      const withApps = () => {
        window.apps = { ChatOpenAI: {} };
        document.getElementById('apps').replaceChildren(new Option('Chat', 'ChatOpenAI'));
        window.proceedWithAppChange = jest.fn();
        window.broadcastParamsUpdate = jest.fn();
        window.sessionAppGone = false;
        window.settingsInSync = true;
      };

      it.each([
        ['with an app that is there', { content: { app_name: 'ChatOpenAI' } }],
        ['that names no app', { content: { model: 'gpt-4o' } }],
        ['without settings', { content: {} }],
        ['taken in, without an app', { content: { model: 'gpt-4o' }, from_import: true }]
      ])('asks before going on, %s', (_, data) => {
        withApps();
        window.appAwaitingSettings = 'ChatOpenAI';
        handlers.handleParametersMessage({ ...data, shown_only: true });
        expect([window.sessionAppGone, window.settingsInSync]).toEqual([true, false]);
        expect(window.broadcastParamsUpdate).not.toHaveBeenCalled();

        window.appAwaitingSettings = 'ChatOpenAI';
        handlers.handleParametersMessage({ content: { app_name: 'ChatOpenAI' }, from_import: data.from_import });
        expect([window.sessionAppGone, window.settingsInSync]).toEqual([false, true]);
      });

      it.each([
        ['of a chat taken in', { content: { app_name: 'ChatOpenAI' }, from_import: true }],
        ['without any setting', { content: {} }]
      ])('asks also when its settings came before the list of apps, %s', (_, data) => {
        window.apps = {};
        handlers.handleParametersMessage({ ...data, shown_only: true });
        const pending = window.pendingParameters;
        withApps();
        handlers.handleParametersMessage(pending);
        expect([window.sessionAppGone, window.settingsInSync]).toEqual([true, false]);
      });
    });

    it("shows the session's app when no list waits for the settings", () => {
      const content = { app_name: 'ChatOpenAI', model: 'gpt-4o' };
      window.apps = { ChatOpenAI: {} };
      document.getElementById('apps').replaceChildren(new Option('Chat', 'ChatOpenAI'));
      window.proceedWithAppChange = jest.fn();

      handlers.handleParametersMessage({ content });

      expect(window.loadedApp).toBe('ChatOpenAI');
      expect(window.proceedWithAppChange.mock.calls).toEqual([['ChatOpenAI', { settings: content }]]);
      expect(window.loadParams).not.toHaveBeenCalled();
      expect(window.initialAppLoaded).toBe(true);
      delete window.proceedWithAppChange;
    });

    it('builds model list when no app_name (generic parameters)', () => {
      const data = {
        content: { model: 'gpt-4o' }
      };

      handlers.handleParametersMessage(data);

      expect(global.getModelsForApp).toHaveBeenCalled();
      expect(document.getElementById('start').focus).toHaveBeenCalled();
    });
  });

  describe('module exports', () => {
    it('exports handleElevenLabsVoices', () => {
      expect(typeof handlers.handleElevenLabsVoices).toBe('function');
    });

    it('exports handleGeminiVoices', () => {
      expect(typeof handlers.handleGeminiVoices).toBe('function');
    });

    it('exports handleAppsMessage', () => {
      expect(typeof handlers.handleAppsMessage).toBe('function');
    });

    it('exports handleParametersMessage', () => {
      expect(typeof handlers.handleParametersMessage).toBe('function');
    });

    it('exports normalizeGroupId', () => {
      expect(typeof handlers.normalizeGroupId).toBe('function');
    });

    it('exposes handlers on window.WsAppDataHandlers', () => {
      expect(typeof window.WsAppDataHandlers).toBe('object');
      expect(typeof window.WsAppDataHandlers.handleElevenLabsVoices).toBe('function');
      expect(typeof window.WsAppDataHandlers.handleGeminiVoices).toBe('function');
      expect(typeof window.WsAppDataHandlers.handleAppsMessage).toBe('function');
      expect(typeof window.WsAppDataHandlers.handleParametersMessage).toBe('function');
    });
  });
});

describe('multiple APPS within one timeout window', () => {
  beforeEach(() => {
    document.body.innerHTML = '';
    const mk = (id, tag = 'div') => { const el = document.createElement(tag); el.id = id; document.body.appendChild(el); return el; };
    mk('monadic-version-number');
    mk('apps', 'select');
    mk('custom-apps-dropdown');
    mk('base-app-title');
    mk('base-app-icon');
    mk('base-app-desc');
    ['websearch-badge', 'tools-badge', 'math-badge'].forEach((id) => mk(id));
    mk('show-all-models', 'input').type = 'checkbox';
    mk('model', 'select');
    mk('model-selected');
    const startBtn = mk('start', 'button');
    startBtn.focus = jest.fn();
    global.savedSetting = jest.fn().mockReturnValue(null);
    window.apps = {};
    window.originalParams = {};
    window.stop_apps_trigger = false;
    window.appsMessageCount = 0;
    window.logTL = jest.fn();
    window.lastApp = null;
    window.isRestoringSession = false;
    window.isImporting = false;
    window.initialAppLoaded = false;
    window.pendingParameters = null;
    window.defaultApp = 'ChatOpenAI';
    window.setBaseAppDescription = jest.fn();
    window.updateAppBadges = jest.fn();
    window.proceedWithAppChange = jest.fn();
    window.updateAvailableProviders = jest.fn();
    window.loadParams = jest.fn();
    global.resetParams = jest.fn();
  });

  const LIST = {
    version: '1.0.0', docker: true,
    content: {
      ChatOpenAI: { app_name: 'ChatOpenAI', display_name: 'Chat', group: 'OpenAI', icon: 'x' },
      OtherOpenAI: { app_name: 'OtherOpenAI', display_name: 'Other', group: 'OpenAI', icon: 'x' }
    }
  };

  it('waits for the settings, and sets the app up once when the list comes twice', () => {
    handlers.handleAppsMessage(LIST);
    handlers.handleAppsMessage(LIST);
    expect(window.proceedWithAppChange).not.toHaveBeenCalled();
    handlers.handleParametersMessage({ content: {} });
    expect(window.proceedWithAppChange.mock.calls).toEqual([['ChatOpenAI']]);
    expect(window.initialAppLoaded).toBe(true);
    expect(handlers.handleParametersMessage({ content: {} })).toBe('skip');
    expect(window.proceedWithAppChange).toHaveBeenCalledTimes(1);
  });

  it("shows the session's app with its settings, whichever comes first", () => {
    const settings = { app_name: 'OtherOpenAI', model: 'chosen' };
    handlers.handleAppsMessage(LIST);
    handlers.handleParametersMessage({ content: settings });
    expect(window.proceedWithAppChange.mock.calls).toEqual([['OtherOpenAI', { settings }]]);

    window.proceedWithAppChange.mockClear();
    window.initialAppLoaded = false;
    window.apps = {};
    document.getElementById('apps').replaceChildren();
    expect(handlers.handleParametersMessage({ content: settings })).toBe('pending');
    handlers.handleAppsMessage(LIST);
    expect(window.proceedWithAppChange.mock.calls).toEqual([['OtherOpenAI', { settings }]]);
  });

  it('keeps the settings for a page that is not ready for them', () => {
    const settings = { app_name: 'OtherOpenAI' };
    const proceed = window.proceedWithAppChange;
    window.proceedWithAppChange = undefined;
    handlers.handleAppsMessage(LIST);
    handlers.handleParametersMessage({ content: settings });
    expect(window.settingsAwaitingPage).toEqual(settings);
    expect(window.initialAppLoaded).toBe(false);
    window.proceedWithAppChange = proceed;
    handlers.setUpShownApp(window.settingsAwaitingPage);
    expect(proceed.mock.calls).toEqual([['OtherOpenAI', { settings }]]);
  });
});

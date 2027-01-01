/**
 * @jest-environment jsdom
 */

// Mock window object
global.window = {
  ...global.window,
  firefoxAudioMode: false,
  firefoxAudioQueue: []
};

// Mock global utilities
global.setAlert = jest.fn();
global.setInputFocus = jest.fn();
global.atob = jest.fn().mockReturnValue('test-audio-data');
global.Uint8Array = {
  from: jest.fn().mockReturnValue(new Uint8Array([116, 101, 115, 116]))
};
global.autoScroll = false;
global.isElementInViewport = jest.fn().mockReturnValue(true);
global.messages = [];
global.URL = {
  createObjectURL: jest.fn().mockReturnValue('blob:test-url'),
  revokeObjectURL: jest.fn()
};
global.createCard = jest.fn().mockImplementation((role, header, content, lang, mid, isAssistant, images) => {
  const card = document.createElement('div');
  card.className = 'card';
  card.innerHTML = 'Test Card';
  return card;
});
global.autoScrollToBottom = jest.fn();
global.setTimeout = jest.fn().mockImplementation((cb) => {
  if (typeof cb === 'function') cb();
  return 123;
});
global.clearTimeout = jest.fn();
global.Blob = jest.fn().mockImplementation(() => ({
  size: 1024,
  type: 'audio/mpeg'
}));
global.Audio = jest.fn().mockImplementation(() => ({
  play: jest.fn().mockResolvedValue(undefined),
  pause: jest.fn(),
  src: '',
  onended: null
}));

// Import the module under test
// card-renderer.js owns window.assistantBadge and precedes this module in the
// bundle (scripts/build_js_bundle.mjs). Take the real helper rather than
// stubbing it — its output is what the assertions below inspect. The suite's
// mocked createCard is kept: the real one pulls in a chain of app globals this
// suite is not built around, and card creation is not what it exercises.
const mockCreateCard = global.createCard;
const { assistantBadge } = require('../../docker/services/ruby/public/js/monadic/card-renderer');
window.assistantBadge = assistantBadge;
// Loading card-renderer also assigns window.createCard; put the suite's mock
// back so the assertions keep inspecting arguments instead of rendered DOM.
global.createCard = mockCreateCard;
const handlers = require('../../docker/services/ruby/public/js/monadic/websocket-handlers');

// Helper: set up DOM elements for a test
function setupDom(ids) {
  ids.forEach(id => {
    let el = document.getElementById(id);
    if (!el) {
      el = document.createElement('div');
      el.id = id;
      document.body.appendChild(el);
    }
  });
}

// Common element IDs used across tests
const commonIds = [
  'api-token', 'ai-user-initial-prompt', 'message', 'monadic-spinner',
  'send', 'clear', 'image-file', 'voice', 'doc', 'url', 'ai_user',
  'ai_user_provider', 'select-role', 'cancel_query', 'discourse',
  'asr-p-value', 'amplitude', 'user-panel', 'check-easy-submit',
  'temp-card', 'chat-bottom'
];

// Reset all mocks before each test
beforeEach(() => {
  jest.clearAllMocks();

  // Clean body
  document.body.innerHTML = '';

  // Set up common DOM elements
  setupDom(commonIds);

  // Also add a span inside monadic-spinner for spinner text updates
  const spinnerEl = document.getElementById('monadic-spinner');
  const spinnerSpan = document.createElement('span');
  spinnerEl.appendChild(spinnerSpan);

  // Ensure global functions are defined
  if (!global.setAlert) global.setAlert = jest.fn();
  if (!global.setInputFocus) global.setInputFocus = jest.fn();
  if (!global.createCard) global.createCard = jest.fn().mockImplementation(() => { const c = document.createElement('div'); c.className = 'card'; c.innerHTML = 'Mock Card'; return c; });
});

describe('WebSocket Handlers', () => {
  // Test the token verification handler
  describe('handleTokenVerification', () => {
    it('should process token verification message', () => {
      const data = {
        type: 'token_verified',
        token: 'test-token',
        ai_user_initial_prompt: 'test-prompt'
      };

      const result = handlers.handleTokenVerification(data);

      expect(result).toBe(true);
      expect(document.getElementById('api-token').value).not.toBe('test-token'); // a key, if sent, is placed nowhere
      expect(document.getElementById('ai-user-initial-prompt').value).toBe('test-prompt');
    });

    it('should return false for non-token messages', () => {
      const result = handlers.handleTokenVerification({ type: 'something-else' });
      expect(result).toBe(false);
    });

    it('should handle token message with additional model data', () => {
      const data = {
        type: 'token_verified',
        token: 'test-token',
        ai_user_initial_prompt: 'test-prompt',
        models: ['gpt-4.1', 'gpt-3.5-turbo']
      };

      const result = handlers.handleTokenVerification(data);

      expect(result).toBe(true);
      expect(document.getElementById('api-token').value).not.toBe('test-token'); // a key, if sent, is placed nowhere
      expect(document.getElementById('ai-user-initial-prompt').value).toBe('test-prompt');
    });
  });

  // Test the error message handler
  describe('handleErrorMessage', () => {
    beforeEach(() => {
      window.StatusBar = { fail: jest.fn() };
      global.getTranslation = (_key, fallback) => fallback;
    });
    afterEach(() => { delete window.StatusBar; });

    it('should handle error messages', () => {
      const data = {
        type: 'error',
        failed_mid: 'prompt',
        content: 'Test error message'
      };

      const result = handlers.handleErrorMessage(data);

      expect(result).toBe(true);
      // Verify controls were re-enabled
      expect(document.getElementById('send').disabled).toBe(false);
      expect(document.getElementById('clear').disabled).toBe(false);
      expect(document.getElementById('message').disabled).toBe(false);

      expect(window.StatusBar.fail).toHaveBeenCalledWith('Test error message', 'prompt');
      expect(document.getElementById('discourse').querySelector('.card')).toBeNull();
    });

    it('should return false for non-error messages', () => {
      const result = handlers.handleErrorMessage({ type: 'something-else' });
      expect(result).toBe(false);
    });

    it('should handle error messages when setAlert is undefined', () => {
      const originalSetAlert = global.setAlert;
      global.setAlert = undefined;

      const data = {
        type: 'error',
        content: 'Test error message'
      };

      const result = handlers.handleErrorMessage(data);

      expect(result).toBe(true);
      expect(document.getElementById('send').disabled).toBe(false);
      expect(document.getElementById('message').disabled).toBe(false);

      global.setAlert = originalSetAlert;
    });

    it('should handle error messages with HTML content', () => {
      const data = {
        type: 'error',
        content: '<strong>Error:</strong> Connection failed'
      };

      const result = handlers.handleErrorMessage(data);

      expect(result).toBe(true);
      expect(window.StatusBar.fail).toHaveBeenCalledWith('<strong>Error:</strong> Connection failed', undefined);
    });

    it('should handle null or empty error content', () => {
      // Test with empty content
      const data = {
        type: 'error',
        content: ''
      };

      const result = handlers.handleErrorMessage(data);
      expect(result).toBe(true);
      expect(window.StatusBar.fail).toHaveBeenCalledWith('Something went wrong', undefined);

      // Test with null content
      window.StatusBar.fail.mockClear();
      const nullData = {
        type: 'error',
        content: null
      };

      const nullResult = handlers.handleErrorMessage(nullData);
      expect(nullResult).toBe(true);
      expect(window.StatusBar.fail).toHaveBeenCalledWith('Something went wrong', undefined);
    });
  });

  // Test the audio message handler
  describe('handleAudioMessage', () => {
    beforeEach(() => {
      handlers.clearProcessedAudioIds();
    });

    it('should handle audio messages', () => {
      const processAudio = jest.fn();
      const data = {
        type: 'audio',
        content: 'dGVzdC1hdWRpby1kYXRh'
      };

      const result = handlers.handleAudioMessage(data, processAudio);

      expect(result).toBe(true);
      expect(atob).toHaveBeenCalledWith('dGVzdC1hdWRpby1kYXRh');
      expect(processAudio).toHaveBeenCalled();
    });

    it('should return false for non-audio messages', () => {
      const result = handlers.handleAudioMessage({ type: 'something-else' });
      expect(result).toBe(false);
    });

    it('should handle errors during audio processing', () => {
      atob.mockImplementationOnce(() => {
        throw new Error('Test error');
      });

      const consoleSpy = jest.spyOn(console, 'error').mockImplementation();

      const data = {
        type: 'audio',
        content: 'invalid-data'
      };

      const result = handlers.handleAudioMessage(data);

      expect(result).toBe(false);
      expect(consoleSpy).toHaveBeenCalled();
      consoleSpy.mockRestore();
    });

    it('should handle invalid content format', () => {
      const consoleSpy = jest.spyOn(console, 'error').mockImplementation();

      const data = {
        type: 'audio',
        content: { invalidFormat: true }
      };

      const result = handlers.handleAudioMessage(data);

      expect(result).toBe(true);
      expect(consoleSpy).toHaveBeenCalled();
      consoleSpy.mockRestore();
    });

    it('should handle audio in Firefox mode', () => {
      window.firefoxAudioMode = true;
      window.firefoxAudioQueue = [];

      const processAudio = jest.fn();
      const data = {
        type: 'audio',
        content: 'ZmlyZWZveC10ZXN0LWRhdGE='
      };

      const result = handlers.handleAudioMessage(data, processAudio);

      expect(result).toBe(true);
      expect(processAudio).toHaveBeenCalled();

      window.firefoxAudioMode = false;
      window.firefoxAudioQueue = [];
    });

    it('should handle audio with empty content', () => {
      const data = {
        type: 'audio',
        content: ''
      };

      atob.mockReturnValueOnce('');

      const result = handlers.handleAudioMessage(data);
      expect(result).toBe(true);
    });
  });

  // Test the HTML message handler
  describe('handleHtmlMessage', () => {
    it('should handle HTML messages from assistant', () => {
      const createCard = jest.fn();

      const data = {
        type: 'html',
        content: {
          role: 'assistant',
          html: '<p>Test response</p>',
          thinking: 'Thinking process',
          lang: 'en',
          mid: 'test123'
        }
      };

      const result = handlers.handleHtmlMessage({ ...data, turn_number: 5 }, createCard);
      expect(createCard.mock.calls[0][7]).toBe(5);

      expect(result).toBe(true);
      expect(createCard).toHaveBeenCalled();
      const msgEl = document.getElementById('message');
      expect(msgEl.style.display).toBe('');
      expect(msgEl.value).toBe('');
      expect(msgEl.disabled).toBe(false);
    });

    it('should handle messages with reasoning_content', () => {
      const createCard = jest.fn();

      const data = {
        type: 'html',
        content: {
          role: 'assistant',
          html: '<p>Test response</p>',
          reasoning_content: 'Reasoning process',
          lang: 'en',
          mid: 'test123'
        }
      };

      const result = handlers.handleHtmlMessage(data, createCard);

      expect(result).toBe(true);
      expect(createCard).toHaveBeenCalled();
      expect(createCard.mock.calls[0][2]).toContain('Reasoning process');

      const msgEl = document.getElementById('message');
      expect(msgEl.style.display).toBe('');
      expect(msgEl.value).toBe('');
    });

    it('should return false for non-assistant role messages', () => {
      const createCard = jest.fn();

      const data = {
        type: 'html',
        content: {
          role: 'user',
          html: '<p>User message</p>',
          lang: 'en',
          mid: 'test456'
        }
      };

      const result = handlers.handleHtmlMessage(data, createCard);
      expect(result).toBe(false);
      expect(createCard).not.toHaveBeenCalled();
    });

    it('should return false for non-html messages', () => {
      const result = handlers.handleHtmlMessage({ type: 'something-else' }, jest.fn());
      expect(result).toBe(false);
    });

    it('should handle HTML messages without createCard function', () => {
      const data = {
        type: 'html',
        content: {
          role: 'assistant',
          html: '<p>Test response</p>',
          lang: 'en',
          mid: 'test123'
        }
      };

      const result = handlers.handleHtmlMessage(data, null);

      expect(result).toBe(true);
      const msgEl = document.getElementById('message');
      expect(msgEl.style.display).toBe('');
      expect(msgEl.value).toBe('');
      expect(msgEl.disabled).toBe(false);
    });

    it('should handle HTML messages with code blocks', () => {
      const createCard = jest.fn();

      const data = {
        type: 'html',
        content: {
          role: 'assistant',
          html: '<p>Here is a code example:</p><pre><code class="language-javascript">console.log("Hello");</code></pre>',
          lang: 'en',
          mid: 'test123'
        }
      };

      const result = handlers.handleHtmlMessage(data, createCard);

      expect(result).toBe(true);
      expect(createCard).toHaveBeenCalled();
      expect(createCard.mock.calls[0][2]).toContain('code class="language-javascript"');

      const msgEl = document.getElementById('message');
      expect(msgEl.style.display).toBe('');
      expect(msgEl.value).toBe('');
    });

    it('should handle messages with malformed content', () => {
      // Test with incomplete content object
      const incompleteData = {
        type: 'html',
        content: { role: 'assistant' }
      };

      const result = handlers.handleHtmlMessage(incompleteData, null);
      expect(result).toBe(true);
      const msgEl = document.getElementById('message');
      expect(msgEl.style.display).toBe('');
      expect(msgEl.value).toBe('');

      // Test with empty html
      const emptyHtmlData = {
        type: 'html',
        content: {
          role: 'assistant',
          html: '',
          mid: 'test123'
        }
      };

      const emptyResult = handlers.handleHtmlMessage(emptyHtmlData, null);
      expect(emptyResult).toBe(true);
      expect(msgEl.style.display).toBe('');
      expect(msgEl.value).toBe('');
    });
  });

  // Test the STT message handler
  describe('handleSTTMessage', () => {
    it('should handle STT messages', () => {
      const msgEl = document.getElementById('message');
      msgEl.value = 'Existing text';

      const data = {
        type: 'stt',
        content: 'Voice transcription',
        logprob: 0.85
      };

      const result = handlers.handleSTTMessage(data);

      expect(result).toBe(true);
      expect(msgEl.value).toBe('Existing text Voice transcription');
      expect(document.getElementById('asr-p-value').textContent).toBe('Last Speech-to-Text p-value: 0.85');
      expect(document.getElementById('send').disabled).toBe(false);
      expect(document.getElementById('clear').disabled).toBe(false);
      expect(document.getElementById('voice').disabled).toBe(false);
      expect(global.setAlert).toHaveBeenCalled();
      expect(global.setInputFocus).toHaveBeenCalled();
    });

    it('takes the Cancel button away before the text is sent, except while the server replies to the turn', () => {
      const cancel = document.getElementById('cancel_query');
      const send = document.getElementById('send');
      document.getElementById('check-easy-submit').checked = true;
      cancel.style.display = '';
      let shownAtSend = null;
      const seen = () => { shownAtSend = cancel.style.display !== 'none'; };
      send.addEventListener('click', seen);
      handlers.handleSTTMessage({ type: 'stt', content: 'words' });
      send.removeEventListener('click', seen);
      expect(shownAtSend).toBe(false);

      cancel.style.display = '';
      window.SttGate = { isStsModelSelected: () => true };
      handlers.handleSTTMessage({ type: 'stt', content: 'words' });
      delete window.SttGate;
      expect(cancel.style.display).toBe('');
    });

    it('says that a part may be missing, and leaves sending to the user', () => {
      const send = jest.spyOn(document.getElementById('send'), 'click');
      document.getElementById('check-easy-submit').checked = true;
      handlers.handleSTTMessage({ type: 'stt', content: 'words', incomplete: true });
      expect(send).not.toHaveBeenCalled();
      expect(document.getElementById('message').value).toContain('words');
      expect(global.setAlert).toHaveBeenLastCalledWith(expect.any(String), 'warning');
      handlers.handleSTTMessage({ type: 'stt', content: 'words' });
      expect(send).toHaveBeenCalledTimes(1);
      send.mockRestore();
    });

    it('shows no p-value without one, and puts no space before the first words', () => {
      document.getElementById('message').value = '';
      document.getElementById('asr-p-value').textContent = '';
      handlers.handleSTTMessage({ type: 'stt', content: 'words', logprob: null });
      expect(document.getElementById('asr-p-value').textContent).toBe('');
      expect(document.getElementById('message').value).toBe('words');
    });

    it('leaves a draft as it is, unsent, after silence', () => {
      const send = jest.spyOn(document.getElementById('send'), 'click');
      const msgEl = document.getElementById('message');
      msgEl.value = 'A draft';
      document.getElementById('check-easy-submit').checked = true;
      ['', '  '].forEach(content => handlers.handleSTTMessage({ type: 'stt', content }));
      expect(send).not.toHaveBeenCalled();
      expect(msgEl.value).toBe('A draft');
      expect(document.getElementById('send').disabled).toBe(false);
      send.mockRestore();
    });

    it('should return false for non-STT messages', () => {
      const result = handlers.handleSTTMessage({ type: 'something-else' });
      expect(result).toBe(false);
    });

    // Speech-to-speech: the server has already taken the turn (appended the
    // user message, generating the reply). Filling the textarea and clicking
    // send would submit the transcript a SECOND time through the ordinary
    // pipeline, where a realtime-only model 404s. This is the client half of
    // integration gap #4.
    it('neither fills the textarea nor auto-submits in STS mode', () => {
      const msgEl = document.getElementById('message');
      msgEl.value = '';
      document.getElementById('check-easy-submit').checked = true;
      const clickSpy = jest.spyOn(document.getElementById('send'), 'click');

      window.SttGate = { isStsModelSelected: () => true };
      try {
        const result = handlers.handleSTTMessage({ type: 'stt', content: 'spoken words', logprob: 0.9 });
        expect(result).toBe(true);
      } finally {
        delete window.SttGate;
      }

      expect(msgEl.value).toBe('');
      expect(clickSpy).not.toHaveBeenCalled();
      // Controls still recover — the turn continues server-side.
      expect(document.getElementById('send').disabled).toBe(false);
    });

    it('should handle STT messages with auto-submit enabled', () => {
      const msgEl = document.getElementById('message');
      msgEl.value = '';

      // Create a proper checkbox
      const easySubmitEl = document.getElementById('check-easy-submit');
      easySubmitEl.checked = true;
      // We need a real input element for .checked to work
      // The div we have won't have checked natively, but we set it directly

      const sendEl = document.getElementById('send');
      const clickSpy = jest.spyOn(sendEl, 'click');

      const data = {
        type: 'stt',
        content: 'Voice transcription with auto-submit',
        logprob: 0.9
      };

      const result = handlers.handleSTTMessage(data);

      expect(result).toBe(true);
      expect(clickSpy).toHaveBeenCalled();
      clickSpy.mockRestore();
    });

    it('should handle STT messages when utility functions are undefined', () => {
      const originalSetAlert = global.setAlert;
      const originalSetInputFocus = global.setInputFocus;
      global.setAlert = undefined;
      global.setInputFocus = undefined;

      const msgEl = document.getElementById('message');
      msgEl.value = '';

      const data = {
        type: 'stt',
        content: 'Voice transcription',
        logprob: 0.85
      };

      const result = handlers.handleSTTMessage(data);

      expect(result).toBe(true);
      expect(msgEl.value).toContain('Voice transcription');

      global.setAlert = originalSetAlert;
      global.setInputFocus = originalSetInputFocus;
    });

    it('should append content to existing message text', () => {
      const msgEl = document.getElementById('message');
      msgEl.value = 'Existing text';

      const data = {
        type: 'stt',
        content: ' additional text',
        logprob: 0.85
      };

      const result = handlers.handleSTTMessage(data);

      expect(result).toBe(true);
      expect(msgEl.value).toBe('Existing text  additional text');
    });

    it('should handle STT messages without logprob value', () => {
      const msgEl = document.getElementById('message');
      msgEl.value = 'Existing text';

      const data = {
        type: 'stt',
        content: 'Voice transcription'
      };

      const result = handlers.handleSTTMessage(data);

      expect(result).toBe(true);
      expect(msgEl.value).toContain('Voice transcription');
    });

    it('does not append content when _alreadyAppended is true (Realtime STT path)', () => {
      // Realtime STT in ws-session-handler.js#handleSTT writes the
      // final transcript to the textarea itself, then delegates to
      // this handler for UI cleanup. Without the flag the value gets
      // the transcript twice (a doubled message).
      const msgEl = document.getElementById('message');
      msgEl.value = 'caller already wrote this';

      const data = {
        type: 'stt',
        content: 'should NOT be appended',
        logprob: 0.9,
        _alreadyAppended: true
      };

      const result = handlers.handleSTTMessage(data);

      expect(result).toBe(true);
      // The value is whatever the caller left it as — handler did not
      // mutate it.
      expect(msgEl.value).toBe('caller already wrote this');
    });

    it('still runs the UI cleanup when _alreadyAppended is true', () => {
      // The flag suppresses ONLY the append. Re-enable, spinner,
      // easy-submit, focus must all still fire so the recording
      // session can complete normally.
      const easySubmitEl = document.getElementById('check-easy-submit');
      easySubmitEl.checked = true;
      const sendEl = document.getElementById('send');
      const clickSpy = jest.spyOn(sendEl, 'click');

      ['send', 'clear', 'voice'].forEach(id => {
        document.getElementById(id).disabled = true;
      });

      const data = {
        type: 'stt',
        content: 'irrelevant',
        logprob: 0.9,
        _alreadyAppended: true
      };

      const result = handlers.handleSTTMessage(data);

      expect(result).toBe(true);
      ['send', 'clear', 'voice'].forEach(id => {
        expect(document.getElementById(id).disabled).toBe(false);
      });
      expect(clickSpy).toHaveBeenCalled();
      expect(global.setInputFocus).toHaveBeenCalled();
      clickSpy.mockRestore();
    });
  });

  // Test the cancel message handler
  describe('handleCancelMessage', () => {
    it('should handle cancel messages', () => {
      const data = {
        type: 'cancel'
      };

      const result = handlers.handleCancelMessage(data);

      expect(result).toBe(true);
      const msgEl = document.getElementById('message');
      expect(msgEl.getAttribute('placeholder')).toBe('Type your message...');
      expect(msgEl.disabled).toBe(false);
      expect(msgEl.style.display).toBe('');
      expect(document.getElementById('send').disabled).toBe(false);
      expect(document.getElementById('clear').disabled).toBe(false);
      expect(document.getElementById('select-role').disabled).toBe(false);
      expect(document.getElementById('cancel_query').style.display).toBe('none');
    });

    it('should return false for non-cancel messages', () => {
      const result = handlers.handleCancelMessage({ type: 'something-else' });
      expect(result).toBe(false);
    });

    it('should handle cancel messages when setInputFocus is undefined', () => {
      const originalSetInputFocus = global.setInputFocus;
      global.setInputFocus = undefined;

      const data = {
        type: 'cancel'
      };

      const result = handlers.handleCancelMessage(data);

      expect(result).toBe(true);
      const msgEl = document.getElementById('message');
      expect(msgEl.getAttribute('placeholder')).toBe('Type your message...');
      expect(msgEl.disabled).toBe(false);
      expect(document.getElementById('send').disabled).toBe(false);
      expect(document.getElementById('cancel_query').style.display).toBe('none');

      global.setInputFocus = originalSetInputFocus;
    });

    // Reset, another app or an import stops a reply on the server, which
    // sends this message: the page must not keep showing it as running.
    it('clears a cancel button shown with !important and replaces the responding status', () => {
      const cancelEl = document.getElementById('cancel_query');
      cancelEl.style.setProperty('display', 'flex', 'important');
      window.responseStarted = true;
      global.setAlert = jest.fn();
      handlers.handleCancelMessage({ type: 'cancel' });
      expect(cancelEl.style.getPropertyValue('display')).toBe('none');
      expect(global.setAlert).toHaveBeenCalledWith(expect.stringContaining('Operation canceled'), 'info');
      expect(window.responseStarted).toBe(false);
      delete global.setAlert;
    });

    it('takes the half-written card away', () => {
      document.getElementById('temp-card').style.display = '';
      handlers.handleCancelMessage({ type: 'cancel' });
      expect(document.getElementById('temp-card').style.display).toBe('none');
    });

    it('leaves the status a user cancel has already set', () => {
      window.responseStarted = false;
      window.streamingResponse = false;
      window.callingFunction = false;
      global.setAlert = jest.fn();
      handlers.handleCancelMessage({ type: 'cancel' });
      expect(global.setAlert).not.toHaveBeenCalled();
      delete global.setAlert;
    });

    it('a reply cut off by a lost connection takes input again, with no cancel status', () => {
      document.getElementById('send').disabled = true;
      document.getElementById('message').disabled = true;
      document.getElementById('cancel_query').style.setProperty('display', 'flex', 'important');
      document.getElementById('temp-card').style.display = '';
      window.streamingResponse = true;
      global.setAlert = jest.fn();
      handlers.endInterruptedReply();
      expect(document.getElementById('send').disabled).toBe(false);
      expect(document.getElementById('message').disabled).toBe(false);
      expect(document.getElementById('cancel_query').style.getPropertyValue('display')).toBe('none');
      expect(document.getElementById('temp-card').style.display).toBe('none');
      expect(window.streamingResponse).toBe(false);
      expect(global.setAlert).not.toHaveBeenCalled();
      delete global.setAlert;
    });

    it('a reply cut off while thinking leaves no spinner: the spinner check sees the flags already reset', () => {
      const { checkAndHideSpinner } = require('../../docker/services/ruby/public/js/monadic/ws-auto-speech.js');
      let reasoning = true;
      window.setReasoningStreamActive = (v) => { reasoning = !!v; };
      window.isReasoningStreamActive = () => reasoning;
      window.checkAndHideSpinner = checkAndHideSpinner;
      window.messages = [{ role: 'user', text: 'q', mid: 'u-1' }];
      window.streamingResponse = true;
      const spinner = document.getElementById('monadic-spinner');
      spinner.style.display = '';
      handlers.endInterruptedReply();
      expect(spinner.style.display).toBe('none');
      expect(reasoning).toBe(false);
      delete window.setReasoningStreamActive;
      delete window.isReasoningStreamActive;
      delete window.checkAndHideSpinner;
      delete window.messages;
    });

    it('a cancel with the reply still marked running hides the spinner too', () => {
      const { checkAndHideSpinner } = require('../../docker/services/ruby/public/js/monadic/ws-auto-speech.js');
      window.checkAndHideSpinner = checkAndHideSpinner;
      window.messages = [{ role: 'user', text: 'q', mid: 'u-1' }];
      window.streamingResponse = true;
      global.setAlert = jest.fn();
      const spinner = document.getElementById('monadic-spinner');
      spinner.style.display = '';
      handlers.handleCancelMessage({ type: 'cancel' });
      expect(spinner.style.display).toBe('none');
      delete window.checkAndHideSpinner;
      delete window.messages;
      delete global.setAlert;
    });

    it('should reset placeholder text for message input', () => {
      const data = {
        type: 'cancel'
      };

      const result = handlers.handleCancelMessage(data);

      const msgEl = document.getElementById('message');
      expect(msgEl.getAttribute('placeholder')).toBe('Type your message...');
    });
  });

  // Additional tests for error edge cases and integration
  describe('Integration and edge cases', () => {
    it('should handle all message types coherently', () => {
      window.StatusBar = { fail: jest.fn() };
      const tokenMsg = { type: 'token_verified', token: 'test-token' };
      const cancelMsg = { type: 'cancel' };
      const errorMsg = { type: 'error', content: 'Error message' };

      expect(handlers.handleTokenVerification(tokenMsg)).toBe(true);
      expect(handlers.handleErrorMessage(errorMsg)).toBe(true);
      expect(handlers.handleCancelMessage(cancelMsg)).toBe(true);
    });

    it('should handle completely invalid input gracefully', () => {
      const invalidInputs = [
        undefined,
        { type: null }
      ];

      invalidInputs.forEach(input => {
        expect(handlers.handleTokenVerification(input)).toBe(false);
        expect(handlers.handleErrorMessage(input)).toBe(false);
      });
    });
  });
});

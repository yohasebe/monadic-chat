/**
 * @jest-environment jsdom
 */

/**
 * Tests for ws-html-handler.js
 *
 * Tests the "html" WebSocket message handler:
 * - handleHtml: Full message rendering (assistant, user, system roles)
 * - Assistant moreComing logic (tool call continuation)
 * - Auto Speech TTS triggering
 * - Streaming state management
 */

function createDOMElement(tag, id) {
  const el = document.createElement(tag);
  el.id = id;
  document.body.appendChild(el);
  return el;
}

beforeEach(() => {
  jest.useFakeTimers();

  // Create DOM elements
  const spinner = createDOMElement('div', 'monadic-spinner');
  spinner.innerHTML = '<span></span>';
  createDOMElement('textarea', 'message');
  createDOMElement('button', 'send');
  createDOMElement('button', 'clear');
  createDOMElement('input', 'image-file');
  createDOMElement('button', 'voice');
  createDOMElement('button', 'doc');
  createDOMElement('button', 'url');
  createDOMElement('select', 'select-role');
  createDOMElement('div', 'temp-card');
  createDOMElement('div', 'indicator');
  createDOMElement('div', 'discourse');
  createDOMElement('div', 'chat');
  createDOMElement('div', 'user-panel');
  createDOMElement('div', 'cancel_query');

  // Mock global functions
  global.setAlert = jest.fn();
  global.isSystemBusy = jest.fn().mockReturnValue(false);
  global.setInputFocus = jest.fn();
  global.clearToolStatus = jest.fn();
  global.isElementInViewport = jest.fn().mockReturnValue(true);
  global.checkAndHideSpinner = jest.fn();
  global.renderThinkingBlock = jest.fn((content, title) => `<div class="thinking">${content}</div>`);
  global.isAutoSpeechSuppressed = jest.fn().mockReturnValue(false);
  global.setAutoSpeechSuppressed = jest.fn();
  global.scheduleAutoTtsSpinnerTimeout = jest.fn();
  global.resetAutoSpeechSpinner = jest.fn();

  // Window globals
  window.streamingResponse = true;
  window.callingFunction = false;
  window.responseStarted = true;
  window.UIState = { set: jest.fn() };
  window.spinnerCheckInterval = null;
  window.setTextResponseCompleted = jest.fn();
  window.setTtsPlaybackStarted = jest.fn();
  window.setReasoningStreamActive = jest.fn();
  window.checkAndHideSpinner = jest.fn();
  window.isForegroundTab = jest.fn().mockReturnValue(true);
  window.params = {};
  window.autoSpeechActive = false;
  window.ttsPlaybackStarted = false;
  window.debugWebSocket = false;
  window.webUIi18n = undefined;
  window.messages = [];
  window.SessionState = { addMessage: jest.fn(), removeMessage: jest.fn() };
  window.appendCard = jest.fn();
  window.mainPanel = document.createElement('div');
  window.wsHandlers = null;
  window.updateAIUserButtonState = jest.fn();
  window.WsAudioQueue = { setSequenceRetryCount: jest.fn(), getLastAutoTtsMessageId: jest.fn(), setLastAutoTtsMessageId: jest.fn() };
  window.highlightStopButton = jest.fn();
  window._lastProcessedIndex = 0;
  window._lastProcessedSequence = 0;
  window.autoPlayAudio = false;
  window.autoTTSSpinnerTimeout = null;
  window.MarkdownRenderer = null;
});

afterEach(() => {
  jest.useRealTimers();
  jest.restoreAllMocks();
  document.body.innerHTML = '';
});

// card-renderer.js owns window.assistantBadge and precedes this module in the
// bundle (scripts/build_js_bundle.mjs), so loading it here matches production
// rather than stubbing the helper away.
require('../../docker/services/ruby/public/js/monadic/card-renderer');
const handlers = require('../../docker/services/ruby/public/js/monadic/ws-html-handler');

describe('ws-html-handler', () => {
  const assistantData = {
    content: {
      role: 'assistant',
      text: 'Hello world',
      html: '<p>Hello world</p>',
      mid: 'msg-1',
      lang: 'en'
    }
  };

  const userData = {
    content: {
      role: 'user',
      text: 'User message',
      html: '<p>User message</p>',
      mid: 'msg-2',
      lang: 'en'
    }
  };

  const systemData = {
    content: {
      role: 'system',
      text: 'System message',
      html: '<p>System message</p>',
      mid: 'msg-3',
      lang: 'en'
    }
  };

  describe('handleHtml - common behavior', () => {
    it('resets completion tracking flags', () => {
      handlers.handleHtml(assistantData);
      expect(window.setTextResponseCompleted).toHaveBeenCalledWith(false);
      expect(window.setTtsPlaybackStarted).toHaveBeenCalledWith(false);
    });

    it('resets sequence retry count', () => {
      handlers.handleHtml(assistantData);
      expect(window.WsAudioQueue.setSequenceRetryCount).toHaveBeenCalledWith(0);
    });

    it('adds message to SessionState', () => {
      handlers.handleHtml(assistantData);
      expect(window.SessionState.addMessage).toHaveBeenCalledWith(assistantData.content);
    });

    it('updates AI User button state', () => {
      handlers.handleHtml(assistantData);
      expect(window.updateAIUserButtonState).toHaveBeenCalled();
    });

    it('clears chat and hides temp-card after rendering', () => {
      document.getElementById('chat').innerHTML = '<p>old</p>';
      handlers.handleHtml(assistantData);
      expect(document.getElementById('chat').innerHTML).toBe('');
      expect(document.getElementById('temp-card').style.display).toBe('none');
    });

    it('shows user-panel', () => {
      document.getElementById('user-panel').style.display = 'none';
      handlers.handleHtml(assistantData);
      expect(document.getElementById('user-panel').style.display).toBe('');
    });

    it('calls setInputFocus', () => {
      handlers.handleHtml(assistantData);
      expect(global.setInputFocus).toHaveBeenCalled();
    });
  });

  describe('handleHtml - wsHandlers delegation', () => {
    it('delegates to wsHandlers.handleHtmlMessage when available', () => {
      const mockHandler = jest.fn().mockReturnValue(true);
      window.wsHandlers = { handleHtmlMessage: mockHandler };

      handlers.handleHtml(assistantData);

      expect(mockHandler).toHaveBeenCalledWith(assistantData, window.appendCard);
    });

    it('skips fallback when handler returns true', () => {
      window.wsHandlers = { handleHtmlMessage: jest.fn().mockReturnValue(true) };

      handlers.handleHtml(assistantData);

      expect(window.appendCard).not.toHaveBeenCalled();
    });

    it('draws what the reply records on its card also when the handler made the card', () => {
      window.wsHandlers = { handleHtmlMessage: jest.fn().mockReturnValue(true) };
      window.Workbench = { drawRecord: jest.fn(), drawLooks: jest.fn(), drawReadings: jest.fn() };
      const artifacts = [{ id: 'a_1', path: 'conversations/c/artifacts/x.png' }];
      const looks = [{ state: 'sent', name: 'x.png' }];
      const readings = [{ id: 'r_1' }];
      handlers.handleHtml({ ...assistantData, content: { ...assistantData.content, artifacts, workbench_looks: looks, library_readings: readings } });

      expect(window.Workbench.drawRecord).toHaveBeenCalledWith(assistantData.content.mid, artifacts);
      expect(window.Workbench.drawLooks).toHaveBeenCalledWith(assistantData.content.mid, looks);
      expect(window.Workbench.drawReadings).toHaveBeenCalledWith(assistantData.content.mid, readings);
      delete window.Workbench;
    });

    it('uses fallback when handler returns false', () => {
      window.wsHandlers = { handleHtmlMessage: jest.fn().mockReturnValue(false) };

      handlers.handleHtml(assistantData);

      expect(window.appendCard).toHaveBeenCalled();
    });
  });

  describe('handleHtml - assistant role', () => {
    it('calls appendCard with assistant role', () => {
      handlers.handleHtml({ ...assistantData, turn_number: 5 });
      expect(window.appendCard).toHaveBeenCalledWith(
        'assistant',
        expect.stringContaining('Assistant'),
        '<p>Hello world</p>',
        'en',
        'msg-1',
        true,
        [],
        5
      );
    });

    // A speech-to-speech turn cut short by barge-in carries only the text the
    // model had produced before it was stopped. Without a marker the card
    // reads as a complete answer and the user cannot tell the rest was never
    // spoken — the same UI-honesty rule that forbids silent fallback.
    it('marks a card the server flagged as interrupted', () => {
      handlers.handleHtml({
        ...assistantData,
        content: { ...assistantData.content, interrupted: true }
      });

      const badge = window.appendCard.mock.calls[0][1];
      expect(badge).toContain('Assistant');
      expect(badge).toMatch(/stopped midway/i);
    });

    it('leaves an ordinary card unmarked', () => {
      handlers.handleHtml(assistantData);

      expect(window.appendCard.mock.calls[0][1]).not.toMatch(/stopped midway/i);
    });

    it('resets streaming state on final message', () => {
      handlers.handleHtml(assistantData);
      expect(window.UIState.set).toHaveBeenCalledWith('streamingResponse', false);
      expect(window.UIState.set).toHaveBeenCalledWith('isStreaming', false);
    });

    it('enables message input on final message', () => {
      document.getElementById('message').disabled = true;
      handlers.handleHtml(assistantData);
      expect(document.getElementById('message').disabled).toBe(false);
    });

    it('shows response received alert', () => {
      handlers.handleHtml(assistantData);
      expect(global.setAlert).toHaveBeenCalledWith(
        expect.stringContaining('Response received'),
        'success'
      );
    });

    it('hides cancel_query on final message', () => {
      handlers.handleHtml(assistantData);
      expect(document.getElementById('cancel_query').style.display).toBe('none');
    });
  });

  describe('handleHtml - assistant moreComing', () => {
    const moreComingData = {
      ...assistantData,
      more_coming: true
    };

    it('sets callingFunction when moreComing', () => {
      handlers.handleHtml(moreComingData);
      expect(window.callingFunction).toBe(true);
    });

    it('keeps streamingResponse true when moreComing', () => {
      handlers.handleHtml(moreComingData);
      expect(window.streamingResponse).toBe(true);
    });

    it('resets responseStarted for next streaming', () => {
      handlers.handleHtml(moreComingData);
      expect(window.responseStarted).toBe(false);
    });

    it('resets sequence tracking', () => {
      handlers.handleHtml(moreComingData);
      expect(window._lastProcessedSequence).toBe(-1);
      expect(window._lastProcessedIndex).toBe(-1);
    });

    it('shows spinner with processing tools message', () => {
      document.getElementById('monadic-spinner').style.display = 'none';
      handlers.handleHtml(moreComingData);
      expect(document.getElementById('monadic-spinner').style.display).toBe('');
    });

    it('keeps cancel button visible', () => {
      handlers.handleHtml(moreComingData);
      expect(document.getElementById('cancel_query').style.display).toBe('flex');
    });
  });

  describe('handleHtml - thinking/reasoning blocks', () => {
    it('renders thinking block when present', () => {
      const dataWithThinking = {
        content: {
          ...assistantData.content,
          thinking: 'I am thinking...'
        }
      };
      handlers.handleHtml(dataWithThinking);
      expect(global.renderThinkingBlock).toHaveBeenCalledWith('I am thinking...', 'Thinking Process');
    });

    it('renders reasoning block when present', () => {
      const dataWithReasoning = {
        content: {
          ...assistantData.content,
          reasoning_content: 'My reasoning...'
        }
      };
      handlers.handleHtml(dataWithReasoning);
      expect(global.renderThinkingBlock).toHaveBeenCalledWith('My reasoning...', 'Reasoning Process');
    });

    it('uses MarkdownRenderer when html field is missing', () => {
      window.MarkdownRenderer = { render: jest.fn().mockReturnValue('<p>rendered</p>') };
      const dataNoHtml = {
        content: {
          role: 'assistant',
          text: 'Plain text',
          mid: 'msg-10',
          lang: 'en',
          app_name: 'TestApp'
        }
      };
      handlers.handleHtml(dataNoHtml);
      expect(window.MarkdownRenderer.render).toHaveBeenCalledWith('Plain text');
    });
  });

  describe('handleHtml - user role', () => {
    it('calls appendCard with user role', () => {
      handlers.handleHtml({ ...userData, turn_number: 5 });
      expect(window.appendCard).toHaveBeenCalledWith(
        'user',
        expect.stringContaining('User'),
        expect.stringContaining('User message'),
        'en',
        'msg-2',
        true,
        undefined,
        5
      );
    });

    it('resets streaming state', () => {
      handlers.handleHtml(userData);
      expect(window.streamingResponse).toBe(false);
    });

    it('clears spinner check interval', () => {
      const intervalId = 42;
      window.spinnerCheckInterval = intervalId;
      global.clearInterval = jest.fn();

      handlers.handleHtml(userData);

      expect(global.clearInterval).toHaveBeenCalledWith(intervalId);
      expect(window.spinnerCheckInterval).toBeNull();
    });

    it('shows ready alert when not busy', () => {
      handlers.handleHtml(userData);
      expect(global.setAlert).toHaveBeenCalledWith(
        expect.stringContaining('Ready for input'),
        'success'
      );
    });
  });

  describe('handleHtml - system role', () => {
    it('calls appendCard with system role', () => {
      handlers.handleHtml(systemData);
      expect(window.appendCard).toHaveBeenCalledWith(
        'system',
        expect.stringContaining('System'),
        '<p>System message</p>',
        'en',
        'msg-3',
        true
      );
    });

    it('resets streaming state', () => {
      handlers.handleHtml(systemData);
      expect(window.streamingResponse).toBe(false);
    });

    it('hides cancel button', () => {
      handlers.handleHtml(systemData);
      expect(document.getElementById('cancel_query').style.display).toBe('none');
    });
  });

  describe('handleHtml - Auto Speech', () => {
    it('does not trigger auto speech by default', () => {
      handlers.handleHtml(assistantData);
      jest.advanceTimersByTime(200);
      expect(window.highlightStopButton).not.toHaveBeenCalled();
    });

    it('triggers auto speech when enabled in params', () => {
      window.params = { auto_speech: true };
      window.autoSpeechActive = true;

      handlers.handleHtml(assistantData);
      jest.advanceTimersByTime(200);

      expect(global.scheduleAutoTtsSpinnerTimeout).toHaveBeenCalled();
    });

    it('skips auto speech for duplicate message IDs', () => {
      window.params = { auto_speech: true };
      window.autoSpeechActive = true;
      window.WsAudioQueue.getLastAutoTtsMessageId.mockReturnValue('msg-1');

      handlers.handleHtml(assistantData);

      expect(window.autoSpeechActive).toBe(false);
    });

    it('suppresses auto speech in background tab', () => {
      window.params = { auto_speech: true };
      window.isForegroundTab = jest.fn().mockReturnValue(false);

      handlers.handleHtml(assistantData);

      expect(global.setAutoSpeechSuppressed).toHaveBeenCalledWith(true, expect.objectContaining({ reason: 'background_tab' }));
    });

    it('handles suppression active state', () => {
      window.params = { auto_speech: true };
      global.isAutoSpeechSuppressed.mockReturnValue(true);

      handlers.handleHtml(assistantData);

      expect(window.autoSpeechActive).toBe(false);
      expect(window.autoPlayAudio).toBe(false);
    });
  });

  describe('module exports', () => {
    it('exports handleHtml', () => {
      expect(typeof handlers.handleHtml).toBe('function');
    });

    it('exposes on window.WsHtmlHandler', () => {
      expect(typeof window.WsHtmlHandler).toBe('object');
      expect(typeof window.WsHtmlHandler.handleHtml).toBe('function');
    });
  });

describe('a reply the user stopped', () => {
  it('adds its card and leaves the input and the status as they are', () => {
    window.assistantBadge = jest.fn().mockReturnValue('badge');
    window.MarkdownRenderer = { render: jest.fn(text => `<p>${text}</p>`) };
    $id('message').value = 'next question';

    window.WsHtmlHandler.handleHtml({
      type: 'html', stopped: true, turn_number: 2,
      content: { role: 'assistant', text: 'So far', mid: 'm1', lang: 'en', interrupted: true }
    });

    expect(window.appendCard).toHaveBeenCalledWith('assistant', 'badge', '<p>So far</p>', 'en', 'm1', true, [], 2);
    expect(window.assistantBadge).toHaveBeenCalledWith(expect.objectContaining({ interrupted: true }));
    expect(window.SessionState.addMessage).toHaveBeenCalledTimes(1);
    expect($id('temp-card')).toBeNull();
    expect($id('message').value).toBe('next question');
    expect(global.setAlert).not.toHaveBeenCalled();
    expect(window.setTextResponseCompleted).not.toHaveBeenCalled();
  });
});
});

describe('where a finished reply is shown', () => {
  function finish({ cardTop, cardBottom = 400, viewTop = 100, role = 'assistant', more = false }) {
    const view = createDOMElement('div', 'main');
    const card = createDOMElement('div', 'm1');
    view.getBoundingClientRect = () => ({ top: viewTop, bottom: 700 });
    card.getBoundingClientRect = () => ({ top: cardTop, bottom: cardBottom });
    card.scrollIntoView = jest.fn();
    handlers.handleHtml({ content: { role, html: '<p>x</p>', text: 'x', mid: 'm1', lang: 'en' }, more_coming: more });
    return card.scrollIntoView;
  }

  test('one that begins above the view is shown from its first line, after the message box takes the focus', () => {
    const scrolled = finish({ cardTop: -400 });
    expect(scrolled).toHaveBeenCalledWith({ block: 'start' });
    expect(global.setInputFocus.mock.invocationCallOrder[0]).toBeLessThan(scrolled.mock.invocationCallOrder[0]);
  });

  test('one that goes on below the view is shown from the view\'s top, and one wholly in view is not moved', () => {
    expect(finish({ cardTop: 500, cardBottom: 1500 })).toHaveBeenCalledWith({ block: 'start' });
    expect(finish({ cardTop: 200, cardBottom: 600 })).not.toHaveBeenCalled();
  });

  test('one whose first line is under the bar at the top of the view is shown below it', () => {
    const real = window.getComputedStyle;
    window.getComputedStyle = () => ({ scrollPaddingTop: '50px' });
    try {
      expect(finish({ cardTop: 120 })).toHaveBeenCalledWith({ block: 'start' });
      expect(finish({ cardTop: 160 })).not.toHaveBeenCalled();
    } finally {
      window.getComputedStyle = real;
    }
  });

  test('a reply the page\'s other handler drew is shown the same way', () => {
    const before = window.wsHandlers;
    window.wsHandlers = { handleHtmlMessage: jest.fn().mockReturnValue(true) };
    try {
      expect(finish({ cardTop: -400 })).toHaveBeenCalledWith({ block: 'start' });
    } finally {
      window.wsHandlers = before;
    }
  });

  test('with auto scroll off, the view stays where it is', () => {
    window.autoScroll = false;
    global.isElementInViewport.mockReturnValue(false);
    window.mainPanel.scrollIntoView = jest.fn();
    try {
      expect(finish({ cardTop: -400 })).not.toHaveBeenCalled();
      expect(window.mainPanel.scrollIntoView).not.toHaveBeenCalled();
    } finally {
      delete window.autoScroll;
    }
  });

  test('one whose first line is in view stays where it is', () => {
    expect(finish({ cardTop: 150 })).not.toHaveBeenCalled();
  });

  test('one that goes on after a tool is followed on', () => {
    expect(finish({ cardTop: -400, more: true })).not.toHaveBeenCalled();
  });

  test("the user's own message is not scrolled", () => {
    expect(finish({ cardTop: -400, role: 'user' })).not.toHaveBeenCalled();
  });
});

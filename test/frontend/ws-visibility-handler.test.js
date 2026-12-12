/**
 * @jest-environment jsdom
 */

/**
 * Tests for ws-visibility-handler.js
 *
 * Handles tab visibility changes: reconnection logic, spinner management,
 * TTS state reset, and WebSocket state recovery.
 */

describe('WsVisibilityHandler', () => {
  beforeEach(() => {
    jest.resetModules();

    // Set up real DOM for getElementById calls
    document.body.innerHTML = '<div id="monadic-spinner" style="display: none;"><span><i class="fas fa-comment fa-pulse"></i> Starting</span></div>';

    global.setAlert = jest.fn();
    global.getTranslation = jest.fn().mockImplementation((key, fallback) => fallback);

    // WebSocket state
    window._wsIsConnecting = false;
    window._wsReconnectionTimer = null;
    window.ws = null;
    window.silentReconnectMode = false;
    window.streamingResponse = false;
    window.callingFunction = false;
    window.isReasoningStreamActive = jest.fn().mockReturnValue(false);
    window.debugWebSocket = false;

    // Functions used by handleVisibilityChange
    window.connect_websocket = jest.fn().mockReturnValue({
      readyState: 1, // OPEN
      send: jest.fn()
    });
    window.reconnect_websocket = jest.fn();
    window.startPing = jest.fn();
    window.stopPing = jest.fn();
    window.closeCurrentWebSocket = jest.fn();
    window.clearAudioQueue = jest.fn();
    window.removeStopButtonHighlight = jest.fn();
    window.setTtsPlaybackStarted = jest.fn();
    window.setTextResponseCompleted = jest.fn();
    // The visibility handler routes its post-resume PING through the
    // H7 wrapper (silentDrop, since this is implicit on tab focus).
    window.safeWsSend = jest.fn(() => ({ sent: true, state: 'OPEN' }));

    // i18n
    window.webUIi18n = undefined;

    // Mock WebSocket constants
    global.WebSocket = {
      CONNECTING: 0,
      OPEN: 1,
      CLOSING: 2,
      CLOSED: 3
    };

    // Mock speechSynthesis
    window.speechSynthesis = {
      cancel: jest.fn()
    };

    // Cookie mock
    Object.defineProperty(document, 'cookie', {
      writable: true,
      value: ''
    });

    // Document hidden state - initially hidden, then becoming visible
    Object.defineProperty(document, 'hidden', {
      writable: true,
      configurable: true,
      value: false
    });
  });

  afterEach(() => {
    delete window._wsIsConnecting;
    delete window._wsReconnectionTimer;
    delete window.ws;
    delete window.silentReconnectMode;
    delete window.streamingResponse;
    delete window.callingFunction;
    delete window.isReasoningStreamActive;
    delete window.debugWebSocket;
    delete window.connect_websocket;
    delete window.reconnect_websocket;
    delete window.startPing;
    delete window.stopPing;
    delete window.closeCurrentWebSocket;
    delete window.clearAudioQueue;
    delete window.removeStopButtonHighlight;
    delete window.setTtsPlaybackStarted;
    delete window.setTextResponseCompleted;
    delete window.WsVisibilityHandler;
    delete window.handleVisibilityChange;
    delete global.WebSocket;
  });

  function loadHandler() {
    require('../../docker/services/ruby/public/js/monadic/ws-visibility-handler');
    return window.WsVisibilityHandler;
  }

  describe('handleVisibilityChange', () => {
    it('should do nothing when document is hidden', () => {
      Object.defineProperty(document, 'hidden', { value: true, configurable: true });
      const handler = loadHandler();
      handler.handleVisibilityChange();
      // No reconnection attempt
      expect(window.connect_websocket).not.toHaveBeenCalled();
      expect(window.reconnect_websocket).not.toHaveBeenCalled();
    });

    it('should reset TTS state when tab becomes visible', () => {
      const handler = loadHandler();
      handler.handleVisibilityChange();
      expect(window.autoSpeechActive).toBe(false);
      expect(window.autoPlayAudio).toBe(false);
      expect(window.setTtsPlaybackStarted).toHaveBeenCalledWith(true);
      expect(window.setTextResponseCompleted).toHaveBeenCalledWith(true);
    });

    it('should cancel speech synthesis when tab becomes visible', () => {
      const handler = loadHandler();
      handler.handleVisibilityChange();
      expect(window.speechSynthesis.cancel).toHaveBeenCalled();
    });

    it('should attempt reconnection when WebSocket is closed', () => {
      window.ws = { readyState: 3 }; // CLOSED
      const handler = loadHandler();
      handler.handleVisibilityChange();
      expect(window.closeCurrentWebSocket).toHaveBeenCalled();
      expect(window.connect_websocket).toHaveBeenCalled();
    });

    it('should not attempt reconnection when already connecting', () => {
      window._wsIsConnecting = true;
      window.ws = { readyState: 3 }; // CLOSED
      const handler = loadHandler();
      handler.handleVisibilityChange();
      expect(window.connect_websocket).not.toHaveBeenCalled();
    });

    it('should send PING via safeWsSend (silentDrop) when WebSocket is open', () => {
      window.ws = { readyState: 1, send: jest.fn() }; // OPEN
      const handler = loadHandler();
      handler.handleVisibilityChange();
      expect(window.safeWsSend).toHaveBeenCalledWith({ message: "PING" }, { silentDrop: true });
    });

    it('should show Stopped message in silent mode', () => {
      window.silentReconnectMode = true;
      window.ws = { readyState: 3 }; // CLOSED
      const handler = loadHandler();
      handler.handleVisibilityChange();
      expect(global.setAlert).toHaveBeenCalledWith(
        expect.stringContaining('Stopped'),
        'warning'
      );
    });

    it('leaves a try that waits its turn, whatever the state of the socket', () => {
      [3, 2, 0, 1].forEach((state) => {
        const waiting = setTimeout(() => {}, 10000);
        window._wsReconnectionTimer = waiting;
        window.ws = { readyState: state };
        window.connect_websocket = jest.fn();
        const handler = loadHandler();
        handler.handleVisibilityChange();
        expect(window._wsReconnectionTimer).toBe(waiting);
        expect(window.connect_websocket).not.toHaveBeenCalled();
        clearTimeout(waiting);
      });
    });

    it('should set isConnecting flag during reconnection', () => {
      window.ws = { readyState: 3, _reconnectAttempts: 0 }; // CLOSED
      const handler = loadHandler();
      handler.handleVisibilityChange();
      // isConnecting should have been set to true (then reset in callback)
      // Since connect_websocket is mocked, the callback isn't automatically called
      // So it should still be true at this point
      expect(window._wsIsConnecting).toBe(true);
    });

    it('should call removeStopButtonHighlight', () => {
      const handler = loadHandler();
      handler.handleVisibilityChange();
      expect(window.removeStopButtonHighlight).toHaveBeenCalled();
    });
  });

  describe('window exports', () => {
    it('should export WsVisibilityHandler to window', () => {
      loadHandler();
      expect(typeof window.WsVisibilityHandler).toBe('object');
      expect(typeof window.WsVisibilityHandler.handleVisibilityChange).toBe('function');
    });

    it('should register visibilitychange listener', () => {
      const spy = jest.spyOn(document, 'addEventListener');
      loadHandler();
      expect(spy).toHaveBeenCalledWith('visibilitychange', expect.any(Function));
      spy.mockRestore();
    });
  });
});

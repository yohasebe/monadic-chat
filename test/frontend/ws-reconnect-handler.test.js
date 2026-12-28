/**
 * @jest-environment jsdom
 */

/**
 * Tests for ws-reconnect-handler.js
 *
 * WebSocket reconnection logic with exponential backoff, maximum attempt
 * limits, state cleanup, and proper connection lifecycle management.
 */

describe('WsReconnectHandler', () => {
  beforeEach(() => {
    jest.resetModules();
    jest.useFakeTimers();

    global.setAlert = jest.fn();
    global.getTranslation = jest.fn().mockImplementation((key, fallback) => fallback);

    // WebSocket constants
    global.WebSocket = {
      CONNECTING: 0,
      OPEN: 1,
      CLOSING: 2,
      CLOSED: 3
    };

    // Shared state
    window._wsReconnectionTimer = null;
    window.silentReconnectMode = false;
    window.debugWebSocket = false;
    window.ws = null;

    // Functions used by reconnect_websocket
    window.connect_websocket = jest.fn().mockReturnValue({
      readyState: 1,
      send: jest.fn(),
      _reconnectAttempts: 0
    });
    window.startPing = jest.fn();
    window.stopPing = jest.fn();
    window.closeCurrentWebSocket = jest.fn();
    window.clearAudioQueue = jest.fn();

    // Constants
    window.WsAudioConstants = {
      maxReconnectAttempts: 5,
      baseReconnectDelay: 1000
    };

    // No intentional stop until a test marks one
    sessionStorage.clear();
    require('../../docker/services/ruby/public/js/monadic/saved-settings.js');

    // i18n
    window.webUIi18n = undefined;
  });

  afterEach(() => {
    jest.useRealTimers();
    delete window._wsReconnectionTimer;
    delete window.electronAPI;
    delete window.silentReconnectMode;
    delete window.debugWebSocket;
    delete window.ws;
    delete window.connect_websocket;
    delete window.startPing;
    delete window.stopPing;
    delete window.closeCurrentWebSocket;
    delete window.clearAudioQueue;
    delete window.WsAudioConstants;
    delete window.WsReconnectHandler;
    delete window.reconnect_websocket;
    delete global.WebSocket;
  });

  function loadHandler() {
    require('../../docker/services/ruby/public/js/monadic/ws-reconnect-handler');
    return window.WsReconnectHandler;
  }

  describe('serverStarted', () => {
    it('ends an intentional stop and connects at once', () => {
      sessionStorage.setItem('silent_reconnect', 'true');
      window.silentReconnectMode = true;
      window.ws = { readyState: 3, _reconnectAttempts: 5, _isReconnecting: true };
      loadHandler().serverStarted();
      expect(window.connect_websocket).toHaveBeenCalledTimes(1);
      expect([window.silentReconnectMode, sessionStorage.getItem('silent_reconnect')]).toEqual([false, null]);
    });

    it('takes the place of a slow try that waits its turn', () => {
      const handler = loadHandler();
      window.ws = { readyState: 3, _reconnectAttempts: 5 };
      handler.reconnect_websocket(window.ws);
      expect(window.connect_websocket).not.toHaveBeenCalled();
      handler.serverStarted();
      expect(window.connect_websocket).toHaveBeenCalledTimes(1);
      jest.advanceTimersByTime(60000);
      expect(window.connect_websocket).toHaveBeenCalledTimes(1);
    });

    it.each([0, 1])('leaves a connection in state %i as it is', (state) => {
      window.ws = { readyState: state };
      loadHandler().serverStarted();
      expect(window.connect_websocket).not.toHaveBeenCalled();
    });
  });

  describe('reconnect_websocket', () => {
    it('should not reconnect in silent mode', () => {
      window.silentReconnectMode = true;
      const handler = loadHandler();
      handler.reconnect_websocket({ readyState: 3 });
      expect(window.connect_websocket).not.toHaveBeenCalled();
    });

    it('should not reconnect when the intentional stop is marked', () => {
      sessionStorage.setItem('silent_reconnect', 'true');
      const handler = loadHandler();
      handler.reconnect_websocket({ readyState: 3 });
      expect(window.connect_websocket).not.toHaveBeenCalled();
    });

    it('still sends over an open socket in silent mode (after Stop and a reload)', () => {
      // The mark of an intentional stop survives a page reload; sends go
      // through reconnect_websocket, which used to return before running them.
      sessionStorage.setItem('silent_reconnect', 'true');
      window.silentReconnectMode = true;
      const handler = loadHandler();
      window.ws = { readyState: 1, _reconnectAttempts: 0, _isReconnecting: false };
      const callback = jest.fn();
      handler.reconnect_websocket(window.ws, callback);
      expect(callback).toHaveBeenCalledWith(window.ws);
      expect(window.silentReconnectMode).toBe(false);
      expect(window.connect_websocket).not.toHaveBeenCalled();
    });

    it('should not reconnect when already reconnecting', () => {
      const handler = loadHandler();
      const mockWs = { readyState: 3, _isReconnecting: true };
      handler.reconnect_websocket(mockWs);
      expect(window.connect_websocket).not.toHaveBeenCalled();
    });

    it('asks another browser to open the page from the app again', () => {
      loadHandler().reconnect_websocket({ readyState: 3, _reconnectAttempts: 5 });
      expect(global.setAlert).toHaveBeenCalledWith(expect.stringContaining('open this page from the app again'), 'stopped');
    });

    it.each([0, 2])('looks again soon at a connection on its way (state %i) between slow tries', (state) => {
      const handler = loadHandler();
      const opening = { readyState: state, _reconnectAttempts: 6 };
      window.ws = opening;
      handler.reconnect_websocket(opening);
      opening.readyState = 1;
      const send = jest.fn();
      opening._isReconnecting = true;
      opening._reconnectAttempts = 0;
      handler.reconnect_websocket(opening, send);
      expect(send).not.toHaveBeenCalled();
      jest.advanceTimersByTime(1000);
      expect(send).toHaveBeenCalledTimes(1);
    });

    it('goes on slowly after the quick tries, and in the app\'s window says that the page connects by itself', () => {
      window.electronAPI = {};
      const handler = loadHandler();
      handler.reconnect_websocket({ readyState: 3, _reconnectAttempts: 5 });
      expect(global.setAlert).toHaveBeenCalledWith(expect.stringContaining('Start Monadic Chat'), 'unreachable');
      jest.advanceTimersByTime(14999);
      expect(window.connect_websocket).not.toHaveBeenCalled();
      jest.advanceTimersByTime(1);
      expect(window.connect_websocket).toHaveBeenCalledTimes(1);
    });

    it('should create new connection when socket is closed', () => {
      const handler = loadHandler();
      const mockWs = { readyState: 3, _reconnectAttempts: 0, _isReconnecting: false };
      handler.reconnect_websocket(mockWs);
      expect(window.stopPing).toHaveBeenCalled();
      expect(window.closeCurrentWebSocket).toHaveBeenCalled();
      expect(window.connect_websocket).toHaveBeenCalled();
    });

    it('should clear audio queue before reconnection', () => {
      const handler = loadHandler();
      const mockWs = { readyState: 3, _reconnectAttempts: 0, _isReconnecting: false };
      handler.reconnect_websocket(mockWs);
      expect(window.clearAudioQueue).toHaveBeenCalled();
    });

    it('should schedule retry when socket is closing', () => {
      const handler = loadHandler();
      const mockWs = { readyState: 2, _reconnectAttempts: 0, _isReconnecting: false };
      handler.reconnect_websocket(mockWs);
      expect(window._wsReconnectionTimer).not.toBeNull();
      // Should not immediately connect
      expect(window.connect_websocket).not.toHaveBeenCalled();
    });

    it('should schedule retry when socket is connecting', () => {
      const handler = loadHandler();
      const mockWs = { readyState: 0, _reconnectAttempts: 0, _isReconnecting: false };
      handler.reconnect_websocket(mockWs);
      expect(window._wsReconnectionTimer).not.toBeNull();
      expect(window.connect_websocket).not.toHaveBeenCalled();
    });

    it('should reset counters when socket is open', () => {
      const handler = loadHandler();
      window.ws = { readyState: 1, _reconnectAttempts: 3, _isReconnecting: true };
      const mockWs = { readyState: 1, _reconnectAttempts: 2, _isReconnecting: false };
      handler.reconnect_websocket(mockWs);
      expect(window.ws._reconnectAttempts).toBe(0);
      expect(window.ws._isReconnecting).toBe(false);
      expect(window.startPing).toHaveBeenCalled();
    });

    it('should call callback when socket is open', () => {
      const handler = loadHandler();
      window.ws = { readyState: 1, _reconnectAttempts: 0, _isReconnecting: false };
      const callback = jest.fn();
      const mockWs = { readyState: 1, _reconnectAttempts: 0, _isReconnecting: false };
      handler.reconnect_websocket(mockWs, callback);
      expect(callback).toHaveBeenCalledWith(window.ws);
    });

    it('should update window.ws after creating new connection', () => {
      const handler = loadHandler();
      const newWs = { readyState: 1, send: jest.fn() };
      window.connect_websocket.mockReturnValue(newWs);
      const mockWs = { readyState: 3, _reconnectAttempts: 0, _isReconnecting: false };
      handler.reconnect_websocket(mockWs);
      expect(window.ws).toBe(newWs);
    });

    it('should use exponential backoff for delay', () => {
      const handler = loadHandler();
      // Attempt 2: delay = 1000 * 1.5^2 = 2250
      const mockWs = { readyState: 2, _reconnectAttempts: 2, _isReconnecting: false };
      handler.reconnect_websocket(mockWs);
      // Timer should be set with backoff delay
      expect(window._wsReconnectionTimer).not.toBeNull();
    });

    it('should clear existing timer before setting new one', () => {
      const existingTimer = setTimeout(() => {}, 99999);
      window._wsReconnectionTimer = existingTimer;
      const clearSpy = jest.spyOn(global, 'clearTimeout');

      const handler = loadHandler();
      const mockWs = { readyState: 2, _reconnectAttempts: 0, _isReconnecting: false };
      handler.reconnect_websocket(mockWs);

      expect(clearSpy).toHaveBeenCalledWith(existingTimer);
      clearSpy.mockRestore();
    });
  });

  describe('a try that waits its turn', () => {
    const closedAfter = (tries) => ({ readyState: 3, _reconnectAttempts: tries });

    it('holds one timer and forgets it when it fires', () => {
      const handler = loadHandler();
      handler.reconnect_websocket(closedAfter(1), jest.fn());

      expect(window._wsReconnectionTimer).not.toBeNull();
      expect(window.connect_websocket).not.toHaveBeenCalled();
      jest.runOnlyPendingTimers();
      expect(window._wsReconnectionTimer).toBeNull();
      expect(window.connect_websocket).toHaveBeenCalledTimes(1);
    });

    it('opens nothing more when a connection was opened while it waited, and hands it the callback', () => {
      const handler = loadHandler();
      const callback = jest.fn();
      const closed = closedAfter(1);
      window.ws = closed;
      handler.reconnect_websocket(closed, callback);

      window.MonadicWs = { usable: () => true, notLetIn: () => false };
      window.ws = { readyState: 1, send: jest.fn() };
      jest.runOnlyPendingTimers();

      expect(window.connect_websocket).not.toHaveBeenCalled();
      expect(callback).toHaveBeenCalledWith(window.ws);
      delete window.MonadicWs;
    });

    it('keeps what a second caller is to send while a try is under way, and does each once', () => {
      const handler = loadHandler();
      const first = jest.fn();
      const second = jest.fn();
      const connecting = { readyState: 0 };
      window.ws = connecting;
      handler.reconnect_websocket(connecting, first);
      handler.reconnect_websocket(connecting, second);
      handler.reconnect_websocket(connecting, second);

      connecting.readyState = 1;
      jest.runOnlyPendingTimers();
      jest.runOnlyPendingTimers();

      expect(first).toHaveBeenCalledTimes(1);
      expect(second).toHaveBeenCalledTimes(1);
    });

    it('keeps it through a try that starts over without it', () => {
      const handler = loadHandler();
      const send = jest.fn();
      let proven = false;
      window.MonadicWs = { usable: () => proven, notLetIn: () => false };
      const open = { readyState: 1, send: jest.fn() };
      window.ws = open;
      handler.reconnect_websocket(null, send);

      // The connection closes while it proves itself; onclose starts over.
      open.readyState = 3;
      handler.reconnect_websocket(open);
      const next = window.connect_websocket.mock.calls[0][0];
      proven = true;
      next({ readyState: 1 });

      expect(send).toHaveBeenCalledTimes(1);
      delete window.MonadicWs;
    });

    it('opens nothing once the page is not let in', () => {
      const handler = loadHandler();
      handler.reconnect_websocket(closedAfter(1), jest.fn());

      window.MonadicWs = { usable: () => true, notLetIn: () => true };
      jest.runOnlyPendingTimers();

      expect(window.connect_websocket).not.toHaveBeenCalled();
      delete window.MonadicWs;
    });

    it('keeps the callback through a tab that comes back while the connection proves itself', () => {
      const handler = loadHandler();
      const callback = jest.fn();
      let proven = false;
      window.MonadicWs = { usable: () => proven, notLetIn: () => false };
      const open = { readyState: 1, send: jest.fn() };
      window.ws = open;
      window.safeWsSend = jest.fn();
      handler.reconnect_websocket(open, callback);

      require('../../docker/services/ruby/public/js/monadic/ws-visibility-handler.js');
      Object.defineProperty(document, 'hidden', { value: false, configurable: true });
      window.WsVisibilityHandler.handleVisibilityChange();
      proven = true;
      jest.runOnlyPendingTimers();

      expect(callback).toHaveBeenCalledTimes(1);
      expect(open._isReconnecting).toBe(false);
      delete window.MonadicWs;
    });
  });

  describe('a try that is given up', () => {
    const laterOpen = (handler) => {
      // Another connection is there later, and the handler is asked without a send.
      delete window.MonadicWs;
      window.silentReconnectMode = false;
      sessionStorage.clear();
      window.ws = { readyState: 1, send: jest.fn() };
      handler.reconnect_websocket(window.ws);
      jest.runOnlyPendingTimers();
    };

    it('hands over what waited once when the quick tries are used up, at once between slow ones, and not again', () => {
      const handler = loadHandler();
      const send = jest.fn();
      const closed = { readyState: 3, _reconnectAttempts: 5 };
      window.ws = closed;
      handler.reconnect_websocket(closed, send);

      expect(send).toHaveBeenCalledTimes(1);
      expect(send).toHaveBeenCalledWith(closed);
      expect(window.connect_websocket).not.toHaveBeenCalled();
      const another = jest.fn();
      handler.reconnect_websocket(closed, another);
      expect(another).toHaveBeenCalledTimes(1);
      laterOpen(handler);
      expect(send).toHaveBeenCalledTimes(1);
      expect(another).toHaveBeenCalledTimes(1);
    });

    it('does the same for a page that is not let in', () => {
      const handler = loadHandler();
      const send = jest.fn();
      window.MonadicWs = { usable: () => false, notLetIn: () => true };
      window.ws = { readyState: 3 };
      handler.reconnect_websocket(window.ws, send);

      expect(send).toHaveBeenCalledTimes(1);
      laterOpen(handler);
      expect(send).toHaveBeenCalledTimes(1);
    });

    it('does the same when the page was stopped on purpose', () => {
      const handler = loadHandler();
      const send = jest.fn();
      window.silentReconnectMode = true;
      window.ws = { readyState: 3 };
      handler.reconnect_websocket(window.ws, send);

      expect(send).toHaveBeenCalledTimes(1);
      expect(window.connect_websocket).not.toHaveBeenCalled();
      laterOpen(handler);
      expect(send).toHaveBeenCalledTimes(1);
    });

    it('does the same when the page is refused while a try waits its turn', () => {
      const handler = loadHandler();
      const send = jest.fn();
      const closed = { readyState: 3, _reconnectAttempts: 1 };
      window.ws = closed;
      handler.reconnect_websocket(closed, send);
      expect(send).not.toHaveBeenCalled();

      window.MonadicWs = { usable: () => false, notLetIn: () => true };
      jest.runOnlyPendingTimers();

      expect(send).toHaveBeenCalledTimes(1);
      expect(window.connect_websocket).not.toHaveBeenCalled();
      laterOpen(handler);
      expect(send).toHaveBeenCalledTimes(1);
    });
  });

  describe('window exports', () => {
    it('should export reconnect_websocket to window', () => {
      loadHandler();
      expect(typeof window.reconnect_websocket).toBe('function');
    });

    it('should export WsReconnectHandler object', () => {
      loadHandler();
      expect(typeof window.WsReconnectHandler).toBe('object');
      expect(typeof window.WsReconnectHandler.reconnect_websocket).toBe('function');
    });
  });
});

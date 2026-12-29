/**
 * @jest-environment jsdom
 */

// A message the page cannot read, and the chat given anew: the page's own
// message handler, with a stand-in socket.

const JS = '../../docker/services/ruby/public/js/monadic/';

describe('a message the page cannot read', () => {
  let sockets;

  const load = () => {
    jest.isolateModules(() => {
      require(JS + 'background-reply');
      require(JS + 'websocket');
    });
    return sockets[sockets.length - 1];
  };

  beforeEach(() => {
    jest.useFakeTimers();
    sockets = [];
    global.WebSocket = class {
      constructor(url) {
        this.url = url;
        this.readyState = 1;
        this.closes = [];
        sockets.push(this);
      }
      send() {}
      close(code) {
        this.closes.push(code);
        this.readyState = 3;
      }
    };
    global.WebSocket.OPEN = 1;
    global.monadicSocketBase = () => 'ws://localhost/';
    global.updateAIUserButtonState = () => {};
    Object.assign(global, require(JS + 'dom-helpers'));
    delete window.electronAPI;
    delete window._wsUnreadableCloses;
    jest.spyOn(console, 'error').mockImplementation(() => {});
  });

  afterEach(() => {
    jest.clearAllTimers();
    jest.useRealTimers();
    console.error.mockRestore();
    delete window.BackgroundReply;
    delete global.WebSocket;
  });

  test('draws the chat given anew before it settles what the page kept of a removed text', () => {
    const order = [];
    window.CardDeletion = { reloaded: () => { order.push('asked'); return (list) => order.push(list); } };
    const socket = load();
    window.WsMessageRenderer = { handlePastMessages: () => order.push('drawn') };
    try {
      socket.onmessage({ data: '{"type":"past_messages","content":[{"mid":"a"}]}' });
      expect(order).toEqual(['asked', 'drawn', [{ mid: 'a' }]]);
    } finally {
      delete window.CardDeletion;
      delete window.WsMessageRenderer;
    }
  });

  test('closes the connection it came on, once, and keeps nothing of the message in the console', () => {
    const socket = load();
    socket.onmessage({ data: '{"type":"info","content":"not secret"}' });
    expect(socket.closes).toEqual([]);
    socket.onmessage({ data: '{"ty%pe": SECRET_TEXT' });
    expect(socket.closes).toEqual([4000]);
    // Further messages on the closed connection close nothing again.
    socket.onmessage({ data: '{"broken' });
    expect(socket.closes).toEqual([4000]);
    const logged = console.error.mock.calls.flat().map(String).join(' ');
    expect(logged).not.toContain('SECRET_TEXT');
  });

  test('closes connections for it only a few times in the life of the page', () => {
    const socket = load();
    const closed = [];
    for (let i = 0; i < 5; i += 1) {
      socket.readyState = 1;
      socket.closes = [];
      socket.onmessage({ data: '{' });
      closed.push(socket.closes.length);
    }
    expect(closed).toEqual([1, 1, 1, 0, 0]);
  });
});

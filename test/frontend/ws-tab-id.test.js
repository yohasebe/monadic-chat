/**
 * @jest-environment jsdom
 */
// A page that finds the ID of a tab it was not handed on: what it goes on
// with while it is not known whose the ID is, and after. The browser's side
// (a copied tab, a page the browser ended) is in reload-browser.test.js.
describe('the ID of a tab', () => {
  const FOUND = 'tab-found';
  let on, answers;

  // Loads the page's module; answers[name](lock or an error) settles a request.
  const load = () => {
    on = {};
    answers = {};
    jest.spyOn(window, 'addEventListener').mockImplementation((name, handler) => { on[name] = handler; });
    Object.defineProperty(navigator, 'locks', {
      configurable: true,
      value: {
        request: (name, options, callback) => new Promise((resolve, reject) => {
          answers[name] = (lock) => (lock instanceof Error ? reject(lock) : resolve((callback || options)(lock)));
        })
      }
    });
    jest.isolateModules(() => require('../../docker/services/ruby/public/js/monadic/ws-tab-id'));
    return window.getMonadicTabId();
  };
  const settled = () => new Promise((resolve) => setTimeout(resolve, 0));
  const kept = (key) => sessionStorage.getItem(key);

  beforeEach(() => {
    sessionStorage.clear();
    sessionStorage.setItem('monadicTabId', FOUND);
    sessionStorage.setItem('monadicState', '{"of":"found"}');
  });

  afterEach(() => {
    jest.restoreAllMocks();
    delete navigator.locks;
  });

  it('is kept by the next page of the tab, handed on', () => {
    sessionStorage.setItem('monadicTabHandedOn', FOUND);
    expect(load()).toBe(FOUND);
    expect(kept('monadicState')).toBe('{"of":"found"}');
  });

  it('is left to the next page when this one goes before it is known', () => {
    expect(load()).not.toBe(FOUND);
    expect(kept('monadicState')).toBeNull();
    on.pagehide();
    expect([kept('monadicTabId'), kept('monadicState'), kept('monadicTabHandedOn')]).toEqual([FOUND, '{"of":"found"}', null]);
  });

  it('is not taken by this page when it is shown again', () => {
    const own = load();
    on.pagehide();
    on.pageshow({ persisted: true });
    expect(window.getMonadicTabId()).toBe(own);
    expect(kept('monadicState')).toBeNull();
  });

  it.each([['another page has it', null], ['it cannot be asked', new Error('refused')]])('is given up for good when %s', async (_, answer) => {
    const own = load();
    answers[`monadic-tab:${FOUND}`](answer);
    await settled();
    sessionStorage.setItem('monadicState', '{"of":"own"}');
    on.pagehide();
    expect([kept('monadicTabId'), kept('monadicState'), kept('monadicTabHandedOn')]).toEqual([own, '{"of":"own"}', own]);
  });
});

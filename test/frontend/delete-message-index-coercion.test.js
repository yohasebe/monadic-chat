/**
 * @jest-environment jsdom
 */

// Acknowledgements name cards even if another message has since arrived.
describe('removing acknowledged messages by id', () => {
  let sent;
  beforeEach(() => {
    document.body.innerHTML = '<div id="discourse"><div class="card" id="prompt"></div></div>';
    global.$id = (id) => document.getElementById(id);
    global.messages = [{ mid: 'earlier' }, { mid: 'prompt' }];
    global.setAlert = jest.fn();
    global.getTranslation = (_, fallback) => fallback;
    window.safeWsSend = (payload) => { sent = payload; return { sent: true }; };
    jest.isolateModules(() => { require('../../docker/services/ruby/public/js/monadic/cards.js'); });
  });

  afterEach(() => window.CardDeletion.cancel());

  test('moves the prompt only after its own result and keeps newer cards', () => {
    const moved = jest.fn();
    window.CardDeletion.open('prompt', moved);
    const request = sent.request;
    window.CardDeletion.receive({ request, mid: 'prompt', type: 'delete_plan', plan: 'p', ok: true,
      options: [{ action: 'delete', scope: 'message', prompt: 'prompt', from: 'prompt', count: 1 }] });
    expect(sent.message).toBe('DELETE_APPLY');
    messages.push({ mid: 'new' });
    const result = { type: 'delete_result', ok: true, mid: 'prompt', mids: ['prompt'] };
    window.CardDeletion.receive({ ...result, request });
    expect(moved).not.toHaveBeenCalled();
    window.CardDeletion.receive({ ...result, request: sent.request });
    expect(moved).toHaveBeenCalledTimes(1);
    expect(messages.map((m) => m.mid)).toEqual(['earlier', 'new']);
    expect($id('prompt')).toBeNull();
  });

  test('never expands a single-card action to a whole range', () => {
    const moved = jest.fn();
    window.CardDeletion.open('prompt', moved);
    window.CardDeletion.receive({ request: sent.request, mid: 'prompt', type: 'delete_plan', ok: true,
      options: [{ action: 'delete', scope: 'below', from: 'prompt', count: 2 }] });
    expect(sent.message).toBe('DELETE_PLAN');
    expect(moved).not.toHaveBeenCalled();
    expect($id('prompt')).not.toBeNull();
  });
});

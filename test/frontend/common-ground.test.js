/**
 * @jest-environment jsdom
 */
// What the chat agreed on, on the page: the lines under the replies, the
// list in the information pane, and the buttons of both.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('What the chat agreed on', () => {
  let sent;
  let sending;
  const wish = { id: 'i1', slot: 'item', text: 'Answer in <b>English</b>.', status: 'active', mid: 'u1', usable: true };
  const view = (more) => ({ version: 'v1', entries: [], proposals: [], made: [], ...more });
  const show = (more) => window.CommonGround.show(more && view(more));
  const bar = () => document.querySelector('#a1 .common-ground-bar');
  const list = () => document.getElementById('common-ground-list');
  const labels = (within) => Array.from(within.querySelectorAll('button')).map((b) => b.textContent);
  const press = (within, label) => Array.from(within.querySelectorAll('button')).find((b) => b.textContent === label).click();
  const pressed = () => sent.map(({ op, target, version }) => [op, target, version]);

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = `
      <div id="u1" class="card" data-turn="1"><div class="card-body">said</div></div>
      <div id="a1" class="card" data-turn="1"><div class="card-body">reply</div></div>
      <textarea id="own-instructions"></textarea>
      <div id="common-ground-panel" style="display:none"><div id="common-ground-list"></div></div>`;
    sent = [];
    sending = { sent: true };
    window.safeWsSend = (payload) => { sent.push(payload); return sending; };
    window.CardNotice = { show: jest.fn() };
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/common-ground.js'));
  });

  test('shows what was kept under the reply, as text, and takes it back', () => {
    show({ entries: [wish], made: [{ cid: 'c1', text: wish.text, was: 'Answer in French.', slot: 'item', mid: 'a1' }] });
    expect(bar().querySelector('b')).toBeNull();
    expect(bar().querySelector('.common-ground-words').textContent).toBe(wish.text);
    expect(bar().querySelector('del').textContent).toBe('Answer in French.');
    press(bar(), 'Undo');
    expect(pressed()).toEqual([['undo', 'c1', 'v1']]);
  });

  test('asks by what would happen: keep, replace, or stop', () => {
    const ask = (proposal) => { show({ proposals: [{ cid: 'p1', slot: 'item', mid: 'a1', acceptable: true, ...proposal }] }); return labels(bar()); };
    expect(ask({ text: 'Be brief.' })).toEqual(['Keep', 'Do not keep this']);
    expect(ask({ text: 'Be brief.', was: 'Be long.' })).toEqual(['Replace', 'Leave as it is']);
    expect(ask({ was: 'Be long.' })).toEqual(['Remove', 'Leave as it is']);
    expect(ask({ text: 'Be brief.', was: 'Be long.', stopped: true })).toEqual(['Keep', 'Do not keep this']);
    expect(bar().textContent).toContain('No longer:');
    expect(ask({ text: 'Be brief.', was: 'Be long.', stopped: true, undoable: true })).toEqual(['Undo', 'Keep', 'Do not keep this']);
    press(bar(), 'Keep');
    show({ proposals: [{ cid: 'p1', slot: 'item', mid: 'a1', acceptable: true, text: 'Be brief.' }] });
    press(bar(), 'Do not keep this');
    expect(pressed()).toEqual([['accept', 'p1', 'v1'], ['decline', 'p1', 'v1']]);
  });

  test('does not let a wish be kept that does not fit, and says why', () => {
    show({ proposals: [{ cid: 'p1', slot: 'item', mid: 'a1', acceptable: false, text: 'Be brief.' }] });
    press(bar(), 'Keep');
    expect(sent).toEqual([]);
    expect(bar().textContent).toContain('No more can be kept');
  });

  test('takes one button at a time, until the server has answered', () => {
    show({ entries: [wish], made: [{ cid: 'c1', text: wish.text, slot: 'item', mid: 'a1' }] });
    press(bar(), 'Undo');
    press(bar(), 'Undo');
    expect(sent).toHaveLength(1);
    window.CommonGround.result({ request: 'another', ok: true });
    expect(bar().querySelector('button').disabled).toBe(true);
    window.CommonGround.result({ request: sent[0].request, ok: false, reason: 'busy' });
    expect(bar().querySelector('button').disabled).toBe(false);
    expect(window.CardNotice.show).toHaveBeenCalledWith('Wait until the AI has replied.');
    press(bar(), 'Undo');
    window.CommonGround.result({ request: sent[1].request, ok: true, reason: 'unsaved' });
    expect(window.CardNotice.show).toHaveBeenLastCalledWith('It is changed here, but could not be saved in the history.');
    press(bar(), 'Undo');
    window.CommonGround.result({ request: sent[2].request, ok: false, reason: 'elsewhere' });
    expect(window.CardNotice.show.mock.lastCall[0]).toContain('another window');
    sending = { sent: false };
    press(bar(), 'Undo');
    expect(bar().querySelector('button').disabled).toBe(false);
  });

  test('lists what is in use by kind, and what waits with why and what can be done', () => {
    document.getElementById('own-instructions').value = 'Use plain words.';
    show({ entries: [{ ...wish, id: 'p', slot: 'purpose', text: 'Plan a trip.' }, wish,
      { ...wish, id: 'e', status: 'edited' }, { ...wish, id: 'f', status: 'file' },
      { id: 'g', slot: 'item', status: 'edited', mid: 'gone', usable: false }] });
    expect(document.getElementById('common-ground-panel').style.display).toBe('');
    expect(Array.from(list().querySelectorAll('h6')).map((h) => h.textContent))
      .toEqual(['Purpose', 'Standing wishes', 'Keep using these?', 'Additional system prompt (your own)']);
    expect(labels(list())).toEqual(['T1', 'T1', 'Use', 'Remove', 'T1', 'Use', 'Remove', 'T1', 'Remove']);
    expect(list().querySelector('b')).toBeNull();
    press(list(), 'Use');
    expect(pressed()).toEqual([['confirm', 'e', 'v1']]);
  });

  test('says of an entry in use that the AI is not given it now', () => {
    show({ entries: [{ ...wish, left_out: true }] });
    expect(list().querySelector('.common-ground-item').textContent).toContain('Not given to the AI now');
    expect(labels(list())).toEqual(['T1']);
  });

  test('says that there is nothing yet, and is not there in an app that keeps nothing', () => {
    show({});
    expect(list().textContent).toContain('Nothing yet.');
    show({ made: [{ cid: 'c1', text: 'x', slot: 'item', mid: 'a1' }] });
    show(null);
    expect(document.getElementById('common-ground-panel').style.display).toBe('none');
    expect([list().textContent, bar()]).toEqual(['', null]);
  });
});

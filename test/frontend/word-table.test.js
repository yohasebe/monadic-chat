/**
 * @jest-environment jsdom
 */
// The panel where the user decides what a chat hides.
describe('word table', () => {
  let wt;
  let sent;
  let dialogAnswer;
  let dialogOpened;

  const table = (over) => Object.assign({ chat: 'c1', marked: false, active: [], kept: [] }, over);
  const lastSent = () => sent[sent.length - 1];

  beforeEach(() => {
    jest.resetModules();
    sent = [];
    document.body.innerHTML = `
      <button id="anonymize"></button><button id="word-table-status" style="display:none"></button>
      <div id="word-table-panel" style="display:none">
        <button id="word-table-close"></button>
        <button id="word-table-help"></button><p id="word-table-how" style="display:none"></p>
        <div><div id="word-table-preview"></div><div id="word-table-add" style="display:none"></div></div>
        <div id="word-table-list"></div><div id="word-table-kept"></div>
        <div id="word-table-error" style="display:none"></div>
        <button id="word-table-apply"></button>
      </div>
      <textarea id="message"></textarea><button id="voice"></button><button id="image-file"></button>
      <input type="checkbox" id="check-auto-speech">
      <dialog id="anonymizeConfirmation"><button id="anonymizeConfirmed"></button></dialog>
      <div id="discourse"></div>`;
    document.body.className = '';
    global.$id = (id) => document.getElementById(id);
    global.$on = (el, event, fn) => { if (el) el.addEventListener(event, fn); };
    global.$dispatch = (el, name) => { if (el) el.dispatchEvent(new Event(name, { bubbles: true })); };
    // The dialog asked before the first word is hidden: answered as
    // dialogAnswer says ('confirm', 'cancel', or null to leave it open).
    dialogAnswer = 'confirm';
    dialogOpened = 0;
    window.MonadicDialog = {
      of: (el) => {
        const hidden = () => el.dispatchEvent(new CustomEvent('mdialog:hidden'));
        return {
          open: () => {
            dialogOpened += 1;
            if (dialogAnswer === 'confirm') document.getElementById('anonymizeConfirmed').click();
            else if (dialogAnswer === 'cancel') hidden();
          },
          close: () => { hidden(); return Promise.resolve(true); }
        };
      }
    };
    global.setAlert = jest.fn();
    // jsdom does not lay out text: a selection has no position of its own.
    if (!Range.prototype.getBoundingClientRect) {
      Range.prototype.getBoundingClientRect = () => ({ top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 });
    }
    window.safeWsSend = (payload) => { sent.push(payload); return { sent: true }; };
    wt = require('../../docker/services/ruby/public/js/monadic/word-table.js');
    wt.handleTable(table());
  });

  const found = (candidates) => {
    document.getElementById('anonymize').click();
    wt.handleFound({ request: lastSent().request, chat: 'c1', candidates });
  };

  const selectInPreview = (word) => {
    const preview = document.getElementById('word-table-preview');
    const node = Array.from(preview.childNodes).find((n) => n.nodeType === 3 && n.nodeValue.includes(word));
    const start = node.nodeValue.indexOf(word);
    const range = document.createRange();
    range.setStart(node, start);
    range.setEnd(node, start + word.length);
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
  };

  describe('adding a word that was not found', () => {
    it('offers the types beside the selected words, and takes the one chosen', () => {
      document.getElementById('message').value = 'Write to Acme Corp today';
      document.getElementById('anonymize').click();
      selectInPreview('Acme Corp');
      wt.offerSelection();

      const menu = document.getElementById('word-table-add');
      expect(menu.style.display).toBe('');
      const buttons = menu.querySelectorAll('button');
      expect(buttons.length).toBe(7);
      Array.from(buttons).find((b) => b.textContent === 'organization' || /organi/i.test(b.textContent)).click();

      expect(wt._state.drafts).toContainEqual({ word: 'Acme Corp', type: 'ORGANIZATION' });
      expect(menu.style.display).toBe('none');
      expect(document.querySelector('#word-table-preview mark').textContent).toContain('Acme Corp');
    });

    it('says why words cannot be hidden instead of offering the types', () => {
      document.getElementById('message').value = 'Line one\nline two';
      document.getElementById('anonymize').click();
      selectInPreview('one\nline');
      wt.offerSelection();

      const menu = document.getElementById('word-table-add');
      expect(menu.querySelectorAll('button').length).toBe(0);
      expect(menu.textContent).not.toBe('');
      expect(wt._state.drafts).toEqual([]);
    });

    it('offers nothing when nothing is selected', () => {
      document.getElementById('message').value = 'Hi';
      document.getElementById('anonymize').click();
      window.getSelection().removeAllRanges();
      wt.offerSelection();
      expect(document.getElementById('word-table-add').style.display).toBe('none');
    });
  });

  describe('the hidden words in the conversation', () => {
    const conversation = (html) => {
      document.getElementById('discourse').innerHTML = `<div class="card"><div class="card-text">${html}</div></div>`;
    };
    const ada = { word: 'Ada', type: 'PERSON', placeholder: '<<PERSON_1>>' };

    it('marks each with what the chat sent in its place, leaving code as it is', () => {
      conversation('Hi Ada, see <code>Ada</code>.');
      wt.handleTable(table({ marked: true, active: [ada] }));

      const shown = document.querySelectorAll('#discourse .word-table-shown');
      expect(shown.length).toBe(1);
      expect(shown[0].textContent).toBe('Ada');
      expect(shown[0].title).toContain('<<PERSON_1>>');
      expect(document.querySelector('#discourse code').textContent).toBe('Ada');
    });

    it('takes the marks off when the word is no longer hidden, leaving the text as it was', () => {
      conversation('Hi Ada.');
      wt.handleTable(table({ marked: true, active: [ada] }));
      wt.handleTable(table({ marked: true, active: [] }));

      expect(document.querySelectorAll('#discourse .word-table-shown').length).toBe(0);
      expect(document.querySelector('#discourse .card-text').innerHTML).toBe('Hi Ada.');
    });

    it('marks a word in a reply shown later', async () => {
      jest.useFakeTimers();
      wt.handleTable(table({ marked: true, active: [ada] }));
      conversation('Ada wrote back.');
      await Promise.resolve();
      jest.advanceTimersByTime(200);
      jest.useRealTimers();
      expect(document.querySelectorAll('#discourse .word-table-shown').length).toBe(1);
    });
  });

  describe('placeholders in text drawn from a file of the chat', () => {
    const ada = { word: 'Ada', type: 'PERSON', placeholder: '<<PERSON_1>>' };
    const drawn = (html) => {
      const box = document.createElement('div');
      box.className = 'workbench-markdown';
      box.innerHTML = html;
      document.body.appendChild(box);
      return box;
    };

    afterEach(() => document.querySelectorAll('.workbench-markdown').forEach((box) => box.remove()));

    it('shows each as its word, with how the file holds it, leaving code and unknown ones as they are', () => {
      wt.handleTable(table({ marked: true, active: [ada] }));
      const box = drawn('<p>&lt;&lt;PERSON_1&gt;&gt; met &lt;&lt;PERSON_2&gt;&gt;.</p><pre><code>&lt;&lt;PERSON_1&gt;&gt;</code></pre>');

      wt.showWordsIn(box);

      const shown = box.querySelectorAll('.word-table-shown');
      expect(shown.length).toBe(1);
      expect(shown[0].textContent).toBe('Ada');
      expect(shown[0].title).toContain('<<PERSON_1>>');
      expect(box.querySelector('p').textContent).toBe('Ada met <<PERSON_2>>.');
      expect(box.querySelector('code').textContent).toBe('<<PERSON_1>>');
    });

    it('shows what the work screen has drawn again when the table changes', () => {
      const box = drawn('<p>&lt;&lt;PERSON_1&gt;&gt; called.</p>');
      wt.handleTable(table({ marked: true, active: [] }));
      expect(box.textContent).toBe('<<PERSON_1>> called.');

      wt.handleTable(table({ marked: true, active: [ada] }));
      expect(box.textContent).toBe('Ada called.');

      wt.handleTable(table({ marked: true, active: [] }));
      expect(box.textContent).toBe('<<PERSON_1>> called.');
      expect(box.querySelectorAll('.word-table-shown').length).toBe(0);
    });

    it('changes nothing in a chat that hides no word', () => {
      wt.handleTable(table({ marked: false, active: [] }));
      const box = drawn('<p>&lt;&lt;PERSON_1&gt;&gt;</p>');

      wt.showWordsIn(box);

      expect(box.innerHTML).toBe('<p>&lt;&lt;PERSON_1&gt;&gt;</p>');
    });
  });

  it('splits a text by the words, taking the longest where several start together', () => {
    expect(wt.splitByWords('Ada Lovelace and Ada.', ['Ada', 'Ada Lovelace'])).toEqual([
      { text: 'Ada Lovelace', word: 'Ada Lovelace' }, { text: ' and ' }, { text: 'Ada', word: 'Ada' }, { text: '.' }
    ]);
  });

  it('matches words literally', () => {
    expect(wt.splitByWords('a.c abc', ['a.c'])).toEqual([{ text: 'a.c', word: 'a.c' }, { text: ' abc' }]);
  });

  it('asks the server about the message and shows what it found, hidden in the text', () => {
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);

    expect(sent[0]).toMatchObject({ message: 'WORDS_FIND', text: 'Hi Ada' });
    expect(document.getElementById('word-table-panel').style.display).toBe('');
    expect(document.querySelector('#word-table-preview mark').textContent).toContain('Ada');
  });

  it('does not show a word as text in markup', () => {
    document.getElementById('message').value = 'x <img src=q> y';
    found([{ word: '<img src=q>', type: 'PERSON' }]);

    expect(document.querySelector('#word-table-preview img')).toBeNull();
    expect(document.querySelector('#word-table-list img')).toBeNull();
  });

  it('ignores an answer to an older request', () => {
    document.getElementById('message').value = 'Hi Ada';
    document.getElementById('anonymize').click();
    const old = lastSent().request;
    document.getElementById('anonymize').click();
    wt.handleFound({ request: old, chat: 'c1', candidates: [{ word: 'Ada', type: 'PERSON' }] });

    expect(document.querySelector('#word-table-list .word-table-word')).toBeNull();
  });

  it('sends the words decided, those taken off as words to leave', () => {
    document.getElementById('message').value = 'Ada and Bob';
    found([{ word: 'Ada', type: 'PERSON' }, { word: 'Bob', type: 'PERSON' }]);
    document.querySelector('#word-table-list .word-table-off').click();

    document.getElementById('word-table-apply').click();

    expect(lastSent()).toMatchObject({ message: 'WORDS_CHANGE', chat: 'c1', hide: [{ word: 'Bob', type: 'PERSON' }], keep: ['Ada'] });
  });

  it('holds a message until what was decided is taken, and sends it then', () => {
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);
    const resend = jest.fn();

    expect(wt.holdSend(resend)).toBe(true);
    expect(resend).not.toHaveBeenCalled();
    wt.handleChanged({ request: lastSent().request, success: true });

    expect(resend).toHaveBeenCalledTimes(1);
    expect(wt.holdSend(resend)).toBe(false);
  });

  it('does not send the message when the words could not be taken', () => {
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);
    const resend = jest.fn();
    wt.holdSend(resend);

    wt.handleChanged({ request: lastSent().request, success: false, error: 'words_refused' });

    expect(resend).not.toHaveBeenCalled();
    expect(document.getElementById('word-table-error').style.display).toBe('');
    expect(wt.holdSend(resend)).toBe(true);
  });

  // What the Send button does: asks, and goes out when nothing holds it.
  const pressSend = () => {
    const out = jest.fn();
    const press = () => { if (!wt.holdSend(press)) out(); };
    press();
    return out;
  };
  const changes = () => sent.filter((m) => m.message === 'WORDS_CHANGE');
  const answer = (request, over) => wt.handleChanged(Object.assign({ request, success: true }, over));

  it('holds a message while names are being looked for, and does not send it by itself', () => {
    const message = document.getElementById('message');
    message.value = 'Hi Ada';
    document.getElementById('anonymize').click();
    const out = pressSend();

    expect(out).not.toHaveBeenCalled();
    expect(document.getElementById('word-table-error').textContent).toBe('stillFinding');

    wt.handleFound({ request: lastSent().request, chat: 'c1', candidates: [{ word: 'Ada', type: 'PERSON' }] });
    expect(out).not.toHaveBeenCalled();
    expect(document.querySelector('#word-table-list .word-table-word')).not.toBeNull();
  });

  it('holds a message after a search that failed, until the panel is closed', () => {
    document.getElementById('message').value = 'Hi Ada';
    document.getElementById('anonymize').click();
    wt.handleFound({ request: lastSent().request, chat: 'c1', error: 'privacy_container_starting' });

    expect(pressSend()).not.toHaveBeenCalled();
    expect(document.getElementById('word-table-error').textContent).toBe('closeToSend');

    document.getElementById('word-table-close').click();
    expect(pressSend()).toHaveBeenCalledTimes(1);
  });

  it('gives up a search when the panel is closed', () => {
    document.getElementById('message').value = 'Hi Ada';
    document.getElementById('anonymize').click();
    const request = lastSent().request;
    document.getElementById('word-table-close').click();

    wt.handleFound({ request, chat: 'c1', candidates: [{ word: 'Ada', type: 'PERSON' }] });

    expect(pressSend()).toHaveBeenCalledTimes(1);
  });

  it('takes words added while a change is on its way before the message goes', () => {
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);
    const out = pressSend();
    const first = lastSent().request;

    document.getElementById('message').value = 'Ada and Bob';
    document.getElementById('anonymize').click();
    wt.handleFound({ request: lastSent().request, chat: 'c1', candidates: [{ word: 'Bob', type: 'PERSON' }] });
    answer(first);

    expect(out).not.toHaveBeenCalled();
    const second = lastSent();
    expect(second).toMatchObject({ message: 'WORDS_CHANGE', hide: [{ word: 'Bob', type: 'PERSON' }] });
    answer(second.request);
    expect(out).toHaveBeenCalledTimes(1);
  });

  it('keeps a type changed while the word is on its way undecided', () => {
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);
    document.getElementById('word-table-apply').click();
    const request = lastSent().request;
    const select = document.querySelector('#word-table-list .word-table-type-select');
    select.value = 'LOCATION';
    select.dispatchEvent(new Event('change'));

    answer(request);

    expect(wt._state.drafts).toEqual([{ word: 'Ada', type: 'LOCATION' }]);
  });

  it('sends changes one at a time and keeps the held message through them', () => {
    wt.handleTable(table({ marked: true, active: [{ word: 'Ada', type: 'PERSON' }, { word: 'Bob', type: 'PERSON' }] }));
    document.getElementById('word-table-status').click();
    document.querySelector('#word-table-list .word-table-off').click();
    const out = pressSend();
    document.querySelector('#word-table-list .word-table-off').click();

    expect(changes()).toHaveLength(1);
    answer(changes()[0].request);
    expect(changes()).toHaveLength(2);
    expect(out).not.toHaveBeenCalled();
    answer(changes()[1].request);
    expect(out).toHaveBeenCalledTimes(1);
  });

  it('sends a message once however often Send is pressed while it waits', () => {
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);
    const resend = jest.fn();
    wt.holdSend(resend);
    wt.holdSend(resend);

    expect(changes()).toHaveLength(1);
    answer(lastSent().request);
    expect(resend).toHaveBeenCalledTimes(1);
  });

  it('shows why a message did not go when the panel was closed', () => {
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);
    document.getElementById('word-table-close').click();
    wt.holdSend(jest.fn());

    answer(lastSent().request, { success: false, error: 'words_refused' });

    expect(document.getElementById('word-table-panel').style.display).toBe('');
    expect(document.getElementById('word-table-error').style.display).toBe('');
  });

  it('does not wait for an answer when the connection is lost or the change cannot be sent', () => {
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);
    const resend = jest.fn();
    wt.holdSend(resend);
    wt.connectionLost();

    expect(wt._state.waiting).toBeNull();
    expect(resend).not.toHaveBeenCalled();
    expect(wt._state.drafts).toHaveLength(1);

    window.safeWsSend = () => ({ sent: false });
    wt.holdSend(resend);
    expect(wt._state.waiting).toBeNull();
    expect(resend).not.toHaveBeenCalled();
  });

  it('treats a search lost with the connection as a failed one', () => {
    document.getElementById('message').value = 'Hi Ada';
    document.getElementById('anonymize').click();
    wt.connectionLost();

    expect(pressSend()).not.toHaveBeenCalled();
    expect(document.getElementById('word-table-error').textContent).toBe('closeToSend');
  });

  it('treats a search that could not be asked for as a failed one, also after the table is shown again', () => {
    document.getElementById('message').value = 'Hi Ada';
    const send = window.safeWsSend;
    window.safeWsSend = () => ({ sent: false });
    document.getElementById('anonymize').click();
    window.safeWsSend = send;

    wt.handleTable(table());
    expect(pressSend()).not.toHaveBeenCalled();
    expect(document.getElementById('word-table-error').textContent).toBe('closeToSend');
  });

  it.each([
    ['running', undefined],
    ['failed', { error: 'words_find_failed' }]
  ])('does not give up a search that is %s when asked to hide the words', (_state, result) => {
    document.getElementById('message').value = 'Hi Ada';
    document.getElementById('anonymize').click();
    if (result) wt.handleFound(Object.assign({ request: lastSent().request, chat: 'c1' }, result));

    document.getElementById('word-table-apply').click();

    expect(document.getElementById('word-table-panel').style.display).toBe('');
    expect(pressSend()).not.toHaveBeenCalled();
  });

  it('keeps the panel open when words are taken after a search that failed', () => {
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);
    document.getElementById('anonymize').click();
    wt.handleFound({ request: lastSent().request, chat: 'c1', error: 'words_find_failed' });
    document.getElementById('word-table-apply').click();

    answer(lastSent().request);

    expect(document.getElementById('word-table-panel').style.display).toBe('');
    expect(pressSend()).not.toHaveBeenCalled();
  });

  it('keeps the panel open when words are taken while a search runs', () => {
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);
    document.getElementById('anonymize').click();
    document.getElementById('word-table-apply').click();

    answer(lastSent().request);

    expect(document.getElementById('word-table-panel').style.display).toBe('');
  });

  it('holds reading aloud until the words shown are decided, without deciding them', () => {
    expect(wt.holdSpeech()).toBe(false);
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);

    expect(wt.holdSpeech()).toBe(true);
    expect(changes()).toHaveLength(0);
    expect(document.getElementById('word-table-error').textContent).toBe('decideFirst');

    document.getElementById('word-table-apply').click();
    expect(wt.holdSpeech()).toBe(true);
    answer(lastSent().request);
    expect(wt.holdSpeech()).toBe(false);
  });

  it('holds reading aloud during a search', () => {
    document.getElementById('message').value = 'Hi Ada';
    document.getElementById('anonymize').click();

    expect(wt.holdSpeech()).toBe(true);
    expect(document.getElementById('word-table-error').textContent).toBe('stillFinding');
  });

  describe('the play button of a card', () => {
    const pressPlay = (held) => {
      const vm = require('vm');
      const fs = require('fs');
      const path = require('path');
      document.body.insertAdjacentHTML('beforeend', `
        <div class="card" id="card1"><div class="card-text">Hi</div><button class="func-play"></button></div>
        <div id="monadic-spinner" style="display:none"><span></span></div>`);
      const send = jest.fn();
      const stop = jest.fn();
      const context = {
        window: {
          WordTable: { holdSpeech: () => held },
          TtsProvider: { providerOf: () => 'openai' },
          safeWsSend: send
        },
        document, console,
        $id: (id) => document.getElementById(id),
        $show: (el) => { el.style.display = ''; },
        ttsStop: stop,
        cleanupCardTextListeners: jest.fn(), cleanupAllTooltips: jest.fn(),
        removeCode: (text) => text, removeMarkdown: (text) => text, removeEmojis: (text) => text,
        setTimeout: (fn) => fn()
      };
      const source = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/public/js/monadic/cards.js'), 'utf8');
      vm.runInNewContext(source, context);
      context.attachEventListeners(document.getElementById('card1'));
      document.querySelector('.func-play').click();
      return { send, stop };
    };

    it('starts nothing while it is held', () => {
      const { send, stop } = pressPlay(true);

      expect(send).not.toHaveBeenCalled();
      expect(stop).not.toHaveBeenCalled();
      expect(document.getElementById('monadic-spinner').style.display).toBe('none');
    });

    it('reads aloud when it is not held', () => {
      const { send } = pressPlay(false);

      expect(send).toHaveBeenCalledWith(expect.objectContaining({ message: 'PLAY_TTS' }));
      expect(document.getElementById('monadic-spinner').style.display).toBe('');
    });
  });

  it.each([
    ['AI User', 'public/js/monadic.js', 'aiUserButton', 'message: "AI_USER_QUERY"']
  ])('holds %s like a message', (_name, file, button, request) => {
    const source = require('fs').readFileSync(require('path').join(__dirname, '../../docker/services/ruby', file), 'utf8');
    const hold = source.indexOf('holdSend(() => { ' + button + '.click(); })');

    expect(hold).toBeGreaterThan(-1);
    expect(source.indexOf(request, hold)).toBeGreaterThan(hold);
  });

  it('holds nothing when nothing is undecided', () => {
    expect(wt.holdSend(jest.fn())).toBe(false);
  });

  it('drops what was undecided when the tab is in another chat', () => {
    document.getElementById('message').value = 'Hi Ada';
    found([{ word: 'Ada', type: 'PERSON' }]);

    wt.handleTable(table({ chat: 'c2' }));

    expect(wt.holdSend(jest.fn())).toBe(false);
    expect(document.getElementById('word-table-panel').style.display).toBe('none');
  });

  it('ignores what was found for another chat', () => {
    document.getElementById('message').value = 'Hi Ada';
    document.getElementById('anonymize').click();
    wt.handleFound({ request: lastSent().request, chat: 'c2', candidates: [{ word: 'Ada', type: 'PERSON' }] });

    expect(wt.holdSend(jest.fn())).toBe(false);
  });

  it('takes a hidden word off at once', () => {
    wt.handleTable(table({ marked: true, active: [{ word: 'Ada', type: 'PERSON' }] }));
    document.getElementById('word-table-status').click();
    document.querySelector('#word-table-list .word-table-off').click();

    expect(lastSent()).toMatchObject({ message: 'WORDS_CHANGE', keep: ['Ada'] });
  });

  it('shows how many words are hidden, and when the table is lost', () => {
    const status = document.getElementById('word-table-status');
    wt.handleTable(table({ marked: true, active: [{ word: 'Ada', type: 'PERSON' }] }));
    expect(status.style.display).toBe('');
    expect(status.textContent).toContain('1');

    wt.handleTable(table({ marked: true, unavailable: true }));
    expect(status.classList.contains('word-table-unavailable')).toBe(true);
  });

  it('shows the words a file of an earlier version hides', () => {
    wt.handleTable(table({ marked: true, active: [{ word: 'Ada', type: 'PERSON' }] }));

    wt.noticeOlderFile(1);

    expect(document.getElementById('word-table-panel').style.display).toBe('');
    expect(document.querySelector('#word-table-list .word-table-word')).not.toBeNull();
    expect(document.getElementById('word-table-error').textContent).toContain('1');
  });

  it('keeps the words of an imported file shown when the table comes again', () => {
    wt.handleTable(table({ chat: 'c2', marked: true, active: [{ word: 'Ada', type: 'PERSON' }] }));
    wt.noticeOlderFile(1);

    wt.handleTable(table({ chat: 'c2', marked: true, active: [{ word: 'Ada', type: 'PERSON' }] }));

    expect(document.getElementById('word-table-panel').style.display).toBe('');
  });

  it('says how to get a lost table back when the panel opens', () => {
    wt.handleTable(table({ marked: true, unavailable: true }));

    document.getElementById('word-table-status').click();

    const error = document.getElementById('word-table-error');
    expect(error.style.display).toBe('');
    expect(error.textContent).toBe('table_unavailable');
  });

  it('says once for a chat that voice is not hidden', () => {
    document.getElementById('voice').click();
    expect(global.setAlert).not.toHaveBeenCalled();

    wt.handleTable(table({ marked: true }));
    document.getElementById('voice').click();
    document.getElementById('voice').click();
    expect(global.setAlert).toHaveBeenCalledTimes(1);

    wt.handleTable(table({ chat: 'c2', marked: true }));
    document.getElementById('voice').click();
    expect(global.setAlert).toHaveBeenCalledTimes(2);
  });

  it('refuses a selection that cannot be a word', () => {
    expect(wt.selectionProblem('  ')).toBe('selectFirst');
    expect(wt.selectionProblem('a\nb')).toBe('oneLine');
    expect(wt.selectionProblem('a<<b')).toBe('cannotHide');
    expect(wt.selectionProblem('Ada')).toBeNull();
  });

  describe('a chat that hides words', () => {
    const draft = (word) => {
      wt._state.drafts.push({ word: word, type: 'PERSON' });
      document.getElementById('word-table-apply').click();
    };
    const changes = () => sent.filter((m) => m.message === 'WORDS_CHANGE');

    it('asks once before the first word is hidden, and sends it on confirm', () => {
      draft('Ada');

      expect(dialogOpened).toBe(1);
      expect(changes()).toHaveLength(1);
      expect(changes()[0].hide).toEqual([{ word: 'Ada', type: 'PERSON' }]);
    });

    it('sends nothing when the user cancels, and keeps the word to decide', () => {
      dialogAnswer = 'cancel';
      draft('Ada');

      expect(changes()).toHaveLength(0);
      expect(wt._state.drafts).toContainEqual({ word: 'Ada', type: 'PERSON' });
    });

    it('sends nothing without the dialog', () => {
      document.getElementById('anonymizeConfirmation').remove();
      draft('Ada');

      expect(changes()).toHaveLength(0);
    });

    it('does not ask again in a chat that hides words already', () => {
      wt.handleTable(table({ marked: true, tainted: true }));
      draft('Ada');

      expect(dialogOpened).toBe(0);
      expect(changes()).toHaveLength(1);
    });

    it('does not ask for words left as they are', () => {
      wt._state.leave.push('Ada');
      document.getElementById('word-table-apply').click();

      expect(dialogOpened).toBe(0);
      expect(changes()[0]).toMatchObject({ hide: [], keep: ['Ada'] });
    });

    it('closes the controls the chat no longer has, and turns auto speech off', () => {
      const autoSpeech = document.getElementById('check-auto-speech');
      autoSpeech.checked = true;
      const turnedOff = jest.fn();
      autoSpeech.addEventListener('change', turnedOff);
      window.LayoutController = { selectedPane: () => 'work', setPane: jest.fn() };

      wt.handleTable(table({ marked: true, tainted: true }));

      expect(document.body.classList.contains('chat-tainted')).toBe(true);
      expect(wt.isTainted()).toBe(true);
      expect(autoSpeech.checked).toBe(false);
      expect(turnedOff).toHaveBeenCalled();
      expect(window.LayoutController.setPane).toHaveBeenCalledWith('settings');
      expect(wt.holdSpeech()).toBe(true);
      delete window.LayoutController;
    });

    it('opens them again in the next chat', () => {
      wt.handleTable(table({ marked: true, tainted: true }));
      wt.handleTable(table({ chat: 'c2' }));

      expect(document.body.classList.contains('chat-tainted')).toBe(false);
      expect(wt.isTainted()).toBe(false);
    });

    it('hides speech, voice input, the work screen and the Library in the page', () => {
      const fs = require('fs');
      const path = require('path');
      const css = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/public/css/monadic.css'), 'utf8');
      ['#side-tab-work', '#side-tab-library', '#voice', '#auto-speech-form', '.func-play'].forEach((selector) => {
        expect(css).toContain('body.chat-tainted ' + selector);
      });
    });
  });

  describe('with an additional system prompt not yet sent', () => {
    afterEach(() => { delete window.OwnInstructions; });

    const instructions = (text, pending = true) => {
      window.OwnInstructions = { pending: () => pending, value: () => text };
    };

    it('searches it with the message, and shows it under its name with hidden words marked', () => {
      instructions('Call me Ada.');
      document.getElementById('message').value = 'Hi';
      found([{ word: 'Ada', type: 'PERSON' }]);
      expect(sent[0]).toMatchObject({ message: 'WORDS_FIND', text: 'Hi\n\nCall me Ada.' });
      const preview = document.getElementById('word-table-preview');
      expect(preview.querySelector('.word-table-preview-label').textContent).toBe('Additional system prompt');
      expect(preview.textContent).toContain('Call me ');
      expect(preview.querySelectorAll('mark.word-table-hidden').length).toBe(1);
    });

    it('searches it alone when the message is empty, and draws it again as it is typed', () => {
      instructions('Call me Ada.');
      document.getElementById('anonymize').click();
      expect(lastSent()).toMatchObject({ message: 'WORDS_FIND', text: 'Call me Ada.' });
      instructions('Call me Bo.');
      document.dispatchEvent(new CustomEvent('own-instructions-change'));
      expect(document.getElementById('word-table-preview').textContent).toContain('Call me Bo.');
    });

    it('leaves out one a message has gone with already', () => {
      instructions('Call me Ada.', false);
      document.getElementById('message').value = 'Hi';
      document.getElementById('anonymize').click();
      expect(lastSent()).toMatchObject({ message: 'WORDS_FIND', text: 'Hi' });
      expect(document.getElementById('word-table-preview').querySelector('.word-table-preview-label')).toBeNull();
    });
  });
});

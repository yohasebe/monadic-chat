/**
 * @jest-environment jsdom
 */
// Deleting a turn (the user's message and the reply) from the deletion
// dialog, and whether what the AI drew on whiteboards stays with it.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('deleting messages from the dialog', () => {
  let sent;

  function card(mid, turn) {
    const el = document.createElement('div');
    el.className = 'card mt-3';
    el.id = mid;
    el.setAttribute('data-turn', String(turn));
    el.innerHTML = `<span class="card-turn-badge" data-turn="${turn}">T${turn}</span><div class="card-body">${mid}</div>`;
    return el;
  }

  beforeEach(() => {
    document.body.innerHTML = '<div id="discourse"></div>';
    const discourse = document.getElementById('discourse');
    [['u1', 1], ['a1', 1], ['u2', 2], ['a2', 2], ['u3', 3], ['a3', 3]].forEach(([mid, turn]) => discourse.appendChild(card(mid, turn)));
    const erb = require('fs').readFileSync(js('../../views/index.erb'), 'utf8');
    const notice = erb.match(/<div id="card-notice"[\s\S]*?<\/div>/)[0];
    document.body.insertAdjacentHTML('beforeend', notice);
    const start = erb.indexOf('<dialog class="mdialog" id="deleteConfirmation"');
    document.body.insertAdjacentHTML('beforeend', erb.slice(start, erb.indexOf('</dialog>', start) + 9));
    sent = [];
    global.$dispatch = (el, name) => el.dispatchEvent(new Event(name, { bubbles: true }));
    global.$toggle = (el, show) => { el.hidden = !show; };
    global.getTranslation = (_, fallback) => fallback;
    global.setAlert = jest.fn();
    window.StatusBar = { addToError: jest.fn(() => false) };
    window.MonadicDialog = { of: (el) => ({ open: () => { el.open = true; }, close: () => { el.open = false; } }) };
    global.$id = (id) => document.getElementById(id);
    global.messages = ['u1', 'a1', 'u2', 'a2', 'u3', 'a3'].map((mid) => ({ mid: mid, text: 'text ' + mid, role: mid[0] === 'u' ? 'user' : 'assistant' }));
    global.mids = new Set(global.messages.map((m) => m.mid));
    window.safeWsSend = (payload) => { sent.push(payload); return { sent: true }; };
    global.cleanupAllTooltips = () => {};
    jest.isolateModules(() => { require(js('monadic/cards.js')); });
    window.detachEventListeners = () => {};
    global.detachEventListeners = () => {};
  });

  function reply(data) {
    const { request, mid, message } = sent[sent.length - 1];
    window.CardDeletion.receive({ request, mid, type: message === 'DELETE_PLAN' ? 'delete_plan' : 'delete_result', ok: true, ...data });
  }

  const turn = { scope: 'turn', count: 2, from: 'u2', drawn: true, installed: false };
  const below = { scope: 'below', count: 4, from: 'u2', drawn: false, installed: true };
  afterEach(() => {
    window.CardDeletion.cancel();
    jest.useRealTimers();
  });

  test('gives the work screen the numbers of the remaining messages', () => {
    const updateTurnNumber = jest.fn();
    window.Workbench = { updateTurnNumber };
    try {
      window.CardDeletion.open('a2');
      reply({ options: [turn], plan: 'p' });
      $id('deleteConfirmButton').click();
      const numbers = { u1: 1, a1: 1, u3: 2, a3: 2 };
      reply({ mids: ['u2', 'a2'], turn_numbers: numbers });
      expect(updateTurnNumber).toHaveBeenCalledWith(numbers);
    } finally {
      delete window.Workbench;
    }
  });

  test('waits for the plan and a single acknowledgement before removing a turn', () => {
    window.CardDeletion.open('a2');
    expect($id('deleteConfirmation').open).toBe(false);
    reply({ options: [turn, below], plan: 'p' });
    expect($id('deleteConfirmation').open).toBe(true);
    expect($id('deleteScopeMessage').disabled).toBe(true);
    expect($id('deleteRemains').hidden).toBe(true);
    $id('deleteScopeBelow').click();
    expect($id('deleteRemains').hidden).toBe(false);
    expect($id('deleteDrawnChoice').hidden).toBe(true);
    $id('deleteScopeTurn').click();
    $id('deleteTakeBackDrawn').checked = false;
    $id('deleteConfirmButton').click();
    $id('deleteConfirmButton').click();
    expect(sent).toHaveLength(2);
    expect(sent[1]).toMatchObject({ message: 'DELETE_APPLY', scope: 'turn', mid: 'a2', plan: 'p', keep_drawn: true });
    expect($id('a2')).not.toBeNull();
    reply({ mids: ['u2', 'a2'], turn_numbers: { u1: 1, a1: 1, u3: 2, a3: 2 } });
    expect(messages.map((m) => m.mid)).toEqual(['u1', 'a1', 'u3', 'a3']);
    expect($id('a2')).toBeNull();
    expect(document.querySelector('#u3 .card-turn-badge').textContent).toBe('T2');
  });

  test('applies the server numbers after a single deletion even if another card shared the turn', () => {
    window.CardDeletion.open('u2', () => {});
    reply({ options: [{ scope: 'message', prompt: 'u2' }], plan: 'p' });
    reply({ mids: ['u2'], turn_numbers: { u1: 1, a1: 1, a2: 1, u3: 2, a3: 2 } });
    const badge = $id('a2').querySelector('.card-turn-badge');
    expect([$id('a2').dataset.turn, badge.dataset.turn, badge.title, badge.textContent]).toEqual(['1', '1', 'Turn 1', 'T1']);
    expect($id('u3').dataset.turn).toBe('2');
  });

  test('shows the text of a card as text, never as markup', () => {
    $id('u2').querySelector('.card-body').textContent = '<img src="x"> hello';
    window.CardDeletion.open('a2');
    reply({ options: [below], plan: 'p' });
    expect($id('messageToDelete').textContent).toBe('<img src="x"> hello');
    expect($id('messageToDelete').children).toHaveLength(0);
  });

  test('shows the first card and asks again when the range changed', () => {
    window.CardDeletion.open('a2');
    reply({ options: [below], plan: 'p', restricted: true });
    expect($id('messageToDelete').textContent).toBe('u2');
    expect($id('deleteRestricted').hidden).toBe(false);
    expect($id('deleteScopeBelow').checked).toBe(true);
    $id('deleteConfirmButton').click();
    reply({ ok: false, reason: 'changed' });
    expect(sent[2].message).toBe('DELETE_PLAN');
    reply({ options: [below], plan: 'new' });
    expect($id('deleteConfirmation').open).toBe(true);
    expect(messages).toHaveLength(6);
    $id('deleteConfirmButton').click();
    reply({ ok: false, reason: 'busy' });
    expect(setAlert).toHaveBeenCalled();
    expect(messages).toHaveLength(6);
  });

  test('ignores a delayed plan after switching conversations or disconnecting', () => {
    window.CardDeletion.open('a2');
    window.CardDeletion.cancel();
    reply({ options: [below], plan: 'p' });
    expect($id('deleteConfirmation').open).toBe(false);
    window.CardDeletion.open('a2');
    window.CardDeletion.cancel(true);
    expect(setAlert).toHaveBeenCalled();
  });

  test('removes the following reply with its prompt and leaves earlier turns alone', () => {
    window.CardDeletion.open('u2');
    reply({ options: [below], plan: 'p' });
    $id('deleteConfirmButton').click();
    reply({ mids: ['u2', 'a2', 'u3', 'a3'] });
    expect(messages.map((m) => m.mid)).toEqual(['u1', 'a1']);
    expect([...document.querySelectorAll('#discourse .card')].map((el) => el.id)).toEqual(['u1', 'a1']);
  });

  test('removes just the last message and keeps the list on a missing id', () => {
    window.CardDeletion.open('missing');
    reply({ ok: false, reason: 'changed' });
    expect(messages).toHaveLength(6);
    window.CardDeletion.open('a3');
    reply({ options: [{ scope: 'message', count: 1, from: 'a3' }], plan: 'p' });
    $id('deleteConfirmButton').click();
    reply({ mids: ['a3'] });
    expect(messages.map((m) => m.mid)).toEqual(['u1', 'a1', 'u2', 'a2', 'u3']);
    expect($id('u3')).not.toBeNull();
    expect($id('a3')).toBeNull();
  });

  describe('putting the first message back into the input', () => {
    const tail = { scope: 'below', count: 4, from: 'u2', own: ['u2', 'u3'], prompt: 'u2' };
    const input = (value) => {
      document.body.insertAdjacentHTML('beforeend', '<textarea id="message"></textarea>');
      $id('message').value = value;
    };
    const ask = (option) => {
      window.CardDeletion.open('a2');
      reply({ options: [option], plan: 'p' });
    };

    test('lists every message of the user in the range and returns only the first', () => {
      input('');
      ask(tail);
      expect([...$id('deleteOwn').children].map((li) => li.textContent)).toEqual(['T2text u2', 'T3text u3']);
      expect($id('deleteOwn').querySelector('.delete-own-text').title).toBe('text u2');
      expect($id('deleteOwnChoice').hidden).toBe(false);
      expect($id('deletePutBack').checked).toBe(true);
      $id('deleteConfirmButton').click();
      expect($id('message').value).toBe('');
      reply({ mids: ['u2', 'a2', 'u3', 'a3'] });
      expect($id('message').value).toBe('text u2');
    });

    test('starts off beside a draft and never loses it, even one written meanwhile', () => {
      input('draft');
      ask(tail);
      expect($id('deletePutBack').checked).toBe(false);
      expect($id('deletePutBackAfter').hidden).toBe(false);
      $id('deletePutBack').checked = true;
      $id('deleteConfirmButton').click();
      $id('message').value = 'draft and more';
      reply({ mids: ['u2', 'a2', 'u3', 'a3'] });
      expect($id('message').value).toBe('draft and more\n\ntext u2');
    });

    test.each([['unticked', tail, false], ['a range that gives nothing back', { ...tail, prompt: undefined }, true]])('leaves the input alone: %s', (_, option, ticked) => {
      input('');
      ask({ ...option, own: ['u2'] });
      expect($id('deleteOwnChoice').hidden).toBe(true);
      expect($id('deletePutBackChoice').hidden).toBe(!option.prompt);
      $id('deletePutBack').checked = ticked;
      $id('deleteConfirmButton').click();
      reply({ mids: ['u2', 'a2', 'u3', 'a3'] });
      expect($id('message').value).toBe('');
    });

    test('keeps the end of a draft as it is', () => {
      input('  draft \n');
      ask(tail);
      $id('deletePutBack').checked = true;
      $id('deleteConfirmButton').click();
      reply({ mids: ['u2'] });
      expect($id('message').value).toBe('  draft \n\n\ntext u2');
    });

    test('leaves a draft for another role alone and shows the message to copy', () => {
      input('');
      document.body.insertAdjacentHTML('beforeend', '<select id="select-role"><option value="user"></option><option value="sample-system"></option></select>');
      ask(tail);
      $id('deleteConfirmButton').click();
      $id('select-role').value = 'sample-system';
      $id('message').value = 'an instruction';
      reply({ mids: ['u2'] });
      expect($id('message').value).toBe('an instruction');
      expect($id('select-role').value).toBe('sample-system');
      expect($id('card-notice').textContent).toContain('text u2');
      ask({ ...tail, prompt: 'u3' });
      expect($id('deletePutBackChoice').hidden).toBe(true);
    });

    test('gives the words back when the connection is lost before the answer', () => {
      input('');
      ask(tail);
      $id('deleteConfirmButton').click();
      window.CardDeletion.cancel(true);
      expect($id('message').value).toBe('text u2');
      window.CardDeletion.cancel(true);
      expect($id('message').value).toBe('text u2');
    });

    test('gives nothing back when the chat is left, or the plan was never applied', () => {
      input('');
      ask(tail);
      $id('deleteConfirmButton').click();
      window.CardDeletion.cancel();
      window.CardDeletion.open('a2');
      window.CardDeletion.cancel(true);
      expect($id('message').value).toBe('');
    });

    test('shows the words as text, never as markup', () => {
      input('');
      messages[2].text = '<img src=x onerror="window.ran = true"> hello';
      ask(tail);
      expect($id('deleteOwn').querySelector('img')).toBeNull();
      expect($id('deleteOwn').textContent).toContain('<img src=x');
    });

    test('says that images stay behind, and copies a whole message', async () => {
      input('');
      messages[2].images = [{ title: 'a.png', data: 'data:' }];
      window.Workbench = { putDataFiles: jest.fn() };
      window.electronAPI = { writeClipboard: jest.fn().mockResolvedValue(true) };
      try {
        ask(tail);
        expect($id('deletePutBackWords').hidden).toBe(false);
        $id('deleteOwn').querySelectorAll('button')[1].click();
        expect(window.electronAPI.writeClipboard).toHaveBeenCalledWith('text u3');
        $id('deleteConfirmButton').click();
        reply({ mids: ['u2'] });
        expect($id('message').value).toBe('text u2');
        expect(window.Workbench.putDataFiles).not.toHaveBeenCalled();
      } finally {
        delete window.Workbench;
        delete window.electronAPI;
      }
    });

    test('leaves none of the words in the dialog, the lists or what a reload starts from', () => {
      input('');
      const save = jest.fn();
      const kept = messages.map((m) => ({ ...m }));
      window.SessionState = { conversation: { messages: kept }, save };
      window.__cachedMessages = messages.map((m) => ({ ...m }));
      try {
        ask(tail);
        $id('deleteConfirmButton').click();
        $id('deleteConfirmation').onclose();
        expect($id('deleteConfirmation').textContent).not.toContain('text u');
        reply({ mids: ['u2', 'a2', 'u3', 'a3'] });
        [messages, kept, window.__cachedMessages].forEach((list) => expect(list.map((m) => m.mid)).toEqual(['u1', 'a1']));
        expect(save).toHaveBeenCalled();
      } finally {
        delete window.SessionState;
        delete window.__cachedMessages;
      }
    });

    test('puts nothing back when the deletion is refused, and asks again when the range changed', () => {
      input('');
      ask(tail);
      $id('deleteConfirmButton').click();
      reply({ ok: false, reason: 'changed' });
      expect(sent[2].message).toBe('DELETE_PLAN');
      reply({ ok: false, reason: 'busy' });
      expect($id('message').value).toBe('');
    });
  });

  function editLastPrompt(installed) {
    document.body.insertAdjacentHTML('beforeend', '<textarea id="message">draft</textarea>');
    messages.pop();
    $id('a3').remove();
    messages[messages.length - 1].text = 'original';
    const prompt = $id('u3');
    prompt.innerHTML = '<button class="func-edit"></button><div class="card-text"><p>original</p></div>';
    window.attachEventListeners(prompt);
    prompt.querySelector('.func-edit').click();
    reply({ options: [{ scope: 'message', installed, prompt: 'u3' }], plan: 'p' });
    expect(sent.map((data) => data.message)).toEqual(['DELETE_PLAN', 'DELETE_APPLY']);
    expect(sent[1]).toMatchObject({ scope: 'message', mid: 'u3' });
    expect($id('u3')).toBe(prompt);
    expect($id('message').value).toBe('draft');
    expect(setAlert).not.toHaveBeenCalled();
    return prompt;
  }

  test.each([true, false])('returns the last prompt to the input after removal (installed %s)', (installed) => {
    editLastPrompt(installed);
    reply({ mids: ['u3'] });
    reply({ mids: ['u3'] });
    expect($id('u3')).toBeNull();
    expect($id('message').value).toBe('draft\n\noriginal');
    expect(setAlert).not.toHaveBeenCalled();
    const notice = $id('card-notice');
    expect(notice.hidden).toBe(!installed);
    if (installed) {
      expect(notice.querySelector('[role="status"]').textContent).toContain('may still be in the environment');
      expect(document.activeElement).toBe($id('message'));
      notice.querySelector('button').click();
      expect(notice.hidden).toBe(true);
    }
  });

  test('a restricted edit leaves focus and the draft alone until the next send', () => {
    jest.isolateModules(() => {
      require(js('monadic/ws-error-handler.js'));
      require(js('monadic/background-reply.js'));
    });
    document.body.insertAdjacentHTML('beforeend', '<textarea id="message">draft</textarea>');
    $id('message').focus();
    window.WsErrorHandler.handleError({ edit_refused: true, reason: 'restricted', mid: 'a1' });
    expect($id('card-notice').hidden).toBe(false);
    expect($id('card-notice').textContent).toContain('cannot be edited');
    expect(document.activeElement).toBe($id('message'));
    expect($id('message').value).toBe('draft');
    expect(setAlert).not.toHaveBeenCalled();
    window.BackgroundReply.expectReply();
    expect($id('card-notice').hidden).toBe(true);
  });

  test('does not take the last prompt back once a reply has come', () => {
    window.CardDeletion.open('u3', () => { throw new Error('taken back'); });
    reply({ options: [{ scope: 'message', count: 1 }, { scope: 'turn', count: 2, prompt: 'u3' }], plan: 'p' });
    expect(sent.map((data) => data.message)).toEqual(['DELETE_PLAN']);
    expect(messages).toHaveLength(6);
  });

  test('keeps the last prompt and draft without an installation warning if removal fails', () => {
    const prompt = editLastPrompt(true);
    reply({ ok: false, reason: 'refused' });
    expect($id('u3')).toBe(prompt);
    expect($id('message').value).toBe('draft');
    expect(setAlert).toHaveBeenCalledTimes(1);
    expect($id('card-notice').hidden).toBe(true);
    expect(setAlert).toHaveBeenCalledWith(expect.stringContaining('Could not confirm deletion'), 'warning');
  });

  describe('taking back a failed prompt', () => {
    const finish = { state: 'finished', request_id: 'q', outcome: 'no_reply' };
    beforeEach(() => {
      jest.isolateModules(() => { require(js('monadic/background-reply.js')); });
      window.BackgroundReply.onReplyState({ state: 'running', request_id: 'q' });
    });

    test.each(['before', 'after'])('handles the error %s the end without a busy notice', (order) => {
      if (order === 'after') window.BackgroundReply.onReplyState(finish);
      window.BackgroundReply.failedPrompt('q', 'u3');
      if (order === 'before') {
        expect(sent).toHaveLength(0);
        window.BackgroundReply.onReplyState(finish);
      }
      window.BackgroundReply.failedPrompt('q', 'u3');
      expect(sent).toHaveLength(1);
      expect(sent[0]).toMatchObject({ message: 'DELETE_PLAN', mid: 'u3', withdraw: true, request_id: 'q' });
      reply({ options: [{ scope: 'message', count: 1, from: 'u3' }], plan: 'p' });
      expect(sent[1]).toMatchObject({ message: 'DELETE_APPLY', scope: 'message', mid: 'u3', withdraw: true, request_id: 'q' });
      reply({ mids: ['u3'] });
      expect($id('u3')).toBeNull();
      expect(setAlert).not.toHaveBeenCalled();
    });

    test('adds one installation warning to the error of the message and withdraws the prompt', () => {
      window.StatusBar.addToError.mockReturnValue(true);
      window.BackgroundReply.failedPrompt('q', 'u3');
      window.BackgroundReply.onReplyState(finish);
      window.BackgroundReply.failedPrompt('q', 'u3');
      reply({ options: [{ scope: 'message', installed: true }], plan: 'p' });
      expect(sent[1]).toMatchObject({ message: 'DELETE_APPLY', mid: 'u3' });
      expect(window.StatusBar.addToError).not.toHaveBeenCalled();
      reply({ mids: ['u3'] });
      expect($id('u3')).toBeNull();
      expect(window.StatusBar.addToError).toHaveBeenCalledTimes(1);
      expect(window.StatusBar.addToError).toHaveBeenCalledWith('u3', expect.stringContaining('may still be in the environment'));
      expect($id('card-notice').hidden).toBe(true);
      expect(setAlert).not.toHaveBeenCalled();
    });

    test('shows the installation warning by itself once the error was closed', () => {
      window.BackgroundReply.failedPrompt('q', 'u3');
      window.BackgroundReply.onReplyState(finish);
      reply({ options: [{ scope: 'message', installed: true }], plan: 'p' });
      reply({ mids: ['u3'] });
      expect($id('card-notice').textContent).toContain('may still be in the environment');
    });

    test('leaves the error unchanged when withdrawing a failed prompt fails', () => {
      window.BackgroundReply.failedPrompt('q', 'u3');
      window.BackgroundReply.onReplyState(finish);
      reply({ options: [{ scope: 'message', installed: true }], plan: 'p' });
      reply({ ok: false, reason: 'refused' });
      expect($id('u3')).not.toBeNull();
      expect(window.StatusBar.addToError).not.toHaveBeenCalled();
      expect(setAlert).toHaveBeenCalledTimes(1);
    });

    test('leaves a prompt that changed since it failed, without a notice', () => {
      window.BackgroundReply.failedPrompt('q', 'u3');
      window.BackgroundReply.onReplyState(finish);
      reply({ ok: false, reason: 'changed' });
      expect($id('u3')).not.toBeNull();
      expect(setAlert).not.toHaveBeenCalled();
    });

    test('never deletes later messages to take back a failed prompt', () => {
      window.BackgroundReply.failedPrompt('q', 'u3');
      window.BackgroundReply.onReplyState(finish);
      reply({ options: [{ ...below, from: 'u3' }], plan: 'p' });
      expect(sent.map((data) => data.message)).toEqual(['DELETE_PLAN']);
      expect(messages).toHaveLength(6);
      window.CardDeletion.withdraw('u2');
      expect(sent[1]).toMatchObject({ message: 'DELETE_PLAN', mid: 'u2' });
    });

    test('ignores a failure once another send begins', () => {
      window.BackgroundReply.failedPrompt('q', 'u3');
      window.BackgroundReply.expectReply();
      window.BackgroundReply.onReplyState(finish);
      window.BackgroundReply.failedPrompt('q', 'u3');
      expect(sent).toHaveLength(0);
    });

    test('finishes the pending card request before taking back the failed prompt', () => {
      window.CardDeletion.open('u1');
      window.BackgroundReply.failedPrompt('q', 'u3');
      window.BackgroundReply.onReplyState(finish);
      expect(sent).toHaveLength(1);
      reply({ ok: false, reason: 'refused' });
      expect(sent[1]).toMatchObject({ message: 'DELETE_PLAN', mid: 'u3' });
    });

    test('does not take back a failed prompt after a sample is sent', () => {
      window.BackgroundReply.failedPrompt('q', 'u3');
      window.BackgroundReply.forgetFailedPrompt();
      window.BackgroundReply.onReplyState(finish);
      expect(sent).toHaveLength(0);
    });

    test('drops a pending withdrawal plan on the next send', () => {
      window.BackgroundReply.failedPrompt('q', 'u3');
      window.BackgroundReply.onReplyState(finish);
      window.BackgroundReply.expectReply();
      reply({ options: [{ scope: 'message', count: 1, from: 'u3' }], plan: 'p' });
      expect(sent).toHaveLength(1);
      expect($id('u3')).not.toBeNull();
    });
  });

  test('keeps all cards on timeout or send failure', () => {
    jest.useFakeTimers();
    window.CardDeletion.open('a2');
    jest.runOnlyPendingTimers();
    window.safeWsSend = () => ({ sent: false });
    window.CardDeletion.open('a2');
    expect(setAlert).toHaveBeenCalledTimes(2);
    expect(messages).toHaveLength(6);
  });
});

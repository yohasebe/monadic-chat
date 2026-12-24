/**
 * @jest-environment jsdom
 */
// The field for the additional system prompt in the settings view.
describe('own instructions', () => {
  let own;
  let mode;

  const field = () => document.getElementById('own-instructions');
  const type = (text) => {
    field().value = text;
    field().dispatchEvent(new Event('input', { bubbles: true }));
  };
  const shown = (id) => document.getElementById(id).style.display !== 'none';

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = `
      <button id="own-instructions-toggle" aria-expanded="false" style="display: none;"><i id="own-instructions-set" style="display: none;"></i></button>
      <div id="own-instructions-box" class="collapse">
        <span id="own-instructions-count"></span>
        <textarea id="own-instructions"></textarea>
        <div id="own-instructions-note" style="display: none;"></div>
      </div>
      <button id="prompt-toggle-assistant"><span data-i18n="ui.initialPromptAssistant">Initial Prompt for AI Assistant</span></button>
      <textarea id="initial-prompt"></textarea>`;
    global.$id = (id) => document.getElementById(id);
    global.$on = (el, event, fn) => { if (el) el.addEventListener(event, fn); };
    global.$toggle = (el, on) => { if (el) el.style.display = on ? '' : 'none'; };
    mode = 'none';
    window.MainTabs = { mode: () => mode };
    own = require('../../docker/services/ruby/public/js/monadic/own-instructions.js');
  });

  const label = () => document.querySelector('#prompt-toggle-assistant span');

  it('shows the field only in an app that takes it, and names the app\'s prompt', () => {
    expect(shown('own-instructions-toggle')).toBe(false);
    own.appChanged('A', { allow_own_instructions: true });
    expect(shown('own-instructions-toggle')).toBe(true);
    expect(label().textContent).toBe('App system prompt');
    expect(label().getAttribute('data-i18n')).toBe('ui.ownInstructions.appPrompt');
    expect(document.getElementById('initial-prompt').readOnly).toBe(true);

    own.appChanged('B', { allow_own_instructions: 'false' });
    expect(shown('own-instructions-toggle')).toBe(false);
    expect(label().textContent).toBe('Initial Prompt for AI Assistant');
    expect(label().getAttribute('data-i18n')).toBe('ui.initialPromptAssistant');
    expect(document.getElementById('initial-prompt').readOnly).toBe(false);
    own.appChanged('C', null);
    expect(own.isAllowed()).toBe(false);
  });

  it('starts closed, and is open in a chat that has a text', () => {
    const open = () => [document.getElementById('own-instructions-box').classList.contains('show'),
      document.getElementById('own-instructions-toggle').getAttribute('aria-expanded')];
    own.appChanged('A', { allow_own_instructions: true });
    expect(open()).toEqual([false, 'false']);
    own.fromServer({ app_name: 'A', own_instructions: 'Two sentences.' }, true);
    expect(open()).toEqual([true, 'true']);
    own.reset();
    expect(open()).toEqual([false, 'false']);
    own.fromServer({ app_name: 'A', own_instructions: 'Two sentences.' }, true);
    own.appChanged('B', {});
    expect(open()).toEqual([false, 'false']);
  });

  it('marks its button while there is a text, and opens for one over the limit', () => {
    const box = document.getElementById('own-instructions-box');
    own.appChanged('A', { allow_own_instructions: true });
    expect(shown('own-instructions-set')).toBe(false);
    type('Two sentences.');
    expect(shown('own-instructions-set')).toBe(true);
    type('  ');
    expect(shown('own-instructions-set')).toBe(false);
    type('x'.repeat(own.LIMIT + 1));
    box.classList.remove('show');
    own.render();
    expect(box.classList.contains('show')).toBe(true);
  });

  it('sends the field\'s text with a message, and no key from an app that does not take it', () => {
    own.appChanged('A', { allow_own_instructions: true });
    type('Two sentences.');
    expect(own.intoParams({ model: 'm' })).toEqual({ model: 'm', own_instructions: 'Two sentences.' });
    type('');
    expect(own.intoParams({})).toEqual({ own_instructions: '' });

    own.appChanged('B', {});
    field().value = 'Left in the field.';
    expect(own.intoParams({ own_instructions: 'stale', model: 'm' })).toEqual({ model: 'm' });
    expect(own.value()).toBe('');
  });

  it('counts characters as code points and marks a text over the limit', () => {
    own.appChanged('A', { allow_own_instructions: true });
    type('a😀');
    expect(document.getElementById('own-instructions-count').textContent).toBe('2 / 8,000');
    expect(own.tooLong()).toBe(false);
    type('😀'.repeat(own.LIMIT));
    expect(own.tooLong()).toBe(false);
    type('😀'.repeat(own.LIMIT + 1));
    expect(own.tooLong()).toBe(true);
    expect(document.getElementById('own-instructions-count').classList.contains('text-danger')).toBe(true);
    expect(shown('own-instructions-note')).toBe(true);
    expect(document.getElementById('own-instructions-note').textContent).toMatch(/8,000/);
  });

  it('says a changed text is used from the next message, in a chat that has begun', () => {
    own.appChanged('A', { allow_own_instructions: true });
    type('Two sentences.');
    expect(own.pending()).toBe(true);
    expect(shown('own-instructions-note')).toBe(false);

    mode = 'active';
    own.render();
    expect(shown('own-instructions-note')).toBe(true);
    expect(document.getElementById('own-instructions-note').textContent).toBe('Used from the next message.');

    own.sentWith({ own_instructions: 'Two sentences.' });
    expect(own.pending()).toBe(false);
    expect(shown('own-instructions-note')).toBe(false);
    type('Two sentences.  ');
    expect(own.pending()).toBe(true);
    type('');
    expect(own.pending()).toBe(true);
    own.sentWith({ own_instructions: '' });
    type('  ');
    expect(own.pending()).toBe(false);
  });

  it('takes back what the chat had when a message is not accepted', () => {
    own.appChanged('A', { allow_own_instructions: true });
    own.fromServer({ app_name: 'A', own_instructions: 'Before.' }, true);
    type('After.');
    own.sentWith({ own_instructions: 'After.' });
    expect(own.pending()).toBe(false);
    own.notAccepted();
    expect(field().value).toBe('After.');
    expect(own.pending()).toBe(true);
  });

  it('begins the chat of another app with an empty field, whatever was typed or sent before', () => {
    own.appChanged('A', { allow_own_instructions: true });
    type('For A.');
    own.sentWith(own.intoParams({}));
    own.appChanged('B', { allow_own_instructions: true });
    expect(field().value).toBe('');
    expect(own.pending()).toBe(false);
    expect(own.intoParams({ own_instructions: 'For A.' })).toEqual({ own_instructions: '' });
    own.appChanged('B', { allow_own_instructions: true });
    type('For B.');
    own.appChanged('B', { allow_own_instructions: true });
    expect(field().value).toBe('For B.');
  });

  it('takes the text of a chat taken in, when its app is shown', () => {
    own.appChanged('A', { allow_own_instructions: true });
    type('Typed before.');
    own.fromServer({ app_name: 'B', own_instructions: 'Kept with the chat.' }, true);
    expect(field().value).toBe('Typed before.');
    own.appChanged('B', { allow_own_instructions: true });
    expect(field().value).toBe('Kept with the chat.');
    expect(own.pending()).toBe(false);
    own.appChanged('A', { allow_own_instructions: true });
    own.appChanged('B', { allow_own_instructions: true });
    expect(field().value).toBe('');
  });

  it('takes the text of a chat taken in with the app already shown, and none from one without', () => {
    own.appChanged('A', { allow_own_instructions: true });
    type('Typed before.');
    own.fromServer({ app_name: 'A', own_instructions: 'Kept with the chat.' }, true);
    expect(field().value).toBe('Kept with the chat.');
    own.fromServer({ app_name: 'A' }, true);
    expect(field().value).toBe('');
    own.fromServer({ app_name: 'A', own_instructions: ['not a text'] }, true);
    expect(field().value).toBe('');
  });

  it('keeps a text being typed when the same chat comes back after a reconnection', () => {
    own.appChanged('A', { allow_own_instructions: true });
    own.fromServer({ app_name: 'A', own_instructions: 'Sent.' }, true);
    type('Being typed.');
    own.fromServer({ app_name: 'A', own_instructions: 'Sent.' }, false);
    expect(field().value).toBe('Being typed.');
    expect(own.pending()).toBe(true);
    type('Sent.');
    own.fromServer({ app_name: 'A', own_instructions: 'Newer.' }, false);
    expect(field().value).toBe('Newer.');
  });

  it('carries nothing into a new chat, and takes none in an app that does not take it', () => {
    own.appChanged('A', { allow_own_instructions: true });
    type('For this chat.');
    own.sentWith(own.intoParams({}));
    own.reset();
    expect(field().value).toBe('');
    expect(own.pending()).toBe(false);
    own.appChanged('B', {});
    own.fromServer({ app_name: 'B', own_instructions: 'From a file.' }, true);
    expect(field().value).toBe('');
  });

  it('tells the page when the field is typed in or what the chat has changes', () => {
    const heard = jest.fn();
    document.addEventListener('own-instructions-change', heard);
    own.appChanged('A', { allow_own_instructions: true });
    type('x');
    own.sentWith({ own_instructions: 'x' });
    own.notAccepted();
    own.fromServer({ app_name: 'A', own_instructions: 'y' }, true);
    own.reset();
    expect(heard).toHaveBeenCalledTimes(6);
    document.removeEventListener('own-instructions-change', heard);
  });

  it('says a change counts from the next start in a Live conversation app', () => {
    const note = () => document.getElementById('own-instructions-note');
    mode = 'active';
    own.appChanged('Live', { allow_own_instructions: true, speech_to_speech: true });
    type('For the next conversation.');
    expect(shown('own-instructions-note')).toBe(true);
    expect(note().textContent).toBe('Used from the next time you start a live conversation.');

    own.appChanged('A', { allow_own_instructions: true });
    type('For the next message.');
    expect(note().textContent).toBe('Used from the next message.');
  });

  it('says what a text over the limit keeps from being done', () => {
    own.appChanged('A', { allow_own_instructions: true });
    type('a'.repeat(own.LIMIT + 1));
    expect(document.getElementById('own-instructions-note').textContent).toBe('Shorten the text to 8,000 characters or fewer to send a message.');

    own.appChanged('Live', { allow_own_instructions: true, speech_to_speech: true });
    type('a'.repeat(own.LIMIT + 1));
    expect(document.getElementById('own-instructions-note').textContent).toBe('Shorten the text to 8,000 characters or fewer to start a live conversation.');
  });
});

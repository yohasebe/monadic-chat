/**
 * @jest-environment jsdom
 */
// The chip on a reply that asks the user to allow running code in the
// chat: Allow sends the next message with the offer's id (only that
// message), Set aside tells the server and leaves a line.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('The chip that allows running code', () => {
  let sent;

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = `
      <div id="r1" class="card"><div class="card-body"><p>May I run wc?</p></div></div>
      <textarea id="message"></textarea><button id="send" type="button"></button>`;
    sent = [];
    window.safeWsSend = (payload) => sent.push(payload);
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/code-run-consent.js'));
  });

  const chip = () => document.querySelectorAll('#r1 .code-run-ask');

  test('Allow writes the message, sends it, and only that message carries the id', () => {
    document.getElementById('message').value = 'my draft';
    let sending = null;
    document.getElementById('send').addEventListener('click', () => { sending = document.getElementById('message').value; });
    window.CodeRunConsent.renderOffer({ mid: 'r1', offer_id: 'cr_1' });
    expect(chip()).toHaveLength(2);
    expect(document.querySelector('#r1 .code-run-detail').textContent).toContain('apt affect other chats');
    chip()[0].click();
    expect(sending).toBe('Confirmed: run code in this chat.');
    expect(window.CodeRunConsent.takeAccept('something else')).toBeNull();
    window.CodeRunConsent.renderOffer({ mid: 'r1', offer_id: 'cr_2' });
    window.CodeRunConsent.takeAccept('x');
    document.querySelectorAll('#r1 .code-run-ask')[0].click();
    expect(window.CodeRunConsent.takeAccept(sending)).toEqual({ id: 'cr_2', draft: 'Confirmed: run code in this chat.' });
    expect(window.CodeRunConsent.takeAccept(sending)).toBeNull();
    expect(Array.from(chip()).every((b) => b.disabled)).toBe(true);
  });

  test('Set aside tells the server this offer only and asks nothing', () => {
    window.CodeRunConsent.renderOffer({ mid: 'r1', offer_id: 'cr_1' });
    chip()[1].click();
    expect(sent).toEqual([{ message: 'OFFER_DECLINE', kind: 'code_run', offer_id: 'cr_1' }]);
    expect(chip()).toHaveLength(0);
    expect(document.querySelector('#r1 .code-run-detail').textContent).toContain('until you allow it');
  });

  test('draws nothing without the offer id', () => {
    window.CodeRunConsent.renderOffer({ mid: 'r1' });
    expect(chip()).toHaveLength(0);
  });
});

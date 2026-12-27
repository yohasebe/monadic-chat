/**
 * @jest-environment jsdom
 */
// The past chats on the page: the chip that allows the AI to look in them,
// apart from the one that allows running code.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('The chip that allows the past chats', () => {
  let sent;

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = `
      <div id="r1" class="card"><div class="card-body"><p>May I look?</p></div></div>
      <textarea id="message"></textarea><button id="send" type="button"></button>`;
    sent = [];
    window.safeWsSend = (payload) => sent.push(payload);
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/code-run-consent.js'));
  });

  const chip = () => document.querySelectorAll('#r1 .past-chats-ask');

  test('says where the text goes, and Allow sends a message only it answers for', () => {
    document.getElementById('message').value = 'my draft';
    window.HistoryConsent.renderOffer({ mid: 'r1', offer_id: 'hc_1' });
    expect(document.querySelector('#r1 .past-chats-detail').textContent).toContain('goes to the AI provider you are using now');
    chip()[0].click();
    const written = document.getElementById('message').value;
    expect(window.CodeRunConsent.takeAccept(written)).toBeNull();
    expect(window.HistoryConsent.takeAccept(written)).toEqual({ id: 'hc_1', draft: 'my draft' });
    expect(window.HistoryConsent.takeAccept(written)).toBeNull();
  });

  test('each chip has its own icon', () => {
    window.HistoryConsent.renderOffer({ mid: 'r1', offer_id: 'hc_1' });
    window.CodeRunConsent.renderOffer({ mid: 'r1', offer_id: 'cr_1' });
    expect(document.querySelector('.past-chats-ask i').className).toBe('fas fa-clock-rotate-left');
    expect(document.querySelector('.code-run-ask i').className).toBe('fas fa-terminal');
  });

  test('Set aside tells the server which offer, and leaves a line', () => {
    window.HistoryConsent.renderOffer({ mid: 'r1', offer_id: 'hc_1' });
    chip()[1].click();
    expect(sent).toEqual([{ message: 'OFFER_DECLINE', kind: 'history', offer_id: 'hc_1' }]);
    expect(chip()).toHaveLength(0);
    expect(document.querySelector('#r1 .past-chats-bar').textContent).toContain('until you allow it');
  });

  test('a new message closes its own chips only', () => {
    window.HistoryConsent.renderOffer({ mid: 'r1', offer_id: 'hc_1' });
    window.CodeRunConsent.closeChips();
    expect(chip()[0].disabled).toBe(false);
    window.HistoryConsent.closeChips();
    expect(chip()[0].disabled).toBe(true);
  });
});

/**
 * @jest-environment jsdom
 */

// The chip on a reply that lets the AI press a button of the work screen's
// browser (js/monadic/browser-press.js).

global.$id = (id) => document.getElementById(id);
global.$on = (el, event, fn) => { if (el) el.addEventListener(event, fn); };
global.$dispatch = (el, name) => { if (el) el.dispatchEvent(new Event(name, { bubbles: true })); };

const BrowserPress = require('../../docker/services/ruby/public/js/monadic/browser-press.js');

const offer = { type: 'browser_press_offer', mid: 'r1', offer_id: 'bp_' + 'a'.repeat(32), text: 'Subscribe', kind: 'button', occurrence: 1 };

function page() {
  document.body.innerHTML =
    '<textarea id="message"></textarea><select id="select-role"><option value="user">user</option>' +
    '<option value="sample-user">sample</option></select><button id="send"></button>' +
    '<div class="card" id="r1"><div class="card-body"><div class="card-text">Shall I?</div></div></div>';
  const sent = [];
  $id('send').addEventListener('click', () => {
    sent.push({ text: $id('message').value, accept: BrowserPress.takeAccept($id('message').value) });
  });
  return sent;
}

describe('the chip to let the AI press a button', () => {
  it("names the button by the server's text, as text", () => {
    page();
    BrowserPress.renderOffer({ ...offer, text: '<img src=x onerror="window.__bp=1">' });
    const bar = document.querySelector('#r1 .browser-press-bar');
    expect(bar.querySelector('.browser-press-detail').textContent).toContain('The AI would press "<img src=x');
    expect(Array.from(bar.querySelectorAll('button')).map((b) => b.textContent.trim())).toEqual(['Allow this', 'Set aside']);
    expect(document.querySelector('#r1 .browser-press-bar img')).toBeNull();
    expect(window.__bp).toBeUndefined();
  });

  it('sends the next message with the offer id once, as the user, then is disabled', () => {
    const sent = page();
    $id('message').value = 'a draft';
    $id('select-role').value = 'sample-user';
    BrowserPress.renderOffer(offer);
    const chip = document.querySelector('.browser-press-ask');
    chip.click();
    expect(sent).toEqual([{ text: 'Confirmed: press "Subscribe".', accept: { id: offer.offer_id, draft: 'a draft' } }]);
    expect($id('select-role').value).toBe('user');
    expect(chip.disabled).toBe(true);
    chip.click();
    expect(sent).toHaveLength(1);
    expect(BrowserPress.takeAccept('Confirmed: press "Subscribe".')).toBeNull();
  });

  it('sets the offer aside on the server by its id, sends no message, and shows it as not pressed', () => {
    const sent = page();
    const told = [];
    window.safeWsSend = (message) => { told.push(message); return { sent: true }; };
    $id('message').value = 'a draft';
    BrowserPress.renderOffer(offer);
    document.querySelector('.browser-press-skip').click();

    expect(told).toEqual([{ message: 'OFFER_DECLINE', kind: 'browser_press', offer_id: offer.offer_id }]);
    expect(sent).toHaveLength(0);
    expect($id('message').value).toBe('a draft');
    expect(document.querySelector('#r1 .browser-press-bar button')).toBeNull();
    expect(document.querySelector('#r1 .browser-press-bar').textContent).toContain('The AI did not press "Subscribe".');
    delete window.safeWsSend;
  });

  it('gives its id to the message it wrote only', () => {
    page();
    BrowserPress.renderOffer(offer);
    $id('send').replaceWith($id('send').cloneNode(true));
    document.querySelector('.browser-press-ask').click();

    expect(BrowserPress.takeAccept('Confirmed: press "Subscribe" twice.')).toBeNull();
    expect(BrowserPress.takeAccept('Confirmed: press "Subscribe".')).toBeNull();
  });

  it("shows a kept reply's offer as text, without a chip, and nothing for an unknown state", () => {
    page();
    BrowserPress.renderMessage({ mid: 'r1', browser_press: { text: '<b>Subscribe</b>', state: 'declined' } });
    const bar = document.querySelector('#r1 .browser-press-bar');
    expect(bar.textContent).toBe('The AI did not press "<b>Subscribe</b>".');
    expect(bar.querySelector('button, b')).toBeNull();
    BrowserPress.renderMessage({ mid: 'r1', browser_press: { text: 'Subscribe', state: 'accepted' } });
    expect(bar.textContent).toBe('You let the AI press "Subscribe".');
    BrowserPress.renderMessage({ mid: 'r1', browser_press: { text: 'Subscribe', state: 'pressed' } });
    expect(bar.textContent).toBe('You let the AI press "Subscribe".');
    BrowserPress.renderMessage({ mid: 'r1', browser_press: { text: 'Subscribe', state: 'accepted', host: 'shop.example.com' } });
    expect(bar.textContent).toBe('You let the AI press "Subscribe". (shop.example.com)');
  });

  it('draws nothing for an offer without its id or text', () => {
    page();
    BrowserPress.renderOffer({ ...offer, offer_id: undefined });
    BrowserPress.renderOffer({ ...offer, text: 42 });
    expect(document.querySelector('.browser-press-bar')).toBeNull();
  });
});

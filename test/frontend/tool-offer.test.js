/**
 * @jest-environment jsdom
 */

// The button on a reply that agrees to a tool that costs
// (js/monadic/tool-offer.js): one part for every kind of offer.

const fs = require('fs');
const path = require('path');

global.$id = (id) => document.getElementById(id);
global.$on = (el, event, fn) => { if (el) el.addEventListener(event, fn); };
global.$dispatch = (el, name) => { if (el) el.dispatchEvent(new Event(name, { bubbles: true })); };

const ToolOffer = require('../../docker/services/ruby/public/js/monadic/tool-offer.js');

const offer = {
  type: 'tool_offer', mid: 'r1', offer_id: 'to_' + 'a'.repeat(32), kind: 'music_critique', subject: 'take.mp3', to: 'Gemini',
  model: 'gemini-audio'
};

function page() {
  document.body.innerHTML =
    '<textarea id="message"></textarea><select id="select-role"><option value="user">user</option>' +
    '<option value="sample-user">sample</option></select><button id="send"></button>' +
    '<div class="card" id="r1"><div class="card-body"><div class="card-text">Shall I?</div></div></div>';
  const sent = [];
  $id('send').addEventListener('click', () => {
    const taken = ToolOffer.takeAccept($id('message').value);
    sent.push({ text: $id('message').value, accept: taken && { id: taken.id, draft: taken.draft } });
  });
  return sent;
}

afterEach(() => { delete global.getTranslation; });

describe('the button that agrees to a tool that costs', () => {
  it('says what is asked of whom, and what agreeing sends, as text', () => {
    page();
    ToolOffer.renderOffer({ ...offer, subject: '<img src=x onerror="window.__to=1">', to: '<b>Gemini</b>' });
    const bar = document.querySelector('#r1 .tool-offer-bar');

    expect(bar.querySelector('.tool-offer-ask').textContent)
      .toBe(' Ask <b>Gemini</b> for a critique of "<img src=x onerror="window.__to=1">"');
    expect(bar.querySelector('img, b')).toBeNull();
    expect(window.__to).toBeUndefined();
    const detail = bar.querySelector('.tool-offer-detail');
    expect(detail.textContent).toBe('The recording is sent to <b>Gemini</b> (gemini-audio), which uses its API beyond this reply. Nothing is sent unless you agree.');
    expect(bar.querySelector('.tool-offer-ask').getAttribute('aria-describedby')).toBe(detail.id);
    expect(bar.querySelectorAll('.tool-offer-detail').length).toBe(1);
  });

  it('shows what the user asked of it, when they did', () => {
    page();
    ToolOffer.renderOffer({ ...offer, about: 'the <i>piano</i> solo' });
    const lines = document.querySelectorAll('#r1 .tool-offer-detail');

    expect(lines.length).toBe(2);
    expect(lines[1].textContent).toBe('Asked about: the <i>piano</i> solo');
    expect(document.querySelector('#r1 i:not(.fas)')).toBeNull();
  });

  it('gives its id to the message it wrote only', () => {
    page();
    ToolOffer.renderOffer(offer);
    $id('send').replaceWith($id('send').cloneNode(true));
    document.querySelector('.tool-offer-ask').click();

    expect(ToolOffer.takeAccept('Something else.')).toBeNull();
    expect(ToolOffer.takeAccept('Ask Gemini for a critique of "take.mp3".')).toBeNull();
  });

  it('gives the draft and the button back when its message could not be sent', () => {
    page();
    $id('message').value = 'half a thought';
    ToolOffer.renderOffer(offer);
    $id('send').replaceWith($id('send').cloneNode(true));
    const button = document.querySelector('.tool-offer-ask');
    button.click();
    const taken = ToolOffer.takeAccept($id('message').value);
    taken.unsent();
    const again = document.querySelector('.tool-offer-ask');

    expect($id('message').value).toBe('half a thought');
    expect(button.isConnected).toBe(false);
    expect(again.disabled).toBe(false);
    expect(document.activeElement).toBe(again);
    expect(ToolOffer.takeAccept('Ask Gemini for a critique of "take.mp3".')).toBeNull();
  });

  it('shows on the reply that the user agreed once its message is sent', () => {
    page();
    ToolOffer.renderOffer(offer);
    $id('send').replaceWith($id('send').cloneNode(true));
    document.querySelector('.tool-offer-ask').click();
    ToolOffer.takeAccept($id('message').value).sent();
    const bar = document.querySelector('#r1 .tool-offer-bar');

    expect(bar.querySelector('button')).toBeNull();
    expect(bar.textContent).toBe('You asked Gemini for a critique of "take.mp3".');
  });

  it('gives the draft and the button back when the server did not take its message, once', () => {
    page();
    $id('message').value = 'half a thought';
    ToolOffer.renderOffer(offer);
    $id('send').replaceWith($id('send').cloneNode(true));
    document.querySelector('.tool-offer-ask').click();
    ToolOffer.takeAccept($id('message').value).sent();

    expect(ToolOffer.reopen()).toBe(true);
    expect($id('message').value).toBe('half a thought');
    expect(document.querySelector('.tool-offer-ask').disabled).toBe(false);
    expect(ToolOffer.reopen()).toBe(false);
  });

  it('gives nothing back for a later message that agreed to nothing', () => {
    page();
    ToolOffer.renderOffer(offer);
    $id('send').replaceWith($id('send').cloneNode(true));
    document.querySelector('.tool-offer-ask').click();
    ToolOffer.takeAccept($id('message').value).sent();
    ToolOffer.takeAccept('Thanks.');

    expect(ToolOffer.reopen()).toBe(false);
    expect(document.querySelector('.tool-offer-ask')).toBeNull();
  });

  it("sends the user's next message with the offer's id, once, and gives the draft back", () => {
    const sent = page();
    $id('message').value = 'half a thought';
    $id('select-role').value = 'sample-user';
    ToolOffer.renderOffer(offer);
    const button = document.querySelector('.tool-offer-ask');
    button.click();

    expect(sent).toEqual([{ text: 'Ask Gemini for a critique of "take.mp3".', accept: { id: offer.offer_id, draft: 'half a thought' } }]);
    expect($id('select-role').value).toBe('user');
    expect(button.disabled).toBe(true);
    button.click();
    expect(sent.length).toBe(1);
    expect(ToolOffer.takeAccept('Ask Gemini for a critique of "take.mp3".')).toBeNull();
  });

  it('closes every button when any message is sent', () => {
    page();
    ToolOffer.renderOffer(offer);
    ToolOffer.closeChips();
    expect(document.querySelector('.tool-offer-ask').disabled).toBe(true);
  });

  it('shows what became of the offer on a kept reply, without a button', () => {
    page();
    ToolOffer.renderMessage({ mid: 'r1', tool_offer: { kind: 'music_critique', subject: '<b>take.mp3</b>', to: 'Gemini', model: 'm', state: 'declined' } });
    const bar = document.querySelector('#r1 .tool-offer-bar');

    expect(bar.querySelector('button')).toBeNull();
    expect(bar.textContent).toBe('Gemini was not asked for a critique of "<b>take.mp3</b>".');
    ToolOffer.renderMessage({ mid: 'r1', tool_offer: { kind: 'music_critique', subject: 'take.mp3', to: 'Gemini', model: 'm', state: 'accepted' } });
    expect(bar.textContent).toBe('You asked Gemini for a critique of "take.mp3".');
    ToolOffer.renderMessage({ mid: 'r1', tool_offer: { kind: 'music_critique', subject: 'take.mp3', to: 'Gemini', model: 'm', state: 'used' } });
    expect(bar.textContent).toBe('You asked Gemini for a critique of "take.mp3".');
  });

  it('draws nothing for a kind it does not know, or an offer that lacks a part', () => {
    page();
    [
      { ...offer, kind: 'format_disk' }, { ...offer, kind: 'constructor' }, { ...offer, offer_id: undefined },
      { ...offer, subject: 42 }, { ...offer, subject: '' }, { ...offer, to: null }, { ...offer, mid: undefined },
      { ...offer, model: undefined }, { ...offer, about: '' }, { ...offer, about: 7 }, null
    ].forEach((data) => ToolOffer.renderOffer(data));
    ToolOffer.renderMessage({ mid: 'r1', tool_offer: { kind: 'format_disk', subject: 'x', to: 'y', state: 'offered' } });

    expect(document.querySelector('.tool-offer-bar')).toBeNull();
  });

  it('uses the page language, with the same names filled in', () => {
    page();
    global.getTranslation = (key, fallback) => (
      key === 'ui.toolOffer.music_critique.ask' ? '{to} に「{subject}」の講評を頼む' : fallback
    );
    ToolOffer.renderOffer(offer);

    expect(document.querySelector('.tool-offer-ask').textContent).toBe(' Gemini に「take.mp3」の講評を頼む');
  });
});

describe('the words of every kind', () => {
  const source = fs.readFileSync(
    path.join(__dirname, '../../docker/services/ruby/public/js/i18n/translations.js'), 'utf8'
  );
  const keys = ['ask', 'message', 'detail', 'about', 'offered', 'accepted', 'declined'];

  it('are in the page script for each kind, with its fallbacks', () => {
    Object.keys(ToolOffer.KINDS).forEach((kind) => {
      keys.forEach((key) => expect(typeof ToolOffer.KINDS[kind][key]).toBe('string'));
      expect(ToolOffer.KINDS[kind].icon).toMatch(/^fa-[a-z-]+$/);
    });
  });

  it('are translated in every language, each filling in the same names', () => {
    Object.keys(ToolOffer.KINDS).forEach((kind) => {
      const blocks = source.split(`        ${kind}: {\n`).slice(1).map((rest) => rest.split('\n        }')[0]);
      expect(blocks.length).toBe(7);
      blocks.forEach((block) => {
        keys.forEach((key) => {
          const line = block.split('\n').find((l) => l.trim().startsWith(`${key}: "`));
          expect(line).toBeDefined();
          const names = (text) => [...new Set(text.match(/\{\w+\}/g) || [])].sort();
          expect(names(line)).toEqual(names(ToolOffer.KINDS[kind][key]));
        });
      });
    });
  });
});

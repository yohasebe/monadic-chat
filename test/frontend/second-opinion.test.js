/**
 * @jest-environment jsdom
 */

// The second opinion on a reply's card (js/monadic/second-opinion.js): the
// Ask chip, the state a kept reply shows, and the evaluator's text.

global.$id = (id) => document.getElementById(id);
global.$on = (el, event, fn) => { if (el) el.addEventListener(event, fn); };
global.$dispatch = (el, name) => { if (el) el.dispatchEvent(new Event(name, { bubbles: true })); };

const SecondOpinion = require('../../docker/services/ruby/public/js/monadic/second-opinion.js');

const offer = {
  type: 'second_opinion_offer', mid: 'r1', offer_id: 'so_' + 'a'.repeat(32), provider: 'Claude', model: 'claude-x',
  focus: 'the units', sends: { earlier: 4, characters: 3120, cut: false }
};

function page() {
  document.body.innerHTML =
    '<textarea id="message"></textarea><select id="select-role"><option value="user">user</option>' +
    '<option value="sample-user">sample</option></select><button id="send"></button>' +
    '<div class="card" id="r1"><div class="card-body"><div class="card-text">42</div></div></div>';
  // The send handler takes the offer the message accepts (monadic.js).
  const sent = [];
  $id('send').addEventListener('click', () => {
    sent.push({ text: $id('message').value, accept: SecondOpinion.takeAccept($id('message').value) });
  });
  return sent;
}

describe('the Ask chip', () => {
  it('names the provider and model, the focus and what is sent', () => {
    page();
    SecondOpinion.renderOffer(offer);
    const bar = document.querySelector('#r1 .second-opinion-bar');
    expect(bar.textContent).toContain('A second opinion from Claude (claude-x)');
    expect(Array.from(bar.querySelectorAll('button')).map((b) => b.textContent.trim())).toEqual(['Send as shown', 'Set aside']);
    expect(bar.textContent).toContain('the units');
    expect(bar.textContent).toContain('4 earlier messages (3120 characters)');
  });

  it('shows provider and model names as text, never as markup, on the chip, the state and the panel', () => {
    page();
    const named = { ...offer, provider: '<b>X</b>', model: '<img src=x onerror="window.__soName=1">' };
    SecondOpinion.renderOffer(named);
    const bar = document.querySelector('#r1 .second-opinion-bar');
    expect(bar.querySelector('b, img')).toBeNull();
    expect(bar.textContent).toContain('<b>X</b>');
    SecondOpinion.renderResult('r1', { provider: named.provider, model: named.model, validity: '<i>9</i>', text: 'ok' });
    const header = document.querySelector('#r1 .second-opinion-header');
    expect(header.querySelector('b, img, i:not(.fa-user-doctor)')).toBeNull();
    expect(header.textContent).toContain('<img src=x');
    expect(window.__soName).toBeUndefined();
  });

  it('sends the next message with the offer id once, then is disabled', () => {
    const sent = page();
    $id('message').value = 'a draft';
    SecondOpinion.renderOffer(offer);
    const button = document.querySelector('.second-opinion-ask');
    button.click();
    button.click();
    expect(sent).toHaveLength(1);
    expect(sent[0].text).toBe('Confirmed: a second opinion from Claude.');
    expect(sent[0].accept).toEqual({ id: offer.offer_id, draft: 'a draft' });
    expect(button.disabled).toBe(true);
    expect(SecondOpinion.takeAccept('Confirmed: a second opinion from Claude.')).toBeNull();
  });

  it('sets the offer aside on the server by its id, sends no message, and shows it as not asked for', () => {
    const sent = page();
    const told = [];
    window.safeWsSend = (message) => { told.push(message); return { sent: true }; };
    $id('message').value = 'a draft';
    SecondOpinion.renderOffer(offer);
    document.querySelector('.second-opinion-skip').click();

    expect(told).toEqual([{ message: 'OFFER_DECLINE', kind: 'second_opinion', offer_id: offer.offer_id }]);
    expect(sent).toHaveLength(0);
    expect($id('message').value).toBe('a draft');
    expect(document.querySelector('#r1 .second-opinion-bar button')).toBeNull();
    expect(document.querySelector('#r1 .second-opinion-bar').textContent).toContain('was not asked for');
    delete window.safeWsSend;
  });

  it('gives its id to the message it wrote only', () => {
    page();
    SecondOpinion.renderOffer(offer);
    $id('send').replaceWith($id('send').cloneNode(true));
    document.querySelector('.second-opinion-ask').click();

    expect(SecondOpinion.takeAccept('Confirmed: a second opinion from Claude, and be harsh.')).toBeNull();
    expect(SecondOpinion.takeAccept('Confirmed: a second opinion from Claude.')).toBeNull();
  });

  it('sends it as the user, whatever role was chosen', () => {
    const sent = page();
    $id('select-role').value = 'sample-user';
    SecondOpinion.renderOffer(offer);
    document.querySelector('.second-opinion-ask').click();
    expect($id('select-role').value).toBe('user');
    expect(sent[0].accept.id).toBe(offer.offer_id);
  });

  it('is disabled by any other message', () => {
    page();
    SecondOpinion.renderOffer(offer);
    SecondOpinion.closeChips();
    expect(document.querySelector('.second-opinion-ask').disabled).toBe(true);
  });
});

describe('a kept reply', () => {
  it('shows the offer\'s state without a button', () => {
    page();
    SecondOpinion.renderMessage({ mid: 'r1', second_opinion: { provider: 'Claude', model: 'claude-x', state: 'declined' } });
    const bar = document.querySelector('#r1 .second-opinion-bar');
    expect(bar.querySelector('button')).toBeNull();
    expect(bar.textContent).toContain('The second opinion from Claude (claude-x) was not asked for.');
  });

  it('shows the evaluator\'s text as it came, headed by the provider and model, without the renderer', () => {
    page();
    const text = '<b>Not bold</b>\n---\nEvaluator model: claude-x (provider: anthropic)';
    SecondOpinion.renderMessage({ mid: 'r1', second_opinion_result: { provider: 'Claude', model: 'claude-x', validity: '7/10', text } });
    const panel = document.querySelector('#r1 .second-opinion-result');
    expect(panel.querySelector('.second-opinion-header').textContent).toContain('Second opinion: Claude (claude-x)');
    expect(panel.querySelector('.second-opinion-header').textContent).toContain('7/10');
    expect(panel.querySelector('.second-opinion-text').textContent).toBe(text);
    expect(panel.querySelector('b')).toBeNull();
  });
});

// The real pipeline the replies use: vendored markdown-it, DOMPurify, the
// renderer and the sanitizer.
const VENDOR = '../../docker/services/ruby/public/vendor/js/';
function vendorPresent() {
  try {
    ['purify.min.js', 'markdown-it.min.js', 'katex.min.js'].forEach((f) => require.resolve(VENDOR + f));
    return true;
  } catch (e) {
    return false;
  }
}

(vendorPresent() ? describe : describe.skip)('the evaluator\'s text drawn as the replies are', () => {
  beforeEach(() => {
    const markdownit = require(VENDOR + 'markdown-it.min.js');
    window.markdownit = markdownit.default || markdownit;
    window.katex = require(VENDOR + 'katex.min.js');
    window.DOMPurify = require(VENDOR + 'purify.min.js')(document.defaultView);
    require('../../docker/services/ruby/public/js/monadic/text-utils.js');
    require('../../docker/services/ruby/public/js/monadic/html-sanitizer.js');
    require('../../docker/services/ruby/public/js/monadic/markdown-renderer.js');
    window.MarkdownRenderer._initMarkdownIt();
  });

  afterEach(() => {
    delete window.MarkdownRenderer;
    delete window.markdownit;
    delete window.katex;
    delete window.__secondOpinionRan;
  });

  it('draws Markdown and runs nothing the evaluator wrote', async () => {
    page();
    const text = '**Mostly right.**\n\n- one caveat\n\n<script>window.__secondOpinionRan = 1</script>' +
      '<img src="x" onerror="window.__secondOpinionRan = 2">\n\n[link](javascript:window.__secondOpinionRan=3)';
    SecondOpinion.renderResult('r1', { provider: 'Claude', model: 'claude-x', validity: '7/10', text });
    await new Promise((resolve) => setTimeout(resolve, 20));
    const body = document.querySelector('#r1 .second-opinion-text');
    expect(body.querySelector('strong').textContent).toBe('Mostly right.');
    expect(body.querySelector('li').textContent).toBe('one caveat');
    expect(body.querySelector('script')).toBeNull();
    body.querySelectorAll('img').forEach((img) => expect(img.getAttribute('onerror')).toBeNull());
    body.querySelectorAll('a').forEach((a) => expect(String(a.getAttribute('href'))).not.toMatch(/^javascript:/i));
    expect(window.__secondOpinionRan).toBeUndefined();
  });
});

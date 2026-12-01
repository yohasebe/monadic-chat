/**
 * @jest-environment jsdom
 */
// The main text web_navigator.py's page_text action reads from the page
// the browser shows (its PAGE_TEXT_SCRIPT, run here as it is): the main
// part or the body without the page's navigation, visible text only, no
// field's value, blocks as lines with a blank line between, cut at a block
// boundary at the limit.
const fs = require('fs');
const path = require('path');

const navigator = fs.readFileSync(
  path.join(__dirname, '../../docker/services/python/scripts/cli_tools/web_navigator.py'), 'utf8');
const SCRIPT = navigator.split('PAGE_TEXT_SCRIPT = r"""')[1].split('"""')[0];
// eslint-disable-next-line no-new-func
const pageText = (limit = 50000) => new Function(`return (${SCRIPT})(arguments[0]);`)(limit);

describe('the text page_text reads', () => {
  beforeEach(() => { document.title = 'Fixture'; });

  test('reads the main part only, block by block, without link targets', () => {
    document.body.innerHTML = `
      <header>Site name</header><nav><a href="/x">Menu</a></nav>
      <main>
        <h1>Title of the article</h1>
        <p>A paragraph with <a href="https://evil.example/">a link</a> in it.</p>
        <ul><li>One</li><li>Two</li></ul>
      </main>
      <aside>Related</aside><footer>Copyright</footer>`;
    expect(pageText()).toEqual({
      title: 'Fixture',
      text: 'Title of the article\n\nA paragraph with a link in it.\n\nOne\n\nTwo'
    });
  });

  test('takes the body without navigation, banners and code when there is no main part', () => {
    document.body.innerHTML = `
      <div role="navigation">Nav</div><div role="banner">Banner</div>
      <p>Body text</p><script>var secret = 1;</script><style>p{}</style><noscript>No JS</noscript>
      <template><p>Template</p></template><svg><text>Drawn</text></svg>
      <div role="contentinfo">Info</div>`;
    expect(pageText().text).toBe('Body text');
  });

  test('leaves out what is hidden', () => {
    document.body.innerHTML = `
      <p>Shown</p><p style="display:none">None</p><p style="visibility:hidden">Invisible</p>
      <p hidden>Hidden</p><p aria-hidden="true">Aria</p>`;
    expect(pageText().text).toBe('Shown');
  });

  test('reads no field\'s value: no input, textarea, select or editable text', () => {
    document.body.innerHTML = `
      <form><label>Name <input id="n" value="typed-name"></label>
      <input type="password" id="p" value="pw-secret">
      <textarea id="t">typed-area</textarea>
      <select><option selected>chosen-option</option></select>
      <div contenteditable="true">typed-editable</div>
      <button>Send</button></form><p>After</p>`;
    document.getElementById('n').value = 'typed-later';
    document.getElementById('t').value = 'typed-area-later';
    const text = pageText().text;
    ['typed', 'pw-secret', 'chosen-option', 'Send'].forEach((word) => expect(text).not.toContain(word));
    expect(text).toBe('Name\n\nAfter');
  });

  test('stops at a block boundary at the limit, adding nothing of its own', () => {
    document.body.innerHTML = '<p>aaaa</p><p>bbbb</p><p>cccc</p>';
    expect(pageText(10).text).toBe('aaaa\n\nbbbb');
    expect(pageText(9).text).toBe('aaaa');
    expect(pageText(3).text).toBe('');
  });
});

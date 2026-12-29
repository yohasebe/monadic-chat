/**
 * @jest-environment jsdom
 */

// A reply drawn as Markdown while it is written (markdown-stream.js), with
// the parser, the formulas and the sanitizer the page uses. Those are
// vendored and absent in CI, where this suite is skipped.
const JS = '../../docker/services/ruby/public/';
const vendored = ['markdown-it', 'katex', 'purify'].every((name) => {
  try { require.resolve(`${JS}vendor/js/${name}.min.js`); return true; } catch (_) { return false; }
});

(vendored ? describe : describe.skip)('MarkdownStream', () => {
  let Stream;
  let place;
  let frames;
  const frame = () => frames.splice(0).forEach((draw) => draw());
  const whole = (text) => {
    const part = document.createElement('div');
    part.innerHTML = window.sanitizeModelHtml(window.MarkdownRenderer.render(text));
    return part.innerHTML;
  };
  // Drawn after each piece, whatever a drawing costs.
  const write = (stream, pieces) => pieces.forEach((piece) => {
    stream.add(piece);
    stream.drawnAt = -Infinity;
    frame();
  });

  beforeEach(() => {
    jest.resetModules();
    window.markdownit = require(`${JS}vendor/js/markdown-it.min.js`);
    window.katex = require(`${JS}vendor/js/katex.min.js`);
    const purify = require(`${JS}vendor/js/purify.min.js`);
    window.DOMPurify = purify.sanitize ? purify : purify(window);
    window.escapeHtml = (text) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
    require(`${JS}js/monadic/html-sanitizer.js`);
    require(`${JS}js/monadic/markdown-renderer.js`);
    Stream = require(`${JS}js/monadic/markdown-stream.js`);
    frames = [];
    window.requestAnimationFrame = (draw) => frames.push(draw);
    document.body.innerHTML = '<div class="card-text"></div>';
    place = document.querySelector('.card-text');
  });

  const SAMPLES = {
    prose: 'One **bold** and *slanted* word.\n\nThen `code`, a [link](https://example.com/a_b) and ~~this~~.\n\nend\n',
    lists: '# Title\n\n- one\n- two\n  - inner **b**\n\n1. first\n2. second\n\nafter\n',
    code: 'Before\n\n```ruby\ndef a\n\n  puts "**not bold**"\nend\n```\n\nAfter\n',
    table: '| a | b |\n|---|---|\n| 1 | **2** |\n| 3 | 4 |\n\nend\n',
    math: 'Let \\(a_b\\) and $x_1^2$.\n\n$$\na + b\n\n= c_1\n$$\n\nIt costs $5 and $10.\n',
    japanese: '**「見出し」**は太字です。\n\n- 一つ目：*『本』*\n- 二つ目\n\n終わり。\n',
    html: '<details><summary>More</summary>\n\nInside **b**\n\nmore\n\n</details>\n\nafter\n',
    diagram: '```mermaid\ngraph TD\n\n  A --> B\n```\n\nafter\n'
  };

  test.each(Object.entries(SAMPLES))('ends as the finished card would show it: %s', (_name, text) => {
    const stream = new Stream(place);
    write(stream, text.split(''));
    expect(place.innerHTML.replace('<!---->', '').replace(/\n/g, '')).toBe(whole(text).replace(/\n/g, ''));
  });

  test.each(Object.entries(SAMPLES))('shows no mark that is still open: %s', (name, text) => {
    const stream = new Stream(place);
    text.split('').forEach((piece) => {
      write(stream, [piece]);
      const prose = place.cloneNode(true);
      prose.querySelectorAll('code, pre, .katex').forEach((part) => part.remove());
      expect(prose.textContent).not.toMatch(/\*\*|`|\]\(|\$\$|\\\(|\|/);
    });
  });

  // What is shown in the middle of a reply, before its last line ends.
  test.each([
    ['a sign of the shell in indented code', '    echo $$\n\nAfter\n\nMore', ['$$', 'After', 'More']],
    ['an escaped bracket', 'Use \\[brackets] in text.\n\nAfter\n\nMore', ['in text.', 'After', 'More']],
    ['an escaped bracket in the last line', 'Use \\[brackets] in', ['brackets] in']],
    ['a mark on its own line that a plain bracket closes', 'A\n\n\\(\nexample)\n\nAfter', ['After']],
    ['a square one on its own line that a plain bracket closes', 'A\n\n\\[\nexample]\n\nAfter', ['After']],
    ['a mark of a formula without an end', 'It is $$ here\n\nAfter', ['here', 'After']],
    ['a comparison', 'x<y holds for all', ['x<y holds for all']],
    ['a comparison with the name of a tag', 'a<b and c', ['a<b and c']],
    ['a number on its own line', 'The answer is:\n42', ['42']]
  ])('does not hide %s', (_name, text, shown) => {
    const stream = new Stream(place);
    write(stream, text.split(''));
    shown.forEach((part) => expect(place.textContent).toContain(part));
  });

  test('a number under a numbered list waits for its mark', () => {
    const stream = new Stream(place);
    write(stream, ['1. one\n2']);
    expect(place.textContent).not.toContain('2');
    write(stream, ['. two']);
    expect([...place.querySelectorAll('ol > li')].map((item) => item.textContent.trim())).toEqual(['one', 'two']);
  });

  test('half a tag is not shown', () => {
    const stream = new Stream(place);
    write(stream, ['One <span class="a']);
    expect(place.textContent.trim()).toBe('One');
  });

  test.each([
    ['after its use', ['[link][ref]\n\nIntro\n', '\n[ref]: https://example.org\n\nEnd\n']],
    ['before its use', ['[ref]: https://example.org\n\nIntro\n', '\n[link][ref]\n\nEnd\n']]
  ])('a link finds its definition %s', (_name, pieces) => {
    const stream = new Stream(place);
    write(stream, pieces);
    expect(place.querySelector('a').getAttribute('href')).toBe('https://example.org');
    expect([...place.querySelectorAll('p')].filter((p) => p.textContent === 'Intro')).toHaveLength(1);
  });

  test('a definition does not load the images drawn before it again', () => {
    const stream = new Stream(place);
    write(stream, ['![a](https://example.com/a.png) [link][ref]\n\nIntro\n']);
    const image = place.querySelector('img');
    write(stream, ['\n[ref]: https://example.org\n\nEnd\n']);
    expect(place.querySelector('a').getAttribute('href')).toBe('https://example.org');
    expect(place.querySelector('img')).toBe(image);
  });

  test('a line of a formula defines no link', () => {
    const stream = new Stream(place);
    ['![plot][p]\n\nIntro\n', '\n$$\n\n[p]: /pic.png\n', '\n$$\n\nAfter\n'].forEach((piece) => {
      write(stream, [piece]);
      expect(place.querySelector('img')).toBeNull();
    });
  });

  test.each([
    ['in pieces', ['![plot][p]\n\nIntro\n', '\n$$x\n\n[p]: /pic.png\n\ny\n', '$$\n\nEnd\n']],
    ['at once', ['![plot][p]\n\nIntro\n', '\n$$x\n\n[p]: /pic.png\n\ny\n$$\n\nEnd\n']]
  ])('a formula with an empty line defines no link and is drawn %s', (_name, pieces) => {
    const stream = new Stream(place);
    pieces.forEach((piece) => {
      write(stream, [piece]);
      expect(place.querySelector('img')).toBeNull();
    });
    expect(place.querySelectorAll('.katex-display')).toHaveLength(1);
  });

  test.each([
    ['in pieces', ['![plot][p]\n\nIntro\n', '\n\\[ (0,1]\n\n[p]: /pic.png\n\ny\n', '\\]\n\nEnd\n']],
    ['at once', ['![plot][p]\n\nIntro\n', '\n\\[ (0,1]\n\n[p]: /pic.png\n\ny\n\\]\n\nEnd\n']]
  ])('a formula with a half-open interval defines no link and is drawn %s', (_name, pieces) => {
    const stream = new Stream(place);
    pieces.forEach((piece) => {
      write(stream, [piece]);
      expect(place.querySelector('img')).toBeNull();
    });
    expect(place.querySelectorAll('.katex-display')).toHaveLength(1);
  });

  test('an image finds its definition', () => {
    const stream = new Stream(place);
    write(stream, ['![one][r] ![two](/a.png)\n\nIntro\n', '\n[r]: /a.png\n\nEnd\n']);
    expect([...place.querySelectorAll('img')].map((image) => image.alt)).toEqual(['one', 'two']);
  });

  test('a definition keeps its title from the next line', () => {
    const stream = new Stream(place);
    write(stream, ['[link][r]\n\nIntro\n', '\n[r]: /foo\n', '  "My title"\n\nEnd\n']);
    expect(place.querySelector('a').title).toBe('My title');
  });

  test('a definition draws again only the part that uses it', () => {
    const stream = new Stream(place);
    write(stream, ['Intro\n\nNext\n', '\n[link][a]\n\nend\n']);
    const first = place.querySelector('p');
    const render = jest.spyOn(window.MarkdownRenderer, 'render');
    write(stream, ['\n[a]: /foo\n\n[b]: /bar\n\nend\n']);
    expect(place.querySelector('a').getAttribute('href')).toBe('/foo');
    expect(place.querySelector('p')).toBe(first);
    expect(render.mock.calls.filter(([text]) => text.includes('Intro'))).toHaveLength(0);
  });

  test('a definition leaves the blocks alone that it does not change', () => {
    const stream = new Stream(place);
    write(stream, ['<table background="https://example.com/a.png"><tr><td>a</td></tr></table>\n\n[link][ref]\n\nIntro\n']);
    const table = place.querySelector('table');
    const watch = new MutationObserver(() => {});
    watch.observe(place, { childList: true, subtree: true });
    write(stream, ['\n[ref]: https://example.org\n\nEnd\n']);
    const removed = watch.takeRecords().flatMap((record) => [...record.removedNodes]);
    expect(place.querySelector('a').getAttribute('href')).toBe('https://example.org');
    expect(place.querySelector('table')).toBe(table);
    expect(removed).not.toContain(table);
  });

  test('a definition does not take an image to another document', () => {
    const stream = new Stream(place);
    write(stream, ['![a](https://example.com/a.png) [link][ref]\n\nIntro\n']);
    const image = place.querySelector('img');
    const pages = [];
    const put = Element.prototype.replaceWith;
    const putNote = CharacterData.prototype.replaceWith;
    const note = (original) => function(...nodes) {
      if (nodes.includes(image)) pages.push(this.ownerDocument);
      return original.apply(this, nodes);
    };
    jest.spyOn(Element.prototype, 'replaceWith').mockImplementation(note(put));
    jest.spyOn(CharacterData.prototype, 'replaceWith').mockImplementation(note(putNote));
    write(stream, ['\n[ref]: https://example.org\n\nEnd\n']);
    jest.restoreAllMocks();
    expect(place.querySelector('img')).toBe(image);
    expect(pages).toEqual([document]);
  });

  test('a line end in two characters is one', () => {
    const stream = new Stream(place);
    write(stream, ['one\r', '\n\r\ntwo\r\n']);
    expect(place.innerHTML).not.toContain('\r');
    expect([...place.querySelectorAll('p')].map((p) => p.textContent)).toEqual(['one', 'two']);
  });

  test('shows all of the text when a part cannot be drawn', () => {
    const stream = new Stream(place);
    jest.spyOn(console, 'error').mockImplementation(() => {});
    jest.spyOn(window.MarkdownRenderer, 'render').mockImplementationOnce(() => { throw new Error('no'); });
    write(stream, ['First\n\nSecond\n']);
    expect(place.textContent).toContain('First');
    expect(place.textContent).toContain('Second');
  });

  test('draws nothing more in a card that was hidden', () => {
    document.body.innerHTML = '<div class="card"><div class="card-text"></div></div>';
    const drawn = jest.fn();
    const stream = new Stream(document.querySelector('.card-text'), drawn);
    stream.add('![a](https://example.com/a.png)\n\nOld\n');
    document.querySelector('.card').style.display = 'none';
    frame();
    expect(drawn).not.toHaveBeenCalled();
    expect(document.querySelector('.card-text').textContent).toBe('');
    expect(stream.holds(document.querySelector('.card-text'))).toBe(false);
  });

  test('reads a long part that cannot be finished once', () => {
    const read = jest.spyOn(window.MarkdownRenderer, 'mathRanges');
    expect(Stream.finishedLength('<details>\n\n' + 'para\n\n'.repeat(300))).toBe(0);
    expect(read).toHaveBeenCalledTimes(1);
  });

  test('leaves finished blocks alone', () => {
    const stream = new Stream(place);
    write(stream, ['First.\n\nSecond\n']);
    const first = place.querySelector('p');
    write(stream, ['one.\n\nThird\n']);
    expect(place.querySelector('p')).toBe(first);
    expect([...place.querySelectorAll('p')].map((p) => p.textContent)).toEqual(['First.', 'Second\none.', 'Third']);
  });

  test('draws once for the pieces of one frame', () => {
    const drawn = jest.fn();
    const stream = new Stream(place, drawn);
    stream.add('a'); stream.add('b'); stream.add('c');
    expect(place.textContent).toBe('');
    frame();
    expect(drawn).toHaveBeenCalledTimes(1);
    expect(place.textContent.trim()).toBe('abc');
  });

  test('a link works once its block is finished', () => {
    const stream = new Stream(place);
    write(stream, ['See https://example.com/pa']);
    expect(place.querySelector('a').hasAttribute('href')).toBe(false);
    write(stream, ['ge now.\n\nNext\n']);
    expect(place.querySelector('a').getAttribute('href')).toBe('https://example.com/page');
  });

  test('an image comes once its block is finished', () => {
    const stream = new Stream(place);
    write(stream, ['See ![a](https://example.com/a.png) and']);
    expect(place.querySelector('img')).toBeNull();
    write(stream, [' more.\n\nNext\n']);
    expect(place.querySelectorAll('img[src="https://example.com/a.png"]')).toHaveLength(1);
  });

  test.each([
    ['a style', '<span style="background-image:url(https://example.com/a.png)">word</span> and'],
    ['an escaped style', '<span style="background:u\\72l(https://example.com/a.png)">word</span> and'],
    ['a table', '<table background="https://example.com/a.png"><tr><td>word</td></tr></table>'],
    ['a drawing', '<svg><image href="https://example.com/a.png"></image></svg> and'],
    ['a link in a drawing', '<svg><a xlink:href="https://example.com/a.png"><text>word</text></a></svg> and']
  ])('%s loads nothing until its block is finished', (_name, text) => {
    const stream = new Stream(place);
    write(stream, [text]);
    expect(place.innerHTML).not.toContain('example.com');
    write(stream, ['\n\nNext\n\nend\n']);
    expect(place.innerHTML).toContain('example.com');
  });

  test('cleans what it draws', () => {
    const stream = new Stream(place);
    write(stream, ['<img src="x" onerror="alert(1)"> <script>alert(1)</script>\n\n[a](javascript:alert(1))\n\nend\n']);
    expect(place.innerHTML).not.toMatch(/onerror|<script|href="javascript/);
  });

  test('draws nothing more once the place is cleared', () => {
    const stream = new Stream(place);
    write(stream, ['before the tool']);
    stream.add(' and after');
    place.innerHTML = '';
    expect(stream.holds(place)).toBe(false);
    stream.drawnAt = -Infinity;
    frame();
    expect(place.innerHTML).toBe('');
  });

  test('waits while its text is selected', () => {
    const stream = new Stream(place);
    write(stream, ['some words']);
    window.getSelection().selectAllChildren(place.querySelector('p'));
    write(stream, [' more']);
    expect(place.textContent.trim()).toBe('some words');
    window.getSelection().removeAllRanges();
    frame();
    expect(place.textContent.trim()).toBe('some words more');
  });

  test('what was opened stays open', () => {
    const stream = new Stream(place);
    write(stream, ['<details><summary>More</summary>\n\nInside']);
    place.querySelector('details').open = true;
    write(stream, [' it']);
    expect(place.querySelector('details').open).toBe(true);
  });

  test('a formula waits until it is whole, a price does not', () => {
    const stream = new Stream(place);
    write(stream, ['So \\(a +']);
    expect(place.textContent.trim()).toBe('So');
    write(stream, [' b\\) costs $5']);
    expect(place.querySelectorAll('.katex')).toHaveLength(1);
    expect(place.textContent).toContain('costs $5');
  });
});

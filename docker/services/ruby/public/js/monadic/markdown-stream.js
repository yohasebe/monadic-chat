/**
 * Draws a reply as Markdown while it is being written.
 *
 * Blocks that are finished are drawn once and left alone; only the last one
 * is drawn again, once per frame at most. What the last line leaves open is
 * closed for display, and a formula waits until it is whole. Diagrams and
 * scores stay as their source: the finished card draws them.
 *
 * What is drawn goes straight into the card's text, as in a finished card.
 */
(function() {
  'use strict';

  // The longest last line that is worth completing while it is written.
  const LONGEST_LINE = 4000;
  // The longest formula that is waited for; a longer one is shown as text.
  const LONGEST_FORMULA = 4000;
  const LONGEST_PHRASE = 500;
  // The longest code that is colored before the reply is finished.
  const LONGEST_COLORED = 10000;

  // A line that so far holds only the mark of a heading, list, checkbox,
  // fence, rule or table says nothing yet, and could still change the line
  // above it.
  const ONLY_A_MARK = /^(#{1,6}|[*+=_]+|[\s|:-]+|([-*+]|\d{1,9}[.)])\s+(\[[ xX]?\]?|\*+|_+|`+|~+)|\d{1,9}[.)]|>|`{1,2}|`{3,}[^`]*|~+)$/;
  // A number under a numbered list may be the mark of its next item.
  const NUMBERED = /(^|\n)[ \t]*\d{1,9}[.)] [^\n]*\n([ \t]*\n)?$/;
  // A tag that has only half arrived.
  const HALF_A_TAG = /<\/?$|<\/?(?:a|abbr|b|big|blockquote|br|code|dd|del|details|div|dl|dt|em|h[1-6]|hr|i|img|ins|kbd|li|mark|ol|p|pre|q|rp|rt|ruby|s|small|span|strong|sub|summary|sup|table|tbody|td|th|thead|tr|u|ul|video|audio|source)(?:\s+[\w-]+\s*=\s*(?:"[^"]*"|'[^']*'))*(?:\s+[\w-]*(?:\s*=\s*(?:"[^"]*|'[^']*)?)?|\s*\/)?$/i;
  // What makes the page load something from inside an attribute.
  const LOADS = /url\s*\(|image-set\s*\(|\\/i;
  const VOID_TAG = /^(br|hr|img|input|source|track|wbr|col)$/i;

  const renderer = () => window.MarkdownRenderer;
  const parse = (text) => renderer().parser().parse(text, {});
  const saysNothing = (line) => !line.trim() || ONLY_A_MARK.test(line.trim());

  // The innermost block at the end of the text.
  function lastBlock(tokens) {
    for (let i = tokens.length - 1; i >= 0; i--) {
      if (tokens[i].nesting >= 0) return tokens[i];
    }
    return null;
  }

  const endsInCode = (text) => {
    const block = lastBlock(parse(text));
    return !!block && (block.type === 'fence' || block.type === 'code_block');
  };

  const endsInTable = (text) => {
    const tokens = parse(text).filter((token) => token.type !== 'blockquote_close' && !/^(list_item|bullet_list|ordered_list)_close$/.test(token.type));
    return tokens.length > 0 && tokens[tokens.length - 1].type === 'table_close';
  };

  // The first row of a table waits for the line that makes it a table.
  function withoutTableHead(text) {
    const start = text.lastIndexOf('\n', text.length - 2) + 1;
    const row = text.slice(start).trim();
    if (row.length < 2 || !row.startsWith('|') || !row.endsWith('|')) return text;
    return endsInTable(text) ? text : text.slice(0, start);
  }

  // Sets the code and the formulas of a line aside: "\0" stands for each. A
  // code span without its closing mark is closed; one with nothing in it yet
  // is left out.
  function setAside(line) {
    const spans = [];
    const mark = /\\\([\s\S]*?\\\)|\\\[[\s\S]*?\\\]|\$\$[\s\S]+?\$\$|\$(?![\s$])[^\n$]*?[^\s\\$]\$(?!\d|\$)|\\.|`+/g;
    let text = '';
    let from = 0;
    let found;
    while ((found = mark.exec(line))) {
      const what = found[0];
      let end = mark.lastIndex;
      if (what[0] === '\\' && what.length === 2) continue;
      text += line.slice(from, found.index);
      if (what[0] === '`') {
        const close = line.indexOf(what, end);
        if (close < 0) {
          const code = line.slice(end);
          if (code) {
            spans.push(what + code + (code.endsWith('`') ? ' ' : '') + what);
            text += '\0';
          }
          return { text, spans };
        }
        end = close + what.length;
      }
      spans.push(line.slice(found.index, end));
      text += '\0';
      mark.lastIndex = from = end;
    }
    return { text: text + line.slice(from), spans };
  }

  function shownLength(line) {
    const length = (tokens) => tokens.reduce((sum, token) =>
      sum + (token.children ? length(token.children) : token.content.length), 0);
    return length(renderer().parser().parseInline(renderer().spaceEmphasis(line), {}));
  }

  function closeEmphasis(line) {
    const open = [];
    const mark = /\\.|\*+|~+|_+/g;
    let found;
    while ((found = mark.exec(line))) {
      const run = found[0];
      const after = line[mark.lastIndex];
      if (run[0] === '\\') continue;
      if (open[open.length - 1] === run) {
        open.pop();
      } else if (after === undefined) {
        // Half of a closing mark, or an opening one with nothing after it.
        line = line.slice(0, found.index);
      } else if (/\S/.test(after)) {
        open.push(run);
      }
    }
    if (!open.length) return line;
    // Whether a mark opens anything depends on what surrounds it, so the
    // parser decides: the closing marks stay only if they were used up.
    const kept = line.trimEnd();
    const closed = kept + open.reverse().join('');
    return shownLength(closed) < shownLength(kept) ? closed : line;
  }

  // The text as it is to be drawn now: what the last line leaves open is
  // closed, so it looks the way it will once the rest has arrived.
  function completeMarkdown(text) {
    const formula = openFormula(renderer().mathRanges(text).rest, parse(text));
    if (formula >= 0) text = text.slice(0, formula);

    const start = text.lastIndexOf('\n') + 1;
    const before = text.slice(0, start);
    const last = text.slice(start);
    if (last.length > LONGEST_LINE || last.includes('\0')) return text;

    if (endsInCode(text)) {
      // A closing fence that has only half arrived.
      return /^[\s>]*(`+|~+)$/.test(last.trimEnd()) ? before : text;
    }
    if (saysNothing(last) || (/^\s*\d{1,9}$/.test(last) && NUMBERED.test(before))) return withoutTableHead(before);

    // A link shows its text while the address arrives.
    const { text: words, spans } = setAside(last);
    const line = closeEmphasis(words
      .replace(/!\[[^\]\n]*(\]\([^)\n]*|\])?$/, '')
      .replace(/(^|[^\\])\[([^\]\n]*)(\]\([^)\n]*|\]\[?|)$/, '$1$2')
      .replace(HALF_A_TAG, ''))
      .replace(/\0/g, () => spans.shift());
    if (saysNothing(line)) return withoutTableHead(before);
    if (/^\s*\|(\s|$)/.test(line) && !endsInTable(before + line)) return before;
    return before + line;
  }

  // Where the formula begins that the text ends in; -1 if it ends in none. A
  // $$ or \[ on a line of its own is waited for; any other mark only within
  // its paragraph. Neither is when a bracket without its backslash closes it (an
  // escaped bracket). A single $ is waited for near the end of the last line.
  // With mayBe, any formula that could still get its end counts: its text is
  // shown, but not yet finished.
  function openFormula(rest, tokens, mayBe = false) {
    const code = tokens.filter((token) => token.type === 'code_block' && token.map).map((token) => token.map);
    const mark = /\$\$|\\\[|\\\(|(?<![\\$])\$(?![\s$\d])(?=[^\n$]{0,200}$)/g;
    let line = 0;
    let counted = 0;
    let found;
    while ((found = mark.exec(rest))) {
      while ((counted = rest.indexOf('\n', counted)) >= 0 && counted < found.index) { line++; counted++; }
      if (counted < 0) counted = rest.length;
      if (code.some(([from, to]) => line >= from && line < to)) continue;
      const lineStart = rest.lastIndexOf('\n', found.index) + 1;
      const inside = rest.slice(mark.lastIndex);
      const waits = mayBe || (/^(\$\$|\\\[)$/.test(found[0]) && !rest.slice(lineStart, found.index).trim() && /^[ \t]*(\n|$)/.test(inside));
      if (inside.length > (waits ? LONGEST_FORMULA : LONGEST_PHRASE)) continue;
      if (!mayBe && ((!waits && /\n[ \t]*\n/.test(inside)) || closesPlainly(inside, found[0]))) continue;
      return found.index;
    }
    return -1;
  }

  // Whether a bracket without a backslash closes the one that is open.
  function closesPlainly(inside, mark) {
    const pair = { '\\[': '[]', '\\(': '()' }[mark];
    if (!pair) return false;
    let depth = 0;
    for (const what of inside.match(/\\.|[\s\S]/g) || []) {
      if (what === pair[0]) depth++;
      else if (what === pair[1] && --depth < 0) return true;
    }
    return false;
  }

  // The change in the number of open HTML elements that a token makes.
  function tagDepth(token) {
    if (token.children) return token.children.reduce((sum, child) => sum + tagDepth(child), 0);
    if (token.type !== 'html_block' && token.type !== 'html_inline') return 0;
    let depth = 0;
    for (const [, close, name] of token.content.matchAll(/<(\/?)([a-z][a-z0-9]*)\b[^>]*>/gi)) {
      if (!VOID_TAG.test(name)) depth += close ? -1 : 1;
    }
    return depth;
  }

  // How much of the text is finished: the blocks that are followed by a whole
  // line of another one, with no HTML element and no formula left open.
  function finishedLength(text) {
    const whole = text.slice(0, text.lastIndexOf('\n') + 1);
    if (!whole || whole.includes('\0')) return 0; // the parser would count other places
    const tokens = parse(whole);
    const lineStarts = [0];
    for (let at = whole.indexOf('\n'); at >= 0; at = whole.indexOf('\n', at + 1)) lineStarts.push(at + 1);

    const { ranges, rest } = renderer().mathRanges(whole);
    const open = openFormula(rest, tokens, true);
    let depth = 0;
    let finished = 0;
    let range = 0;
    for (const token of tokens) {
      if (token.level === 0 && token.nesting >= 0 && token.map && depth <= 0) {
        const at = lineStarts[token.map[0]];
        if (open >= 0 && at > open) break;
        while (range < ranges.length && ranges[range][1] <= at) range++;
        if (range >= ranges.length || ranges[range][0] >= at) finished = at;
      }
      depth += tagDepth(token);
    }
    return finished;
  }

  class MarkdownStream {
    /**
     * @param {HTMLElement} place - where the reply is drawn
     * @param {Function} [onDraw] - called after each drawing
     */
    constructor(place, onDraw) {
      this.place = place;
      this.onDraw = onDraw;
      this.source = '';   // the part that is drawn again each time
      this.live = [];     // its nodes
      this.parts = [];    // the finished parts: { text, nodes, names }
      this.env = { references: {} }; // the link definitions in them
      this.waiting = '';  // what has arrived since the last drawing
      this.asked = false;
      this.cost = 0;
      this.drawnAt = -Infinity;
      // Goes away with the text when the place is cleared for another reply.
      this.mark = document.createComment('');
      place.replaceChildren(this.mark);
    }

    // Whether the place still shows this reply.
    holds(place) {
      return this.place === place && this.mark.parentNode === place;
    }

    static available() {
      return !!(window.MarkdownRenderer && typeof window.MarkdownRenderer.parser === 'function' &&
        window.MarkdownRenderer.parser() && typeof window.sanitizeModelHtml === 'function' &&
        typeof window.requestAnimationFrame === 'function');
    }

    add(text) {
      this.waiting += text.replace(/\r/g, '');
      this.ask();
    }

    ask() {
      if (this.asked) return;
      this.asked = true;
      window.requestAnimationFrame(() => {
        this.asked = false;
        // Taken away or cleared meanwhile, or hidden because the reply was
        // stopped: nothing more to draw.
        const card = this.place.closest('.card');
        if (!this.place.isConnected || (card && card.style.display === 'none')) this.mark.remove();
        if (!this.holds(this.place)) return;
        if (this.ready()) this.draw();
        else this.ask();
      });
    }

    // Leaves the page time for other work when a block is slow to draw, and
    // does not take away text that is being selected.
    ready() {
      const selection = window.getSelection && window.getSelection();
      if (selection && selection.rangeCount && !selection.isCollapsed) {
        const range = selection.getRangeAt(0);
        if (this.live.some((node) => range.intersectsNode(node))) return false;
      }
      return performance.now() - this.drawnAt >= this.cost * 4;
    }

    draw() {
      const start = performance.now();
      this.source += this.waiting;
      const newLine = this.waiting.includes('\n');
      this.waiting = '';
      let part = null;
      let live;
      try {
        const finished = newLine ? finishedLength(this.source) : 0;
        if (finished) part = this.settle(this.source.slice(0, finished));
        this.source = this.source.slice(finished);
        live = this.nodes(completeMarkdown(this.source), true);
      } catch (e) {
        console.error('[MarkdownStream] drawn as text:', e);
        live = [document.createTextNode(this.source)];
      }
      const settled = part ? part.nodes : [];
      this.keepOpen(this.live, settled.concat(live));
      this.live.forEach((node) => node.remove());
      this.place.append(...settled, ...live);
      this.live = live;
      this.drawnAt = performance.now();
      this.cost = this.drawnAt - start;
      if (this.onDraw) this.onDraw();
    }

    // A finished part of the reply, with the names in brackets in it: each may
    // be a link that is defined further down.
    settle(text) {
      const { normalizeReference } = renderer().parser().utils;
      const known = new Set(Object.keys(this.env.references));
      const part = { text, nodes: this.nodes(text, false) };
      part.names = new Set(Array.from(text.matchAll(/\[([^[\]]+)\]/g), (match) => normalizeReference(match[1])));
      const added = Object.keys(this.env.references).filter((name) => !known.has(name));
      if (added.length) {
        this.parts.filter((earlier) => added.some((name) => earlier.names.has(name))).forEach((earlier) => this.redraw(earlier));
      }
      this.parts.push(part);
      return part;
    }

    // A block that is still the same stays where it is, and so do the images
    // and players of one that is not: drawn again, or taken to the template,
    // they would be loaded again.
    redraw(part) {
      const shown = part.nodes;
      const nodes = this.nodes(part.text, false);
      if (nodes.length !== shown.length) return;
      part.nodes = nodes.map((node, i) => {
        const old = shown[i];
        if (old.isEqualNode(node)) return old;
        const kept = this.setMediaAside(old, node);
        this.keepOpen([old], [node]);
        old.replaceWith(node);
        kept.forEach(([place, media]) => place.replaceWith(media));
        return node;
      });
    }

    // Leaves a mark in the new block for each image or player it shares with
    // the old one.
    setMediaAside(before, after) {
      if (before.nodeType !== 1 || after.nodeType !== 1) return [];
      const shown = [...before.querySelectorAll('img, video, audio')];
      return [...after.querySelectorAll('img, video, audio')].flatMap((media) => {
        const i = shown.findIndex((old) => old.isEqualNode(media));
        if (i < 0) return [];
        const place = document.createComment('');
        media.replaceWith(place);
        return [[place, shown.splice(i, 1)[0]]];
      });
    }

    nodes(markdown, unfinished) {
      // The definitions of a finished part stay; those of the part that is
      // being written may still change.
      const env = unfinished ? { references: { ...this.env.references } } : this.env;
      // A template loads nothing until its nodes are on the page.
      const template = document.createElement('template');
      template.innerHTML = window.sanitizeModelHtml(renderer().render(markdown, env));
      const part = template.content;
      if (window.SyntaxHighlight && typeof window.hljs !== 'undefined') {
        part.querySelectorAll('pre').forEach((block) => {
          const code = block.querySelector('code');
          if (!code || code.textContent.length > LONGEST_COLORED) return;
          // Without a language it would be guessed anew at each drawing.
          if (!unfinished || /\blanguage-/.test(code.className)) window.SyntaxHighlight.apply(block);
        });
      }
      // An address may still be growing, and what is drawn again would be
      // loaded again: links work, and images and players come, once their
      // block is finished.
      if (unfinished) {
        part.querySelectorAll('img, video, audio, image, feImage').forEach((media) => media.remove());
        part.querySelectorAll('*').forEach((element) => {
          Array.from(element.attributes).forEach((attribute) => {
            if (/^(href|background)$/.test(attribute.localName) || LOADS.test(attribute.value)) element.removeAttributeNode(attribute);
          });
        });
      }
      return Array.from(part.childNodes);
    }

    // What the reader has opened stays open when it is drawn again.
    keepOpen(before, after) {
      const details = (list) => list.flatMap((node) => node.nodeType !== 1 ? []
        : [...(node.matches('details') ? [node] : []), ...node.querySelectorAll('details')]);
      const opened = details(before).map((element) => element.open);
      details(after).forEach((element, i) => { if (i in opened) element.open = opened[i]; });
    }
  }

  MarkdownStream.completeMarkdown = completeMarkdown;
  MarkdownStream.finishedLength = finishedLength;
  window.MarkdownStream = MarkdownStream;

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = MarkdownStream;
  }
})();

// The components in view of an application, in document order (main frame, no
// shadow trees): run by components.rb in a world of its own beside the page's.
// clip: what of a box is within the view and every ancestor that clips.
// on: whether el, or something in it, is what is seen at (x, y).
// textOf: the text of a text node that can be seen, character by character
// when only a part of it can. words: that of all under el, without what is
// inside a control, a field or an editable text (skip); own: nor what is in
// a block of its own, which is told by itself. ink: the box of the text
// words gave, not of its whole line.
(function (limits) {
  var vv = window.visualViewport;
  var vw = vv.width, vh = vv.height;
  var out = [], visited = 0, looks = 0, ink = null;
  var CONTROL = 'button, [role=button], summary, a[href], [role=link], select, textarea, input, [role=checkbox], [role=radio], [role=switch], canvas, img, svg, video, option, datalist, script, style, noscript, template';
  function skip(el) { return el.matches(CONTROL) || editable(el); }
  function editable(el) { return el.isContentEditable; }
  function shown(el) {
    for (var e = el; e; e = e.parentElement) {
      var s = getComputedStyle(e);
      if (s.display === 'none' || parseFloat(s.opacity) < 0.05) return false;
      if (/opacity\(0(%|\.0+)?\)/.test(s.filter)) return false;
      if (e === el && s.visibility !== 'visible') return false;
    }
    return true;
  }
  function inked(el) {
    var s = getComputedStyle(el);
    if (parseFloat(s.fontSize) < 1) return false;
    if (s.webkitTextSecurity && s.webkitTextSecurity !== 'none') return false;
    // The alpha: the fourth of rgba(), or what follows the / of any other.
    var m = /^rgba\((?:[^,]*,){3}([^)]*)\)$/.exec(s.webkitTextFillColor) || /\/([^)]*)\)$/.exec(s.webkitTextFillColor);
    return !(m && parseFloat(m[1]) < 0.05);
  }
  function clip(el, r) {
    var b = { l: Math.max(r.left, 0), t: Math.max(r.top, 0), r: Math.min(r.right, vw), b: Math.min(r.bottom, vh) };
    for (var e = el; e && e !== document.documentElement; e = e.parentElement) {
      var s = getComputedStyle(e);
      if (e !== document.body && (s.overflowX !== 'visible' || s.overflowY !== 'visible')) {
        var c = e.getBoundingClientRect();
        b.l = Math.max(b.l, c.left); b.t = Math.max(b.t, c.top); b.r = Math.min(b.r, c.right); b.b = Math.min(b.b, c.bottom);
      }
      if (s.position === 'fixed') break;
    }
    return b.r - b.l >= 1 && b.b - b.t >= 1 ? b : null;
  }
  function on(el, x, y) {
    var hit = document.elementFromPoint(x, y);
    if (!hit) return false;
    if (hit === el || el.contains(hit)) return true;
    return hit.contains(el) && getComputedStyle(el).pointerEvents === 'none';
  }
  function whole(r, b) { return b && r.left >= b.l - 1 && r.top >= b.t - 1 && r.right <= b.r + 1 && r.bottom <= b.b + 1; }
  function readable(el, r) {
    if (r.width <= 0 || r.height <= 0) return false;
    var b = clip(el, r);
    // Its ends too: a cover may leave only its middle.
    var y = (r.top + r.bottom) / 2, end = Math.min(2, r.width / 4);
    return !!b && whole(r, b) && on(el, (r.left + r.right) / 2, y) && on(el, r.left + end, y) && on(el, r.right - end, y);
  }
  function inline(el) { return /^inline/.test(getComputedStyle(el).display); }
  function inkOf(node) {
    var range = document.createRange();
    range.selectNodeContents(node);
    var r = range.getBoundingClientRect();
    if (!ink) ink = { left: r.left, top: r.top, right: r.right, bottom: r.bottom };
    ink.left = Math.min(ink.left, r.left); ink.top = Math.min(ink.top, r.top);
    ink.right = Math.max(ink.right, r.right); ink.bottom = Math.max(ink.bottom, r.bottom);
  }
  function textOf(node) {
    var el = node.parentElement;
    if (!node.data.trim() || !shown(el) || !inked(el)) return '';
    var range = document.createRange();
    range.selectNodeContents(node);
    var rects = Array.from(range.getClientRects());
    if (rects.length && rects.length <= 8 && node.data.length <= limits.text * 2 && rects.every(function (r) { return r.width <= 0 || readable(el, r); })) return node.data;
    var got = '', i = 0;
    for (var c of node.data) {
      if (got.length > limits.text * 2 || ++looks > limits.characters) break;
      range.setStart(node, i); i += c.length; range.setEnd(node, i);
      if (!c.trim()) { got += ' '; continue; }
      var r = range.getClientRects()[0];
      if (r && readable(el, r)) got += c;
    }
    return got;
  }
  function words(el, own) {
    var got = '';
    for (var n of el.childNodes) {
      if (got.length > limits.text * 2) break;
      if (n.nodeType === 3) {
        var said = textOf(n);
        if (said.trim()) inkOf(n);
        got += said;
      } else if (n.nodeType === 1 && !skip(n) && !(own && !inline(n))) {
        var gap = getComputedStyle(n).display === 'inline' ? '' : ' ';
        got += gap + words(n, own) + gap;
      }
    }
    return got;
  }
  function kindOf(el) {
    var tag = el.localName, role = el.getAttribute('role'), type = tag === 'input' ? el.type : '';
    // What can hold what the user typed is told by what it is, not its role.
    if (editable(el)) return 'input';
    if (type === 'hidden') return null;
    if (/^(submit|button|reset|image)$/.test(type)) return 'button';
    if (/^(checkbox|radio)$/.test(type)) return 'checkbox';
    if (tag === 'input' || tag === 'textarea') return 'input';
    if (tag === 'select') return 'select';
    if (tag === 'button' || tag === 'summary' || role === 'button') return 'button';
    if (/^(checkbox|radio|switch)$/.test(role || '')) return 'checkbox';
    if ((tag === 'a' && el.hasAttribute('href')) || role === 'link') return 'link';
    if (tag === 'canvas') return 'canvas';
    if (tag === 'img' || tag === 'svg' || tag === 'video') return 'image';
    return null;
  }
  function labels(el) {
    var got = '';
    for (var l of (el.labels || [])) if (!editable(l)) got += ' ' + words(l);
    return got;
  }
  function put(kind, el, text, box) {
    if (!shown(el)) return false;
    var b = clip(el, box || el.getBoundingClientRect());
    if (!b) return false;
    var w = b.r - b.l, h = b.b - b.t;
    var spots = [[0.5, 0.5], [0.2, 0.5], [0.8, 0.5], [0.5, 0.2], [0.5, 0.8]];
    if (!spots.some(function (s) { return on(el, b.l + w * s[0], b.t + h * s[1]); })) return false;
    out.push({ kind: kind, text: String(text).slice(0, limits.text * 4), disabled: !!(el.matches(':disabled') || el.getAttribute('aria-disabled') === 'true'), x: b.l, y: b.t, w: w, h: h });
    return true;
  }
  // told: what of el is told already: 'all', its 'own' words, or ''.
  function walk(el, told) {
    if (out.length >= limits.read || ++visited > limits.elements) return;
    if (/^(script|style|noscript|template|head|iframe|object|embed)$/.test(el.localName)) return;
    var kind = kindOf(el);
    if (kind) {
      var text = '';
      if (kind === 'button') text = el.localName === 'input' ? (inked(el) && el.type !== 'image' ? el.value : '') : words(el);
      else if (kind === 'link') text = words(el);
      else if (kind === 'checkbox') text = labels(el) || (el.localName === 'input' ? '' : words(el));
      else if (kind === 'select') text = labels(el);
      else if (kind === 'input') text = labels(el) + (el.localName && el.matches('input:placeholder-shown, textarea:placeholder-shown') && inked(el) ? ' ' + el.placeholder : '');
      put(kind, el, text);
      return;
    }
    var direct = !told && Array.from(el.childNodes).some(function (n) { return n.nodeType === 3 && n.data.trim(); });
    var heading = /^h[1-6]$/.test(el.localName);
    if (!told && (direct || heading)) {
      ink = null;
      var said = words(el, !heading);
      if (said.trim() && put(heading ? 'heading' : 'text', el, said, ink)) told = heading ? 'all' : 'own';
    }
    for (var child of el.children) walk(child, told === 'own' && !inline(child) ? '' : told);
  }
  if (document.body) walk(document.body, '');
  return { view: { w: vw, h: vh, x: vv.offsetLeft, y: vv.offsetTop, scale: vv.scale }, components: out };
})

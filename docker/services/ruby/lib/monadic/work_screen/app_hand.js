/**
 * Finds the parts of a web application the AI made and tells what became of
 * them, while the server operates it (AppHand). Runs in a world of its own
 * beside the page's: the page can neither see nor replace anything here, and
 * nothing is written into the page but the value of a field (choose, put).
 *
 * The value of this script is the object of functions the server calls by
 * name; what the model wrote comes as their arguments only.
 */
(function () {
  'use strict';

  const PARTS = 500;
  const ELEMENTS = 5000;
  const NAME_CHARS = 200;
  const NEAR_CHARS = 80;
  const SAME_ID = 20;
  const PAGE_CHARS = 200000;
  const CONTROL = 'a[href], area[href], button, input, select, textarea, summary, [contenteditable], [role], [onclick], [tabindex]';
  const PRESSED_ROLES = ['button', 'link', 'checkbox', 'radio', 'switch', 'tab', 'option', 'treeitem',
    'menuitem', 'menuitemcheckbox', 'menuitemradio'];
  const BUTTONS = ['button', 'submit', 'reset', 'image'];
  const SET = ['range', 'date', 'time', 'datetime-local', 'month', 'week', 'color'];

  let parts = [];
  let before = { lines: new Map(), sign: 0 };
  let given = null;
  const secrets = new WeakSet();

  const clean = (text) => String(text === null || text === undefined ? '' : text).replace(/\s+/g, ' ').trim();
  const isField = (el) => ['input', 'select', 'textarea'].includes(el.localName);

  // The text in an element, without that of the fields and scripts in it.
  function textIn(el) {
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, (node) =>
      node.nodeType === Node.ELEMENT_NODE
        ? (node.matches('select, textarea, button, script, style') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP)
        : NodeFilter.FILTER_ACCEPT);
    const texts = [];
    while (walker.nextNode()) texts.push(walker.currentNode.data);
    return clean(texts.join(' '));
  }

  // [what it is, the action it is for], or null for what is not operated.
  function kindOf(el) {
    const tag = el.localName;
    const type = tag === 'input' ? el.type : '';
    if (tag === 'select') return el.multiple ? ['list of several choices', ''] : ['select', 'choose'];
    if (tag === 'textarea') return ['text field', 'fill'];
    if (type === 'hidden') return null;
    if (BUTTONS.includes(type)) return ['button', 'press'];
    if (type === 'checkbox' || type === 'radio') return [type, 'press'];
    if (type === 'file') return ['file field', ''];
    if (SET.includes(type)) return [`${type} field`, 'set'];
    if (tag === 'input') return ['text field', 'fill'];
    if (el.isContentEditable) return el.parentElement && el.parentElement.isContentEditable ? null : ['text field', 'fill'];
    if ((tag === 'a' || tag === 'area') && el.hasAttribute('href')) return ['link', 'press'];
    if (tag === 'button' || tag === 'summary') return ['button', 'press'];
    const role = clean(el.getAttribute('role')).toLowerCase();
    if (PRESSED_ROLES.includes(role)) return [role, 'press'];
    if (el.hasAttribute('onclick') || el.hasAttribute('tabindex')) return ['element', 'press'];
    return null;
  }

  // An element that is only styled as one to press.
  function looksPressed(el) {
    return !el.closest(`label, ${CONTROL}`) && getComputedStyle(el).cursor === 'pointer' &&
      !(el.parentElement && getComputedStyle(el.parentElement).cursor === 'pointer');
  }

  // Every name it goes by: its label, the words on it, #id.
  function namesOf(el, does) {
    const names = Array.from(el.labels || [], textIn);
    const labelled = clean(el.getAttribute('aria-labelledby'));
    if (labelled) names.push(labelled.split(' ').map((id) => document.getElementById(id)).filter(Boolean).map(textIn).join(' '));
    names.push(el.getAttribute('aria-label'));
    if (!isField(el) && does !== 'fill') names.push(el.innerText === undefined ? el.textContent : el.innerText);
    if (el.localName === 'input' && BUTTONS.includes(el.type)) names.push(el.value, el.alt);
    const image = el.querySelector && el.querySelector('img[alt], svg title');
    if (image) names.push(image.alt || image.textContent);
    names.push(el.getAttribute('title'), el.getAttribute('placeholder'));
    return Array.from(new Set(names.map(clean).filter(Boolean)));
  }

  const isShown = (el) => el.getClientRects().length > 0 && getComputedStyle(el).visibility === 'visible';

  // What is pressed for it: itself, or its label (a checkbox is often hidden
  // behind one).
  const standsFor = (el) => [el, ...(el.labels || [])].filter(isShown);

  const isTransparent = (el) => !el.checkVisibility({ opacityProperty: true });
  const isDisabled = (el) => el.matches(':disabled') || el.getAttribute('aria-disabled') === 'true';

  // The row, group or section it is in, to tell it from others of its name.
  function nearOf(el) {
    const around = el.closest('tr, li, [role="row"], [role="listitem"], fieldset, dialog, article, section, form');
    return around ? textIn(around).slice(0, NEAR_CHARS) : '';
  }

  const cut = (text, chars) => (text.length > chars ? `${text.slice(0, chars)}…` : text);
  // A field once seen to be a password field stays one, also when the page
  // shows what it holds.
  const isSecret = (el) => {
    if (el.type === 'password') secrets.add(el);
    return secrets.has(el);
  };
  const same = (text) => clean(text).normalize('NFKC').toLowerCase();

  function chosenIn(el) {
    return Array.from(el.selectedOptions, (option) => clean(option.text)).join(', ');
  }

  // null once it is not on the page.
  function stateOf(el) {
    if (!el.isConnected) return null;
    const state = {};
    if (el.localName === 'select') state.value = cut(chosenIn(el), NAME_CHARS);
    else if (el.type === 'checkbox' || el.type === 'radio') state.checked = el.checked;
    else if (isSecret(el)) state.characters = el.value.length;
    else if (isField(el) && el.type !== 'file' && !BUTTONS.includes(el.type)) state.value = cut(el.value, NAME_CHARS);
    else if (el.isContentEditable) state.value = cut(el.innerText, NAME_CHARS);
    for (const name of ['expanded', 'pressed', 'selected', 'checked']) {
      if (name in state) continue;
      const said = el.getAttribute(`aria-${name}`);
      if (said !== null) state[name] = said.slice(0, 10);
    }
    if (el.localName === 'summary' && el.parentElement) state.expanded = String(el.parentElement.open === true);
    if (isDisabled(el)) state.disabled = true;
    if (isField(el) && el.willValidate && !el.validity.valid) state.invalid = clean(el.validationMessage).slice(0, NAME_CHARS);
    return state;
  }

  // The lines the page shows, and what its fields hold, but for the part
  // operated (stateOf tells that), each with how often it is there; sign
  // tells whether they are the same in the same order; partial: the page has
  // more.
  function linesOf(own) {
    const lines = new Map();
    let sign = 0;
    const add = (line) => {
      if (!line) return;
      lines.set(line, (lines.get(line) || 0) + 1);
      for (const char of `${line}\n`) sign = (sign * 31 + char.codePointAt(0)) | 0;
    };
    const text = document.body ? document.body.innerText : '';
    const fields = document.querySelectorAll('input, select, textarea');
    text.slice(0, PAGE_CHARS).split('\n').forEach((line) => add(clean(line)));
    for (const el of Array.from(fields).slice(0, PARTS)) {
      if (el === own || !isShown(el) || isSecret(el) || el.type === 'file' || BUTTONS.includes(el.type)) continue;
      const state = stateOf(el);
      const value = 'checked' in state ? (state.checked ? 'on' : 'off') : state.value;
      add(`${(namesOf(el, 'fill')[0] || 'field').slice(0, NEAR_CHARS)}: ${clean(value)}`);
    }
    return { lines, sign, partial: text.length > PAGE_CHARS || fields.length > PARTS };
  }

  // The lines that from has more of than to has, chars characters at most.
  function more(from, to, chars) {
    const lines = [];
    let whole = true;
    for (const [line, times] of from) {
      if (times <= (to.get(line) || 0)) continue;
      if (chars <= 0) { whole = false; break; }
      lines.push(line.slice(0, chars));
      if (line.length > chars) whole = false;
      chars -= line.length;
    }
    return { lines, whole, left: Math.max(chars, 0) };
  }

  const textOf = (el) => (isField(el) ? el.value : el.innerText).replace(/\r\n/g, '\n').replace(/\n$/, '');
  // What a field made of the text typed into it: same, refused (it is as it
  // was, or empty), or other (it wrote it another way).
  function takenBy(el) {
    const has = textOf(el);
    if (has === given.text) return 'same';
    return has === given.had || has === '' ? 'refused' : 'other';
  }
  const elementOf = (index) => (parts[index] ? parts[index].el : null);
  const keyOf = (el) => { const kind = kindOf(el) || ['element', 'press']; return JSON.stringify([kind, namesOf(el, kind[1]), el.id]); };

  function told(el) {
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  }

  // The point to press on el: one that nothing else covers, and that is not
  // on another control inside it. at: that point only.
  function pointOn(el, part, at) {
    const pressed = (x, y) => {
      const hit = document.elementFromPoint(x, y);
      if (!hit || !el.contains(hit)) return { cover: hit };
      const inner = hit.closest(CONTROL);
      return !inner || inner === part || inner.contains(el) ? { x, y } : {};
    };
    if (at) return pressed(at.x, at.y);

    const rects = Array.from(el.getClientRects()).sort((a, b) => b.width * b.height - a.width * a.height).slice(0, 5);
    let cover = null;
    for (const rect of rects) {
      const left = Math.max(rect.left, 0);
      const top = Math.max(rect.top, 0);
      const width = Math.min(rect.right, innerWidth) - left;
      const height = Math.min(rect.bottom, innerHeight) - top;
      if (width < 1 || height < 1) continue;
      for (const [across, down] of [[0.5, 0.5], [0.1, 0.5], [0.9, 0.5], [0.5, 0.1], [0.5, 0.9]]) {
        const found = pressed(left + width * across, top + height * down);
        if ('x' in found) return found;
        cover = cover || found.cover;
      }
    }
    return { cover };
  }

  // Why the part is not to be operated, or null.
  function problemOf(index) {
    const el = elementOf(index);
    if (!el || !el.isConnected || !standsFor(el).length) return { problem: 'gone' };
    if (keyOf(el) !== parts[index].key) return { problem: 'changed' };
    if (isDisabled(el)) return { problem: 'disabled' };
    if (['fill', 'set'].includes(parts[index].kind[1]) && el.readOnly && !['range', 'color'].includes(el.type)) return { problem: 'read_only' };
    return null;
  }

  const coveredBy = (cover) => ({ problem: 'covered', by: cover ? (namesOf(cover, 'press')[0] || cover.localName).slice(0, NEAR_CHARS) : '' });

  return {
    // The parts of the page, in its order: names (those short enough to be
    // compared), shown (what it is called), kind, does (its action), near,
    // id, disabled, transparent, secret (a password field). more: there are
    // others. Those of the id target gives (#id), SAME_ID at most, are always
    // among them.
    list(target) {
      parts = [];
      const all = document.querySelectorAll('*');
      for (let i = 0; i < all.length && i < ELEMENTS && parts.length < PARTS; i++) {
        const el = all[i];
        const kind = el.matches(CONTROL) ? kindOf(el) : (looksPressed(el) ? ['element', 'press'] : null);
        if (kind && standsFor(el).length) parts.push({ el, kind });
      }
      const more = parts.length >= PARTS || all.length > ELEMENTS;
      if (more && target && /^#./.test(target)) {
        const listed = new Set(parts.map((part) => part.el));
        for (const el of Array.from(document.querySelectorAll(`[id="${CSS.escape(target.slice(1))}"]`)).slice(0, SAME_ID)) {
          const kind = kindOf(el);
          if (kind && standsFor(el).length && !listed.has(el)) parts.push({ el, kind });
        }
      }
      return {
        more,
        parts: parts.map((part) => {
          const names = namesOf(part.el, part.kind[1]);
          part.key = keyOf(part.el);
          return {
            names: names.filter((name) => name.length <= NAME_CHARS), shown: (names[0] || '').slice(0, NEAR_CHARS),
            kind: part.kind[0], does: part.kind[1], near: nearOf(part.el), id: part.el.id.length > NAME_CHARS ? '' : part.el.id,
            disabled: isDisabled(part.el), transparent: standsFor(part.el).every(isTransparent), secret: isSecret(part.el)
          };
        })
      };
    },

    // Where to press the part, scrolled to: { x, y }, or { problem } (gone,
    // changed, disabled, read_only, covered: by what).
    spot(index) {
      const problem = problemOf(index);
      if (problem) return problem;
      const el = elementOf(index);
      let cover = null;
      for (const stand of standsFor(el)) {
        stand.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
        const point = pointOn(stand, el);
        if ('x' in point) return point;
        cover = cover || point.cover;
      }
      return coveredBy(cover);
    },

    // Whether x, y is still a place to press the part at: {}, or { problem }.
    at(index, x, y) {
      const problem = problemOf(index);
      if (problem) return problem;
      const el = elementOf(index);
      const found = standsFor(el).map((stand) => pointOn(stand, el, { x, y }));
      return found.some((point) => 'x' in point) ? {} : coveredBy(found[0].cover);
    },

    // Whether what is typed now goes into the part.
    holds(index) {
      const el = elementOf(index);
      return !!el && el.isConnected && document.activeElement === el;
    },

    focus(index) {
      elementOf(index).focus();
      return this.holds(index);
    },

    selectAll(index) {
      const el = elementOf(index);
      given = { had: textOf(el) };
      if (isField(el)) el.select();
      else getSelection().selectAllChildren(el);
      return true;
    },

    // Whether what is typed now goes into the part in place of all it has.
    // A number field does not say what is selected in it.
    selected(index) {
      const el = elementOf(index);
      if (!this.holds(index)) return false;
      if (isField(el)) return el.selectionStart === null || (el.selectionStart === 0 && el.selectionEnd === el.value.length);
      const selection = getSelection();
      if (!selection.rangeCount) return false;
      const all = document.createRange();
      all.selectNodeContents(el);
      const range = selection.getRangeAt(0);
      return range.compareBoundaryPoints(Range.START_TO_START, all) <= 0 && range.compareBoundaryPoints(Range.END_TO_END, all) >= 0;
    },

    // What the field made of the text typed into it (takenBy), or gone. has:
    // what it holds, but for a password field.
    typed(index, text) {
      const el = elementOf(index);
      if (!el || !el.isConnected) return { gone: true };
      given.text = text.replace(/\r\n/g, '\n').replace(/\n$/, '');
      const taken = takenBy(el);
      if (taken === 'same') return { same: true };
      const said = { refused: taken === 'refused' };
      if (!isSecret(el)) said.has = cut(textOf(el), NAME_CHARS);
      return said;
    },

    // The options of a select that say text: how many, what there is.
    choose(index, text) {
      const el = elementOf(index);
      const options = Array.from(el.options).filter((option) => !option.disabled && !(option.parentElement.disabled));
      const found = options.filter((option) => same(option.text) === same(text));
      if (found.length !== 1) {
        return { found: found.length, options: options.slice(0, 30).map((option) => clean(option.text).slice(0, NEAR_CHARS)) };
      }
      el.focus();
      given = { chosen: clean(found[0].text) };
      found[0].selected = true;
      told(el);
      return { found: 1 };
    },

    // Gives a slider, a date or a color its value.
    put(index, value) {
      const el = elementOf(index);
      given = { value: value.toLowerCase() };
      el.focus();
      el.value = value;
      told(el);
      return true;
    },

    // Whether the part has what it was given, once the page had its say; null
    // when it is gone.
    kept(index) {
      const el = elementOf(index);
      if (!el || !el.isConnected) return null;
      if ('had' in given) return takenBy(el) !== 'refused';
      return 'chosen' in given ? chosenIn(el) === given.chosen : el.value.toLowerCase() === given.value;
    },

    state(index) {
      const el = elementOf(index);
      return el ? stateOf(el) : null;
    },

    // What the page shows now is what changed() compares with.
    mark(index) {
      before = linesOf(elementOf(index));
      return true;
    },

    // What the page shows that it did not (appeared) and shows no more
    // (gone), chars characters in all; whole: that is all of it; moved: it
    // is not what it was, if only in its order; partial: not all of the page
    // was compared.
    changed(index, chars) {
      const now = linesOf(elementOf(index));
      const gained = more(now.lines, before.lines, Math.ceil(chars * 2 / 3));
      const lost = more(before.lines, now.lines, chars - Math.ceil(chars * 2 / 3) + gained.left);
      return {
        appeared: gained.lines, gone: lost.lines, whole: gained.whole && lost.whole,
        moved: now.sign !== before.sign, partial: now.partial || before.partial, sign: now.sign
      };
    }
  };
})()

/**
 * row-menu.js
 *
 * The small menu of a row or a band in the side column ("⋯" in the Files
 * and History tabs) and the panel of a button (the filters): one at a time,
 * in the look of Bootstrap's dropdown menu. It is put on the body and
 * placed by its button (fixed), not inside the column: the column scrolls
 * and is its own layer (overflow, transform), which would cut it off.
 *
 *   RowMenu.open(button, items, opts): items are { label, icon, action,
 *     disabled, title, note, danger, checked } (or 'divider'). note: a line
 *     under the label. checked: one of a set, marked when true. ↑ and ↓ move
 *     between them, Enter or Space runs one, Esc or Tab closes. opts.restore:
 *     where the focus goes back when the button is gone (its list was drawn
 *     anew). opts.search { label, none }: a field over a long set of choices
 *     that shows those whose label or entry.words hold what is typed.
 *   RowMenu.openPanel(button, node): node (a form) is shown as it is; Esc
 *     closes. Changes in it act at once (no Apply).
 *   RowMenu.close()
 *
 * It closes on a click outside, on Esc or Tab, when the page or a column
 * scrolls, and when the window is resized. When the focus was in it, it
 * goes back to its button (or to opts.restore when the button is gone); a
 * click elsewhere keeps the focus where it went.
 */
(function () {
  'use strict';

  const CHOSEN = '[aria-checked="true"], [aria-selected="true"]';

  let current = null; // { box, button, onClose }

  function element(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  // Under the button, its right edges aligned; above it when there is no
  // room below; always inside the window.
  function place(box, button) {
    const r = button.getBoundingClientRect();
    const w = box.offsetWidth;
    const h = box.offsetHeight;
    const margin = 4;
    let left = Math.min(r.right - w, window.innerWidth - w - margin);
    left = Math.max(margin, left);
    let top = r.bottom + 2;
    if (top + h > window.innerHeight - margin && r.top - h - 2 >= margin) top = r.top - h - 2;
    top = Math.max(margin, Math.min(top, window.innerHeight - h - margin));
    box.style.left = `${Math.round(left)}px`;
    box.style.top = `${Math.round(top)}px`;
  }

  function items() {
    return current ? Array.from(current.box.querySelectorAll('.dropdown-item:not(:disabled):not([hidden])')) : [];
  }

  function onKey(e) {
    // A key that belongs to an input method's conversion is not the menu's.
    if (!current || e.isComposing) return;
    if (e.key === 'Escape') {
      e.preventDefault();
      e.stopPropagation();
      close(true);
      return;
    }
    if (!current.list) return;
    const list = items();
    const at = list.indexOf(document.activeElement);
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault();
      if (!list.length) return;
      const chosen = Math.max(0, list.findIndex((item) => item.matches(CHOSEN)));
      const next = at < 0 ? chosen : (at + (e.key === 'ArrowDown' ? 1 : -1) + list.length) % list.length;
      list[next].focus();
    } else if (e.key === 'Tab') {
      // The menu is at the end of the page: the focus goes back to its
      // button rather than past everything.
      e.preventDefault();
      close(true);
    }
  }

  function onOutside(e) {
    if (!current) return;
    if (current.box.contains(e.target) || current.button.contains(e.target)) return;
    close(false);
  }

  function onMove(e) {
    if (!current) return;
    if (e && e.type === 'scroll' && current.box.contains(e.target)) return;
    close(false);
  }

  function show(button, box, list, onClose, restore) {
    close(false);
    box.classList.add('row-menu', 'dropdown-menu', 'show');
    box.style.position = 'fixed';
    box.style.margin = '0';
    box.style.maxHeight = list ? 'min(28rem, calc(100vh - 8px))' : 'calc(100vh - 8px)';
    box.style.overflowY = 'auto';
    document.body.appendChild(box);
    current = { box: box, button: button, list: list, onClose: onClose, restore: restore };
    button.setAttribute('aria-expanded', 'true');
    place(box, button);
    document.addEventListener('keydown', onKey, true);
    document.addEventListener('mousedown', onOutside, true);
    window.addEventListener('resize', onMove);
    document.addEventListener('scroll', onMove, true);
  }

  // back: the focus returns to the button (Esc, or after an item ran); it
  // does also when it was in the menu (a scroll or a resize closed it).
  function close(back) {
    if (!current) return;
    const { box, button, onClose, restore } = current;
    const focusWasIn = box.contains(document.activeElement);
    current = null;
    document.removeEventListener('keydown', onKey, true);
    document.removeEventListener('mousedown', onOutside, true);
    window.removeEventListener('resize', onMove);
    document.removeEventListener('scroll', onMove, true);
    box.remove();
    button.setAttribute('aria-expanded', 'false');
    if (back || focusWasIn) {
      if (button.isConnected && typeof button.focus === 'function') button.focus({ preventScroll: true });
      else if (typeof restore === 'function') restore();
    }
    if (typeof onClose === 'function') onClose();
  }

  // Without accents (francais finds français); the marks of other scripts,
  // which tell letters apart, stay.
  const plain = (text) => text.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();

  // The field over the choices: it shows those that hold what is typed.
  function searchField(list, words) {
    const field = element('input', 'form-control form-control-sm row-menu-search');
    field.type = 'search';
    field.placeholder = words.label;
    field.setAttribute('aria-label', words.label);
    const none = element('div', 'row-menu-none');
    none.setAttribute('role', 'status');
    list.after(none);
    field.addEventListener('input', function () {
      const typed = plain(field.value.trim());
      let shown = 0;
      list.querySelectorAll('.dropdown-item').forEach(function (item) {
        item.hidden = !item.dataset.words.includes(typed);
        if (!item.hidden) shown += 1;
      });
      none.textContent = shown ? '' : words.none;
      list.scrollTop = 0;
    });
    field.addEventListener('keydown', function (e) {
      if (e.key !== 'Enter' || e.isComposing) return;
      e.preventDefault();
      if (field.value.trim() && items()[0]) items()[0].click();
    });
    return field;
  }

  // The chosen item in the middle of its list, the others around it.
  function showChosen(list, item) {
    const l = list.getBoundingClientRect();
    const i = item.getBoundingClientRect();
    list.scrollTop += i.top - l.top - (l.height - i.height) / 2;
  }

  function open(button, entries, opts) {
    if (current && current.button === button) { close(true); return; }
    const search = opts && opts.search;
    const box = element('div');
    const list = search ? element('div', 'row-menu-list') : box;
    const name = button.getAttribute('aria-label') || button.textContent.trim() || button.title;
    list.setAttribute('role', search ? 'listbox' : 'menu');
    list.setAttribute('aria-label', name);
    if (search) {
      box.classList.add('row-menu-searched');
      box.setAttribute('role', 'dialog');
      box.setAttribute('aria-label', name);
      box.appendChild(list);
      box.prepend(searchField(list, search));
    }
    (entries || []).forEach(function (entry) {
      if (entry === 'divider') {
        list.appendChild(element('hr', 'dropdown-divider'));
        return;
      }
      const item = element('button', `dropdown-item${entry.danger ? ' row-menu-danger' : ''}`);
      item.type = 'button';
      if (search) {
        item.setAttribute('role', 'option');
        item.setAttribute('aria-selected', String(!!entry.checked));
        item.dataset.words = plain([entry.label].concat(entry.words || []).join('\n'));
      } else if (entry.checked === undefined) {
        item.setAttribute('role', 'menuitem');
      } else {
        item.setAttribute('role', 'menuitemradio');
        item.setAttribute('aria-checked', String(entry.checked));
      }
      if (entry.icon) {
        const i = element('i', `${entry.icon} me-2`);
        i.setAttribute('aria-hidden', 'true');
        item.appendChild(i);
      }
      if (entry.note) {
        item.classList.add('row-menu-noted');
        const text = element('span');
        text.append(element('span', 'row-menu-label', entry.label), element('span', 'row-menu-note', entry.note));
        item.appendChild(text);
      } else {
        item.appendChild(document.createTextNode(entry.label));
      }
      if (entry.checked !== undefined) {
        const mark = element('i', 'fa-solid fa-check row-menu-check');
        mark.setAttribute('aria-hidden', 'true');
        item.appendChild(mark);
      }
      if (entry.title) item.title = entry.title;
      item.disabled = !!entry.disabled;
      item.addEventListener('click', function () {
        close(true);
        if (typeof entry.action === 'function') entry.action();
      });
      list.appendChild(item);
    });
    show(button, box, true, null, opts && opts.restore);
    const first = box.querySelector(CHOSEN) || items()[0];
    if (search) box.style.width = `${box.offsetWidth}px`; // as it is while the list gets shorter
    if (first) showChosen(list, first);
    // On a touch screen the field would bring up the keyboard over the list.
    const touch = typeof window.matchMedia === 'function' && window.matchMedia('(pointer: coarse)').matches;
    const start = search && !touch ? box.querySelector('.row-menu-search') : first;
    if (start) start.focus({ preventScroll: true });
  }

  function openPanel(button, node, onClose) {
    if (current && current.button === button) { close(true); return; }
    const box = element('div', 'row-menu-panel');
    box.appendChild(node);
    show(button, box, false, onClose);
    const first = box.querySelector('select, input, button');
    if (first) first.focus({ preventScroll: true });
  }

  function isOpen() {
    return !!current;
  }

  const api = { open: open, openPanel: openPanel, close: close, isOpen: isOpen };
  window.RowMenu = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();

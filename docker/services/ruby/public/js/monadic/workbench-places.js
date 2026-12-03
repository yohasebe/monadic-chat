/**
 * The work screen's present desk (workbench.js fills it): what is on the
 * desk now, Now and Latest in one list (each item tagged with who placed
 * it and when), and under it a drawer of what was put away. Earlier turns'
 * desks are shown from their cards in the conversation, not here. Each is a
 * panel as the side column's others are (rounded, shaded), with a head and
 * a body that scrolls on its own; the drawer folds by hand (kept for the
 * next page, folded at first) and has a box that narrows its rows by name.
 *
 * WorkbenchPlaces.build(container, t) → places:
 * - places.regions[name] (desk, stash): { root, head, body, title, count, name }
 * - places.fill(counts, info): counts { current: n, latest: n, previous: n, stash: n };
 *   info { limit, empty: { text, icon, action: { label, run, disabled }, drop } (what an
 *   empty desk says; drop: it is a drop area, whose click runs drop), stashName (the
 *   drawer's name) }
 * - places.fillStash(away): the drawer's count (away rows), hidden with none, narrowed by its box
 * - places.regionOf(node): the region a node is in, or null
 * WorkbenchPlaces.regionOf(place): the region an item of a place is shown
 * in (desk, stash), or null (Before is not shown).
 */
(function (window) {
  'use strict';

  const PLACES = ['desk', 'stash'];
  // What the AI sees is on the desk: Now, Latest and Before.
  const REGIONS = { current: 'desk', latest: 'desk', previous: 'desk', stash: 'stash' };
  const OPEN_KEY = 'monadic.workbench.drawer.open';
  const ICONS = { desk: 'fa-pencil', stash: 'fa-box-archive' };

  function element(tag, className, text) {
    const el = document.createElement(tag);
    if (className) el.className = className;
    if (text !== undefined) el.textContent = text;
    return el;
  }

  function storedOpen() {
    try {
      return !!window.localStorage && window.localStorage.getItem(OPEN_KEY) === 'true';
    } catch (_) {
      return false;
    }
  }

  function keepOpen(on) {
    try {
      if (window.localStorage) window.localStorage.setItem(OPEN_KEY, on ? 'true' : 'false');
    } catch (_) {
      // Not kept: the next page starts folded.
    }
  }

  function build(container, t) {
    const say = typeof t === 'function' ? t : (_key, fallback) => fallback;
    const names = {
      desk: say('ui.workbench.placeDesk', 'On the desk'),
      stash: say('ui.workbench.placeStash', 'Put away')
    };
    const regions = {};
    container.replaceChildren();
    PLACES.forEach((name) => {
      const root = element('section', `workbench-place workbench-place-${name} rounded shaded-panel`);
      root.dataset.place = name;
      const body = element('div', 'workbench-place-body');
      body.dataset.place = name;
      body.id = `workbench-place-${name}`;
      body.setAttribute('aria-label', names[name]);
      const head = element('h5', 'workbench-place-head mb-0');
      const title = element('span', 'text workbench-place-title');
      title.append(element('i', `fa-solid ${ICONS[name]}`), document.createTextNode(` ${names[name]}`));
      const side = element('span', 'workbench-place-side');
      const count = element('span', 'workbench-place-count');
      side.appendChild(count);
      head.append(title, side);
      root.append(head);
      if (name === 'stash') {
        // The drawer: its head opens and folds it.
        head.classList.add('sidebar-collapse-toggle');
        head.setAttribute('role', 'button');
        head.tabIndex = 0;
        head.setAttribute('aria-controls', body.id);
        side.appendChild(element('i', 'fas fa-chevron-down sidebar-collapse-icon'));
        const turn = () => setOpen(root.classList.contains('is-folded'));
        head.addEventListener('click', turn);
        head.addEventListener('keydown', (e) => {
          if (e.key !== 'Enter' && e.key !== ' ') return;
          e.preventDefault();
          turn();
        });
        const filter = element('input', 'form-control form-control-sm workbench-stash-filter');
        filter.type = 'search';
        filter.placeholder = say('ui.workbench.stashFilter', 'Find by name');
        filter.setAttribute('aria-label', say('ui.workbench.stashFilter', 'Find by name'));
        filter.addEventListener('input', () => narrow(body, filter.value));
        root.append(filter);
        root.prepend(gripFor(root, say));
        regions[name] = { root, head, body, title, count, name: names[name], filter };
      } else {
        regions[name] = { root, head, body, title, count, name: names[name] };
      }
      root.append(body);
      container.appendChild(root);
    });

    // The line between the desk and the drawer: dragged up or down (or moved
    // with the arrow keys), it moves the boundary between them (the drawer
    // keeps to the bottom of the pane, the desk takes the rest); the
    // drawer's height stays while the page is.
    function gripFor(root, words) {
      const grip = element('div', 'workbench-drawer-grip');
      grip.setAttribute('role', 'separator');
      grip.setAttribute('aria-orientation', 'horizontal');
      grip.setAttribute('aria-label', words('ui.workbench.drawerResize', 'Height of the drawer'));
      grip.tabIndex = 0;
      const pane = () => root.parentElement;
      const setHeight = (px) => {
        const most = Math.max(120, (pane() ? pane().clientHeight : 600) - 120);
        root.dataset.height = `${Math.round(Math.min(most, Math.max(80, px)))}px`;
        root.style.height = root.dataset.height;
      };
      grip.addEventListener('pointerdown', (e) => {
        if (e.button !== 0) return;
        e.preventDefault();
        const startY = e.clientY;
        const startHeight = root.getBoundingClientRect().height;
        if (grip.setPointerCapture) grip.setPointerCapture(e.pointerId);
        const move = (ev) => setHeight(startHeight - (ev.clientY - startY));
        const stop = () => {
          grip.removeEventListener('pointermove', move);
          grip.removeEventListener('pointerup', stop);
          grip.removeEventListener('pointercancel', stop);
        };
        grip.addEventListener('pointermove', move);
        grip.addEventListener('pointerup', stop);
        grip.addEventListener('pointercancel', stop);
      });
      grip.addEventListener('keydown', (e) => {
        if (e.key !== 'ArrowUp' && e.key !== 'ArrowDown') return;
        e.preventDefault();
        setHeight(root.getBoundingClientRect().height + (e.key === 'ArrowUp' ? 24 : -24));
      });
      return grip;
    }

    function setOpen(on) {
      const root = regions.stash.root;
      root.classList.toggle('is-folded', !on);
      // A height dragged applies while the drawer is open.
      root.style.height = on && root.dataset.height ? root.dataset.height : '';
      regions.stash.head.setAttribute('aria-expanded', on ? 'true' : 'false');
      keepOpen(on);
    }

    // The drawer's rows whose name holds what was typed (any case).
    function narrow(body, text) {
      const wanted = String(text || '').trim().toLowerCase();
      Array.from(body.children).forEach((row) => {
        const name = row.querySelector('.workbench-stash-name');
        if (!name) return;
        row.hidden = wanted !== '' && !name.textContent.toLowerCase().includes(wanted);
      });
    }

    function fill(counts, info) {
      const given = info || {};
      const now = Number(counts && counts.current) || 0;
      const latest = (Number(counts && counts.latest) || 0) + (Number(counts && counts.previous) || 0);
      const away = Number(counts && counts.stash) || 0;
      const desk = regions.desk;
      // How many are in Now is shown only as it nears the limit.
      desk.count.textContent = given.limit ? `${now} / ${given.limit}` : '';
      desk.root.classList.toggle('is-near-limit', !!given.limit && now >= given.limit - 2);
      desk.root.classList.toggle('is-empty', now + latest === 0);
      // The tab's name over the desk (given.title): always (titleAlways), or
      // while nothing is on it.
      desk.root.classList.toggle('has-title', !!given.title && (!!given.titleAlways || now + latest === 0));
      desk.title.lastChild.textContent = ` ${given.title || names.desk}`;
      // An empty desk says how things come onto it (given.empty: what the
      // tab in front says, and a button that opens what it holds).
      const said = given.empty || { text: say('ui.workbench.placeEmpty', 'Drop a file here, or use the buttons above'),
                                    icon: 'fa-arrow-up-from-bracket' };
      let note = desk.body.querySelector(':scope > .workbench-place-none');
      if (note && (now + latest > 0 || note.dataset.text !== said.text)) {
        note.remove();
        note = null;
      }
      if (now + latest === 0 && !note) {
        const empty = element('div', 'workbench-place-none');
        empty.dataset.text = said.text;
        empty.append(element('i', `fa-solid ${said.icon || 'fa-circle-info'}`), element('span', null, said.text));
        // A note that does something (said.drop: what choosing files runs;
        // said.action: what opens the tab's whiteboard or browser) is a
        // button as a whole, by click, Enter or Space; a drop area also
        // takes files dropped on it.
        const press = said.drop || (said.action && said.action.run);
        if (press) {
          empty.classList.add('workbench-place-press');
          if (said.drop) {
            empty.classList.add('workbench-place-drop');
            empty.setAttribute('aria-label', said.text);
          }
          if (said.action) empty.appendChild(element('span', 'workbench-place-action', said.action.label));
          empty.setAttribute('role', 'button');
          empty.tabIndex = 0;
          const run = () => {
            if (empty.getAttribute('aria-disabled') !== 'true') press();
          };
          empty.addEventListener('click', run);
          empty.addEventListener('keydown', (e) => {
            if (e.key !== 'Enter' && e.key !== ' ') return;
            e.preventDefault();
            run();
          });
        }
        desk.body.appendChild(empty);
      }
      const pressable = desk.body.querySelector(':scope > .workbench-place-press');
      if (pressable && said.action) pressable.setAttribute('aria-disabled', said.action.disabled ? 'true' : 'false');
      // The drawer is named for the tab in front.
      const stashName = given.stashName || names.stash;
      regions.stash.name = stashName;
      regions.stash.title.lastChild.textContent = ` ${stashName}`;
      regions.stash.body.setAttribute('aria-label', stashName);
      fillStash(away);
    }

    // The drawer holds away rows: their number, the drawer hidden with
    // none, and what was typed in its box applied to them.
    function fillStash(away) {
      regions.stash.count.textContent = String(away);
      regions.stash.root.classList.toggle('is-empty', away === 0);
      narrow(regions.stash.body, regions.stash.filter.value);
    }

    function regionOf(node) {
      const body = node && node.closest ? node.closest('.workbench-place-body') : null;
      return body ? body.dataset.place : null;
    }

    setOpen(storedOpen());
    return { regions, fill, fillStash, regionOf };
  }

  window.WorkbenchPlaces = { PLACES, build, regionOf: (place) => REGIONS[place] || null };
})(typeof window !== 'undefined' ? window : globalThis);

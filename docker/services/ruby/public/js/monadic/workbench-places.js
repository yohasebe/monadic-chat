/**
 * The work screen's present desk (workbench.js fills it): Now and Latest in
 * one list (each item tagged with who placed it and when), a panel as the
 * side column's others are (rounded, shaded), with a head and a body that
 * scrolls. Earlier turns' desks are shown from their cards in the
 * conversation, not here.
 *
 * WorkbenchPlaces.build(container, t) → { root, head, body, title, count, name, fill }
 * - fill(counts, info): counts { current: n, latest: n }; info { limit,
 *   title, titleAlways, empty: { text, icon, action: { label, run, disabled },
 *   drop } (what an empty desk says; drop: it is a drop area, whose click
 *   runs drop) }
 */
(function (window) {
  'use strict';

  function element(tag, className, text) {
    const el = document.createElement(tag);
    if (className) el.className = className;
    if (text !== undefined) el.textContent = text;
    return el;
  }

  function build(container, t) {
    const say = typeof t === 'function' ? t : (_key, fallback) => fallback;
    const name = say('ui.workbench.placeDesk', 'On the desk');
    container.replaceChildren();
    const root = element('section', 'workbench-place workbench-place-desk rounded shaded-panel');
    const body = element('div', 'workbench-place-body');
    body.id = 'workbench-place-desk';
    body.dataset.place = 'desk';
    body.setAttribute('aria-label', name);
    const head = element('h5', 'workbench-place-head mb-0');
    const title = element('span', 'text workbench-place-title');
    title.append(element('i', 'fa-solid fa-pencil'), document.createTextNode(` ${name}`));
    const side = element('span', 'workbench-place-side');
    const count = element('span', 'workbench-place-count');
    side.appendChild(count);
    head.append(title, side);
    root.append(head, body);
    container.appendChild(root);

    function fill(counts, info) {
      const given = info || {};
      const now = Number(counts && counts.current) || 0;
      const latest = Number(counts && counts.latest) || 0;
      // How many are in Now is shown only as it nears the limit.
      count.textContent = given.limit ? `${now} / ${given.limit}` : '';
      root.classList.toggle('is-near-limit', !!given.limit && now >= given.limit - 2);
      root.classList.toggle('is-empty', now + latest === 0);
      // The tab's name over the desk (given.title): always (titleAlways), or
      // while nothing is on it.
      root.classList.toggle('has-title', !!given.title && (!!given.titleAlways || now + latest === 0));
      title.lastChild.textContent = ` ${given.title || name}`;
      // An empty desk says how things come onto it (given.empty: what the
      // tab in front says, and a button that opens what it holds).
      const said = given.empty || { text: say('ui.workbench.placeEmpty', 'Drop a file here, or use the buttons above'),
                                    icon: 'fa-arrow-up-from-bracket' };
      let note = body.querySelector(':scope > .workbench-place-none');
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
        body.appendChild(empty);
      }
      const pressable = body.querySelector(':scope > .workbench-place-press');
      if (pressable && said.action) pressable.setAttribute('aria-disabled', said.action.disabled ? 'true' : 'false');
    }

    return { root, head, body, title, count, name, fill };
  }

  window.WorkbenchPlaces = { build };
})(typeof window !== 'undefined' ? window : globalThis);

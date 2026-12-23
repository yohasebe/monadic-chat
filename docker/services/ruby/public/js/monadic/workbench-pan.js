/**
 * Moving a view that shows only a part of what it holds (a PDF's page or an
 * image, zoomed): the hand. The view has no scroll bars of its own; with the
 * hand on, dragging over it moves what it shows. The hand comes on as the
 * view is zoomed and is shown only then; off, a drag does what it does in
 * the view otherwise (such as selecting the text of a page).
 *
 * WorkbenchPan.attach({ view, tips }) returns a handle:
 * - controls: the hand's button, to be put in the view's bar (the arrow keys
 *   move the view while the button has the focus)
 * - setZoomed(flag): whether the view shows only a part
 * - active(): whether the hand is on
 * - center(): what is in the middle of the view, as fractions of all it
 *   holds ({ x, y }); showCenter(at): puts that in the middle again
 * - dispose()
 *
 * A drag on a mark, or while one is being drawn, is the mark's.
 */
(function (window) {
  'use strict';

  const DRAWING = '.workbench-pointer-drawing, .workbench-image-draw.is-drawing';
  // How far an arrow key moves the view, in pixels.
  const STEP = 60;

  function t(key, fallback) {
    return typeof webUIi18n !== 'undefined' ? webUIi18n.t(key) : fallback;
  }

  function attach({ view, tips }) {
    const { control, group } = window.WorkbenchPointer;
    const name = t('ui.workbench.panTool', 'Drag to move the view');
    const hand = control('workbench-pan-toggle', name, 'fa-solid fa-hand', { tips });
    const controls = group(name, hand);
    controls.hidden = true;
    let zoomed = false;
    let on = false;
    let held = null;

    function set(next) {
      on = !!next && zoomed;
      if (!on) letGo();
      view.classList.toggle('is-pan', on);
      hand.classList.toggle('active', on);
      hand.setAttribute('aria-pressed', on ? 'true' : 'false');
    }

    function letGo() {
      held = null;
      view.classList.remove('is-panning');
    }

    function down(e) {
      if (!on || e.button !== 0 || view.querySelector(DRAWING)) return;
      if (e.target.closest && e.target.closest('.workbench-pointer')) return;
      held = { id: e.pointerId, x: e.clientX, y: e.clientY, left: view.scrollLeft, top: view.scrollTop };
      view.classList.add('is-panning');
      if (typeof view.setPointerCapture === 'function') view.setPointerCapture(e.pointerId);
      e.preventDefault();
    }

    function move(e) {
      if (!held || e.pointerId !== held.id) return;
      view.scrollLeft = held.left - (e.clientX - held.x);
      view.scrollTop = held.top - (e.clientY - held.y);
    }

    function up(e) {
      if (held && e.pointerId === held.id) letGo();
    }

    function key(e) {
      const by = { ArrowLeft: [-STEP, 0], ArrowRight: [STEP, 0], ArrowUp: [0, -STEP], ArrowDown: [0, STEP] }[e.key];
      if (!by || !on || e.altKey || e.ctrlKey || e.metaKey) return;
      view.scrollLeft += by[0];
      view.scrollTop += by[1];
      e.preventDefault();
      e.stopPropagation();
    }

    hand.addEventListener('click', () => set(!on));
    hand.addEventListener('keydown', key);
    view.addEventListener('pointerdown', down);
    view.addEventListener('pointermove', move);
    view.addEventListener('pointerup', up);
    view.addEventListener('pointercancel', up);
    set(false);

    return {
      controls: controls,
      setZoomed: (flag) => {
        if (zoomed === !!flag) return;
        zoomed = !!flag;
        controls.hidden = !zoomed;
        set(zoomed);
      },
      active: () => on,
      center: () => ({
        x: view.scrollWidth > 0 ? (view.scrollLeft + view.clientWidth / 2) / view.scrollWidth : 0.5,
        y: view.scrollHeight > 0 ? (view.scrollTop + view.clientHeight / 2) / view.scrollHeight : 0.5
      }),
      showCenter: (at) => {
        view.scrollLeft = at.x * view.scrollWidth - view.clientWidth / 2;
        view.scrollTop = at.y * view.scrollHeight - view.clientHeight / 2;
      },
      dispose: () => {
        letGo();
        view.removeEventListener('pointerdown', down);
        view.removeEventListener('pointermove', move);
        view.removeEventListener('pointerup', up);
        view.removeEventListener('pointercancel', up);
      }
    };
  }

  window.WorkbenchPan = { attach: attach };
})(window);

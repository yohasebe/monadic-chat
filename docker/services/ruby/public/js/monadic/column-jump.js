/**
 * The two buttons at the right end of each column's bar: to the top and to
 * the end of what the column shows. They are shown while it is longer than
 * its view, each disabled where it would not move.
 *
 * What scrolls is the column itself, or the part of the work screen that
 * scrolls in its own box (INNER) while one does.
 */
(function (window) {
  'use strict';

  const COLUMNS = ['main', 'menu'];
  const INNER = '.workbench-terminal, .workbench-turn, .workbench-place-body';
  // The least length out of view (px) the buttons are shown for, and how
  // near an end counts as there.
  const LEAST = 40;
  const AT_END = 4;

  function room(el) {
    return el.scrollHeight - el.clientHeight;
  }

  // Whether the user can scroll el now (a terminal with a mark holds still).
  function scrolls(el) {
    return el.clientHeight > 0 && room(el) > LEAST && ['auto', 'scroll'].includes(window.getComputedStyle(el).overflowY);
  }

  function scrollerOf(column) {
    return Array.from(column.querySelectorAll(INNER)).find(scrolls) || column;
  }

  function wire(column) {
    const group = column.querySelector('.column-jump');
    if (!group) return;
    const [top, end] = ['top', 'end'].map((to) => group.querySelector(`[data-jump="${to}"]`));
    let waiting = false;
    let sizes = null;

    function place() {
      waiting = false;
      const scroller = scrollerOf(column);
      if (sizes) [column, ...column.children, ...scroller.children].forEach((el) => sizes.observe(el));
      const short = room(scroller) <= LEAST;
      if (group.hidden !== short) group.hidden = short;
      top.disabled = scroller.scrollTop <= AT_END;
      end.disabled = room(scroller) - scroller.scrollTop <= AT_END;
    }

    function soon() {
      if (waiting) return;
      waiting = true;
      window.requestAnimationFrame(place);
    }

    top.addEventListener('click', () => scrollerOf(column).scrollTo({ top: 0, behavior: 'smooth' }));
    end.addEventListener('click', () => {
      const scroller = scrollerOf(column);
      scroller.scrollTo({ top: scroller.scrollHeight, behavior: 'smooth' });
    });
    // A scroll does not bubble: the capture hears the inner boxes' too.
    column.addEventListener('scroll', soon, { capture: true, passive: true });
    if (typeof window.ResizeObserver === 'function') sizes = new window.ResizeObserver(soon);
    new window.MutationObserver(soon).observe(column, { childList: true, subtree: true, attributes: true, attributeFilter: ['hidden'] });
    place();
  }

  function start() {
    COLUMNS.map((id) => document.getElementById(id)).filter(Boolean).forEach(wire);
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start);
  else start();
})(window);

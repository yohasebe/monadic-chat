/**
 * DOM Helper Utilities
 *
 * Lightweight helper functions for common DOM operations.
 * Replaces verbose getElementById + null-check patterns with concise calls.
 *
 * Usage:
 *   $id("model")                  // document.getElementById("model") (returns element or null)
 *   $show(el)                     // el.style.display = ""
 *   $hide(el)                     // el.style.display = "none"
 *   $toggle(el, visible)          // show or hide based on boolean
 *   $on(el, event, fn)            // el.addEventListener(event, fn)
 *   $dispatch(el, eventName)      // el.dispatchEvent(new Event(eventName, {bubbles: true}))
 */
(function(window) {
  'use strict';

  /** Get element by ID (null if not found) */
  function $id(id) {
    return document.getElementById(id);
  }

  /** Show element (clear inline display) */
  function $show(el) {
    if (el) el.style.display = "";
  }

  /** Hide element */
  function $hide(el) {
    if (el) el.style.display = "none";
  }

  /** Toggle element visibility */
  function $toggle(el, visible) {
    if (el) el.style.display = visible ? "" : "none";
  }

  /** Add event listener with null safety */
  function $on(el, event, fn, options) {
    if (el) el.addEventListener(event, fn, options);
  }

  /** Dispatch bubbling event */
  function $dispatch(el, eventName) {
    if (el) el.dispatchEvent(new Event(eventName, { bubbles: true }));
  }

  // The end of a name that stays shown (characters), and the length from
  // which a name is taken as one that may not fit.
  const NAME_END = 12;
  const NAME_LONG = 24;

  /** Write a name in el on one line: its middle is left out where it does not fit (.short-name) */
  function $name(el, name) {
    // By letters as they are seen: a mark stays with the letter it is on.
    const chars = Array.from(new Intl.Segmenter().segment(String(name)), (part) => part.segment);
    const cut = chars.length > NAME_LONG ? chars.length - NAME_END : chars.length;
    const start = document.createElement("span");
    start.className = "short-name-start";
    start.textContent = chars.slice(0, cut).join("");
    const end = document.createElement("span");
    end.className = "short-name-end";
    end.textContent = chars.slice(cut).join("");
    el.classList.add("short-name");
    el.replaceChildren(start, end);
  }

  // Export
  window.$id = $id;
  window.$show = $show;
  window.$hide = $hide;
  window.$toggle = $toggle;
  window.$on = $on;
  window.$dispatch = $dispatch;
  window.$name = $name;

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = { $id, $show, $hide, $toggle, $on, $dispatch, $name };
  }
})(typeof window !== 'undefined' ? window : globalThis);

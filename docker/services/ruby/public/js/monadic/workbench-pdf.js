/**
 * A PDF in the work screen, drawn with pdf.js (kept under /vendor/pdfjs at
 * a pinned version, loaded the first time a PDF is shown): one page at a
 * time, with pdf.js's text layer over it so the user can select its text.
 * ‹ and › (or ← and → while the PDF has the focus) move between pages; −
 * and + zoom. The page fits the pane's width, also when the pane's width
 * changes (a moment after it stops changing), until the user zooms; from
 * then on the scale they chose stays. The page shown stays. The page is
 * shown whole; zoomed wider than the pane, it is shown in part, in a view
 * of the size the whole page had, moved with the hand (workbench-pan.js).
 *
 * The bytes are the item's, taken whole from its address (the version the
 * item was opened at). Nothing in the PDF acts: no scripts, no forms, no
 * links (annotations are not drawn). A canvas is never larger than
 * MAX_PIXELS; on a high-density screen the page is drawn sharper within
 * that.
 *
 * WorkbenchPdf.show(box, bytes, onChange, onMark) draws into box and returns a
 * handle: state() (the page and scale asked for), shown() (what is drawn
 * now: { status: 'ready', page, pages, scale, drawing } once a page and its
 * text layer are drawn, drawing being the number of that drawing,
 * otherwise { status: 'loading' | 'drawing' | 'failed' }), canvas() and
 * textLayer() (the page's canvas and its text layer, as drawn now), and
 * dispose() (stops drawing and lets the document go). onChange is called
 * whenever shown() changes; onMark whenever the user's mark is made, moved
 * or taken away.
 *
 * The pointer (workbench-pointer.js) is over the page: pointer() is the
 * part the user marked ({ page, by, shape, color, x, y, w, h }, the four as
 * fractions of the page's width and height) or null; pointerSeq() counts
 * its changes; setPointable(flag) shows or hides its buttons (they are
 * shown only where the chat's model takes images); clearPointer() takes its
 * mark away.
 *
 * The document is let go through the task that loads it (getDocument's
 * return): pdf.js's document has no destroy of its own. Disposed before
 * pdf.js is loaded, the document is never asked for; disposed while it
 * loads or a page draws, what finishes later changes nothing here.
 */
(function (window) {
  'use strict';

  const BASE = '/vendor/pdfjs/';
  const MAX_PIXELS = 4096 * 4096;
  const MIN_SCALE = 0.25;
  const MAX_SCALE = 4;
  const ZOOM_STEP = 1.25;
  // Two scales closer than this are the same (rounding).
  const SAME_SCALE = 1.01;
  // Milliseconds the pane's width must stay still before the page is fitted
  // to it again.
  const REFIT_DELAY = 150;

  let loading = null;


  function t(key, fallback) {
    return typeof webUIi18n !== 'undefined' ? webUIi18n.t(key) : fallback;
  }

  function element(tag, className, text) {
    const el = document.createElement(tag);
    if (className) el.className = className;
    if (text !== undefined) el.textContent = text;
    return el;
  }

  function clamp(scale) {
    return Math.min(Math.max(scale, MIN_SCALE), MAX_SCALE);
  }

  // pdf.js, loaded once (again after a failure).
  function library() {
    if (!loading) {
      loading = Promise.resolve(WorkbenchPdf.loader()).then((lib) => {
        lib.GlobalWorkerOptions.workerSrc = `${BASE}pdf.worker.min.mjs`;
        return lib;
      });
      loading.catch(() => { loading = null; });
    }
    return loading;
  }

  function show(box, bytes, onChange, onMark) {
    // rendering: the page being drawn; loading: the task that loads the
    // document (and lets it go).
    // fit: the scale follows the pane's width (until the user zooms).
    const state = { page: 1, pages: 0, scale: null, fit: true, lib: null, doc: null, rendering: null, loading: null, text: null,
                    disposed: false };
    // What is drawn: the drawing it comes from (gen) and its status.
    let gen = 0;
    let drawnNow = { status: 'loading' };
    function settle(next) {
      drawnNow = next;
      if (typeof onChange === 'function' && !state.disposed) onChange(drawnNow);
    }
    // The bar: three groups (pages, zoom, the pointer), each button with its
    // name as a tooltip.
    const bar = element('div', 'workbench-pdf-bar d-flex flex-wrap align-items-center gap-3');
    const tips = [];
    const { group } = window.WorkbenchPointer;
    const control = (className, label, icon) => window.WorkbenchPointer.control(className, label, icon, { tips });
    const prev = control('workbench-pdf-prev', t('ui.workbench.pdfPrev', 'Previous page'), 'fa-solid fa-chevron-left');
    const next = control('workbench-pdf-next', t('ui.workbench.pdfNext', 'Next page'), 'fa-solid fa-chevron-right');
    const where = element('span', 'workbench-pdf-label workbench-pdf-where', '');
    const smaller = control('workbench-pdf-out', t('ui.workbench.zoomOut', 'Zoom out'), 'fa-solid fa-minus');
    const larger = control('workbench-pdf-in', t('ui.workbench.zoomIn', 'Zoom in'), 'fa-solid fa-plus');
    const zoom = element('span', 'workbench-pdf-label workbench-pdf-zoom', '');
    [prev, next, smaller, larger].forEach((b) => { b.disabled = true; });
    bar.append(group(t('ui.workbench.page', 'Page'), prev, where, next),
      group(t('ui.workbench.zoomIn', 'Zoom in'), smaller, zoom, larger));
    const sheet = element('div', 'workbench-pdf-page');
    const canvas = element('canvas');
    sheet.append(canvas);
    const view = element('div', 'workbench-zoom-view');
    view.append(sheet);
    const pan = window.WorkbenchPan.attach({ view, tips });
    // The pointer, over the page (above its text layer while a mark is
    // being drawn); a mark is shown on its own page only.
    const pointing = window.WorkbenchPointer.attach({
      surface: sheet, where: () => state.page, changed: () => { if (typeof onMark === 'function') onMark(); }
    });
    bar.append(pan.controls, pointing.controls);
    box.classList.add('workbench-pdf');
    box.setAttribute('tabindex', '0');
    box.replaceChildren(bar, view);

    function fail() {
      if (state.disposed) return;
      settle({ status: 'failed' });
      box.replaceChildren(element('div', 'alert alert-warning mb-0', t('ui.workbench.pdfFailed', 'The PDF could not be shown.')));
    }


    function label() {
      pointing.refresh();
      where.textContent = t('ui.workbench.pageOf', 'Page {n} of {total}')
        .replace('{n}', String(state.page)).replace('{total}', String(state.pages));
      zoom.textContent = `${Math.round(state.scale * 100)}%`;
      prev.disabled = state.page <= 1;
      next.disabled = state.page >= state.pages;
      smaller.disabled = state.scale <= MIN_SCALE;
      larger.disabled = state.scale >= MAX_SCALE;
    }

    // The scale at which the page (its size at scale 1) is as wide as the
    // pane, or null when the pane has no width.
    let pageSize = null;
    function fitScale() {
      return pageSize && box.clientWidth > 0 && pageSize.width > 0 ? clamp(box.clientWidth / pageSize.width) : null;
    }

    // The view is the whole page's size, and shows a part of a wider page.
    function frame() {
      const fit = fitScale();
      const part = !!fit && state.scale > fit * SAME_SCALE;
      view.style.height = part ? `${Math.floor(pageSize.height * fit)}px` : '';
      pan.setZoomed(part);
    }

    async function draw() {
      const n = state.page;
      const mine = ++gen;
      settle({ status: 'drawing' });
      const page = await state.doc.getPage(n);
      if (state.disposed || mine !== gen) return;
      // The text of the page drawn before goes now (and stops being drawn):
      // each drawing has a text layer of its own.
      stopText();
      pageSize = page.getViewport({ scale: 1 });
      if (!state.scale) {
        fittedWidth = box.clientWidth;
        state.scale = fitScale() || 1;
      }
      const viewport = page.getViewport({ scale: state.scale });
      const ratio = Math.min(window.devicePixelRatio || 1, Math.sqrt(MAX_PIXELS / (viewport.width * viewport.height)));
      stopRendering();
      canvas.width = Math.max(1, Math.floor(viewport.width * ratio));
      canvas.height = Math.max(1, Math.floor(viewport.height * ratio));
      canvas.style.width = `${Math.floor(viewport.width)}px`;
      canvas.style.height = `${Math.floor(viewport.height)}px`;
      sheet.style.setProperty('--total-scale-factor', String(state.scale));
      sheet.style.setProperty('--scale-round-x', '1px');
      sheet.style.setProperty('--scale-round-y', '1px');
      frame();
      if (center) pan.showCenter(center);
      center = null;
      label();
      const task = page.render({
        canvas: canvas, canvasContext: canvas.getContext('2d'), viewport: viewport,
        transform: ratio !== 1 ? [ratio, 0, 0, ratio, 0, 0] : null,
        annotationMode: state.lib.AnnotationMode.DISABLE
      });
      state.rendering = task;
      try {
        await task.promise;
      } catch (e) {
        if (e && e.name === 'RenderingCancelledException') return;
        throw e;
      }
      if (state.disposed || mine !== gen) return;
      // This drawing's text, in a layer of its own, hidden until it is
      // whole and still the latest; a newer drawing takes it out first.
      const layer = element('div', 'textLayer');
      layer.style.visibility = 'hidden';
      sheet.appendChild(layer);
      const text = new state.lib.TextLayer({ textContentSource: page.streamTextContent(), container: layer, viewport: viewport });
      state.text = text;
      try {
        await text.render();
      } catch (e) {
        if (state.disposed || mine !== gen) return;
        throw e;
      }
      if (state.disposed || mine !== gen) return;
      layer.style.visibility = '';
      settle({ status: 'ready', page: n, pages: state.pages, scale: state.scale, drawing: mine });
    }

    function stopRendering() {
      const task = state.rendering;
      state.rendering = null;
      try {
        if (task) task.cancel();
      } catch (_) { /* already done */ }
    }

    // The document goes with the task that loaded it; a failure to let it
    // go stops nothing that comes after.
    function release() {
      const task = state.loading;
      state.loading = null;
      state.doc = null;
      if (!task) return;
      try {
        Promise.resolve(task.destroy()).catch(() => {});
      } catch (_) { /* already gone */ }
    }

    // The text layer drawn last stops and leaves the page.
    function stopText() {
      if (state.text && typeof state.text.cancel === 'function') state.text.cancel();
      state.text = null;
      sheet.querySelectorAll('.textLayer').forEach((old) => old.remove());
    }

    // A drawing that fails is said only while it is the latest.
    function redraw() {
      const drawing = draw();
      const mine = gen;
      drawing.catch(() => { if (mine === gen) fail(); });
    }

    function turn(delta) {
      const page = Math.min(Math.max(state.page + delta, 1), state.pages);
      if (page === state.page) return;
      state.page = page;
      view.scrollLeft = 0;
      view.scrollTop = 0;
      redraw();
    }

    // What was in the middle of the view stays there. Back at the pane's
    // width, the page follows it again.
    let center = null;
    function scaleBy(factor) {
      const scale = clamp(state.scale * factor);
      if (scale === state.scale) return;
      const fit = fitScale();
      state.fit = !!fit && scale <= fit * SAME_SCALE && scale >= fit / SAME_SCALE;
      if (state.fit) fittedWidth = box.clientWidth;
      center = pan.center();
      state.scale = state.fit ? fit : scale;
      redraw();
    }

    // The pane's width changed (the border between the columns moved, the
    // window was resized): once it stays, the page is fitted to it again,
    // while it follows the width. A hidden pane (no width) changes nothing.
    let fittedWidth = 0;
    let refitTimer = null;
    const watcher = typeof ResizeObserver === 'function' ? new ResizeObserver(() => {
      const width = box.clientWidth;
      // Hidden (no width) before the wait was over: nothing is fitted.
      clearTimeout(refitTimer);
      refitTimer = null;
      if (!width || width === fittedWidth) return;
      refitTimer = setTimeout(() => {
        refitTimer = null;
        const now = box.clientWidth;
        if (state.disposed || !state.doc || !now) return;
        if (!state.fit && state.scale) frame();
        if (!state.fit || now === fittedWidth) return;
        state.scale = null;
        redraw();
      }, REFIT_DELAY);
    }) : null;
    if (watcher) watcher.observe(box);

    prev.addEventListener('click', () => turn(-1));
    next.addEventListener('click', () => turn(1));
    smaller.addEventListener('click', () => scaleBy(1 / ZOOM_STEP));
    larger.addEventListener('click', () => scaleBy(ZOOM_STEP));
    box.addEventListener('keydown', (e) => {
      if (e.key === 'Escape' && pointing.escape()) {
        e.preventDefault();
        return;
      }
      if (!state.doc || e.altKey || e.ctrlKey || e.metaKey) return;
      if (e.key === 'ArrowLeft' || e.key === 'PageUp') turn(-1);
      else if (e.key === 'ArrowRight' || e.key === 'PageDown') turn(1);
      else return;
      e.preventDefault();
    });

    library().then((lib) => {
      if (state.disposed) return null;
      state.lib = lib;
      state.loading = lib.getDocument({
        data: new Uint8Array(bytes), cMapUrl: `${BASE}cmaps/`, cMapPacked: true,
        standardFontDataUrl: `${BASE}standard_fonts/`, wasmUrl: `${BASE}wasm/`, iccUrl: `${BASE}iccs/`,
        // Named so that nothing in the PDF runs, whatever a later version
        // makes of them (the pinned one has no eval and draws no
        // annotations here).
        enableXfa: false, enableScripting: false, isEvalSupported: false
      });
      return state.loading.promise;
    }).then((doc) => {
      if (!doc || state.disposed) return null;
      state.doc = doc;
      state.pages = doc.numPages;
      redraw();
      return null;
    }).catch(fail);

    return {
      state: () => ({ page: state.page, pages: state.pages, scale: state.scale }),
      shown: () => Object.assign({}, drawnNow),
      canvas: () => canvas,
      textLayer: () => sheet.querySelector('.textLayer'),
      pointer: () => {
        const marked = pointing.pointer();
        if (!marked) return null;
        const { at, ...rest } = marked;
        return Object.assign({ page: at }, rest);
      },
      // Every mark, each with the page it is on.
      marks: () => pointing.marks().map(({ at, ...rest }) => Object.assign({ page: at }, rest)),
      pointerSeq: () => pointing.pointerSeq(),
      setPointable: (flag) => pointing.setPointable(flag),
      clearPointer: () => pointing.clear(),
      dropMarks: (ids) => pointing.drop(ids),
      // Shows page n (within the document), drawing it.
      goTo: (n) => {
        const page = Math.min(Math.max(Math.round(n), 1), state.pages || 1);
        if (page === state.page || !state.doc) return;
        state.page = page;
        redraw();
      },
      dispose: () => {
        if (state.disposed) return;
        state.disposed = true;
        tips.forEach((tip) => { try { tip.dispose(); } catch (_) { /* gone with the page */ } });
        pointing.dispose();
        pan.dispose();
        if (watcher) watcher.disconnect();
        clearTimeout(refitTimer);
        stopRendering();
        try {
          if (state.text && typeof state.text.cancel === 'function') state.text.cancel();
        } catch (_) { /* already done */ }
        state.text = null;
        release();
      }
    };
  }

  const WorkbenchPdf = {
    show: show,
    // How pdf.js is loaded (a module beside the page's scripts).
    loader: () => import(`${BASE}pdf.min.mjs`)
  };
  window.WorkbenchPdf = WorkbenchPdf;
})(window);

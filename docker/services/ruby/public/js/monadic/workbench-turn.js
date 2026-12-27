/**
 * The work screen as an earlier turn left it, shown from the turn's card in
 * the conversation (workbench.js asks the server for it, WORKBENCH_TURN_VIEW,
 * and shows this in place of the present desk). Only looked at: a banner
 * saying which turn it is and that the AI sees the present work screen,
 * then the items of that turn's desk in the tab chosen with the work
 * screen's own tabs (Files, Whiteboard, Browser; first the turn's 'front'),
 * Now then Latest, each newest first, each tagged with who placed it
 * and where it was, with a line when it changed since or is no longer on
 * the work screen. What is still at that version is shown open, as it was:
 * an image with the marks it had then (lighter), a drawing or a text
 * drawn, a PDF a page at a time, a video or a sound to play.
 *
 * WorkbenchTurn.show(box, data, { turn, back, t, area, areaOf, tag }):
 * - data: the server's answer ({ status, by, items, assets, renders, put_away, front }); an
 *   item with sent: true is a picture the user's message was sent with
 * - turn: the card's turn number (or null)
 * - back(): going back to the present desk
 * - area: the tab shown (null: every item, for a page without tabs)
 * - areaOf(item): the tab an item is in; tag(item): its tag (the present
 *   desk's), or null
 * - bringBack(item): takes the item back to the present work screen, as its
 *   way_back (the server's: bring, restore or page) says; an item without
 *   one has no button for it
 * WorkbenchTurn.showArea(area): the same turn in another tab.
 * WorkbenchTurn.forget(): the turn shown goes (back to now, another chat,
 *   a connection's first view).
 */
(function (window) {
  'use strict';

  function element(tag, className, text) {
    const el = document.createElement(tag);
    if (className) el.className = className;
    if (text !== undefined) el.textContent = text;
    return el;
  }

  // What the last view drew (a drawing's images) is let go when another is shown.
  let shown = [];
  function letGo() {
    shown.forEach((drawing) => { try { drawing.dispose(); } catch (_) { /* gone with the view */ } });
    shown = [];
  }

  // The longest text shown of a plain text item.
  const TEXT_CHARS = 20000;

  function iconOf(item) {
    if (item.kind === 'page') return 'fa-globe';
    if (item.kind === 'image' || item.preview === 'image') return 'fa-image';
    if (item.kind === 'browser') return 'fa-globe';
    if (item.kind === 'library') return 'fa-book';
    if (item.preview === 'pdf') return 'fa-file-pdf';
    if (item.preview === 'audio') return 'fa-file-audio';
    if (item.preview === 'video') return 'fa-file-video';
    return 'fa-file-lines';
  }

  // The turn shown ({ box, data, opts }), for showArea.
  let last = null;

  function show(box, data, options) {
    const opts = options || {};
    last = { box: box, data: data, opts: opts };
    const say = typeof opts.t === 'function' ? opts.t : (_key, fallback) => fallback;
    letGo();
    box.replaceChildren();
    const banner = element('div', 'workbench-turn-banner rounded shaded-panel');
    banner.setAttribute('role', 'status');
    const whose = data && data.by === 'agent'
      ? say('ui.workbench.turnByAgent', "the AI's reply")
      : say('ui.workbench.turnByUser', 'your message');
    const title = opts.turn
      ? say('ui.workbench.turnTitle', 'The work screen at T{turn} ({whose})').replace('{turn}', String(opts.turn))
      : say('ui.workbench.turnTitleNoNumber', 'The work screen at this turn ({whose})');
    const head = element('div', 'workbench-turn-title');
    head.append(element('i', 'fa-solid fa-clock-rotate-left'), document.createTextNode(` ${title.replace('{whose}', whose)}`));
    const back = element('button', 'btn btn-sm btn-secondary workbench-turn-back');
    back.type = 'button';
    back.append(element('i', 'fa-solid fa-arrow-right-to-bracket'), document.createTextNode(` ${say('ui.workbench.backToNow', 'Back to now')}`));
    back.addEventListener('click', () => { if (typeof opts.back === 'function') opts.back(); });
    const top = element('div', 'workbench-turn-top');
    top.append(head, back);
    banner.append(top);
    box.appendChild(banner);

    if (data && data.terminal && opts.area === 'terminal' && window.WorkbenchTerminal) {
      window.WorkbenchTerminal.renderPast(box, data.terminal, say);
      return;
    }
    if (!data || data.status !== 'ok') {
      box.appendChild(element('div', 'workbench-turn-none text-secondary',
        say('ui.workbench.turnNone', 'The work screen of this turn was not recorded.')));
      return;
    }
    const list = element('div', 'workbench-turn-items');
    // Now then Latest, each newest first, as the desk shows them (a record
    // may also name a place under Latest, previous); those of the tab shown.
    const area = opts.area || null;
    const areaOf = typeof opts.areaOf === 'function' ? opts.areaOf : (item) => item.area;
    const given = (Array.isArray(data.items) ? data.items : []).filter((item) => !area || areaOf(item) === area);
    const items = ['current', 'latest', 'previous'].flatMap((place) => given.filter((item) => item.place === place).reverse())
      .concat(given.filter((item) => !['current', 'latest', 'previous'].includes(item.place)));
    if (items.length === 0) {
      list.appendChild(element('div', 'workbench-turn-none text-secondary', area
        ? say('ui.workbench.turnEmptyTab', 'Nothing was in this tab.')
        : say('ui.workbench.turnEmpty', 'Nothing was on the desk.')));
    }
    items.forEach((item) => list.appendChild(itemOf(item, data, opts, say)));
    box.appendChild(list);
  }

  function itemOf(item, data, opts, say) {
    const part = element('section', 'workbench-turn-item rounded shaded-panel');
    part.dataset.item = item.id;
    const bar = element('div', 'workbench-turn-bar');
    const name = element('span', 'workbench-turn-name');
    // A picture the user's message was sent with (sent), the browser then,
    // the open whiteboard by the turn, or the item by its name.
    const board = openBoard(item);
    const label = item.sent ? say('ui.workbench.turnSentPicture', 'The picture sent with the message')
      : item.kind === 'browser' ? say('ui.workbench.turnBrowser', 'The browser (open then)')
        : board ? boardLabel(opts.turn, say) : (item.name || item.kind || '');
    const text = element('span');
    $name(text, label);
    name.append(element('i', `fa-solid ${board ? 'fa-chalkboard' : iconOf(item)}`), text);
    name.title = item.path || label;
    if (window.MonadicTip) window.MonadicTip.attach(name, { delay: { show: 300, hide: 0 } });
    bar.appendChild(name);
    // Who placed it and where it was then, tagged as the present desk tags
    // its items (opts.tag), or else who placed it (the open whiteboard: who
    // placed it only, the turn being in its label).
    const tag = !board && typeof opts.tag === 'function' ? opts.tag(item) : null;
    if (tag) {
      bar.appendChild(tag);
    } else {
      const who = item.by === 'agent' ? say('ui.workbench.placeByAgent', 'AI') : say('ui.workbench.placeByUser', 'You');
      bar.appendChild(element('span', `workbench-item-tag is-by-${item.by === 'agent' ? 'agent' : 'user'}`, who));
    }
    if (item.way_back && typeof opts.bringBack === 'function') bar.appendChild(backButton(item, label, opts, say));
    part.appendChild(bar);

    // A page of the browser: the address it was at (the browser then is not
    // shown: only the present work screen shows it).
    const address = item.url || (item.page && item.page.url);
    if (address && (item.kind === 'browser' || item.kind === 'page' || item.page)) {
      const line = element('div', 'workbench-turn-state text-secondary');
      line.append(element('i', 'fa-solid fa-globe me-1'), element('code', null, address));
      if (item.kind === 'browser' && item.name) line.append(document.createTextNode(` ${item.name}`));
      part.appendChild(line);
    }
    if (item.now === 'changed') {
      part.appendChild(element('div', 'workbench-turn-state text-secondary',
        say('ui.workbench.turnChanged', 'Changed since this turn: shown as it is now in the present work screen.')));
    } else if (item.now === 'gone') {
      // A picture sent with the message that can no longer be read is
      // listed as sent, without it.
      part.appendChild(element('div', 'workbench-turn-state text-secondary', item.sent
        ? say('ui.workbench.turnSentUnreadable', 'This picture can no longer be read.')
        : say('ui.workbench.turnGone', 'No longer on the work screen.')));
    }
    const url = item.now === 'same' && data.assets ? data.assets[item.id] : null;
    if (url && (item.kind === 'image' || item.preview === 'image')) {
      const frame = element('div', 'workbench-image-frame workbench-turn-image');
      const img = element('img', 'workbench-image');
      img.src = url;
      img.alt = item.name || '';
      img.draggable = false;
      frame.appendChild(img);
      // The marks shown on it then, lighter and fixed.
      const marks = Array.isArray(item.marks) ? item.marks.filter((m) => m && m.rect) : [];
      if (marks.length > 0) {
        const layer = element('div', 'workbench-marks-earlier');
        layer.setAttribute('aria-hidden', 'true');
        marks.forEach((m) => {
          const mark = element('div', `workbench-mark-earlier ${m.shape === 'ellipse' ? 'is-ellipse' : 'is-rect'}`);
          mark.style.left = `${m.rect.x * 100}%`;
          mark.style.top = `${m.rect.y * 100}%`;
          mark.style.width = `${m.rect.w * 100}%`;
          mark.style.height = `${m.rect.h * 100}%`;
          layer.appendChild(mark);
        });
        frame.appendChild(layer);
      }
      // What was drawn on it then, painted over it as the turn sent it.
      const shapes = item.drawing && Array.isArray(item.drawing.shapes) ? item.drawing.shapes : [];
      if (shapes.length > 0) paintOver(frame, img, shapes);
      part.appendChild(frame);
    } else if (item.now === 'same' && openBody(item, data, part) && item.preview !== 'pdf') {
      // Shown open as it was.
    } else if (Array.isArray(item.marks) && item.marks.length > 0) {
      part.appendChild(element('div', 'workbench-turn-state text-secondary',
        say('ui.workbench.turnMarks', '{n} marks then').replace('{n}', String(item.marks.length))));
    }
    return part;
  }

  // What takes the item back to the present work screen, by how it goes.
  const BACK = {
    bring: ['ui.workbench.turnBring', 'Return to the present work screen'],
    restore: ['ui.workbench.turnRestore', 'Return the whiteboard to this state'],
    page: ['ui.workbench.turnPage', 'Open this page again']
  };

  function backButton(item, label, opts, say) {
    const text = say(...(BACK[item.way_back.action] || BACK.bring));
    const button = element('button', 'btn btn-sm btn-secondary workbench-turn-bring');
    button.type = 'button';
    button.append(element('i', 'fa-solid fa-arrow-turn-up'), document.createTextNode(` ${text}`));
    button.setAttribute('aria-label', `${text}: ${label}`);
    button.addEventListener('click', () => opts.bringBack(item));
    return button;
  }

  // The whiteboard open in Now then (shown as a picture of the board).
  function openBoard(item) {
    return item.render === 'whiteboard' && item.place === 'current' && !item.frozen;
  }

  function boardLabel(turn, say) {
    return turn
      ? say('ui.workbench.turnWhiteboard', 'The whiteboard at T{turn}').replace('{turn}', String(turn))
      : say('ui.workbench.turnWhiteboardNoNumber', 'The whiteboard at this turn');
  }

  // What an item still at that version holds, shown open in part: a
  // drawing or a text drawn (WorkbenchRender), a plain text, a PDF
  // (WorkbenchPdf; its marks are only counted), a video or a sound to
  // play. Whether there was one to show.
  function openBody(item, data, part) {
    const render = data.renders && data.renders[item.id];
    const asset = data.assets && data.assets[item.id];
    if (render && item.render && window.WorkbenchRender && typeof fetch === 'function') {
      const box = element('div', 'workbench-rendered workbench-turn-body');
      part.appendChild(box);
      fetch(render, { credentials: 'same-origin', cache: 'no-store' })
        .then((response) => (response.ok ? response.text() : Promise.reject(new Error(String(response.status)))))
        .then((text) => {
          if (!box.isConnected) return;
          const drawing = window.WorkbenchRender.draw(box, item.render, text, { name: item.name });
          shown.push(drawing);
          drawing.done.catch(() => box.remove());
        })
        .catch(() => box.remove());
      return true;
    }
    if (asset && (item.preview === 'video' || item.preview === 'audio')) {
      const media = element(item.preview, `workbench-${item.preview}`);
      media.controls = true;
      media.preload = 'metadata';
      media.src = asset;
      if (item.preview === 'video') {
        const frame = element('div', 'workbench-sizable workbench-turn-body');
        frame.appendChild(media);
        part.appendChild(frame);
      } else {
        part.appendChild(media);
      }
      return true;
    }
    if (asset && item.preview === 'pdf' && window.WorkbenchPdf && typeof fetch === 'function') {
      const box = element('div', 'workbench-pdf workbench-turn-body');
      part.appendChild(box);
      fetch(asset, { credentials: 'same-origin', cache: 'no-store' })
        .then((response) => (response.ok ? response.arrayBuffer() : Promise.reject(new Error(String(response.status)))))
        .then((bytes) => { if (box.isConnected) shown.push(window.WorkbenchPdf.show(box, bytes)); })
        .catch(() => box.remove());
      return true;
    }
    if (asset && item.preview === 'text' && typeof fetch === 'function') {
      const pre = element('pre', 'workbench-text workbench-turn-body');
      part.appendChild(pre);
      fetch(asset, { credentials: 'same-origin', cache: 'no-store' })
        .then((response) => (response.ok ? response.text() : Promise.reject(new Error(String(response.status)))))
        .then((text) => { pre.textContent = text.length > TEXT_CHARS ? `${text.slice(0, TEXT_CHARS)}…` : text; })
        .catch(() => pre.remove());
      return true;
    }
    return false;
  }

  // shapes painted on a canvas over img, once it is had, by the board's
  // painter (WorkbenchWhiteboard) on the sheet of the image's proportions.
  function paintOver(frame, img, shapes) {
    const board = window.WorkbenchWhiteboard;
    if (!board || typeof board.paintShapes !== 'function') return;
    const canvas = element('canvas', 'workbench-turn-drawing');
    canvas.setAttribute('aria-hidden', 'true');
    frame.appendChild(canvas);
    const paint = () => {
      const size = board.overlayFrame(img.naturalWidth, img.naturalHeight);
      if (!size) return;
      canvas.width = img.naturalWidth;
      canvas.height = img.naturalHeight;
      const context = canvas.getContext('2d');
      if (context) board.paintShapes(Object.assign({ shapes: shapes }, size), context, canvas.width, canvas.height);
    };
    if (img.complete && img.naturalWidth > 0) paint();
    else img.addEventListener('load', paint, { once: true });
  }

  // The turn shown, in the tab area.
  function showArea(area) {
    if (!last || !last.box.isConnected) return;
    show(last.box, last.data, Object.assign({}, last.opts, { area: area }));
  }

  // The turn shown goes: its addresses (given to the connection it was
  // asked on) are not drawn again.
  function forget() {
    letGo();
    last = null;
  }

  function renumber(turn) {
    if (last && last.box.isConnected) show(last.box, last.data, Object.assign({}, last.opts, { turn }));
  }

  window.WorkbenchTurn = { show, showArea, renumber, forget };
})(typeof window !== 'undefined' ? window : globalThis);

/**
 * A whiteboard on the work screen: shapes on a sheet (a pen's and a
 * marker's strokes, lines, arrows, rectangles, ellipses, texts and paths:
 * outlines with a line and an inside, which the AI draws pictures with), drawn
 * as SVG and edited with the tools in its bar. The sheet is WIDTH ×
 * HEIGHT, or, for a board drawn on a picture (version 2), the width and
 * height the server gave it from the picture (its longer side
 * LONG_SIDE); the picture lies under the shapes and is never chosen,
 * moved or erased. A shape
 * chosen with the select tool can be moved, resized (but a text), restyled
 * and deleted. A grid can be shown on it; the ends of lines and shapes, the
 * place of a text and the edges of a shape moved or resized are then drawn
 * to its lines when near them (not while Alt is held). What it holds is the same as
 * the file keeps ({ version, width, height, shapes }); the server checks it
 * when it is saved (Workbench::Whiteboard).
 *
 * WorkbenchWhiteboard.show(box, data, { onChange, loadPicture, frozen })
 * draws data in box and returns a handle (loadPicture() gives the picture
 * under a board drawn on one, as a Blob; frozen: a board only looked at,
 * with no tools to draw, frozenNote saying why when not the default):
 * - data(): the board as it is now
 * - load(data): the board drawn again as data has it (the undo history is
 *   let go)
 * - size(): its sheet's { width, height }
 * - pictureReady(): whether it is ready to paint (a board drawn on a
 *   picture: once the picture is had)
 * - retryPicture(): the picture asked for again after it could not be had
 * - paint(context, width, height): the board painted on a canvas context of
 *   that size (as it is shown, without the tools); false, painting
 *   nothing, until it is ready
 * - exportAs(kind): the board written out as an SVG, a PNG or a PDF, handed
 *   to save(blob, name)
 * - clear(): every shape taken off, as the Clear button does (undone with
 *   Undo); isEmpty(): whether nothing is drawn
 * - dispose()
 * onChange(data) is called after each change the user makes.
 */
(function (window) {
  'use strict';

  const WIDTH = 1600;
  const HEIGHT = 1000;
  const SHEET = { width: WIDTH, height: HEIGHT };
  // The longer side of a sheet drawn on a picture.
  const LONG_SIDE = 1600;
  const SVG = 'http://www.w3.org/2000/svg';
  // The colors and sizes a shape can take (by name / by number), the same
  // as the server takes.
  const COLORS = {
    black: '#222222', red: '#d04848', orange: '#e08a2e', yellow: '#f2c230', lime: '#9ccc3c',
    green: '#3c9a5f', sky: '#5bb8e8', blue: '#2f6fd0', violet: '#8c6ed2', pink: '#f08cb4',
    white: '#ffffff', silver: '#c8c8c8', gray: '#808080', brown: '#8b5a2b', peach: '#f2c29b',
    olive: '#7a7f2a', teal: '#2a9d8f', navy: '#1f3a7a', purple: '#6a3d9a', magenta: '#c2409a'
  };
  // A width or size is taken as the nearest of these.
  const STROKES = [3, 6, 12, 24];
  const SIZES = [20, 24, 32, 40, 48, 72, 96];
  const FILLS = ['none', 'light', 'solid'];
  // How light a light fill is; a marker's width (times its stroke's) and
  // how light it is.
  const LIGHT = 0.2;
  const LIGHT_OF_DARK = 0.1;
  const MARKER_WIDTH = 3;
  const MARKER_ALPHA = 0.35;
  const GRID = 40;
  // How light an earlier turn's drawing is under this turn's.
  const EARLIER_ALPHA = 0.45;
  // How near a grid line (on screen, in pixels) a point is drawn to it.
  const SNAP_PX = 8;
  // The margin around a chosen shape, and the size of its handles.
  const PAD = 8;
  const HANDLE = 14;
  const HANDLES = [['nw', 0, 0], ['n', 0.5, 0], ['ne', 1, 0], ['e', 1, 0.5], ['se', 1, 1], ['s', 0.5, 1], ['sw', 0, 1],
    ['w', 0, 0.5]];
  const GRID_KEY = 'monadic-whiteboard-grid';
  // How large the board is shown: 1 fits its width, at most 3 times that.
  const ZOOMS = [1, 1.25, 1.5, 2, 3];
  const TOOLS = [
    ['select', 'fa-solid fa-arrow-pointer', 'Select'],
    ['pen', 'fa-solid fa-pen', 'Pen'],
    ['marker', 'fa-solid fa-highlighter', 'Marker'],
    ['line', 'fa-solid fa-minus', 'Line'],
    ['arrow', 'fa-solid fa-arrow-right-long', 'Arrow'],
    ['rect', 'fa-regular fa-square', 'Rectangle'],
    ['ellipse', 'fa-regular fa-circle', 'Ellipse'],
    ['text', 'fa-solid fa-font', 'Text'],
    ['eraser', 'fa-solid fa-eraser', 'Eraser']
  ];
  const HISTORY = 100;
  // How far down and right of a shape its copy is put.
  const COPY_STEP = 20;
  // A pen's points closer than this (on the board) are one.
  const STEP = 2;

  function t(key, fallback) {
    return typeof webUIi18n !== 'undefined' ? webUIi18n.t(key) : fallback;
  }

  function element(tag, className, text) {
    const el = document.createElement(tag);
    if (className) el.className = className;
    if (text !== undefined) el.textContent = text;
    return el;
  }

  function svg(tag, attrs) {
    const el = document.createElementNS(SVG, tag);
    Object.entries(attrs || {}).forEach(([k, v]) => el.setAttribute(k, String(v)));
    return el;
  }

  let counter = 0;
  function newId() {
    counter += 1;
    return `s${Date.now().toString(36)}${counter.toString(36)}${Math.floor(Math.random() * 1296).toString(36)}`;
  }

  const round = (v) => Math.round(v * 10) / 10;
  const color = (shape) => COLORS[shape.color] || COLORS.black;
  const nearest = (value, choices, fallback) => (typeof value === 'number' && Number.isFinite(value)
    ? choices.reduce((best, c) => (Math.abs(c - value) < Math.abs(best - value) ? c : best)) : fallback);
  const widthOf = (shape) => nearest(shape.stroke, STROKES, STROKES[1]) * (shape.type === 'marker' ? MARKER_WIDTH : 1);
  const sizeOf = (shape) => nearest(shape.size, SIZES, SIZES[0]);
  const fillOf = (shape) => (shape.fill === true ? 'light' : FILLS.includes(shape.fill) ? shape.fill : 'none');
  // How bright a color looks, 0 to 255.
  function brightness(hex) {
    const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
    return 0.299 * r + 0.587 * g + 0.114 * b;
  }
  const fillAlpha = (shape) => (fillOf(shape) === 'solid' ? 1 : brightness(color(shape)) < 80 ? LIGHT_OF_DARK : LIGHT);
  const textLines = (shape) => String(shape.text || '').split('\n');
  // A path's outline: segments ['M', x, y], ['L', x, y], ['Q', …4],
  // ['C', …6] or ['Z'], as the server keeps them. Its places (and control
  // points), the same outline with every place mapped, and its SVG data.
  const outlineOf = (shape) => (Array.isArray(shape.outline) ? shape.outline : []);
  const outlinePoints = (shape) => outlineOf(shape).flatMap(([, ...n]) => {
    const points = [];
    for (let i = 0; i + 1 < n.length; i += 2) points.push([n[i], n[i + 1]]);
    return points;
  });
  const outlineMapped = (shape, mx, my) => outlineOf(shape).map(([command, ...n]) =>
    [command].concat(n.map((v, i) => (i % 2 === 0 ? mx(v) : my(v)))));
  const outlineData = (shape) => outlineOf(shape).map(([command, ...n]) => command + n.join(' ')).join(' ');
  // A path's line and inside: null where it has none.
  const lineColor = (shape) => (shape.color === 'none' ? null : color(shape));
  const insideColor = (shape) => COLORS[shape.fill_color] || null;

  // The sheet of data: a board drawn on a picture (version 2) takes the
  // width and height the server gave it, and the picture's sha256 tells
  // which picture it is; any other board is the plain sheet.
  function sheetOf(data, overlay) {
    const side = (v) => Number.isInteger(v) && v >= 1 && v <= LONG_SIDE;
    // Drawn over an image: the image's proportions (overlayFrame), no sheet
    // of its own.
    if (overlay && side(overlay.width) && side(overlay.height)) {
      return { version: 'overlay', width: overlay.width, height: overlay.height, picture: null };
    }
    const picture = data && data.background && typeof data.background === 'object' ? data.background : null;
    if (data && data.version === 2 && picture && typeof picture.sha256 === 'string' && side(data.width) &&
        side(data.height)) {
      return { version: 2, width: data.width, height: data.height, picture: picture.sha256 };
    }
    return { version: 1, width: WIDTH, height: HEIGHT, picture: null };
  }

  // The board taken from data as far as it is one (the server keeps it so).
  function boardOf(data, overlay) {
    const shapes = data && Array.isArray(data.shapes) ? data.shapes.filter((s) => s && typeof s === 'object' && s.id) : [];
    return Object.assign(sheetOf(data, overlay), { shapes: shapes.map((s) => Object.assign({}, s)) });
  }

  // The sheet drawn over an image of width × height pixels: its longer side
  // LONG_SIDE, the other as the image has it (Workbench::Whiteboard.frame_of).
  function overlayFrame(width, height) {
    const long = Math.max(width, height);
    if (!(long > 0)) return null;
    return { width: Math.max(1, Math.round(width * LONG_SIDE / long)), height: Math.max(1, Math.round(height * LONG_SIDE / long)) };
  }

  // ---- where a shape is -----------------------------------------------

  // [width, height] a text takes at size, estimated by its characters (a
  // wide one as wide as the text is tall, others 0.6 of it), as the server
  // does (WhiteboardLayout.text_size).
  const WIDE = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}\u3000-\u303F\uFF00-\uFFEF]/u;
  function textSize(text, size) {
    const lines = String(text || '').split('\n');
    const width = Math.max(...lines.map((line) => Array.from(line).reduce((w, c) => w + (WIDE.test(c) ? size : size * 0.6), 0)));
    return [width, lines.length * size * 1.25];
  }

  // The box a shape takes on the board, { x, y, w, h } (a text's by the
  // number of its characters and lines, roughly).
  function bounds(shape) {
    const box = (xs, ys) => {
      if (xs.length === 0) return { x: 0, y: 0, w: 0, h: 0 };
      const x = Math.min(...xs);
      const y = Math.min(...ys);
      return { x: x, y: y, w: Math.max(...xs) - x, h: Math.max(...ys) - y };
    };
    switch (shape.type) {
      case 'pen':
      case 'marker': {
        const points = shape.points || [];
        return box(points.map((p) => p[0]), points.map((p) => p[1]));
      }
      case 'path': {
        const points = outlinePoints(shape);
        return box(points.map((p) => p[0]), points.map((p) => p[1]));
      }
      case 'line':
      case 'arrow': {
        const path = shape.path || [[shape.x1, shape.y1], [shape.x2, shape.y2]];
        return box(path.map((p) => p[0]), path.map((p) => p[1]));
      }
      case 'text': {
        const [w, h] = textSize(shape.text, sizeOf(shape));
        return { x: shape.x, y: shape.y, w: w, h: h };
      }
      default:
        return { x: shape.x, y: shape.y, w: shape.w, h: shape.h };
    }
  }

  // The shape taken from the box from to the box to (moved, and scaled on
  // each side that has a size; a text only moved).
  function fitted(shape, from, to) {
    const sx = from.w > 0 ? to.w / from.w : 1;
    const sy = from.h > 0 ? to.h / from.h : 1;
    const mx = (v) => round(to.x + (v - from.x) * sx);
    const my = (v) => round(to.y + (v - from.y) * sy);
    const out = Object.assign({}, shape);
    switch (shape.type) {
      case 'pen':
      case 'marker':
        out.points = (shape.points || []).map((p) => [mx(p[0]), my(p[1])]);
        break;
      case 'path':
        out.outline = outlineMapped(shape, mx, my);
        break;
      case 'line':
      case 'arrow':
        Object.assign(out, { x1: mx(shape.x1), y1: my(shape.y1), x2: mx(shape.x2), y2: my(shape.y2) });
        break;
      case 'text':
        Object.assign(out, { x: mx(shape.x), y: my(shape.y) });
        break;
      default:
        Object.assign(out, { x: mx(shape.x), y: my(shape.y), w: round(shape.w * sx), h: round(shape.h * sy) });
    }
    return out;
  }

  // How far from a shape's edge the end of a line joining it stops.
  const GAP = 6;

  // Where the way from a shape's middle toward a point leaves the shape
  // (a line's or an arrow's middle itself).
  function edge(shape, toward, gap = GAP) {
    const b = bounds(shape);
    const cx = b.x + b.w / 2;
    const cy = b.y + b.h / 2;
    const dx = toward[0] - cx;
    const dy = toward[1] - cy;
    const length = Math.hypot(dx, dy);
    if (length === 0 || shape.type === 'line' || shape.type === 'arrow') return [cx, cy];
    let k;
    if (shape.type === 'ellipse') {
      k = b.w > 0 && b.h > 0 ? 1 / Math.hypot(dx / (b.w / 2), dy / (b.h / 2)) : 0;
    } else {
      k = Math.min(dx === 0 ? Infinity : b.w / 2 / Math.abs(dx), dy === 0 ? Infinity : b.h / 2 / Math.abs(dy));
    }
    const out = k + (gap > 0 ? widthOf(shape) / 2 + gap : 0) / length;
    return [round(cx + dx * out), round(cy + dy * out)];
  }

  // ---- the route of a line -------------------------------------------
  // A right-angled line keeps this far from a box to turn beside it, and
  // goes round others this far from them (as WhiteboardLayout on the
  // server, which checks the same routes for lines through boxes).
  const ROUTE_MIN = 20;
  const LANE = 30;
  // How round a line's turns and a rectangle's corners are.
  const TURN = 16;
  const CORNER = 14;
  // What the sides of two boxes share, at least, for a straight line.
  const LEVEL_MIN = 12;
  const asBox = (b) => [b.x, b.y, b.w, b.h];

  // Whether the segment a–b passes through box [x, y, w, h] (Liang–Barsky).
  function through(a, b, box) {
    if (box[2] <= 0 || box[3] <= 0) return false;
    const dx = b[0] - a[0];
    const dy = b[1] - a[1];
    let low = 0;
    let high = 1;
    const sides = [[-dx, a[0] - box[0]], [dx, box[0] + box[2] - a[0]], [-dy, a[1] - box[1]], [dy, box[1] + box[3] - a[1]]];
    for (const [p, q] of sides) {
      if (p === 0) {
        if (q < 0) return false;
      } else {
        const t = q / p;
        if (p < 0) low = Math.max(low, t);
        else high = Math.min(high, t);
        if (low > high) return false;
      }
    }
    return true;
  }

  function elbow(a, b) {
    if (a[0] === b[0] || a[1] === b[1]) return [a, b];
    const mx = round((a[0] + b[0]) / 2);
    return [a, [mx, a[1]], [mx, b[1]], b];
  }

  // Where a line from s to e (numbers) turns: half way, or, with a text to
  // write (label long), near its start, so that the text has its last step,
  // which it shares with no other line from there.
  function turnAt(s, e, label) {
    return label > 0 && Math.abs(e - s) >= ROUTE_MIN * 2 ? s + Math.sign(e - s) * ROUTE_MIN : (s + e) / 2;
  }

  function sideways(s, e, label) {
    if (s[1] === e[1]) return [s, e];
    const mx = turnAt(s[0], e[0], label[0]);
    return [s, [mx, s[1]], [mx, e[1]], e];
  }

  function upright(s, e, label) {
    if (s[0] === e[0]) return [s, e];
    const my = turnAt(s[1], e[1], label[1]);
    return [s, [s[0], my], [e[0], my], e];
  }

  // The two ends s and e, on one line (along axis: 0 x, 1 y) when the sides
  // of a and b face each other there and little is between them.
  function level(s, e, a, b, axis) {
    const low = Math.max(a[axis], b[axis]);
    const high = Math.min(a[axis] + a[axis + 2], b[axis] + b[axis + 2]);
    const near = Math.abs(s[axis] - e[axis]) <= ROUTE_MIN || Math.abs(s[1 - axis] - e[1 - axis]) < ROUTE_MIN;
    if (!near || high - low < LEVEL_MIN) return [s, e];
    const at = Math.max(low + LEVEL_MIN / 2, Math.min(high - LEVEL_MIN / 2, (s[axis] + e[axis]) / 2));
    return [s, e].map((p) => (axis === 0 ? [at, p[1]] : [p[0], at]));
  }

  // The right-angled route from box a to box b ([x, y, w, h]) that goes
  // through none of obstacles: out of the side facing b and into the side
  // facing a (sideways first, then up or down; straight when they face each
  // other there), else round below them, else round above them, else round
  // beside them; the first when every one goes through one.
  // flow 'down': up or down first, and round beside them before below.
  // round: round them first. label: the size of the line's text ([w, h]),
  // which a way round leaves room for. sheet: the board's width and height.
  function route(a, b, obstacles, { sheet = SHEET, flow = null, round: around = false, label = [0, 0] } = {}) {
    const ac = [a[0] + a[2] / 2, a[1] + a[3] / 2];
    const bc = [b[0] + b[2] / 2, b[1] + b[3] / 2];
    const direct = [];
    // Beside and above each other first with room to turn, then without.
    [ROUTE_MIN, 0].forEach((room) => {
      const beside = [];
      const above = [];
      if (b[0] - (a[0] + a[2]) >= room) beside.push(sideways(...level([a[0] + a[2], ac[1]], [b[0], bc[1]], a, b, 1), label));
      else if (a[0] - (b[0] + b[2]) >= room) beside.push(sideways(...level([a[0], ac[1]], [b[0] + b[2], bc[1]], a, b, 1), label));
      if (b[1] - (a[1] + a[3]) >= room) above.push(upright(...level([ac[0], a[1] + a[3]], [bc[0], b[1]], a, b, 0), label));
      else if (a[1] - (b[1] + b[3]) >= room) above.push(upright(...level([ac[0], a[1]], [bc[0], b[1] + b[3]], a, b, 0), label));
      direct.push(...(flow === 'down' ? above.concat(beside) : beside.concat(above)));
    });
    if (direct.length === 0) direct.push([ac, bc]);
    const ways = [roundAlong(a, b, obstacles, 0, sheet.height, LANE + label[1] / 2),
      roundAlong(a, b, obstacles, 1, sheet.width, LANE + label[0] / 2)];
    const turns = (flow === 'down' ? ways.reverse() : ways).flat();
    const candidates = around ? turns.concat(direct) : direct.concat(turns);
    const clear = candidates.find((points) => points.slice(1).every((q, i) =>
      obstacles.every((o) => !through(points[i], q, [o[0] + 4, o[1] + 4, o[2] - 8, o[3] - 8]))));
    return (clear || candidates[0]).map(([x, y]) => [round(x), round(y)]);
  }

  // The ways round a, b and what is between them, lane away: below, then
  // above (axis 0), or on the right, then on the left (axis 1), on a sheet
  // limit long. None where the middles of a and b meet, since such a way
  // would go through one of them.
  function roundAlong(a, b, obstacles, axis, limit, lane) {
    const across = 1 - axis;
    const from = a[axis] + a[axis + 2] / 2;
    const to = b[axis] + b[axis + 2] / 2;
    if (Math.abs(from - to) < LEVEL_MIN) return [];
    const low = Math.min(from, to);
    const high = Math.max(from, to);
    const span = [a, b].concat(obstacles.filter((o) => o[axis] <= high && o[axis] + o[axis + 2] >= low));
    const point = (along, at) => (axis === 0 ? [along, at] : [at, along]);
    const far = Math.max(...span.map((o) => o[across] + o[across + 2])) + lane;
    const near = Math.min(...span.map((o) => o[across])) - lane;
    const out = [];
    if (far <= limit) out.push([point(from, a[across] + a[across + 2]), point(from, far), point(to, far), point(to, b[across] + b[across + 2])]);
    if (near >= 0) out.push([point(from, a[across]), point(from, near), point(to, near), point(to, b[across])]);
    return out;
  }

  // Whether a line goes round the two shapes it joins, as another joins
  // them straight: the one that leads back (to the left, or up where they
  // are one above the other), or, when both lead the same way, the later.
  function leadsRound(shape, shapes) {
    const lines = Array.from(shapes.values()).filter((s) => (s.type === 'line' || s.type === 'arrow') && s.route === 'elbow');
    const others = lines.filter((s) => s.id !== shape.id &&
      ((s.from === shape.from && s.to === shape.to) || (s.from === shape.to && s.to === shape.from)));
    if (others.length === 0) return false;
    if (others.some((s) => s.from === shape.from)) return lines.findIndex((s) => s.id === shape.id) > lines.findIndex((s) => s.id === others[0].id);
    const [a, b] = [shape.from, shape.to].map((id) => bounds(shapes.get(id)));
    const [dx, dy] = [b.x + b.w / 2 - a.x - a.w / 2, b.y + b.h / 2 - a.y - a.h / 2];
    return Math.abs(dx) >= LEVEL_MIN ? dx < 0 : dy < 0;
  }

  // A shape as it is drawn: a line or an arrow joining shapes (from, to)
  // has its ends at their edges, facing each other, or (route 'elbow') goes
  // with right angles between them, round the boxes in its way; its points
  // are in path. Ends whose shape is gone stay where they were kept.
  // shapes: the board's, by id; sheet: its width and height.
  function placed(shape, shapes, sheet = SHEET) {
    if (!(shape.type === 'line' || shape.type === 'arrow')) return shape;
    const from = shape.from && shapes.get(shape.from);
    const to = shape.to && shapes.get(shape.to);
    const ends = (path) => Object.assign({}, shape, { path: path, x1: path[0][0], y1: path[0][1],
      x2: path[path.length - 1][0], y2: path[path.length - 1][1] });
    if (shape.route === 'elbow' && from && to) {
      const obstacles = Array.from(shapes.values())
        .filter((s) => s.id !== from.id && s.id !== to.id && s.id !== shape.id && s.type !== 'line' && s.type !== 'arrow')
        .map((s) => asBox(bounds(s)));
      return ends(route(asBox(bounds(from)), asBox(bounds(to)), obstacles, { sheet: sheet, flow: shape.flow,
        round: leadsRound(shape, shapes), label: shape.text ? textSize(shape.text, sizeOf(shape)) : undefined }));
    }
    if (!from && !to) return ends(shape.route === 'elbow' ? elbow([shape.x1, shape.y1], [shape.x2, shape.y2])
      : [[shape.x1, shape.y1], [shape.x2, shape.y2]]);
    const middle = (s) => {
      const b = bounds(s);
      return [b.x + b.w / 2, b.y + b.h / 2];
    };
    const a = from ? middle(from) : [shape.x1, shape.y1];
    const z = to ? middle(to) : [shape.x2, shape.y2];
    // Shapes close together: the ends stop at their edges without the gap,
    // or, when even those would cross, at their middles, so the line still
    // points from one to the other.
    const facing = (p, q) => (q[0] - p[0]) * (z[0] - a[0]) + (q[1] - p[1]) * (z[1] - a[1]) > 0;
    let start = from ? edge(from, z) : a;
    let end = to ? edge(to, a) : z;
    if (!facing(start, end)) {
      start = from ? edge(from, z, 0) : a;
      end = to ? edge(to, a, 0) : z;
    }
    if (!facing(start, end)) [start, end] = [a, z];
    return ends([start, end]);
  }

  const byId = (shapes) => new Map(shapes.map((s) => [s.id, s]));

  // The color a text written in a shape takes: the shape's, or, on a solid
  // fill, black or white as the fill is light or dark.
  function labelColor(shape) {
    if (fillOf(shape) !== 'solid') return color(shape);
    return brightness(color(shape)) > 150 ? '#222222' : '#ffffff';
  }

  // ---- drawing a shape ------------------------------------------------

  // A stroke through points, smoothed: a curve through the middles of its
  // steps, as [command, ...numbers] (M, Q, L), the same for SVG and canvas.
  function curve(points) {
    if (points.length < 3) return points.map((p, i) => [i === 0 ? 'M' : 'L', p[0], p[1]]);
    const out = [['M', points[0][0], points[0][1]]];
    for (let i = 1; i < points.length - 1; i += 1) {
      const [p, n] = [points[i], points[i + 1]];
      out.push(['Q', p[0], p[1], round((p[0] + n[0]) / 2), round((p[1] + n[1]) / 2)]);
    }
    const last = points[points.length - 1];
    out.push(['L', last[0], last[1]]);
    return out;
  }

  // A line through points, its turns rounded, in the same steps.
  function turned(points) {
    const out = [['M', ...points[0]]];
    for (let i = 1; i < points.length - 1; i += 1) {
      const at = points[i];
      const toward = (p) => {
        const length = Math.hypot(p[0] - at[0], p[1] - at[1]);
        const k = length === 0 ? 0 : Math.min(TURN, length / 2) / length;
        return [round(at[0] + (p[0] - at[0]) * k), round(at[1] + (p[1] - at[1]) * k)];
      };
      out.push(['L', ...toward(points[i - 1])], ['Q', ...at, ...toward(points[i + 1])]);
    }
    out.push(['L', ...points[points.length - 1]]);
    return out;
  }

  const cornerOf = (shape) => Math.min(CORNER, shape.w / 4, shape.h / 4);

  function trace(context, steps) {
    steps.forEach(([command, ...n]) => {
      if (command === 'M') context.moveTo(n[0], n[1]);
      else if (command === 'L') context.lineTo(n[0], n[1]);
      else if (command === 'C') context.bezierCurveTo(n[0], n[1], n[2], n[3], n[4], n[5]);
      else if (command === 'Z') context.closePath();
      else context.quadraticCurveTo(n[0], n[1], n[2], n[3]);
    });
  }

  // The SVG element of a shape (its id in data-id), among shapes (by id).
  function shapeElement(given, shapes, sheet = SHEET) {
    const shape = placed(given, shapes || new Map(), sheet);
    const stroke = color(shape);
    const width = widthOf(shape);
    let el;
    switch (shape.type) {
      case 'pen':
      case 'marker': {
        const points = shape.points || [];
        const filled = shape.type === 'pen' && fillOf(shape) !== 'none' && points.length > 2;
        if (points.length === 1) {
          el = svg('circle', { cx: points[0][0], cy: points[0][1], r: width / 2, fill: stroke });
        } else {
          const d = curve(points).map(([command, ...n]) => command + n.join(' ')).join(' ') + (filled ? ' Z' : '');
          el = svg('path', { d: d, fill: filled ? stroke : 'none', stroke: stroke, 'stroke-width': width,
            'stroke-linecap': 'round', 'stroke-linejoin': 'round' });
          if (filled) el.setAttribute('fill-opacity', String(fillAlpha(shape)));
        }
        if (shape.type === 'marker') el.setAttribute('opacity', String(MARKER_ALPHA));
        break;
      }
      case 'path':
        el = svg('path', { d: outlineData(shape), fill: insideColor(shape) || 'none', stroke: lineColor(shape) || 'none',
          'stroke-width': width, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' });
        break;
      case 'line':
      case 'arrow': {
        const path = shape.path;
        const group = svg('g');
        group.appendChild(svg('path', { d: turned(path).map(([command, ...n]) => command + n.join(' ')).join(' '), fill: 'none', stroke: stroke,
          'stroke-width': width, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' }));
        if (shape.type === 'arrow') {
          group.appendChild(svg('polygon', { points: arrowHead(path, width).map((p) => p.join(',')).join(' '), fill: stroke }));
        }
        if (shape.text) {
          const box = lineLabel(shape);
          group.appendChild(svg('rect', { x: box.x, y: box.y, width: box.w, height: box.h, rx: 4, fill: '#ffffff',
            'fill-opacity': 0.9 }));
          const label = svg('text', { x: box.cx, fill: stroke, 'font-size': box.size, 'font-family': 'sans-serif',
            'text-anchor': 'middle', 'dominant-baseline': 'central' });
          box.lines.forEach((line, i) => {
            const span = svg('tspan', { x: box.cx, y: round(box.cy + (i - (box.lines.length - 1) / 2) * box.size * 1.25) });
            span.textContent = line || ' ';
            label.appendChild(span);
          });
          group.appendChild(label);
        }
        el = group;
        break;
      }
      case 'rect':
      case 'ellipse':
        el = shape.type === 'rect'
          ? svg('rect', { x: shape.x, y: shape.y, width: shape.w, height: shape.h, rx: cornerOf(shape) })
          : svg('ellipse', { cx: shape.x + shape.w / 2, cy: shape.y + shape.h / 2, rx: shape.w / 2, ry: shape.h / 2 });
        el.setAttribute('stroke', stroke);
        el.setAttribute('stroke-width', String(width));
        el.setAttribute('fill', fillOf(shape) !== 'none' ? stroke : 'none');
        if (fillOf(shape) !== 'none') el.setAttribute('fill-opacity', String(fillAlpha(shape)));
        if (shape.text) {
          const group = svg('g');
          const size = sizeOf(shape);
          const lines = textLines(shape);
          const label = svg('text', { x: shape.x + shape.w / 2, fill: labelColor(shape), 'font-size': size,
            'font-family': 'sans-serif', 'text-anchor': 'middle', 'dominant-baseline': 'central' });
          lines.forEach((line, i) => {
            const span = svg('tspan', { x: shape.x + shape.w / 2,
              y: round(shape.y + shape.h / 2 + (i - (lines.length - 1) / 2) * size * 1.25) });
            span.textContent = line || ' ';
            label.appendChild(span);
          });
          group.append(el, label);
          el = group;
        }
        break;
      case 'text': {
        const size = sizeOf(shape);
        el = svg('text', { x: shape.x, y: shape.y, fill: stroke, 'font-size': size, 'font-family': 'sans-serif' });
        textLines(shape).forEach((line, i) => {
          const span = svg('tspan', { x: shape.x, dy: i === 0 ? size : size * 1.25 });
          span.textContent = line || ' ';
          el.appendChild(span);
        });
        break;
      }
      default:
        return null;
    }
    el.setAttribute('data-id', shape.id);
    el.classList.add('workbench-whiteboard-shape');
    return el;
  }

  // The three corners of an arrow's head, at the end of path: as long as
  // its width asks, but at most 0.4 of the last step (a short arrow keeps a
  // shaft), and at least 6.
  function arrowHead(path, width) {
    const [x1, y1] = path[path.length - 2];
    const [x2, y2] = path[path.length - 1];
    const angle = Math.atan2(y2 - y1, x2 - x1);
    const length = Math.min(10 + width * 3, Math.max(6, 0.4 * Math.hypot(x2 - x1, y2 - y1)));
    const spread = Math.PI / 7;
    return [
      [x2, y2],
      [round(x2 - length * Math.cos(angle - spread)), round(y2 - length * Math.sin(angle - spread))],
      [round(x2 - length * Math.cos(angle + spread)), round(y2 - length * Math.sin(angle + spread))]
    ];
  }

  // Where a line's text goes: the middle of its last step when it has room
  // for the text there, else of its longest, on a box a little larger than
  // the text.
  function lineLabel(shape) {
    const path = shape.path;
    const size = sizeOf(shape);
    const lines = textLines(shape);
    const [w, h] = textSize(shape.text, size);
    const step = (i) => Math.hypot(path[i + 1][0] - path[i][0], path[i + 1][1] - path[i][1]);
    let best = path.length - 2;
    const level = path[best][1] === path[best + 1][1];
    if (step(best) < (level ? w : h) + ROUTE_MIN * 2) {
      best = 0;
      for (let i = 1; i < path.length - 1; i += 1) if (step(i) > step(best)) best = i;
    }
    const cx = round((path[best][0] + path[best + 1][0]) / 2);
    const cy = round((path[best][1] + path[best + 1][1]) / 2);
    return { cx: cx, cy: cy, size: size, lines: lines, x: round(cx - w / 2 - 6), y: round(cy - h / 2 - 3), w: round(w + 12), h: round(h + 6) };
  }

  // Paints the board on a canvas context of width × height (white, as it is
  // shown), on picture (an image of the sheet's proportions) when given.
  function paint(board, context, width, height, picture) {
    const scale = Math.min(width / board.width, height / board.height);
    context.save();
    context.fillStyle = '#ffffff';
    context.fillRect(0, 0, width, height);
    context.scale(scale, scale);
    if (picture) context.drawImage(picture, 0, 0, board.width, board.height);
    context.restore();
    paintShapes(board, context, width, height);
  }

  // Paints the board's shapes alone (nothing under them) on a canvas
  // context of width × height, as they are shown; alpha makes them all
  // lighter (an earlier turn's, under this turn's).
  function paintShapes(board, context, width, height, alpha = 1) {
    const scale = Math.min(width / board.width, height / board.height);
    context.save();
    context.scale(scale, scale);
    context.lineCap = 'round';
    context.lineJoin = 'round';
    const shapes = byId(board.shapes);
    board.shapes.forEach((given) => {
      const shape = placed(given, shapes, board);
      const stroke = color(shape);
      const lineWidth = widthOf(shape);
      context.strokeStyle = stroke;
      context.fillStyle = stroke;
      context.lineWidth = lineWidth;
      context.globalAlpha = (shape.type === 'marker' ? MARKER_ALPHA : 1) * alpha;
      context.beginPath();
      switch (shape.type) {
        case 'pen':
        case 'marker': {
          const points = shape.points || [];
          if (points.length === 1) {
            context.arc(points[0][0], points[0][1], lineWidth / 2, 0, Math.PI * 2);
            context.fill();
            break;
          }
          trace(context, curve(points));
          if (shape.type === 'pen' && fillOf(shape) !== 'none' && points.length > 2) {
            context.closePath();
            context.globalAlpha = fillAlpha(shape);
            context.fill();
            context.globalAlpha = 1;
          }
          context.stroke();
          break;
        }
        case 'path':
          trace(context, outlineOf(shape));
          if (insideColor(shape)) {
            context.fillStyle = insideColor(shape);
            context.fill();
          }
          if (lineColor(shape)) context.stroke();
          break;
        case 'line':
        case 'arrow':
          trace(context, turned(shape.path));
          context.stroke();
          if (shape.type === 'arrow') {
            const head = arrowHead(shape.path, lineWidth);
            context.beginPath();
            context.moveTo(head[0][0], head[0][1]);
            context.lineTo(head[1][0], head[1][1]);
            context.lineTo(head[2][0], head[2][1]);
            context.closePath();
            context.fill();
          }
          if (shape.text) {
            const box = lineLabel(shape);
            context.globalAlpha = 0.9;
            context.fillStyle = '#ffffff';
            context.fillRect(box.x, box.y, box.w, box.h);
            context.globalAlpha = 1;
            context.fillStyle = stroke;
            context.font = `${box.size}px sans-serif`;
            context.textAlign = 'center';
            context.textBaseline = 'middle';
            box.lines.forEach((line, i) => context.fillText(line, box.cx, box.cy + (i - (box.lines.length - 1) / 2) * box.size * 1.25));
            context.textAlign = 'left';
          }
          break;
        case 'rect':
        case 'ellipse':
          if (shape.type === 'rect') context.roundRect(shape.x, shape.y, shape.w, shape.h, cornerOf(shape));
          else context.ellipse(shape.x + shape.w / 2, shape.y + shape.h / 2, shape.w / 2, shape.h / 2, 0, 0, Math.PI * 2);
          if (fillOf(shape) !== 'none') {
            context.globalAlpha = fillAlpha(shape);
            context.fill();
            context.globalAlpha = 1;
          }
          context.stroke();
          if (shape.text) {
            const size = sizeOf(shape);
            const lines = textLines(shape);
            context.font = `${size}px sans-serif`;
            context.fillStyle = labelColor(shape);
            context.textAlign = 'center';
            context.textBaseline = 'middle';
            lines.forEach((line, i) => context.fillText(line, shape.x + shape.w / 2,
              shape.y + shape.h / 2 + (i - (lines.length - 1) / 2) * size * 1.25));
            context.textAlign = 'left';
          }
          break;
        case 'text': {
          const size = sizeOf(shape);
          context.font = `${size}px sans-serif`;
          context.textBaseline = 'top';
          textLines(shape).forEach((line, i) => context.fillText(line, shape.x, shape.y + i * size * 1.25));
          break;
        }
        default:
          break;
      }
    });
    context.globalAlpha = 1;
    context.restore();
  }

  // The board as the text of an SVG (its shapes as the editor draws them),
  // for a view that only shows it or a file written out: white, or, for a
  // board drawn on a picture, on picture (a data: URL of it) when given,
  // else on gray (the picture not had).
  function svgText(data, picture) {
    const board = boardOf(data);
    const root = svg('svg', { viewBox: `0 0 ${board.width} ${board.height}`, width: board.width, height: board.height });
    const under = board.version === 2 && !picture ? '#e9edf1' : '#ffffff';
    root.appendChild(svg('rect', { x: 0, y: 0, width: board.width, height: board.height, fill: under }));
    if (board.version === 2 && picture) {
      root.appendChild(svg('image', { href: picture, x: 0, y: 0, width: board.width, height: board.height,
        preserveAspectRatio: 'none' }));
    }
    const shapes = byId(board.shapes);
    board.shapes.map((s) => shapeElement(s, shapes, board)).filter(Boolean).forEach((el) => root.appendChild(el));
    return new XMLSerializer().serializeToString(root);
  }

  // ---- the editor -----------------------------------------------------

  // What a size and a fill look like on their buttons.
  const strokeDot = (i) => {
    const px = [3, 6, 10, 15][i] || 6;
    return `<span class="workbench-whiteboard-stroke-dot" style="width:${px}px;height:${px}px"></span>`;
  };
  const fillSwatch = (fill) => `<span class="workbench-whiteboard-fill-swatch" data-fill="${FILLS.includes(fill) ? fill : 'none'}"></span>`;

  // A PDF of one page holding a JPEG of width × height pixels, the page as
  // large as the board in points (a quarter of the picture's pixels at 2×).
  function pdfOf(jpeg, width, height) {
    const encoder = new TextEncoder();
    const pageW = Math.round(width / 4);
    const pageH = Math.round(height / 4);
    const content = `q ${pageW} 0 0 ${pageH} 0 0 cm /Im0 Do Q`;
    const objects = [
      ['<< /Type /Catalog /Pages 2 0 R >>'],
      ['<< /Type /Pages /Kids [3 0 R] /Count 1 >>'],
      [`<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${pageW} ${pageH}] /Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>`],
      [`<< /Type /XObject /Subtype /Image /Width ${width} /Height ${height} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length ${jpeg.length} >>\nstream\n`, jpeg, '\nendstream'],
      [`<< /Length ${content.length} >>\nstream\n${content}\nendstream`]
    ];
    const parts = [];
    const offsets = [];
    let length = 0;
    const add = (part) => {
      const bytes = typeof part === 'string' ? encoder.encode(part) : part;
      parts.push(bytes);
      length += bytes.length;
    };
    add('%PDF-1.4\n');
    objects.forEach((pieces, i) => {
      offsets.push(length);
      add(`${i + 1} 0 obj\n`);
      pieces.forEach(add);
      add('\nendobj\n');
    });
    const xref = length;
    add(`xref\n0 ${objects.length + 1}\n0000000000 65535 f \n`);
    offsets.forEach((offset) => add(`${String(offset).padStart(10, '0')} 00000 n \n`));
    add(`trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`);
    return new Blob(parts, { type: 'application/pdf' });
  }

  // Whether the grid was last shown (this browser's choice).
  function gridKept() {
    try { return window.localStorage.getItem(GRID_KEY) === '1'; } catch (_) { return false; }
  }

  function show(box, data, { onChange, name, save, loadPicture, frozen = false, frozenNote, overlay = null } = {}) {
    // Over an image (overlay { width, height, earlier }): the image's
    // proportions, a clear sheet, and the shapes earlier turns drew under
    // this turn's, lighter and never chosen.
    let board = boardOf(data, overlay);
    const past = [];
    const future = [];
    const state = { zoom: 1, tool: 'pen', color: 'black', stroke: STROKES[1], size: 40, fill: 'none', grid: overlay ? false : gridKept(),
      disposed: false };
    const tips = [];

    const control = (className, label, icon) => window.WorkbenchPointer.control(className, label, icon, { tips });
    const group = window.WorkbenchPointer.group;
    const bar = element('div', 'workbench-whiteboard-bar d-flex flex-wrap align-items-center');
    const toolButtons = TOOLS.map(([tool, icon, name]) => {
      const b = control(`workbench-whiteboard-tool workbench-whiteboard-${tool}`, t(`ui.workbench.wb_${tool}`, name), icon);
      b.dataset.tool = tool;
      b.addEventListener('click', () => choose({ tool: tool }));
      return b;
    });
    // A choice that opens from a button showing what is chosen (the color,
    // the size, the fill): one open at a time, closed by a pick, Esc or a
    // press outside it.
    const pickers = [];
    function picker(className, label, options) {
      const wrap = element('div', 'workbench-whiteboard-picker');
      const button = element('button', `btn btn-sm btn-tool workbench-icon-btn workbench-whiteboard-picker-button ${className}`);
      button.type = 'button';
      button.setAttribute('aria-label', label);
      button.setAttribute('aria-haspopup', 'true');
      button.setAttribute('aria-expanded', 'false');
      button.title = label;
      const face = element('span', 'workbench-whiteboard-face');
      button.append(face, element('i', 'fa-solid fa-caret-down workbench-whiteboard-caret'));
      const menu = element('div', `workbench-whiteboard-menu ${className}-menu`);
      menu.setAttribute('role', 'group');
      menu.setAttribute('aria-label', label);
      menu.hidden = true;
      menu.append(...options);
      wrap.append(button, menu);
      const self = {
        wrap: wrap,
        face: face,
        button: button,
        open: () => {
          pickers.forEach((p) => p !== self && p.close());
          menu.hidden = false;
          button.setAttribute('aria-expanded', 'true');
          document.addEventListener('pointerdown', outside, true);
        },
        close: () => {
          menu.hidden = true;
          button.setAttribute('aria-expanded', 'false');
          document.removeEventListener('pointerdown', outside, true);
        }
      };
      function outside(e) { if (!wrap.contains(e.target)) self.close(); }
      button.addEventListener('click', () => (menu.hidden ? self.open() : self.close()));
      wrap.addEventListener('keydown', (e) => {
        if (e.key !== 'Escape' || menu.hidden) return;
        e.preventDefault();
        self.close();
        button.focus();
      });
      options.forEach((b) => b.addEventListener('click', () => self.close()));
      pickers.push(self);
      return self;
    }

    const swatches = Object.keys(COLORS).map((name) => {
      const b = element('button', 'workbench-whiteboard-color');
      b.type = 'button';
      b.dataset.color = name;
      b.style.setProperty('--wb-color', COLORS[name]);
      const label = t(`ui.workbench.wb_color_${name}`, name);
      b.setAttribute('aria-label', label);
      b.title = label;
      b.addEventListener('click', () => {
        choose({ color: name });
        restyle({ color: name });
      });
      return b;
    });
    const strokes = STROKES.map((width, i) => {
      const b = element('button', 'btn btn-sm btn-tool btn-icon workbench-icon-btn workbench-whiteboard-stroke');
      b.type = 'button';
      b.dataset.stroke = String(width);
      b.innerHTML = strokeDot(i);
      const label = t(`ui.workbench.wb_stroke_${i + 1}`, ['Thin', 'Medium', 'Thick', 'Very thick'][i]);
      b.setAttribute('aria-label', label);
      b.title = label;
      b.addEventListener('click', () => {
        choose({ stroke: width });
        restyle({ stroke: width });
      });
      return b;
    });
    const sizes = SIZES.map((size) => {
      const b = element('button', 'btn btn-sm btn-tool workbench-whiteboard-size', String(size));
      b.type = 'button';
      b.dataset.size = String(size);
      b.addEventListener('click', () => {
        choose({ size: size });
        restyle({ size: size });
      });
      return b;
    });
    const fills = FILLS.map((fill) => {
      const b = element('button', 'btn btn-sm btn-tool btn-icon workbench-icon-btn workbench-whiteboard-fill');
      b.type = 'button';
      b.dataset.fill = fill;
      b.innerHTML = fillSwatch(fill);
      const label = t(`ui.workbench.wb_fill_${fill}`, { none: 'No fill', light: 'Light fill', solid: 'Solid fill' }[fill]);
      b.setAttribute('aria-label', label);
      b.title = label;
      b.addEventListener('click', () => {
        choose({ fill: fill });
        restyle({ fill: fill });
      });
      return b;
    });
    // The color inside the chosen path: one of the colors, or none.
    const insides = [...Object.keys(COLORS), 'none'].map((name) => {
      const b = element('button', 'workbench-whiteboard-color workbench-whiteboard-inside');
      b.type = 'button';
      b.dataset.inside = name;
      if (name !== 'none') b.style.setProperty('--wb-color', COLORS[name]);
      const label = name === 'none' ? t('ui.workbench.wb_inside_none', 'Nothing inside') : t(`ui.workbench.wb_color_${name}`, name);
      b.setAttribute('aria-label', label);
      b.title = label;
      b.addEventListener('click', () => paintInside(name));
      return b;
    });
    const colorPicker = picker('workbench-whiteboard-colors', t('ui.workbench.wb_colors', 'Color'), swatches);
    const insidePicker = picker('workbench-whiteboard-insides', t('ui.workbench.wb_insides', 'Color inside'), insides);
    const strokePicker = picker('workbench-whiteboard-strokes', t('ui.workbench.wb_strokes', 'Width'), strokes);
    const sizePicker = picker('workbench-whiteboard-sizes', t('ui.workbench.wb_sizes', 'Text size'), sizes);
    const fillPicker = picker('workbench-whiteboard-fills', t('ui.workbench.wb_fills', 'Fill'), fills);
    const zoomOut = control('workbench-whiteboard-zoom-out', t('ui.workbench.wb_zoom_out', 'Zoom out'),
      'fa-solid fa-magnifying-glass-minus');
    const zoomIn = control('workbench-whiteboard-zoom-in', t('ui.workbench.wb_zoom_in', 'Zoom in'),
      'fa-solid fa-magnifying-glass-plus');
    const zoomLevel = element('button', 'btn btn-sm btn-tool workbench-whiteboard-zoom-level', '100%');
    zoomLevel.type = 'button';
    zoomLevel.title = t('ui.workbench.wb_zoom_fit', 'Fit to the width');
    zoomLevel.setAttribute('aria-label', zoomLevel.title);
    zoomOut.addEventListener('click', () => zoomTo([...ZOOMS].reverse().find((z) => z < state.zoom - 0.01) || ZOOMS[0]));
    zoomIn.addEventListener('click', () => zoomTo(ZOOMS.find((z) => z > state.zoom + 0.01) || ZOOMS[ZOOMS.length - 1]));
    zoomLevel.addEventListener('click', () => zoomTo(1));
    const grid = control('workbench-whiteboard-grid', t('ui.workbench.wb_grid', 'Grid'), 'fa-solid fa-border-all');
    grid.addEventListener('click', () => {
      choose({ grid: !state.grid });
      try { window.localStorage.setItem(GRID_KEY, state.grid ? '1' : '0'); } catch (_) { /* kept for this board only */ }
    });
    const undo = control('workbench-whiteboard-undo', t('ui.workbench.wb_undo', 'Undo'), 'fa-solid fa-rotate-left');
    const redo = control('workbench-whiteboard-redo', t('ui.workbench.wb_redo', 'Redo'), 'fa-solid fa-rotate-right');
    const clear = control('workbench-whiteboard-clear', t('ui.workbench.wb_clear', 'Clear the whiteboard'), 'fa-solid fa-trash-can');
    clear.classList.add('btn-danger');
    // What is done to the chosen shape: a copy of it, over or under the
    // others, taken off.
    const copy = control('workbench-whiteboard-copy', t('ui.workbench.wb_copy', 'Duplicate'), 'fa-regular fa-clone');
    const front = control('workbench-whiteboard-front', t('ui.workbench.wb_front', 'Bring to the front'), 'fa-solid fa-angles-up');
    const back = control('workbench-whiteboard-back', t('ui.workbench.wb_back', 'Send to the back'), 'fa-solid fa-angles-down');
    const remove = control('workbench-whiteboard-remove', t('ui.workbench.wb_remove', 'Delete the shape'), 'fa-solid fa-delete-left');
    copy.addEventListener('click', () => duplicate());
    front.addEventListener('click', () => reorder(true));
    back.addEventListener('click', () => reorder(false));
    remove.addEventListener('click', () => removeChosen());
    const chosenGroup = () => group(t('ui.workbench.wb_chosen', 'The chosen shape'), insidePicker.wrap, copy, front, back, remove);
    undo.addEventListener('click', () => step(past, future));
    redo.addEventListener('click', () => step(future, past));
    clear.addEventListener('click', clearAll);
    // A board kept as it was (it left Now) is only looked at: its view's
    // buttons, and a line saying why there is nothing to draw with.
    if (frozen) {
      const note = element('span', 'workbench-whiteboard-frozen-note text-secondary',
        frozenNote || t('ui.workbench.wbFrozenNote', 'Kept as it was when it left Now.'));
      bar.append(group(t('ui.workbench.wb_view', 'View'), zoomOut, zoomLevel, zoomIn, grid), note);
    } else if (overlay) {
      // Over an image: the view follows the image's (no zoom or grid).
      bar.append(group(t('ui.workbench.wb_tools', 'Tools'), ...toolButtons),
        group(t('ui.workbench.wb_style', 'Color, width, text size and fill'), colorPicker.wrap, strokePicker.wrap, sizePicker.wrap, fillPicker.wrap),
        chosenGroup(),
        group(t('ui.workbench.wb_history', 'Undo and redo'), undo, redo, clear));
    } else {
      bar.append(group(t('ui.workbench.wb_tools', 'Tools'), ...toolButtons),
        group(t('ui.workbench.wb_style', 'Color, width, text size and fill'), colorPicker.wrap, strokePicker.wrap, sizePicker.wrap, fillPicker.wrap),
        chosenGroup(),
        group(t('ui.workbench.wb_view', 'View'), zoomOut, zoomLevel, zoomIn, grid),
        group(t('ui.workbench.wb_history', 'Undo and redo'), undo, redo, clear));
    }

    const sheet = element('div', 'workbench-whiteboard-sheet');
    const canvas = svg('svg', { class: 'workbench-whiteboard-canvas', role: 'img' });
    canvas.setAttribute('aria-label', t('ui.workbench.wb_board', 'Whiteboard'));
    // The picture under a board drawn on one, below everything.
    const pictureLayer = svg('g', { class: 'workbench-whiteboard-picture', 'pointer-events': 'none' });
    const gridLayer = svg('path', { fill: 'none', stroke: '#d6dce3', 'stroke-width': 1,
      'vector-effect': 'non-scaling-stroke', class: 'workbench-whiteboard-gridlines', 'pointer-events': 'none' });
    const layer = svg('g');
    const preview = svg('g', { class: 'workbench-whiteboard-preview' });
    const chrome = svg('g', { class: 'workbench-whiteboard-chrome' });
    canvas.setAttribute('tabindex', '0');
    const earlierLayer = svg('g', { class: 'workbench-whiteboard-earlier', 'pointer-events': 'none', opacity: String(EARLIER_ALPHA) });
    canvas.append(pictureLayer, gridLayer, earlierLayer, layer, preview, chrome);
    if (overlay) {
      sheet.classList.add('is-overlay');
      const earlier = Array.isArray(overlay.earlier) ? overlay.earlier.filter((s) => s && typeof s === 'object' && s.id) : [];
      const earlierById = byId(earlier);
      earlierLayer.replaceChildren(...earlier.map((s) => shapeElement(s, earlierById, board)).filter(Boolean));
    }
    // Says while the picture under the board is being had, or that it
    // could not be.
    const pictureNote = element('div', 'workbench-whiteboard-picture-note');
    pictureNote.setAttribute('role', 'status');
    pictureNote.hidden = true;
    sheet.append(canvas, pictureNote);

    // The sheet drawn at the board's size: its view, its grid (lines over
    // the whole sheet, each on the very place a point is drawn to, shown
    // when on) and its proportions.
    function fitSheet() {
      canvas.setAttribute('viewBox', `0 0 ${board.width} ${board.height}`);
      const lines = [];
      for (let x = GRID; x < board.width; x += GRID) lines.push(`M${x} 0V${board.height}`);
      for (let y = GRID; y < board.height; y += GRID) lines.push(`M0 ${y}H${board.width}`);
      gridLayer.setAttribute('d', lines.join(''));
      sheet.style.setProperty('--wb-aspect', `${board.width} / ${board.height}`);
    }
    fitSheet();

    // The picture under a board drawn on one: had with loadPicture, decoded
    // once and turned as the image says, taken only when it has the
    // sheet's proportions (the server's, from the same picture turned the
    // same way). Kept at most twice the sheet's size, it is drawn under the
    // shapes and painted and written out with them; until then, or when it
    // cannot be had, the board is not painted or written out.
    const picture = { state: 'none', canvas: null, url: null, type: 'image/png' };
    let pictureRun = 0;

    function letPictureGo() {
      if (picture.url && typeof URL !== 'undefined' && URL.revokeObjectURL) URL.revokeObjectURL(picture.url);
      Object.assign(picture, { canvas: null, url: null });
      pictureLayer.replaceChildren();
    }

    function showPictureState() {
      const text = picture.state === 'loading'
        ? t('ui.workbench.wb_pictureLoading', 'Getting the picture under the whiteboard…')
        : picture.state === 'failed'
          ? t('ui.workbench.wb_pictureMissing', 'The picture under this whiteboard could not be shown.') : '';
      pictureNote.textContent = text;
      pictureNote.hidden = !text;
      sheet.dataset.picture = picture.state;
    }

    // Whether a picture of w × h pixels has the sheet's proportions.
    function sameSheet(w, h) {
      const long = Math.max(w, h);
      const sw = Math.max(1, Math.round(w * LONG_SIDE / long));
      const sh = Math.max(1, Math.round(h * LONG_SIDE / long));
      return Math.abs(sw - board.width) <= 1 && Math.abs(sh - board.height) <= 1;
    }

    async function takePicture() {
      pictureRun += 1;
      const run = pictureRun;
      const current = () => run === pictureRun && !state.disposed;
      letPictureGo();
      picture.state = board.version === 2 ? 'loading' : 'none';
      showPictureState();
      if (board.version !== 2) return;
      try {
        if (typeof loadPicture !== 'function' || typeof createImageBitmap !== 'function') throw new Error('no picture');
        const blob = await loadPicture();
        const bitmap = await createImageBitmap(blob, { imageOrientation: 'from-image' });
        try {
          if (!current()) return;
          if (!sameSheet(bitmap.width, bitmap.height)) throw new Error('not the sheet\'s proportions');
          const scale = Math.min(1, (board.width * 2) / bitmap.width);
          const turned = document.createElement('canvas');
          turned.width = Math.max(1, Math.round(bitmap.width * scale));
          turned.height = Math.max(1, Math.round(bitmap.height * scale));
          turned.getContext('2d').drawImage(bitmap, 0, 0, turned.width, turned.height);
          // A photograph stays a JPEG; anything else (it may be clear in
          // parts) a PNG.
          const type = blob.type === 'image/jpeg' ? 'image/jpeg' : 'image/png';
          const shown = await new Promise((resolve) => turned.toBlob(resolve, type, 0.92));
          if (!shown) throw new Error('not drawn');
          if (!current()) return;
          Object.assign(picture, { canvas: turned, url: URL.createObjectURL(shown), type: type, state: 'ready' });
          pictureLayer.replaceChildren(svg('image', { href: picture.url, x: 0, y: 0, width: board.width,
            height: board.height, preserveAspectRatio: 'none' }));
        } finally {
          if (typeof bitmap.close === 'function') bitmap.close();
        }
      } catch (_) {
        if (!current()) return;
        picture.state = 'failed';
      }
      showPictureState();
    }

    const pictureReady = () => board.version !== 2 || picture.state === 'ready';

    // The board shown at level (its size on the board unchanged), the
    // place under around (a pointer's [x, y] on screen; else the middle of
    // the view) kept where it is.
    function zoomTo(level, around) {
      const next = Math.min(Math.max(level, ZOOMS[0]), ZOOMS[ZOOMS.length - 1]);
      if (Math.abs(next - state.zoom) < 0.001) return;
      const rect = sheet.getBoundingClientRect();
      const ax = around ? around[0] - rect.left : sheet.clientWidth / 2;
      const ay = around ? around[1] - rect.top : sheet.clientHeight / 2;
      const ratio = next / state.zoom;
      state.zoom = next;
      canvas.style.width = `${next * 100}%`;
      sheet.dataset.zoomed = next > 1 ? 'true' : 'false';
      sheet.scrollLeft = (sheet.scrollLeft + ax) * ratio - ax;
      sheet.scrollTop = (sheet.scrollTop + ay) * ratio - ay;
      showZoom();
    }

    function showZoom() {
      zoomLevel.textContent = `${Math.round(state.zoom * 100)}%`;
      zoomOut.disabled = state.zoom <= ZOOMS[0];
      zoomIn.disabled = state.zoom >= ZOOMS[ZOOMS.length - 1];
    }

    // ⌘ or Ctrl with the wheel (a pinch on a trackpad) zooms where the
    // pointer is.
    sheet.addEventListener('wheel', (e) => {
      if (!(e.ctrlKey || e.metaKey)) return;
      e.preventDefault();
      zoomTo(state.zoom * Math.exp(-e.deltaY * 0.01), [e.clientX, e.clientY]);
    }, { passive: false });
    box.classList.add('workbench-whiteboard');
    box.replaceChildren(bar, sheet);

    function choose(next) {
      Object.assign(state, next);
      toolButtons.forEach((b) => {
        const on = b.dataset.tool === state.tool;
        b.classList.toggle('active', on);
        b.setAttribute('aria-pressed', on ? 'true' : 'false');
      });
      swatches.forEach((b) => b.classList.toggle('active', b.dataset.color === state.color));
      strokes.forEach((b) => b.classList.toggle('active', Number(b.dataset.stroke) === state.stroke));
      fills.forEach((b) => b.classList.toggle('active', b.dataset.fill === state.fill));
      colorPicker.face.innerHTML = `<span class="workbench-whiteboard-color-face" style="--wb-color:${COLORS[state.color]}"></span>`;
      showSize();
      if (typing) typing.restyle(next);
      strokePicker.face.innerHTML = strokeDot(STROKES.indexOf(state.stroke));
      fillPicker.face.innerHTML = fillSwatch(state.fill);
      grid.classList.toggle('active', state.grid);
      grid.setAttribute('aria-pressed', state.grid ? 'true' : 'false');
      gridLayer.style.display = state.grid ? '' : 'none';
      if (!frozen) sheet.dataset.tool = state.tool;
      if (state.tool !== 'select' && picked.length > 0) {
        picked = [];
        drawChrome();
      }
    }

    // The text being typed on the board (editText), or null: a press on the
    // pickers leaves the box as it is.
    let typing = null;
    bar.addEventListener('mousedown', (e) => {
      if (typing && e.target.closest('.workbench-whiteboard-picker')) e.preventDefault();
    });

    // The shapes chosen with the select tool (their ids), each drawn with a
    // box; one alone also has its handles. chosen: that one, or null when
    // none or several are.
    let picked = [];
    const chosenAll = () => board.shapes.filter((s) => picked.includes(s.id));
    const chosen = () => {
      const all = chosenAll();
      return all.length === 1 ? all[0] : null;
    };
    // A shape as it is drawn now (a joined line's ends at its shapes), and
    // the same let go of what it joins: moved, it stays where it is put.
    const drawnAs = (shape) => placed(shape, byId(board.shapes), board);
    const loose = (shape) => {
      const out = Object.assign({}, drawnAs(shape));
      delete out.from;
      delete out.to;
      delete out.path;
      return out;
    };
    // A joined line among shapes moved together follows them when it joins
    // one of them; otherwise it is let go and moved with them.
    const follows = (shape, ids) => !!((shape.from && ids.includes(shape.from)) || (shape.to && ids.includes(shape.to)));
    // The box around the shapes (as drawn).
    const boundsOf = (shapes) => {
      const boxes = shapes.map((s) => bounds(drawnAs(s)));
      if (boxes.length === 0) return { x: 0, y: 0, w: 0, h: 0 };
      const x = Math.min(...boxes.map((b) => b.x));
      const y = Math.min(...boxes.map((b) => b.y));
      return { x: x, y: y, w: Math.max(...boxes.map((b) => b.x + b.w)) - x, h: Math.max(...boxes.map((b) => b.y + b.h)) - y };
    };
    // How far shapes inside the box b can go by dx, dy and stay on the board.
    const shiftWithin = (b, dx, dy) => [within(b.x + dx, 0, Math.max(0, board.width - b.w)) - b.x,
      within(b.y + dy, 0, Math.max(0, board.height - b.h)) - b.y];
    // The shapes (by original, as kept before a move) moved by dx, dy: a
    // joined line let go unless it follows the others.
    function shifted(originals, dx, dy) {
      const ids = originals.map((o) => o.id);
      return originals.map((o) => {
        if ((o.from || o.to) && follows(o, ids)) return o;
        const base = o.from || o.to ? loose(o) : o;
        const b = bounds(base);
        return fitted(base, b, { x: b.x + dx, y: b.y + dy, w: b.w, h: b.h });
      });
    }
    // Puts shapes (with the ids of shapes on the board) in their places.
    function putBack(shapes) {
      shapes.forEach((shape) => {
        const index = board.shapes.findIndex((s) => s.id === shape.id);
        if (index >= 0) board.shapes[index] = shape;
      });
    }

    // The text size on its picker: the chosen texts' when they share one,
    // otherwise the one a new text takes.
    function showSize() {
      const shared = new Set(chosenAll().filter((s) => s.text).map(sizeOf));
      const size = shared.size === 1 ? [...shared][0] : state.size;
      sizes.forEach((b) => b.classList.toggle('active', Number(b.dataset.size) === size));
      sizePicker.face.innerHTML = `<i class="fa-solid fa-text-height"></i><span class="workbench-whiteboard-size-face">${size}</span>`;
    }

    // The chosen shape's buttons: off without one, the color inside for a
    // path only, and no way further up or down than the board has.
    function showChosen(all) {
      showSize();
      const n = all.length;
      const indices = all.map((s) => board.shapes.indexOf(s));
      copy.disabled = n === 0;
      remove.disabled = n === 0;
      // Already the top (or bottom) n shapes, in any order.
      front.disabled = n === 0 || indices.every((i) => i >= board.shapes.length - n);
      back.disabled = n === 0 || indices.every((i) => i < n);
      const paths = all.filter((s) => s.type === 'path');
      insidePicker.button.disabled = paths.length === 0;
      if (paths.length === 0) insidePicker.close();
      // The paths' color inside when they share one (null when they differ).
      const kinds = new Set(paths.map((path) => (COLORS[path.fill_color] ? path.fill_color : 'none')));
      const inside = kinds.size === 1 ? [...kinds][0] : null;
      insides.forEach((b) => b.classList.toggle('active', inside !== null && b.dataset.inside === inside));
      insidePicker.face.innerHTML = inside === null || inside === 'none'
        ? '<span class="workbench-whiteboard-color-face workbench-whiteboard-inside-none"></span>'
        : `<span class="workbench-whiteboard-color-face" style="--wb-color:${COLORS[inside]}"></span>`;
    }

    function drawChrome() {
      const all = chosenAll();
      picked = all.map((s) => s.id);
      showChosen(all);
      if (all.length === 0) {
        chrome.replaceChildren();
        return;
      }
      const boxOf = (b) => ({ x: b.x - PAD, y: b.y - PAD, w: b.w + PAD * 2, h: b.h + PAD * 2 });
      const parts = all.map((s) => {
        const box = boxOf(bounds(drawnAs(s)));
        return svg('rect', { x: box.x, y: box.y, width: box.w, height: box.h, class: 'workbench-whiteboard-selection',
          'data-handle': 'move' });
      });
      const shape = all.length === 1 ? all[0] : null;
      const box = boxOf(boundsOf(all));
      if (shape && shape.type !== 'text') {
        HANDLES.forEach(([name, fx, fy]) => parts.push(svg('rect', { x: box.x + box.w * fx - HANDLE / 2,
          y: box.y + box.h * fy - HANDLE / 2, width: HANDLE, height: HANDLE, class: 'workbench-whiteboard-handle',
          'data-handle': name })));
      }
      chrome.replaceChildren(...parts);
    }

    // The chosen shape restyled as the user picked (its color, its width or
    // the size of its text, its fill), as one change.
    function restyle(next) {
      const all = chosenAll();
      if (all.length === 0) return;
      change(() => all.forEach((shape) => {
        // A path without a line takes the color inside.
        if (next.color && shape.type === 'path' && shape.color === 'none') shape.fill_color = next.color;
        else if (next.color) shape.color = next.color;
        if (next.stroke && shape.type !== 'text') shape.stroke = next.stroke;
        if (next.size && shape.text) shape.size = next.size;
        if (next.fill && ['pen', 'rect', 'ellipse'].includes(shape.type)) shape.fill = next.fill;
      }));
    }

    // The color inside the chosen path (name, or 'none': nothing inside,
    // which a path without a line cannot be).
    function paintInside(name) {
      const paths = chosenAll().filter((shape) => shape.type === 'path' &&
        !(name === 'none' ? !shape.fill_color || shape.color === 'none' : shape.fill_color === name));
      if (paths.length === 0) return;
      change(() => paths.forEach((shape) => {
        if (name === 'none') delete shape.fill_color;
        else shape.fill_color = name;
      }));
    }

    // Copies of the chosen shapes a step down and right of them (as far as
    // the board goes), over the others and chosen in their place. A joined
    // line's copy joins the copies of the shapes copied with it, and is
    // otherwise let go.
    function duplicate() {
      const all = chosenAll();
      if (all.length === 0) return;
      const fresh = new Map(all.map((s) => [s.id, newId()]));
      const ids = [...fresh.keys()];
      const [dx, dy] = shiftWithin(boundsOf(all), COPY_STEP, COPY_STEP);
      const made = shifted(JSON.parse(JSON.stringify(all)), dx, dy).map((shape) => {
        const out = Object.assign(shape, { id: fresh.get(shape.id), by: 'user' });
        if (out.from || out.to) {
          if (follows(out, ids)) {
            if (out.from) out.from = fresh.get(out.from) || out.from;
            if (out.to) out.to = fresh.get(out.to) || out.to;
          }
        }
        return out;
      });
      change(() => {
        board.shapes.push(...made);
        picked = made.map((s) => s.id);
      });
    }

    // The chosen shapes over every other (front) or under them, in the
    // order they had among themselves.
    function reorder(toFront) {
      const all = chosenAll();
      const n = all.length;
      const indices = all.map((s) => board.shapes.indexOf(s));
      if (n === 0 || indices.every((i) => (toFront ? i >= board.shapes.length - n : i < n))) return;
      change(() => {
        const rest = board.shapes.filter((s) => !all.includes(s));
        board.shapes = toFront ? rest.concat(all) : all.concat(rest);
      });
    }

    function removeChosen() {
      const ids = chosenAll().map((s) => s.id);
      if (ids.length === 0) return;
      change(() => { board.shapes = board.shapes.filter((s) => !ids.includes(s.id)); });
    }

    function redraw() {
      const shapes = byId(board.shapes);
      layer.replaceChildren(...board.shapes.map((s) => shapeElement(s, shapes, board)).filter(Boolean));
      hideTyped();
      drawChrome();
      undo.disabled = past.length === 0;
      redo.disabled = future.length === 0;
      clear.disabled = board.shapes.length === 0;
    }

    // The text typed again now is seen in its box only.
    function hideTyped() {
      sheet.classList.toggle('is-typing', !!typing);
      [...layer.children].forEach((el) => el.classList.toggle('is-typed', !!typing && el.getAttribute('data-id') === typing.id));
    }

    const snapshot = () => JSON.stringify(board.shapes);

    // A change the user makes: kept for undo, drawn, and told.
    // Every shape taken off (undone with Undo).
    function clearAll() {
      if (board.shapes.length === 0) return;
      change(() => { board.shapes = []; });
    }

    function change(apply) {
      past.push(snapshot());
      if (past.length > HISTORY) past.shift();
      future.length = 0;
      apply();
      redraw();
      if (typeof onChange === 'function') onChange(handle.data());
    }

    // A change made already (a drag), kept for undo as from before and told.
    function keep(before) {
      past.push(before);
      if (past.length > HISTORY) past.shift();
      future.length = 0;
      redraw();
      if (typeof onChange === 'function') onChange(handle.data());
    }

    function step(from, to) {
      if (from.length === 0) return;
      to.push(snapshot());
      board.shapes = JSON.parse(from.pop());
      redraw();
      if (typeof onChange === 'function') onChange(handle.data());
    }

    // Where a pointer event is on the board.
    function at(e) {
      const rect = canvas.getBoundingClientRect();
      if (!(rect.width > 0 && rect.height > 0)) return [0, 0];
      return [round((e.clientX - rect.left) * board.width / rect.width),
        round((e.clientY - rect.top) * board.height / rect.height)];
    }

    // A place drawn to the nearest grid line when the grid is shown and it
    // is near one (not while Alt is held); elsewhere it stays as it is.
    const near = (v, e) => {
      if (!state.grid || (e && e.altKey)) return v;
      const rect = canvas.getBoundingClientRect();
      const reach = SNAP_PX * (rect.width > 0 ? board.width / rect.width : 1);
      const line = Math.round(v / GRID) * GRID;
      return Math.abs(line - v) <= reach ? line : v;
    };
    const snap = (p, e) => [near(p[0], e), near(p[1], e)];
    // Where a side of size moved to start goes: shifted so that the one of
    // its edges nearer a grid line is on it (as near takes it).
    const align = (start, size, e) => {
      const shifts = [near(start, e) - start, near(start + size, e) - (start + size)].filter((d) => d !== 0);
      return shifts.length === 0 ? start : start + shifts.reduce((a, b) => (Math.abs(b) < Math.abs(a) ? b : a));
    };
    const within = (v, low, high) => Math.min(Math.max(v, low), high);
    const freehand = () => state.tool === 'pen' || state.tool === 'marker';

    let drawing = null;

    function shapeFrom(start, end) {
      const base = { id: newId(), type: state.tool, by: 'user', color: state.color, stroke: state.stroke };
      if (state.tool === 'line' || state.tool === 'arrow') {
        return Object.assign(base, { x1: start[0], y1: start[1], x2: end[0], y2: end[1] });
      }
      return Object.assign(base, { x: Math.min(start[0], end[0]), y: Math.min(start[1], end[1]),
        w: round(Math.abs(end[0] - start[0])), h: round(Math.abs(end[1] - start[1])), fill: state.fill });
    }

    function strokeShape(points, id) {
      const shape = { id: id, type: state.tool, by: 'user', color: state.color, stroke: state.stroke, points: points };
      if (state.tool === 'pen') shape.fill = state.fill;
      return shape;
    }

    function eraseAt(e) {
      const hit = document.elementFromPoint ? document.elementFromPoint(e.clientX, e.clientY) : null;
      const shapeEl = hit && hit.closest ? hit.closest('[data-id]') : null;
      if (!shapeEl || !layer.contains(shapeEl)) return;
      const id = shapeEl.getAttribute('data-id');
      change(() => { board.shapes = board.shapes.filter((s) => s.id !== id); });
    }

    canvas.addEventListener('pointerdown', (e) => {
      if (e.button !== 0 || state.disposed || frozen) return;
      e.preventDefault();
      if (state.tool === 'text') {
        writeText(snap(at(e), e));
        return;
      }
      if (state.tool === 'select') {
        startSelect(e);
      } else if (state.tool === 'eraser') {
        drawing = { erasing: true };
        eraseAt(e);
      } else {
        const start = freehand() ? at(e) : snap(at(e), e);
        drawing = { start: start, points: [start] };
      }
      if (canvas.setPointerCapture) {
        try { canvas.setPointerCapture(e.pointerId); } catch (_) { /* not captured */ }
      }
    });

    canvas.addEventListener('pointermove', (e) => {
      if (!drawing) return;
      if (drawing.erasing) {
        eraseAt(e);
        return;
      }
      if (drawing.select) {
        dragSelect(e);
        return;
      }
      const now = freehand() ? at(e) : snap(at(e), e);
      if (freehand()) {
        const last = drawing.points[drawing.points.length - 1];
        if (Math.hypot(now[0] - last[0], now[1] - last[1]) < STEP) return;
        drawing.points.push(now);
        preview.replaceChildren(shapeElement(strokeShape(drawing.points, 'preview')));
      } else {
        drawing.end = now;
        preview.replaceChildren(shapeElement(Object.assign(shapeFrom(drawing.start, now), { id: 'preview' })));
      }
    });

    function finish() {
      const done = drawing;
      drawing = null;
      preview.replaceChildren();
      if (!done || done.erasing) return;
      if (done.select) {
        if (done.mode === 'area') {
          pickArea(done);
          return;
        }
        if (done.moved && done.before !== snapshot()) keep(done.before);
        return;
      }
      if (freehand()) {
        const shape = strokeShape(done.points.slice(0, 5000), newId());
        change(() => { board.shapes.push(shape); });
        return;
      }
      if (!done.end) return;
      const shape = shapeFrom(done.start, done.end);
      const tiny = shape.type === 'line' || shape.type === 'arrow'
        ? Math.hypot(shape.x2 - shape.x1, shape.y2 - shape.y1) < 4 : shape.w < 4 || shape.h < 4;
      if (tiny) return;
      change(() => { board.shapes.push(shape); });
    }
    // The select tool: a press on a handle resizes the chosen shape, on a
    // chosen shape's box or on a shape moves the chosen ones (choosing the
    // shape first when it is not), and elsewhere draws a box choosing the
    // shapes wholly inside it. With Shift, a shape pressed is added to the
    // chosen ones or taken out, and a box adds to them.
    function shapeAt(e, point) {
      const target = e.target && e.target.closest ? e.target.closest('[data-id]') : null;
      if (target && layer.contains(target)) return target.getAttribute('data-id');
      // Else the smallest shape whose box (with a margin) holds the point.
      let best = null;
      board.shapes.forEach((s) => {
        const b = bounds(drawnAs(s));
        const pad = PAD + widthOf(s) / 2;
        if (point[0] < b.x - pad || point[0] > b.x + b.w + pad || point[1] < b.y - pad || point[1] > b.y + b.h + pad) return;
        const area = (b.w + pad * 2) * (b.h + pad * 2);
        if (!best || area <= best.area) best = { id: s.id, area: area };
      });
      return best ? best.id : null;
    }

    function startSelect(e) {
      const point = at(e);
      if (canvas.focus) canvas.focus({ preventScroll: true });
      const grip = e.target && e.target.closest ? e.target.closest('[data-handle]') : null;
      let mode = grip && chrome.contains(grip) ? grip.getAttribute('data-handle') : null;
      if (mode !== 'move' && mode && !chosen()) mode = null;
      if (!mode || e.shiftKey) {
        const hit = shapeAt(e, point);
        if (e.shiftKey) {
          if (hit) {
            picked = picked.includes(hit) ? picked.filter((id) => id !== hit) : picked.concat(hit);
            drawChrome();
          } else {
            drawing = { select: true, mode: 'area', start: point, end: point, adding: picked.slice() };
          }
          return;
        }
        if (!hit) {
          picked = [];
          drawChrome();
          drawing = { select: true, mode: 'area', start: point, end: point, adding: [] };
          return;
        }
        if (!picked.includes(hit)) picked = [hit];
        mode = 'move';
        drawChrome();
      }
      const all = chosenAll();
      if (all.length === 0) return;
      if (mode !== 'move') {
        const shape = all[0];
        const original = shape.from || shape.to ? loose(shape) : Object.assign({}, shape);
        drawing = { select: true, mode: mode, start: point, from: bounds(original), original: original,
          before: snapshot(), moved: false };
        return;
      }
      const originals = all.map((s) => Object.assign({}, s));
      drawing = { select: true, mode: 'move', start: point, from: boundsOf(all), originals: originals,
        before: snapshot(), moved: false };
    }

    // The box drawn with the select tool, and the shapes wholly inside it
    // chosen (with those chosen before, with Shift).
    function areaOf(d) {
      return { x: Math.min(d.start[0], d.end[0]), y: Math.min(d.start[1], d.end[1]),
        w: Math.abs(d.end[0] - d.start[0]), h: Math.abs(d.end[1] - d.start[1]) };
    }

    function pickArea(d) {
      const a = areaOf(d);
      const inside = a.w < 4 && a.h < 4 ? [] : board.shapes.filter((s) => {
        const b = bounds(drawnAs(s));
        return b.x >= a.x && b.y >= a.y && b.x + b.w <= a.x + a.w && b.y + b.h <= a.y + a.h;
      }).map((s) => s.id);
      picked = d.adding.concat(inside.filter((id) => !d.adding.includes(id)));
      drawChrome();
    }

    function dragSelect(e) {
      const d = drawing;
      const now = at(e);
      if (d.mode === 'area') {
        d.end = now;
        const a = areaOf(d);
        preview.replaceChildren(svg('rect', { x: a.x, y: a.y, width: a.w, height: a.h,
          class: 'workbench-whiteboard-area' }));
        return;
      }
      const dx = now[0] - d.start[0];
      const dy = now[1] - d.start[1];
      const b = d.from;
      if (d.mode === 'move') {
        const [mx, my] = shiftWithin(b, align(b.x + dx, b.w, e) - b.x, align(b.y + dy, b.h, e) - b.y);
        putBack(shifted(d.originals, mx, my));
        d.moved = d.moved || dx !== 0 || dy !== 0;
        redraw();
        return;
      }
      const m = d.mode;
      let left = b.x;
      let right = b.x + b.w;
      let top = b.y;
      let bottom = b.y + b.h;
      if (m.includes('w') && b.w > 0) left = within(near(b.x + dx, e), 0, board.width);
      if (m.includes('e') && b.w > 0) right = within(near(b.x + b.w + dx, e), 0, board.width);
      if (m.includes('n') && b.h > 0) top = within(near(b.y + dy, e), 0, board.height);
      if (m.includes('s') && b.h > 0) bottom = within(near(b.y + b.h + dy, e), 0, board.height);
      const to = { x: Math.min(left, right), y: Math.min(top, bottom), w: Math.abs(right - left), h: Math.abs(bottom - top) };
      if ((b.w > 0 && to.w < 4) || (b.h > 0 && to.h < 4)) return;
      const index = board.shapes.findIndex((s) => s.id === d.original.id);
      if (index < 0) return;
      board.shapes[index] = fitted(d.original, b, to);
      d.moved = d.moved || dx !== 0 || dy !== 0;
      redraw();
    }

    // With the select tool, Ctrl or Cmd with A anywhere on the whiteboard
    // (its buttons or the board, not a field being typed in) chooses every
    // shape, not the page's text, and the board takes the keys after it.
    // The key goes no further: the desktop app selects the page's text from
    // a listener of its own on the document.
    box.addEventListener('keydown', (e) => {
      if (drawing || frozen || state.tool !== 'select') return;
      if (!((e.ctrlKey || e.metaKey) && !e.altKey && e.key.toLowerCase() === 'a')) return;
      const target = e.target;
      if (target && (target.isContentEditable || ['INPUT', 'TEXTAREA', 'SELECT'].includes(target.tagName))) return;
      e.preventDefault();
      e.stopPropagation();
      picked = board.shapes.map((s) => s.id);
      drawChrome();
      if (canvas.focus) canvas.focus({ preventScroll: true });
    });

    // With shapes chosen: Delete or Backspace removes them, the arrows move
    // them (by 10 with Shift), Ctrl or Cmd with D copies them, ] and [ put
    // them over and under the others, Esc lets them go.
    canvas.addEventListener('keydown', (e) => {
      if (drawing || frozen) return;
      const all = chosenAll();
      if (all.length === 0) return;
      const arrows = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] };
      if (e.key === 'Delete' || e.key === 'Backspace') {
        e.preventDefault();
        removeChosen();
      } else if ((e.ctrlKey || e.metaKey) && !e.altKey && e.key.toLowerCase() === 'd') {
        e.preventDefault();
        duplicate();
      } else if (e.key === ']' || e.key === '[') {
        e.preventDefault();
        reorder(e.key === ']');
      } else if (e.key === 'Escape') {
        e.preventDefault();
        picked = [];
        drawChrome();
      } else if (arrows[e.key]) {
        e.preventDefault();
        const by = e.shiftKey ? 10 : 1;
        const [dx, dy] = shiftWithin(boundsOf(all), arrows[e.key][0] * by, arrows[e.key][1] * by);
        change(() => putBack(shifted(all.map((s) => Object.assign({}, s)), dx, dy)));
      }
    });

    canvas.addEventListener('pointerup', finish);
    canvas.addEventListener('pointercancel', finish);

    // A text typed in a box over the board at point (its top left): Enter
    // keeps it (Shift+Enter starts a new line), so does leaving the box, and
    // Esc lets it go. keep(text) is given what was typed (maybe empty).
    // The box is as large as what is typed, its letters where they are drawn
    // after; id: the text written again. The bar's pickers restyle it.
    function editText(point, { initial = '', colorName = state.color, id = null, keep }) {
      const rect = canvas.getBoundingClientRect();
      const input = element('textarea', 'form-control workbench-whiteboard-input');
      input.rows = 1;
      input.wrap = 'off';
      input.value = initial;
      input.style.left = `${(point[0] / board.width) * rect.width}px`;
      input.style.top = `${(point[1] / board.height) * rect.height}px`;
      const fit = () => {
        input.style.width = '0';
        input.style.height = '0';
        // Room for the next letter on the right.
        input.style.width = `${Math.ceil(input.scrollWidth + parseFloat(input.style.fontSize) / 2)}px`;
        input.style.height = `${input.scrollHeight + 2}px`;
      };
      const dress = ({ size, color }) => {
        if (size) input.style.fontSize = `${(size / board.height) * rect.height}px`;
        if (color) input.style.color = COLORS[color] || COLORS.black;
        if (size) fit();
      };
      input.setAttribute('aria-label', t('ui.workbench.wb_text', 'Text'));
      sheet.appendChild(input);
      typing = { id: id, restyle: dress };
      dress({ size: state.size, color: colorName });
      hideTyped();
      input.addEventListener('input', fit);
      let done = false;
      const finish = (save) => {
        if (done) return;
        done = true;
        const text = input.value.replace(/\s+$/, '').slice(0, 1000);
        input.remove();
        typing = null;
        hideTyped();
        if (save) keep(text);
      };
      input.addEventListener('keydown', (e) => {
        if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
          e.preventDefault();
          finish(true);
        } else if (e.key === 'Escape') {
          e.preventDefault();
          finish(false);
        }
      });
      input.addEventListener('blur', () => finish(true));
      setTimeout(() => input.focus(), 0);
    }

    // A new text where the user clicked.
    function writeText(point) {
      editText(point, {
        keep: (text) => {
          if (!text.trim()) return;
          const shape = { id: newId(), type: 'text', by: 'user', color: state.color, size: state.size, x: point[0],
            y: point[1], text: text };
          change(() => { board.shapes.push(shape); });
        }
      });
    }

    // With the select tool, a double click on a rectangle, an ellipse or a
    // text writes its text again: a shape's text in its middle (none when
    // left empty), a text's own (taken off when left empty).
    canvas.addEventListener('dblclick', (e) => {
      if (state.tool !== 'select' || state.disposed || drawing || frozen) return;
      const id = shapeAt(e, at(e));
      const shape = board.shapes.find((s) => s.id === id);
      if (!shape || !['rect', 'ellipse', 'text'].includes(shape.type)) return;
      e.preventDefault();
      const b = bounds(shape);
      if (shape.text) choose({ size: sizeOf(shape) });
      editText([b.x, b.y], {
        initial: shape.text || '', colorName: shape.color, id: shape.type === 'text' ? id : null,
        keep: (text) => {
          if ((shape.text || '') === text) return;
          change(() => {
            const now = board.shapes.find((s) => s.id === id);
            if (!now) return;
            if (text.trim()) {
              now.text = text;
              now.size = state.size;
            } else if (now.type === 'text') {
              board.shapes = board.shapes.filter((s) => s.id !== id);
            } else {
              delete now.text;
              delete now.size;
            }
          });
        }
      });
    });

    // The board written out as a file of kind (svg, png or pdf) to keep or
    // pass on, handed to save with the board's name (the file itself stays
    // the board's shapes).
    // A board drawn on a picture is written out only with it (the SVG
    // holds it), never on a blank sheet.
    function exportAs(kind) {
      if (typeof save !== 'function') return;
      if (!pictureReady()) {
        if (typeof window.setAlert === 'function') {
          window.setAlert(t('ui.workbench.wb_pictureMissing', 'The picture under this whiteboard could not be shown.'),
            'warning');
        }
        return;
      }
      const base = String(name || 'whiteboard').replace(/\.wb\.json$/i, '') || 'whiteboard';
      if (kind === 'svg') {
        const under = picture.canvas ? picture.canvas.toDataURL(picture.type, 0.92) : null;
        save(new Blob([`<?xml version="1.0" encoding="UTF-8"?>\n${svgText(sheetData(), under)}`],
          { type: 'image/svg+xml' }), `${base}.svg`);
        return;
      }
      const out = document.createElement('canvas');
      out.width = board.width * 2;
      out.height = board.height * 2;
      paint(board, out.getContext('2d'), out.width, out.height, picture.canvas);
      if (kind === 'png') {
        out.toBlob((png) => { if (png) save(png, `${base}.png`); }, 'image/png');
        return;
      }
      out.toBlob(async (jpeg) => {
        if (!jpeg) return;
        save(pdfOf(new Uint8Array(await jpeg.arrayBuffer()), out.width, out.height), `${base}.pdf`);
      }, 'image/jpeg', 0.92);
    }

    // The board with what svgText needs to know of its picture (which one).
    const sheetData = () => Object.assign(handle.data(),
      board.version === 2 ? { background: { sha256: board.picture } } : {});

    const handle = {
      // The server keeps the sheet and the picture as they are; the
      // version says which kind of board this page saves.
      data: () => ({ version: board.version, width: board.width, height: board.height,
        shapes: board.shapes.map((s) => Object.assign({}, s)) }),
      load: (next) => {
        const was = `${board.version}|${board.picture}`;
        board = boardOf(next, overlay);
        picked = [];
        past.length = 0;
        future.length = 0;
        fitSheet();
        redraw();
        if (`${board.version}|${board.picture}` !== was) takePicture();
      },
      size: () => ({ width: board.width, height: board.height }),
      pictureReady: pictureReady,
      retryPicture: () => { if (picture.state === 'failed') takePicture(); },
      paint: (context, width, height) => {
        if (!pictureReady()) return false;
        paint(board, context, width, height, picture.canvas);
        return true;
      },
      exportAs: exportAs,
      clear: () => { if (!frozen) clearAll(); },
      isEmpty: () => board.shapes.length === 0,
      dispose: () => {
        state.disposed = true;
        pictureRun += 1;
        letPictureGo();
        pickers.forEach((p) => p.close());
        tips.forEach((tip) => { try { tip.dispose(); } catch (_) { /* gone with the board */ } });
      }
    };
    choose({});
    showZoom();
    redraw();
    takePicture();
    return handle;
  }

  window.WorkbenchWhiteboard = {
    show: show, svgText: svgText, pdfOf: pdfOf, route: route, textSize: textSize, WIDTH: WIDTH, HEIGHT: HEIGHT, COLORS: COLORS,
    // Drawing over an image: its sheet, and its shapes painted alone.
    overlayFrame: overlayFrame, EARLIER_ALPHA: EARLIER_ALPHA,
    paintShapes: (data, context, width, height, alpha) => paintShapes(boardOf(data, { width: data.width, height: data.height }),
      context, width, height, alpha)
  };
  if (typeof module !== 'undefined' && module.exports) module.exports = window.WorkbenchWhiteboard;
})(typeof window !== 'undefined' ? window : globalThis);

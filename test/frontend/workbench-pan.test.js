/**
 * @jest-environment jsdom
 */
// The hand that moves a zoomed view, and the line saying a text can be
// selected to point at it.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('WorkbenchPan', () => {
  let view;
  let pan;

  beforeEach(() => {
    jest.resetModules();
    window.localStorage.clear();
    document.body.innerHTML = '<div id="view"><p id="in"></p><div class="workbench-pointer" id="mark"></div></div>';
    view = document.getElementById('view');
    require(js('monadic/workbench-pointer.js'));
    require(js('monadic/workbench-pan.js'));
    pan = window.WorkbenchPan.attach({ view, tips: [] });
    document.body.appendChild(pan.controls);
  });

  const hand = () => pan.controls.querySelector('.workbench-pan-toggle');
  const fire = (type, x, y, target) => {
    const e = new MouseEvent(type, { bubbles: true, cancelable: true, clientX: x, clientY: y, button: 0 });
    Object.defineProperty(e, 'pointerId', { value: 1 });
    target.dispatchEvent(e);
  };
  const drag = (target) => {
    fire('pointerdown', 100, 100, target);
    fire('pointermove', 70, 80, target);
    fire('pointerup', 70, 80, target);
  };
  const at = () => [view.scrollLeft, view.scrollTop];

  test('is on and shown only while zoomed, and moves the view as it is dragged', () => {
    const inside = document.getElementById('in');
    expect(pan.controls.hidden).toBe(true);
    drag(inside);
    expect(at()).toEqual([0, 0]);
    pan.setZoomed(true);
    expect(pan.controls.hidden).toBe(false);
    expect(hand().getAttribute('aria-pressed')).toBe('true');
    drag(inside);
    expect(at()).toEqual([30, 20]);
    hand().click();
    drag(inside);
    expect(at()).toEqual([30, 20]);
    pan.setZoomed(false);
    expect(pan.controls.hidden).toBe(true);
  });

  test('leaves a drag on a mark, or while one is drawn, to the mark', () => {
    pan.setZoomed(true);
    drag(document.getElementById('mark'));
    expect(at()).toEqual([0, 0]);
    document.getElementById('in').className = 'workbench-pointer-drawing';
    drag(document.getElementById('in'));
    expect(at()).toEqual([0, 0]);
  });

  test('moves with the arrow keys on its button', () => {
    pan.setZoomed(true);
    const press = new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true, cancelable: true });
    hand().dispatchEvent(press);
    expect(at()).toEqual([0, 60]);
    expect(press.defaultPrevented).toBe(true);
  });

  test('says a text can be selected until the user has selected one', () => {
    document.body.appendChild(window.WorkbenchPointer.selectHint());
    expect(document.querySelector('.workbench-select-hint').textContent).toBe('Select text to point the AI at it');
    window.WorkbenchPointer.selected();
    expect(document.querySelector('.workbench-select-hint')).toBeNull();
    expect(window.WorkbenchPointer.selectHint()).toBeNull();
  });
});

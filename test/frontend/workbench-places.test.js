/**
 * @jest-environment jsdom
 */
// The work screen's present desk: Now and Latest in one panel.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('WorkbenchPlaces', () => {
  let container;

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = '<div id="view"></div>';
    container = document.getElementById('view');
    require(js('monadic/workbench-places.js'));
  });

  test('makes one panel, the desk, with a head and a body, and no place for what was put away', () => {
    const desk = window.WorkbenchPlaces.build(container);
    expect(Array.from(container.children)).toEqual([desk.root]);
    expect(desk.title.textContent.trim()).toBe('On the desk');
    expect(desk.root.classList.contains('shaded-panel')).toBe(true);
    expect(desk.head.tagName).toBe('H5');
    expect(desk.body.parentElement).toBe(desk.root);
  });

  test('takes a desk with only what the last turn left as not empty', () => {
    const desk = window.WorkbenchPlaces.build(container);
    desk.fill({ current: 0, latest: 1 }, { limit: 10 });
    expect(desk.body.querySelector('.workbench-place-none')).toBeNull();
  });

  test('counts Now against its limit and shows it only as it nears the limit, and says when the desk holds nothing', () => {
    const desk = window.WorkbenchPlaces.build(container);
    const near = () => desk.root.classList.contains('is-near-limit');
    desk.fill({ current: 0, latest: 0 }, { limit: 10 });
    expect(desk.count.textContent).toBe('0 / 10');
    expect(near()).toBe(false);
    expect(desk.body.querySelector('.workbench-place-none').textContent).toBe('Drop a file here, or use the buttons above');
    desk.fill({ current: 2, latest: 1 }, { limit: 10 });
    expect(desk.count.textContent).toBe('2 / 10');
    expect(near()).toBe(false);
    desk.fill({ current: 8, latest: 0 }, { limit: 10 });
    expect(near()).toBe(true);
    expect(desk.body.querySelector('.workbench-place-none')).toBeNull();
  });
});

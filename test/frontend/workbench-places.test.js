/**
 * @jest-environment jsdom
 */
// The work screen's present desk: Now and Latest in one panel, and a drawer
// of what was put away, folded by hand and narrowed by name.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('WorkbenchPlaces', () => {
  let container;

  beforeEach(() => {
    jest.resetModules();
    window.localStorage.clear();
    document.body.innerHTML = '<div id="view"></div>';
    container = document.getElementById('view');
    require(js('monadic/workbench-places.js'));
  });

  const row = (name) => {
    const node = document.createElement('div');
    node.className = 'workbench-stash-row';
    const span = document.createElement('span');
    span.className = 'workbench-stash-name';
    span.textContent = name;
    node.appendChild(span);
    return node;
  };

  test('makes the desk and the drawer, each a panel with a head and a body of its own', () => {
    const places = window.WorkbenchPlaces.build(container);
    expect(Array.from(container.querySelectorAll('.workbench-place')).map((n) => n.dataset.place)).toEqual(['desk', 'stash']);
    expect(places.regions.desk.title.textContent.trim()).toBe('On the desk');
    expect(places.regions.stash.title.textContent.trim()).toBe('Put away');
    expect(places.regions.desk.root.classList.contains('shaded-panel')).toBe(true);
    expect(places.regions.desk.head.tagName).toBe('H5');
    // The desk does not fold; the drawer does.
    expect(places.regions.desk.head.querySelector('.sidebar-collapse-icon')).toBeNull();
    expect(places.regions.stash.head.querySelector('.sidebar-collapse-icon')).not.toBeNull();
    expect(places.regionOf(places.regions.stash.body.appendChild(document.createElement('p')))).toBe('stash');
  });

  test('shows Now, Latest and Before on the desk (what the AI sees), and Put away in the drawer', () => {
    const regionOf = window.WorkbenchPlaces.regionOf;
    expect(['current', 'latest', 'previous', 'stash'].map(regionOf)).toEqual(['desk', 'desk', 'desk', 'stash']);
  });

  test('makes the drawer taller or shorter from the line along its top, kept while it is open', () => {
    Object.defineProperty(container, 'clientHeight', { value: 800, configurable: true });
    const places = window.WorkbenchPlaces.build(container);
    const drawer = places.regions.stash.root;
    const grip = drawer.querySelector('.workbench-drawer-grip');
    expect(grip.getAttribute('role')).toBe('separator');
    const head = places.regions.stash.head;
    if (drawer.classList.contains('is-folded')) head.click();
    drawer.getBoundingClientRect = () => ({ height: 200, top: 0, bottom: 200, left: 0, right: 0, width: 0 });
    grip.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }));
    expect(drawer.style.height).toBe('224px');
    head.click();
    expect(drawer.classList.contains('is-folded')).toBe(true);
    expect(drawer.style.height).toBe('');
    head.click();
    expect(drawer.style.height).toBe('224px');
  });

  test('takes a desk with only what the turn before last left as not empty', () => {
    const places = window.WorkbenchPlaces.build(container);
    places.fill({ current: 0, latest: 0, previous: 1, stash: 0 }, { limit: 10 });
    expect(places.regions.desk.body.querySelector('.workbench-place-none')).toBeNull();
  });

  test('counts Now against its limit and shows it only as it nears the limit, says when the desk holds nothing, and counts the drawer', () => {
    const places = window.WorkbenchPlaces.build(container);
    const near = () => places.regions.desk.root.classList.contains('is-near-limit');
    places.fill({ current: 0, latest: 0, stash: 0 }, { limit: 10 });
    expect(places.regions.desk.count.textContent).toBe('0 / 10');
    expect(near()).toBe(false);
    expect(places.regions.desk.body.querySelector('.workbench-place-none').textContent).toBe('Drop a file here, or use the buttons above');
    expect(places.regions.stash.root.classList.contains('is-empty')).toBe(true);
    places.fill({ current: 2, latest: 1, stash: 4 }, { limit: 10 });
    expect(places.regions.desk.count.textContent).toBe('2 / 10');
    expect(near()).toBe(false);
    places.fill({ current: 8, latest: 0, stash: 4 }, { limit: 10 });
    expect(near()).toBe(true);
    expect(places.regions.desk.body.querySelector('.workbench-place-none')).toBeNull();
    expect(places.regions.stash.count.textContent).toBe('4');
  });

  test('keeps the drawer folded at first, opens and folds it from its head, with the keys too, and keeps that', () => {
    let places = window.WorkbenchPlaces.build(container);
    const drawer = places.regions.stash;
    expect(drawer.root.classList.contains('is-folded')).toBe(true);
    expect(drawer.head.getAttribute('aria-expanded')).toBe('false');
    drawer.head.click();
    expect(drawer.root.classList.contains('is-folded')).toBe(false);
    expect(drawer.head.getAttribute('aria-expanded')).toBe('true');
    // The next page opens it as it was left.
    places = window.WorkbenchPlaces.build(container);
    expect(places.regions.stash.root.classList.contains('is-folded')).toBe(false);
    places.regions.stash.head.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
    expect(places.regions.stash.root.classList.contains('is-folded')).toBe(true);
  });

  test('narrows the drawer to the rows whose name holds what is typed, in any case, also after a fill', () => {
    const places = window.WorkbenchPlaces.build(container);
    const body = places.regions.stash.body;
    body.append(row('Plan.pdf'), row('notes.txt'), row('whiteboard-1.png'));
    places.regions.stash.filter.value = 'PL';
    places.regions.stash.filter.dispatchEvent(new Event('input'));
    expect(Array.from(body.children).map((n) => n.hidden)).toEqual([false, true, true]);
    body.appendChild(row('plain.md'));
    places.fill({ current: 0, latest: 0, stash: 4 }, {});
    expect(Array.from(body.children).map((n) => n.hidden)).toEqual([false, true, true, false]);
    places.regions.stash.filter.value = '';
    places.regions.stash.filter.dispatchEvent(new Event('input'));
    expect(Array.from(body.children).every((n) => !n.hidden)).toBe(true);
  });
});

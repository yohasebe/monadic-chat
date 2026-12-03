/**
 * @jest-environment jsdom
 */
// A video on the work screen: its player shows the subtitles the server
// names for it (a <track> from the work screen's own address), also when
// they come after the video was drawn; the page tells the player's time, and
// gives the frame the player shows for a look at the video.
const path = require('path');

const js = (f) => path.join(__dirname, '../../docker/services/ruby/public/js', f);

describe('Workbench video', () => {
  let sent;
  let layout;

  const clip = {
    id: 'i_v', kind: 'file', actor: 'user', name: 'clip.mp4', path: 'clip.mp4', preview: 'video',
    sha256: 'e'.repeat(64), version: 'e'.repeat(64), status: 'ok'
  };

  function view(extra = {}) {
    window.Workbench.onView(Object.assign({
      board: { board_id: 'b1', chat_id: 'c_1', revision: 1, items: [clip] },
      approvals: { i_v: 'tok-i_v' },
      assets: { i_v: '/workbench/asset/v' },
      selected: 'i_v',
      selection_serial: 7
    }, extra));
  }

  const player = () => document.querySelector('#workbench-view video');

  // The player as a browser has it once it can show a frame.
  function playing(media, { time = 83.4, duration = 754.2, ready = 4, width = 640, height = 360 } = {}) {
    Object.defineProperty(media, 'currentTime', { value: time, configurable: true, writable: true });
    Object.defineProperty(media, 'duration', { value: duration, configurable: true });
    Object.defineProperty(media, 'readyState', { value: ready, configurable: true });
    Object.defineProperty(media, 'videoWidth', { value: width, configurable: true });
    Object.defineProperty(media, 'videoHeight', { value: height, configurable: true });
    media.parentElement.getBoundingClientRect = () => ({ top: 20, bottom: 200, left: 0, right: 400, height: 180, width: 400 });
  }

  beforeEach(() => {
    jest.resetModules();
    document.body.innerHTML = `
      <div id="discourse"></div>
      <div id="workbench-status"></div>
      <div id="workbench-view" hidden></div>
      <div id="workbench-turn" hidden></div>
      <textarea id="message"></textarea>
      <span id="side-tab-work-new" hidden></span>
      <div id="work-screen-pane"><div class="workbench-head"><div class="workbench-put"><button id="workbench-put"></button></div></div><input type="file" id="workbench-put-input" multiple></div>`;
    sent = [];
    layout = { hidden: false, pane: 'work' };
    window.LayoutController = {
      isMenuHidden: () => layout.hidden,
      setMenuHidden: jest.fn((h) => { layout.hidden = h; }),
      selectedPane: () => layout.pane,
      setPane: jest.fn((p) => { layout.pane = p; })
    };
    window.WorkScreen = { refresh: jest.fn() };
    window.safeWsSend = (payload, opts) => sent.push({ payload, opts });
    window.SessionState = { getMessages: () => [] };
    window.setAlert = jest.fn();
    delete window.electronAPI;
    delete global.webUIi18n;
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/workbench-places.js'));
    require(js('monadic/workbench.js'));
  });

  afterEach(() => {
    delete global.fetch;
    jest.restoreAllMocks();
  });

  describe('subtitles', () => {
    test('puts the subtitles the server names on the player, shown by default, once', () => {
      view({ subtitles: { i_v: '/workbench/asset/sub-1' } });
      const tracks = player().querySelectorAll('track');
      expect(tracks.length).toBe(1);
      expect(tracks[0].getAttribute('src')).toBe('/workbench/asset/sub-1');
      expect(tracks[0].kind).toBe('subtitles');
      expect(tracks[0].default).toBe(true);
      expect(tracks[0].label).toBe('Transcript');
      view({ board: { board_id: 'b1', chat_id: 'c_1', revision: 2, items: [clip] }, subtitles: { i_v: '/workbench/asset/sub-2' } });
      expect(player().querySelectorAll('track').length).toBe(1);
    });

    test('gives a video drawn before its subtitles were made the subtitles, on the same player', () => {
      view();
      const first = player();
      expect(first.querySelector('track')).toBeNull();
      view({ board: { board_id: 'b1', chat_id: 'c_1', revision: 2, items: [clip] }, subtitles: { i_v: '/workbench/asset/sub-1' } });
      expect(player()).toBe(first);
      expect(first.querySelector('track').getAttribute('src')).toBe('/workbench/asset/sub-1');
    });

    test('puts no track on a video without subtitles, nor on an audio file', () => {
      const talk = Object.assign({}, clip, { id: 'i_a', name: 'talk.mp3', path: 'talk.mp3', preview: 'audio' });
      view({ board: { board_id: 'b1', chat_id: 'c_1', revision: 1, items: [talk] }, assets: { i_a: '/workbench/asset/a' },
        selected: 'i_a', subtitles: { i_a: '/workbench/asset/sub-a' } });
      expect(document.querySelector('#workbench-view audio track')).toBeNull();
    });
  });

  describe("the player's time and frame", () => {
    const flush = () => new Promise((r) => setTimeout(r, 0));

    async function answer(request) {
      const posted = jest.fn(() => Promise.resolve({ status: 204 }));
      global.fetch = posted;
      window.Workbench.onCapture(Object.assign({
        type: 'workbench_capture', id: 'cap-v', item_id: 'i_v', version: 'e'.repeat(64), serial: 7, wants: ['frame']
      }, request));
      await flush();
      expect(posted).toHaveBeenCalledTimes(1);
      return JSON.parse(posted.mock.calls[0][1].body);
    }

    function canvasDraws() {
      const drawImage = jest.fn();
      jest.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => ({ drawImage }));
      jest.spyOn(HTMLCanvasElement.prototype, 'toDataURL').mockImplementation(() => 'data:image/png;base64,iVBORw0KGgo=');
      return drawImage;
    }

    test("tells the player's time of the video shown", () => {
      view();
      playing(player());
      expect(window.Workbench.rangeNow()).toMatchObject({
        item_id: 'i_v', range: { position_seconds: 83, duration_seconds: 754 }, note: null
      });
    });

    test('gives the frame the player shows, as drawn from the player, with its time and the length', async () => {
      view();
      const media = player();
      playing(media);
      const drawImage = canvasDraws();
      const body = await answer();
      expect(drawImage).toHaveBeenCalledWith(media, 0, 0, 640, 360, 0, 0, 640, 360);
      expect(body).toMatchObject({
        image: 'iVBORw0KGgo=', position: 83.4, duration: 754.2,
        crop: { x: 0, y: 0, width: 640, height: 360, sent_width: 640, sent_height: 360 }
      });
    });

    test('gives no frame while the player has none to show, or the pane is not shown', async () => {
      view();
      playing(player(), { ready: 1 });
      canvasDraws();
      expect(await answer()).toMatchObject({ image_note: 'drawing' });
      expect((await answer()).image).toBeUndefined();
      playing(player());
      layout.pane = 'settings';
      expect(await answer()).toMatchObject({ image_note: 'not_in_view' });
    });

    test('gives no frame for another item than the one asked for', async () => {
      view();
      playing(player());
      canvasDraws();
      const body = await answer({ item_id: 'i_other' });
      expect(body).toEqual({ range: null, note: 'selection_changed' });
    });
  });
});

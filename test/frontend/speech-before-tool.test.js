/**
 * @jest-environment jsdom
 */

// Speech read before a tool that takes a while (reply_continues): the answer
// is still being made, so its spinner stays while the speech plays and when
// it ends, and the rest of the answer plays after it.

const js = (f) => `../../docker/services/ruby/public/js/monadic/${f}`;
let made;

function fakeAudio() {
  const el = { playbackRate: 1, src: '', onended: null, onerror: null, play: jest.fn(() => Promise.resolve()),
    pause: jest.fn(), addEventListener: jest.fn() };
  made.push(el);
  return el;
}

const spinner = () => document.getElementById('monadic-spinner');
const shown = () => spinner().style.display !== 'none';
const audio = (id, extra) => window.addToAudioQueue(new Uint8Array([1, 2, 3]), id, 'audio/mpeg', extra);
const early = { replyContinues: true };
const complete = (extra) => window.WsTTSHandler.handleTTSComplete(Object.assign({ type: 'tts_complete', total_segments: 1 }, extra));

beforeEach(() => {
  jest.resetModules();
  document.body.innerHTML = '<div id="discourse"></div><div id="monadic-spinner"><span><i></i> Making</span></div>' +
    '<div id="tts-toast"><div id="tts-toast-body"></div></div>';
  made = [];
  window.Audio = jest.fn(fakeAudio);
  global.URL.createObjectURL = jest.fn(() => 'blob:x');
  global.URL.revokeObjectURL = jest.fn();
  window.setAlert = jest.fn();
  window.messages = [{}];
  window.params = { auto_speech: true };
  window.streamingResponse = false;
  window.autoSpeechActive = false;
  window.autoPlayAudio = false;
  window._ttsPartsPending = false;
  window._replyContinues = false;
  ['dom-helpers', 'ws-audio-playback', 'ws-audio-queue', 'ws-auto-speech', 'ws-tts-handler'].forEach((f) => require(js(f)));
  window.setTextResponseCompleted(false);
  window.setTtsPlaybackStarted(false);
  window.isForegroundTab = () => true;
  made = [];
});

afterEach(() => {
  delete window._ttsPartsPending;
  delete window._replyContinues;
});

test('the spinner stays while it plays, when it was sent whole and when it ends', async () => {
  audio('a', early);
  await Promise.resolve();
  window.WsTTSHandler.handleTTSProgress({ reply_continues: true });
  complete({ reply_continues: true });
  expect(shown()).toBe(true);
  made[0].onended();
  expect(shown()).toBe(true);
  expect(spinner().textContent).toContain('Making');
  expect(window._ttsPlaybackStarted).toBe(false);
});

test('the spinner stays also when the speech of the answer before was played', async () => {
  window.setTextResponseCompleted(true);
  window.setTtsPlaybackStarted(true);
  audio('a', early);
  await Promise.resolve();
  expect(shown()).toBe(true);
});

test('the rest plays after it, and ends the speech', async () => {
  audio('a', early);
  audio('b');
  complete();
  expect(made).toHaveLength(1);
  made[0].onended();
  expect(made).toHaveLength(2);
  await Promise.resolve();
  expect(window._ttsPlaybackStarted).toBe(true);
  made[1].onended();
  expect(shown()).toBe(false);
});

test('with no rest, the end of the answer ends the speech, played out or still playing', () => {
  audio('a', early);
  complete({ reply_continues: true });
  made[0].onended();
  complete({ total_segments: 0 });
  expect(shown()).toBe(false);
  expect(window._replyContinues).toBe(false);

  window.removeStopButtonHighlight = jest.fn();
  audio('b', early);
  complete({ total_segments: 0 });
  expect(window.removeStopButtonHighlight).not.toHaveBeenCalled();
  made[1].onended();
  expect(window.removeStopButtonHighlight).toHaveBeenCalled();
});

test('it does not end the speech while its answer goes on', () => {
  window.removeStopButtonHighlight = jest.fn();
  audio('a', early);
  complete({ reply_continues: true });
  made[0].onended();
  expect(window.removeStopButtonHighlight).not.toHaveBeenCalled();
});

test('read by the browser, it leaves the spinner too', () => {
  window.speechSynthesis = { speak: jest.fn(), cancel: jest.fn(), getVoices: () => [] };
  window.WsTTSHandler.handleWebSpeech({ type: 'web_speech', content: 'I will make a cat.', reply_continues: true });
  expect(shown()).toBe(true);
});

test('an error of the answer hides the spinner, and the next answer is not held by it', () => {
  audio('a', early);
  complete({ reply_continues: true });
  made[0].onended();
  window.StatusBar = { fail: jest.fn() };
  require(js('websocket-handlers')).handleErrorMessage({ type: 'error', content: 'no answer' });
  expect(window._replyContinues).toBe(false);
  expect(shown()).toBe(false);
});

test('a cleared queue and a stopped speech leave nothing of it', () => {
  audio('a', early);
  window.clearAudioQueue();
  expect(window._replyContinues).toBe(false);
  audio('b', early);
  window.WsTTSHandler.handleTTSStopped({});
  expect(window._replyContinues).toBe(false);
});

test('the audio message says it to the queue', () => {
  const handlers = require(js('websocket-handlers'));
  const queued = jest.spyOn(window, 'addToAudioQueue').mockImplementation(() => {});
  global.addToAudioQueue = window.addToAudioQueue;
  handlers.handleAudioMessage({ type: 'audio', content: 'AQID', sequence_id: 'x', mime_type: 'audio/mpeg', reply_continues: true });
  expect(queued.mock.calls[0][3]).toMatchObject({ replyContinues: true });
});

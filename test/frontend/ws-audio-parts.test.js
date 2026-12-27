/**
 * @jest-environment jsdom
 */

// A speech sent part by part (OpenAI): each part played at the speed the
// server gives (the pitch kept), the speech still playing while more parts
// are on their way, ended by the server's tts_complete, and parts left out
// said in a notice.

let made;

function fakeAudio() {
  const el = { playbackRate: 1, preservesPitch: false, src: '', onended: null, onerror: null,
    play: jest.fn(() => Promise.resolve()), pause: jest.fn(), addEventListener: jest.fn() };
  made.push(el);
  return el;
}

beforeEach(() => {
  jest.resetModules();
  made = [];
  document.body.innerHTML = '<div id="monadic-spinner"><span></span></div>' +
    '<div id="tts-toast"><div id="tts-toast-body"></div></div>';
  window.Audio = jest.fn(fakeAudio);
  global.URL.createObjectURL = jest.fn(() => 'blob:x');
  global.URL.revokeObjectURL = jest.fn();
  window.removeStopButtonHighlight = jest.fn();
  window.hideTtsToast = jest.fn();
  window.$id = (id) => document.getElementById(id);
  window.$hide = jest.fn();
  window.isSystemBusy = jest.fn(() => true);
  window.autoSpeechActive = true;
  window._ttsPartsPending = false;
  require('../../docker/services/ruby/public/js/monadic/ws-audio-playback');
  require('../../docker/services/ruby/public/js/monadic/ws-audio-queue');
  require('../../docker/services/ruby/public/js/monadic/ws-tts-handler');
  // Only the elements the parts are played with.
  made = [];
  window.Audio.mockClear();
});

afterEach(() => {
  delete window._ttsPartsPending;
});

const bytes = () => new Uint8Array([1, 2, 3]);

test('plays a part at the speed given, the pitch kept, and the next one without it at 1', async () => {
  window.addToAudioQueue(bytes(), 'tts_p_0', 'audio/mpeg', { playbackRate: 1.5 });
  expect(made[0].playbackRate).toBe(1.5);
  expect(made[0].preservesPitch).toBe(true);
  made[0].onended();
  window.addToAudioQueue(bytes(), 'tts_q_0', 'audio/mpeg');
  expect(made[1].playbackRate).toBe(1);
});

test('stays playing between parts while more come, and ends on tts_complete', () => {
  window._ttsPartsPending = true;
  window.addToAudioQueue(bytes(), 'tts_p_0', 'audio/mpeg');
  made[0].onended();
  expect(window.autoSpeechActive).toBe(true);
  expect(window.removeStopButtonHighlight).not.toHaveBeenCalled();

  window.WsTTSHandler.handleTTSComplete({});
  expect(window._ttsPartsPending).toBe(false);
  expect(window.removeStopButtonHighlight).toHaveBeenCalled();
  expect(window.autoSpeechActive).toBe(false);
});

test('does not end a speech on tts_complete while a part still plays', () => {
  window._ttsPartsPending = true;
  window.addToAudioQueue(bytes(), 'tts_p_0', 'audio/mpeg');
  window.WsTTSHandler.handleTTSComplete({});
  expect(window.removeStopButtonHighlight).not.toHaveBeenCalled();
  expect(window.Audio).toHaveBeenCalledTimes(1);
  made[0].onended();
  expect(window.removeStopButtonHighlight).toHaveBeenCalled();
});

test('waits for no more of an answer that is over, with parts of it still to play', () => {
  window.addToAudioQueue(bytes(), 'tts_p_0', 'audio/mpeg', { replyContinues: true });
  window.addToAudioQueue(bytes(), 'tts_p_1', 'audio/mpeg', { replyContinues: true });
  window.WsAudioQueue.answerOver();
  made[0].onended();
  expect(window.Audio).toHaveBeenCalledTimes(2);
  expect(window._replyContinues).toBe(false);
  made[1].onended();
  expect(window.removeStopButtonHighlight).toHaveBeenCalled();
});

test('a cleared queue and a stopped speech wait for no more parts', () => {
  window._ttsPartsPending = true;
  window.clearAudioQueue();
  expect(window._ttsPartsPending).toBe(false);
  window._ttsPartsPending = true;
  window.WsTTSHandler.handleTTSStopped({});
  expect(window._ttsPartsPending).toBe(false);
});

test('says how many parts were left out, without their text', () => {
  require('../../docker/services/ruby/public/js/monadic/ws-auto-speech');
  window.showTtsNotice({ notice_type: 'not_as_written', count: 2 });
  const body = document.getElementById('tts-toast-body').textContent;
  expect(body).toContain('2 part(s) of the text were left out of the audio');
  expect(body).toContain('They were not read as written');
});

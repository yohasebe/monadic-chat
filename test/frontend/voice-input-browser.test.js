// Voice input in a real browser with a fake microphone, driven by
// support/voice-input-browser.mjs in a child process; a run that does not
// finish is a failure.
const path = require('path');
const { spawnSync } = require('child_process');

describe('Voice input in a browser', () => {
  let r;

  beforeAll(() => {
    const run = spawnSync(process.execPath, [path.join(__dirname, 'support/voice-input-browser.mjs')],
      { encoding: 'utf8', timeout: 60000 });
    if (run.status !== 0) throw new Error(run.stderr || `exit ${run.status}`);
    r = JSON.parse(run.stdout.trim().split('\n').pop());
  }, 70000);

  const messages = (state) => state.sent.map((s) => s.message);
  const usable = (state) => {
    expect(state.disabled).toEqual([]);
    expect(state.spinner).toBe(false);
    expect(state.live).toBe(false);
    expect(state.cancel).toBe(false);
    expect(state.label).toBe('Speech Input');
    expect(state.placeholder).toBe('Type here');
  };

  test('a realtime model is sent the sound as it comes, then the end of it', () => {
    const { sent, errors } = r.recorded;
    const parts = sent.filter((s) => s.message === 'AUDIO_CHUNK');
    expect(parts.length).toBeGreaterThanOrEqual(3);
    parts.forEach((s) => {
      expect(s.bytes).toBeGreaterThan(0);
      expect(s).toMatchObject({ stt_model: 'realtime-model', chat_model: 'chat-model' });
    });
    const idsOf = (state) => [...new Set(state.sent.filter((s) => s.message === 'AUDIO_CHUNK').map((s) => s.recording_id))];
    expect(idsOf(r.recorded)).toEqual([expect.stringMatching(/./)]);
    expect(idsOf(r.notSent)).not.toEqual(idsOf(r.recorded));
    expect(sent[sent.length - 1]).toMatchObject({ message: 'AUDIO_COMMIT', chat_model: 'chat-model' });
    expect(errors).toEqual([]);
    expect(r.recorded.live).toBe(false);
  });

  test('stopped before the recording began, the page is usable again and nothing is recorded', () => {
    [r.stoppedBeforeStart, r.stoppedWhilePreparing, r.stoppedAtOnceBatch].forEach((state) => {
      expect(messages(state)).toEqual([]);
      expect(state.alerts[state.alerts.length - 1]).toBe('error');
      expect(state.errors).toEqual([]);
      usable(state);
    });
  });

  test('a recording that cannot begin closes the microphone and leaves the page usable', () => {
    [r.notStarted, r.speechNotStarted].forEach((state) => {
      expect(state.opened).toBe(1);
      expect(messages(state)).toEqual([]);
      expect(state.alerts[state.alerts.length - 1]).toBe('error');
      usable(state);
    });
  });

  test('when the end of the sound cannot be sent, the page does not wait for an answer', () => {
    expect(messages(r.notSent)).not.toContain('AUDIO_COMMIT');
    usable(r.notSent);
  });

  test('without the streaming helper the sound is sent whole', () => {
    expect(messages(r.fallback)).toEqual(['AUDIO']);
    expect(r.fallback).toMatchObject({ opened: 2, live: false });
  });
});

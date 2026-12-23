const fs = require('fs');
const path = require('path');
const withoutErb = html => html.replace(/<%[\s\S]*?%>/g, '');
require('../../docker/services/ruby/public/js/monadic/model_spec');
const TtsProvider = require('../../docker/services/ruby/public/js/monadic/tts-provider');
const handlers = require('../../docker/services/ruby/public/js/monadic/ws-app-data-handlers');
const html = fs.readFileSync(path.resolve(__dirname, '../../docker/services/ruby/views/index.erb'), 'utf8');
const select = id => withoutErb(html.match(new RegExp(`<select\\b[^>]*id="${id}"[\\s\\S]*?</select>`))[0]);

const values = () => [...document.querySelectorAll('#tts-provider option')]
  .filter(option => TtsProvider.providerOf(option.value) === 'mistral');

beforeEach(() => {
  window.TtsProvider = TtsProvider;
  document.body.innerHTML = select('tts-provider') + select('stt-model') + '<select id="mistral-tts-voice"></select>';
  global.savedSetting = jest.fn(name => ({ 'tts-provider': 'mistral-3-1' })[name]);
});

test('every Mistral choice of the table and of the catalog is on the page', () => {
  expect(values().map(option => option.value)).toEqual(TtsProvider.idsOf('mistral'));
  const transcription = [...document.querySelectorAll('#stt-model option[id^="mistral-stt-"]')].map(option => option.value);
  expect(transcription).toEqual(window.providerDefaults.mistral.audio_transcription);
});

test('the voices enable every Mistral choice, restore the saved one, and disable them when there are none', () => {
  handlers.handleMistralVoices({ content: [{ voice_id: 'v1', name: 'One' }] });
  expect(values().every(option => !option.disabled)).toBe(true);
  expect(document.getElementById('tts-provider').value).toBe('mistral-3-1');
  handlers.handleMistralVoices({ content: [] });
  expect(values().every(option => option.disabled)).toBe(true);
});

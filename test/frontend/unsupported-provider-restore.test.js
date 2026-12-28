/**
 * @jest-environment jsdom
 */
// A saved text-to-speech choice of a provider that is not offered
// (unsupportedProviders in model_spec.js): the page has no option for it, so
// the selector takes the default choice instead.
const fs = require('fs');
const path = require('path');
const root = path.resolve(__dirname, '../..');
const js = file => path.join(root, 'docker/services/ruby/public/js', file);
const html = fs.readFileSync(path.join(root, 'docker/services/ruby/views/index.erb'), 'utf8');

// The table of this test, whatever model_spec.js lists now.
const NOT_OFFERED = { cohere: true, mistral: true };

// The selectors as the server renders them for a table: the options of a
// provider that is not offered are left out, the rest of the template's
// tags dropped.
function rendered(table) {
  const select = id => html.match(new RegExp(`<select\\b[^>]*id="${id}"[\\s\\S]*?<\\/select>`))[0];
  return (select('tts-provider') + select('stt-model'))
    .replace(/<% if MonadicDSL::ProviderConfig\.offered\?\("([a-z]+)"\) %>([\s\S]*?)<% end %>/g,
      (_, provider, inner) => (table[provider] === true ? '' : inner))
    .replace(/<%[\s\S]*?%>/g, '');
}

let cookie;

function page(table) {
  document.body.innerHTML = rendered(table);
  jest.isolateModules(() => {
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/model_spec.js'));
    window.unsupportedProviders = table;
    window.TtsProvider = require(js('monadic/tts-provider.js'));
    cookie = require(js('monadic/saved-settings.js'));
  });
  window.savedSetting = global.savedSetting = cookie.savedSetting;
}

beforeEach(() => {
  document.cookie.split(';').forEach(c => { document.cookie = c.split('=')[0].trim() + '=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/'; });
  page(NOT_OFFERED);
});

afterEach(() => {
  document.body.innerHTML = '';
});

test('the page offers no speech option of a provider that is not offered', () => {
  const values = Array.from(document.querySelectorAll('#tts-provider option, #stt-model option')).map(o => o.value);
  expect(values.filter(v => /mistral|voxtral/.test(v))).toEqual([]);
  expect(values).not.toContain('voxtral-mini-transcribe-3-0');
  expect(values).not.toContain('cohere-transcribe-2.0');
  expect(values).toContain('openai-audio');
});

test('a saved text-to-speech choice of theirs gives the default choice', () => {
  cookie.saveSetting('tts-provider', 'mistral');
  cookie.applySavedSettings();
  expect(document.getElementById('tts-provider').value).toBe('openai-audio');
});

test('a saved choice of a provider that is offered is kept', () => {
  page({});
  const values = Array.from(document.querySelectorAll('#tts-provider option, #stt-model option')).map(o => o.value);
  expect(values).toEqual(expect.arrayContaining(['mistral', 'voxtral-mini-transcribe-3-0', 'cohere-transcribe-2.0']));
  cookie.saveSetting('tts-provider', 'mistral');
  cookie.applySavedSettings();
  expect(document.getElementById('tts-provider').value).toBe('mistral');
});

// The part of monadic.js that takes the kept model up as the page opens, as it is written there.
function restoreSpeechRecognition(params) {
  const source = fs.readFileSync(js('monadic.js'), 'utf8');
  const start = source.indexOf('  const savedSTTModel = (function() {');
  const last = 'params["stt_model"] = savedSTTModel;\n  }\n';
  const end = source.indexOf(last, start);
  if (start < 0 || end < 0) throw new Error('monadic.js no longer restores the speech recognition model here');
  new Function('savedSetting', 'saveSetting', '$id', 'params', source.slice(start, end + last.length))(
    cookie.savedSetting, cookie.saveSetting, (id) => document.getElementById(id), params);
}

test('a chosen speech recognition model is there again on a page opened anew', () => {
  const select = () => document.getElementById('stt-model');
  const other = Array.from(select().options).find(o => o.value && !o.selected).value;
  cookie.saveSetting('stt-model', other);
  page(NOT_OFFERED);
  expect(select().value).not.toBe(other);
  const params = {};
  restoreSpeechRecognition(params);
  expect(select().value).toBe(other);
  expect(params.stt_model).toBe(other);
});

test('a kept speech recognition model of a provider that is not offered is not taken up', () => {
  const before = document.getElementById('stt-model').value;
  cookie.saveSetting('stt-model', 'cohere-transcribe-2.0');
  const params = {};
  restoreSpeechRecognition(params);
  expect(document.getElementById('stt-model').value).toBe(before);
  expect(params).toEqual({});
});

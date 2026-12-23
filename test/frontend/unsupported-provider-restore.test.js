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
  expect(values).not.toContain('cohere-transcribe-03-2026');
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
  expect(values).toEqual(expect.arrayContaining(['mistral', 'voxtral-mini-transcribe-3-0', 'cohere-transcribe-03-2026']));
  cookie.saveSetting('tts-provider', 'mistral');
  cookie.applySavedSettings();
  expect(document.getElementById('tts-provider').value).toBe('mistral');
});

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
const { unsupportedProviders } = require(js('monadic/model_spec.js'));

// The selector as the server renders it: the options of a provider that is
// not offered are left out, the rest of the template's tags dropped.
function rendered(markup) {
  return markup
    .replace(/<% if MonadicDSL::ProviderConfig\.offered\?\("([a-z]+)"\) %>([\s\S]*?)<% end %>/g,
      (_, provider, inner) => (unsupportedProviders[provider] === true ? '' : inner))
    .replace(/<%[\s\S]*?%>/g, '');
}

const providerSelect = rendered(html.match(/<select\b[^>]*id="tts-provider"[\s\S]*?<\/select>/)[0]);
const sttSelect = rendered(html.match(/<select\b[^>]*id="stt-model"[\s\S]*?<\/select>/)[0]);

let cookie;

beforeEach(() => {
  document.cookie.split(';').forEach(c => { document.cookie = c.split('=')[0].trim() + '=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/'; });
  document.body.innerHTML = providerSelect + sttSelect;
  jest.isolateModules(() => {
    require(js('monadic/dom-helpers.js'));
    require(js('monadic/model_spec.js'));
    window.TtsProvider = require(js('monadic/tts-provider.js'));
    cookie = require(js('monadic/cookie-utils.js'));
  });
  window.getCookie = global.getCookie = cookie.getCookie;
});

afterEach(() => {
  document.body.innerHTML = '';
});

test('the page offers no speech option of a provider that is not offered', () => {
  const values = Array.from(document.querySelectorAll('#tts-provider option, #stt-model option')).map(o => o.value);
  expect(Object.keys(unsupportedProviders).length).toBeGreaterThan(0);
  expect(values).not.toContain('mistral');
  expect(values).not.toContain('voxtral-mini-transcribe-3-0');
  expect(values).not.toContain('cohere-transcribe-03-2026');
  expect(values).toContain('openai-audio');
});

test('a saved text-to-speech choice of theirs gives the default choice', () => {
  cookie.setCookie('tts-provider', 'mistral', 30);
  cookie.setCookieValues();
  expect(document.getElementById('tts-provider').value).toBe('openai-audio');
});

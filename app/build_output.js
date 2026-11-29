// monadic.sh output arrives in chunks that are not cut at lines, and a chunk
// holding a known message is shown as its translation instead. A warning
// printed just before that message (for one, an image that could not be
// downloaded, so the installed one stays in use) would go with it. The
// warnings of a replaced chunk are kept in front of the translation (chunks
// are whole lines; see createLineBuffer).
const WARNING_LINE = /^\[HTML\]:.*color:\s*#FF7F07/i;

function keepWarnings(original, translated) {
  if (translated === original) return translated;
  const warnings = String(original).split('\n').filter((line) => WARNING_LINE.test(line) && !translated.includes(line));
  return warnings.length ? `${warnings.join('\n')}\n${translated}` : translated;
}

// Whole lines only: a chunk is cut after its last newline and the rest
// waits for the next one, so no line (a warning, a marker) is split between
// two calls of `handle`. flush() passes on what is left when the output ends.
function createLineBuffer(handle) {
  let pending = '';
  return {
    push(chunk) {
      const text = pending + String(chunk);
      const cut = text.lastIndexOf('\n');
      if (cut < 0) {
        pending = text;
        return;
      }
      pending = text.slice(cut + 1);
      handle(text.slice(0, cut + 1));
    },
    flush() {
      const rest = pending;
      pending = '';
      if (rest) handle(rest);
    }
  };
}

// The versions in monadic.sh's line "Monadic Chat app vA ... Container image
// vB</p>": { app, container }, with container null when there is no Ruby
// image yet (monadic.sh writes "None"). null for any other line.
function versionsIn(output) {
  const app = /Monadic Chat app v([^\s<]+)/.exec(output);
  const container = /Container image v([^\s<]+)/.exec(output);
  if (!app || !container) return null;
  return { app: app[1], container: container[1] === 'None' ? null : container[1] };
}

// monadic.sh names each of its console messages (data-i18n-key=
// "console.NAME") and carries the values in it (data-p-NAME, HTML-escaped);
// the English is the text it writes. A message is shown in the interface
// language when that has a translation, with {{NAME}} filled from the
// values, and keeps its English (data-i18n-en) for a later change of
// language. `t` gives a key's translation, or null. Lines without a name
// come back unchanged.
const NAMED = /<(p|li)( data-i18n-key='(console\.\w+)'[^>]*)>((?:<i [^>]*><\/i>\s*)?)([\s\S]*?)<\/\1>/g;
const VALUE = / data-p-(\w+)='([^']*)'/g;

function consoleValues(attrs) {
  const values = {};
  for (const [, name, value] of String(attrs).matchAll(VALUE)) values[name] = value;
  return values;
}

function fillValues(text, values) {
  return Object.keys(values).reduce((out, name) => out.split(`{{${name}}}`).join(values[name]), text);
}

function attrEscape(text) {
  return String(text).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

function translateConsole(output, t) {
  return String(output).replace(NAMED, (whole, tag, attrs, key, icon, english) => {
    const translated = t(key);
    const shown = typeof translated === 'string' ? fillValues(translated, consoleValues(attrs)) : english;
    return `<${tag}${attrs} data-i18n-en="${attrEscape(english)}">${icon}${shown}</${tag}>`;
  });
}

module.exports = { keepWarnings, createLineBuffer, versionsIn, translateConsole, consoleValues, fillValues };

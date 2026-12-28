// The names of the interface that the manual (docs/, in English) speaks of,
// in the other languages of the interface: written to interface_names.json,
// which search_manual and read_manual_page add to what they return.
//
//   node scripts/build_interface_names.mjs            write the file
//   node scripts/build_interface_names.mjs --verify   exit 1 when it is out of date
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const OUT = path.join(ROOT, 'docker/services/ruby/lib/monadic/help/interface_names.json');
const LONGEST = 60;

const read = (file) => fs.readFileSync(path.join(ROOT, file), 'utf8');

// The object literal a translation file assigns to name.
function literal(file, name) {
  const source = read(file);
  const start = source.indexOf(`const ${name} = {`);
  const end = source.indexOf('\n};', start);
  if (start < 0 || end < 0) throw new Error(`${file}: no ${name}`);
  return vm.runInNewContext(`(${source.slice(source.indexOf('{', start), end + 2)})`);
}

function flat(object, prefix = '', out = {}) {
  for (const [key, value] of Object.entries(object || {})) {
    if (value && typeof value === 'object') flat(value, `${prefix}${key}.`, out);
    else out[prefix + key] = String(value).replace(/<[^>]+>/g, '').trim();
  }
  return out;
}

// The web page, the settings window, and the main window with its menus.
function sources() {
  const main = Object.fromEntries(fs.readdirSync(path.join(ROOT, 'app/translations')).filter((file) => file.endsWith('.json'))
    .map((file) => [path.basename(file, '.json'), JSON.parse(read(`app/translations/${file}`))]));
  return [literal('docker/services/ruby/public/js/i18n/translations.js', 'webUITranslations'),
    literal('app/settingsTranslations.js', 'settingsTranslations'), main];
}

// The names written as `Name` or **Name**, and the parts of A > B > C.
export function namesIn(text) {
  const names = new Set();
  for (const match of text.replace(/```[\s\S]*?```/g, '').matchAll(/`([^`\n]+)`|\*\*([^*\n]+)\*\*/g)) {
    (match[1] || match[2]).split(/\s*[>→]\s*/).forEach((name) => names.add(name.trim()));
  }
  return names;
}

function pages(dir = 'docs') {
  return fs.readdirSync(path.join(ROOT, dir), { withFileTypes: true }).flatMap((entry) => {
    const file = `${dir}/${entry.name}`;
    if (entry.isDirectory()) return ['docs/ja', 'docs/assets'].includes(file) ? [] : pages(file);
    return entry.name.endsWith('.md') ? [file] : [];
  });
}

// The names of the apps, which are the same in every language.
function appNames(dir = 'docker/services/ruby/apps') {
  return fs.readdirSync(path.join(ROOT, dir), { recursive: true }).map(String).filter((file) => file.endsWith('.mdsl'))
    .flatMap((file) => [...read(`${dir}/${file}`).matchAll(/^\s*display_name\s+["'](.+?)["']/gm)].map((match) => match[1]));
}

export function build() {
  const used = new Set(pages().flatMap((file) => [...namesIn(read(file))]));
  appNames().forEach((name) => used.delete(name));
  const found = {};
  for (const source of sources()) {
    const english = flat(source.en);
    for (const [language, words] of Object.entries(source)) {
      if (language === 'en') continue;
      const translated = flat(words);
      for (const [key, name] of Object.entries(english)) {
        const other = translated[key];
        if (!used.has(name) || !other || other === name || other.length > LONGEST) continue;
        const names = ((found[language] ||= {})[name] ||= []);
        if (!names.includes(other)) names.push(other);
      }
    }
  }
  const sorted = (object, value) => Object.fromEntries(Object.keys(object).sort().map((key) => [key, value(object[key])]));
  return `${JSON.stringify(sorted(found, (names) => sorted(names, (list) => list.join(' / '))), null, 1)}\n`;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const made = build();
  if (process.argv.includes('--verify')) {
    if (!fs.existsSync(OUT) || fs.readFileSync(OUT, 'utf8') !== made) {
      console.error('interface_names.json is out of date. Run `npm run build:names`.');
      process.exit(1);
    }
  } else {
    fs.writeFileSync(OUT, made);
  }
}

// Every wording the page asks for by its name is in the translations: one that
// is not is shown to the user as its name.
const fs = require('fs');
const path = require('path');

const PUBLIC = path.join(__dirname, '../../docker/services/ruby/public/js');
const source = fs.readFileSync(path.join(PUBLIC, 'i18n/translations.js'), 'utf8');
const words = new Function(`${source.slice(0, source.indexOf('class WebUIi18n'))}\nreturn webUITranslations;`)();
const wordOf = (name, language) => name.split('.').reduce((at, key) => at?.[key], words[language]);

const pages = [path.join(PUBLIC, '../../views/index.erb'), path.join(PUBLIC, 'monadic.js'),
  ...fs.readdirSync(path.join(PUBLIC, 'monadic')).filter((f) => f.endsWith('.js') && !f.includes('.min.')).map((f) => path.join(PUBLIC, 'monadic', f))];

test.each(Object.keys(words))('the page asks for no wording that is not there (%s)', (language) => {
  const missing = new Set();
  let asked = 0;
  pages.forEach((file) => {
    const text = fs.readFileSync(file, 'utf8');
    const names = [...text.matchAll(/\bt\(\s*['"](ui\.[\w.]+)['"]\s*[,)]/g), ...text.matchAll(/data-i18n(?:-[a-z-]+)?="(ui\.[\w.]+)"/g)];
    names.forEach(([, name]) => {
      asked += 1;
      if (typeof wordOf(name, language) !== 'string') missing.add(`${path.basename(file)}: ${name}`);
    });
  });
  expect(asked).toBeGreaterThan(500);
  expect([...missing]).toEqual([]);
});

// Those whose names are put together where they are used.
test.each(Object.keys(words))('the headings of the tools and the question before a new chat have their wording (%s)', (language) => {
  ['ui.toolsAlways', 'ui.toolsConditional', 'ui.capabilities', 'ui.modals.changeApp', 'ui.modals.appChangeConfirmation', 'ui.modals.readOnlyChat', 'ui.modals.readOnlyChatConfirmation']
    .forEach((name) => expect([name, typeof wordOf(name, language)]).toEqual([name, 'string']));
});

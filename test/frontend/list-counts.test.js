/**
 * @jest-environment jsdom
 */
// Every list of the side column words how many it shows the same way
// (webUIi18n.count with ui.counts), in each language, through the real
// translator.
const fs = require('fs');
const path = require('path');

const SOURCE = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/public/js/i18n/translations.js'), 'utf8');

describe('the words for how many a list shows', () => {
  let i18n;
  beforeAll(() => {
    new Function(SOURCE)(); // eslint-disable-line no-new-func
    i18n = window.webUIi18n;
  });

  const use = (lang) => { i18n.currentLanguage = lang; };

  test('fill in every number, in English and Japanese', () => {
    use('en');
    expect(i18n.count('items', { n: 7 })).toBe('7 items');
    expect(i18n.count('itemsOf', { shown: 3, total: 7 })).toBe('3 of 7 items');
    expect(i18n.count('atLeast', { n: 50 })).toBe('50+ items');
    expect(i18n.count('range', { first: 1, last: 50, total: 120 })).toBe('1–50 of 120 items');
    use('ja');
    expect(i18n.count('items', { n: 7 })).toBe('7 件');
    expect(i18n.count('range', { first: 1, last: 50, total: 120 })).toBe('1–50 / 120 件');
  });

  test('every language has the four, each naming its numbers', () => {
    ['en', 'ja', 'zh', 'ko', 'es', 'fr', 'de'].forEach((lang) => {
      use(lang);
      const text = [i18n.count('items', { n: 'N' }), i18n.count('itemsOf', { shown: 'S', total: 'T' }),
        i18n.count('atLeast', { n: 'N' }), i18n.count('range', { first: 'F', last: 'L', total: 'T' })];
      expect({ lang, text: text.map((x) => /\{|counts\./.test(x)) }).toEqual({ lang, text: [false, false, false, false] });
      expect(text[3]).toMatch(/F.*L.*T/);
    });
  });
});

// What main puts into the app's pages as script: a value from the settings
// file goes in as JSON, never as the text of the script.
const fs = require('fs');
const path = require('path');

const main = fs.readFileSync(path.join(__dirname, '../../app/main.js'), 'utf8');

test('every value in a script given to a page is JSON', () => {
  const scripts = Array.from(main.matchAll(/executeJavaScript\(\s*`((?:[^`$]|\$(?!\{)|\$\{(?:[^{}`]|`[^`]*`|\{[^{}]*\})*\})*)`/g), (m) => m[1]);
  expect(scripts.length).toBeGreaterThan(3);
  const values = scripts.flatMap((script) => Array.from(script.matchAll(/\$\{(\S+)/g), (m) => m[1]));
  expect(values.filter((value) => value.startsWith('JSON.stringify(')).length).toBeGreaterThan(4);
  // The value inside the JSON of a cookie is encoded as one.
  expect(values.filter((value) => !value.startsWith('JSON.stringify(') && !value.startsWith('encodeURIComponent('))).toEqual([]);
});

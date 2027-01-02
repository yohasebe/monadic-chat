/**
 * What a key field of the settings window makes of the text put in it.
 */
const fs = require('fs');
const path = require('path');

const page = ['settings.html', 'settings-page.js'].map((file) => fs.readFileSync(path.join(__dirname, '../../app', file), 'utf8')).join('\n');
const source = page.match(/const keyText = (\(value\) => .*);\n/)[1];
const keyText = new Function(`return ${source}`)();

describe('the text of a key field', () => {
  test.each([
    ['"op://Vault/Item/field"', 'op://Vault/Item/field'],
    ["'op://Vault/Item/field'", 'op://Vault/Item/field'],
    ['\u201cop://Vault/Item/field\u201d', 'op://Vault/Item/field'],
    ['  "op://Vault/My Item/field" \n', 'op://Vault/My Item/field'],
    [' sk-key ', 'sk-key'],
    ['sk-"key', 'sk-"key'],
    ['"sk-key', '"sk-key'],
    ['', '']
  ])('%j is used as %j', (given, used) => {
    expect(keyText(given)).toBe(used);
  });

  test('is put right when the field is left, checked and saved', () => {
    expect(page).toContain("input.addEventListener('change', () => { input.value = keyText(input.value); });");
    const checked = page.slice(page.indexOf('const mine = ++checkId;'), page.indexOf('window.electronAPI.checkApiKey('));
    expect(checked).toContain('input.value = keyText(input.value);');
    const saved = page.slice(page.indexOf('async function saveSettingsFromForm()'), page.indexOf('const data = {'));
    expect(saved).toContain('input.value = keyText(input.value);');
  });
});

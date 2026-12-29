// Every rounding of the Web UI's stylesheets is one of the tokens (a mark,
// a control, a container), a pill, or none, so boxes on one screen round
// alike. The print sheet keeps its own.
const fs = require('fs');
const path = require('path');

const CSS = path.join(__dirname, '../../docker/services/ruby/public/css');
const ALLOWED = /^(0|0px|50%|999px|inherit|var\(--radius-(mark|control|container)\)|var\(--btn-radius\)|var\(--bs-[\w-]+\)|calc\(var\(--radius-container\) - 1px\))$/;

describe('roundings', () => {
  const sheets = fs.readdirSync(CSS).filter((name) => name.endsWith('.css') && name !== 'print.css');

  test('the sheets are read', () => {
    expect(sheets).toEqual(expect.arrayContaining(['monadic.css', 'buttons.css', 'tokens.css', 'workflow-viewer.css']));
  });

  test('each rounding is a token, a pill or none', () => {
    const off = [];
    sheets.forEach((name) => {
      fs.readFileSync(path.join(CSS, name), 'utf8').split('\n').forEach((line, i) => {
        const m = line.match(/(?:^|\s|-)(?:border(?:-[a-z]+)*-radius):\s*([^;]+);/);
        if (!m) return;
        const value = m[1].trim().replace(/\s*!important$/, '');
        const parts = ALLOWED.test(value) ? [value] : value.match(/var\([^)]*\)|\S+/g);
        if (!parts.every((part) => ALLOWED.test(part))) off.push(`${name}:${i + 1} ${value}`);
      });
    });
    expect(off).toEqual([]);
  });

  // A collapsed table takes no rounding.
  test('the framed tables are rounded, on the page and in the start window', () => {
    const page = fs.readFileSync(path.join(CSS, 'monadic.css'), 'utf8');
    const start = fs.readFileSync(path.join(__dirname, '../../app/index.html'), 'utf8');
    [[page, '.workbench-nb-html table {'], [start, '.disk-usage {']].forEach(([text, rule]) => {
      const body = text.slice(text.indexOf(rule)).split('}')[0];
      expect(body).toMatch(/border-collapse: separate;/);
      expect(body).toMatch(/border-radius: var\(--radius-container/);
      expect(body).toMatch(/overflow: hidden;/);
    });
    expect(page).not.toMatch(/border-collapse: collapse/);
  });

  test('the tokens are three, Bootstrap\'s roundings among them', () => {
    const tokens = fs.readFileSync(path.join(CSS, 'tokens.css'), 'utf8');
    ['mark', 'control', 'container'].forEach((kind) => expect(tokens).toMatch(new RegExp(`--radius-${kind}:\\s*\\d+px;`)));
    expect(tokens).toMatch(/--bs-border-radius:\s*var\(--radius-container\);/);
    expect(tokens).toMatch(/--bs-border-radius-sm:\s*var\(--radius-control\);/);
  });
});

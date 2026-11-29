// A warning that shares a chunk of monadic.sh output with a message shown as
// its translation must not disappear with it.
const { keepWarnings, createLineBuffer, versionsIn, translateConsole } = require('../../app/build_output');

const WARNING = "[HTML]: <p><i class='fa-solid fa-circle-exclamation' style='color:#FF7F07;'></i> The Privacy Filter image could not be downloaded (check the network); the one already installed stays in use.</p>";

describe('keeping warnings when a chunk is translated', () => {
  test('keeps a warning that came in the same chunk as a success message', () => {
    const chunk = `${WARNING}\n[INFO] Privacy container build succeeded.\n`;
    const shown = keepWarnings(chunk, '[HTML]: <p>Privacy Filter is ready.</p>');
    expect(shown).toBe(`${WARNING}\n[HTML]: <p>Privacy Filter is ready.</p>`);
  });

  test('leaves a chunk shown as it came alone', () => {
    expect(keepWarnings(WARNING, WARNING)).toBe(WARNING);
  });

  test('adds nothing when the replaced chunk had no warning', () => {
    expect(keepWarnings('[INFO] Privacy container build succeeded.', 'done')).toBe('done');
  });

  test('keeps a warning whose line was cut between two chunks', () => {
    // the cut falls inside the warning; the success marker comes after it
    const shown = [];
    const lines = createLineBuffer((chunk) => {
      shown.push(chunk.includes('build succeeded') ? keepWarnings(chunk, 'READY') : chunk);
    });
    const stream = `${WARNING}\n[INFO] Privacy container build succeeded.\n`;
    const at = stream.indexOf('or:#FF7F07');
    lines.push(stream.slice(0, at));
    lines.push(stream.slice(at));
    lines.flush();
    expect(shown).toEqual([`${WARNING}\nREADY`]);
  });

  test('passes on whole lines, and what is left when the output ends', () => {
    const got = [];
    const lines = createLineBuffer((chunk) => got.push(chunk));
    lines.push('one\ntw');
    lines.push('o\nthr');
    lines.flush();
    expect(got).toEqual(['one\n', 'two\n', 'thr']);
  });

  test('main.js passes every chunk through it', () => {
    const main = require('fs').readFileSync(require('path').join(__dirname, '../../app/main.js'), 'utf8');
    expect(main).toMatch(/writeToScreen\(keepWarnings\(output, translatedOutput\)\);/);
    expect(main).toMatch(/const stdoutLines = createLineBuffer\(function \(output\) \{/);
    expect(main).toMatch(/subprocess\.on\('close', function \(code\) \{\n\s*stdoutLines\.flush\(\);/);
  });
});

describe('the versions in the line monadic.sh writes', () => {
  const line = (container) => `[HTML]: <p>Monadic Chat app v1.2.3-beta.4 <i class='fa-solid fa-arrow-right-arrow-left'></i> Container image v${container}</p>`;

  test('reads both versions without the markup after them', () => {
    expect(versionsIn(line('1.2.3-beta.4'))).toEqual({ app: '1.2.3-beta.4', container: '1.2.3-beta.4' });
  });

  test('says there is no container version when no Ruby image is built yet', () => {
    expect(versionsIn(line('None'))).toEqual({ app: '1.2.3-beta.4', container: null });
  });

  test('is null for any other line', () => {
    expect(versionsIn('Starting all Monadic Chat containers...')).toBeNull();
  });
});

describe('the messages monadic.sh names for the console', () => {
  const { SCRIPT, consoleMessages } = require('./support/console-messages');
  const t = (table) => (key) => (key in table ? table[key] : null);
  const line = "[HTML]: <p data-i18n-key='console.codeFolderIsLink' data-p-name='apps' data-p-dir='/home/a &amp; b'>" +
    "<i class='fa-solid fa-circle-exclamation'></i> The apps folder in the shared folder (/home/a &amp; b) is a link.</p><hr />";

  test('shows one in the interface language with its values, after its icon, keeping its English and what follows', () => {
    const out = translateConsole(line, t({ 'console.codeFolderIsLink': '{{name}} は（{{dir}}）リンクです。' }));
    expect(out).toContain("<i class='fa-solid fa-circle-exclamation'></i> apps は（/home/a &amp; b）リンクです。</p><hr />");
    expect(out).toContain(' data-i18n-en="The apps folder in the shared folder (/home/a &amp;amp; b) is a link."');
  });

  test('keeps the English of one without a translation, and leaves a line without a name as it is', () => {
    expect(translateConsole(line, t({}))).toContain('</i> The apps folder in the shared folder (/home/a &amp; b) is a link.</p>');
    const plain = "[HTML]: <p><code>Error response from daemon</code></p>";
    expect(translateConsole(plain, t({}))).toBe(plain);
  });

  test('reads every message monadic.sh names, items of a list too', () => {
    const named = (SCRIPT.match(/data-i18n-key='console\./g) || []).length;
    const seen = [];
    translateConsole(SCRIPT, (key) => { seen.push(key); return null; });
    expect(seen.length).toBe(named);
    expect(Object.keys(consoleMessages()).length).toBeGreaterThan(80);
  });

  test('every sentence monadic.sh shows in the console is named', () => {
    // Shown as they come: the engine's own message, the version line (the
    // app draws it), and the lists the script builds.
    const shownAsTheyCome = [/^<p><code>\$\{reason\}<\/code><\/p>/, /^<p>Monadic Chat app v/, /^\$\{(html_table|list_containers)\}/];
    const unnamed = SCRIPT.split('\n')
      .map((l) => (l.match(/\[HTML\]: (.*)"/) || [])[1])
      .filter((html) => html !== undefined)
      .filter((html) => /<p>(?!<\/p>)/.test(html) || /^[^<$]/.test(html))
      .filter((html) => !shownAsTheyCome.some((re) => re.test(html)));
    expect(unnamed).toEqual([]);
  });
});

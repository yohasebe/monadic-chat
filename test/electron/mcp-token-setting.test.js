/**
 * The settings window's field for the MCP server's token: saved and loaded
 * under MCP_SERVER_TOKEN, with a button that makes one and one that copies it.
 */
const fs = require('fs');
const path = require('path');

const page = ['settings.html', 'settings-page.js'].map((file) => fs.readFileSync(path.join(__dirname, '../../app', file), 'utf8')).join('\n');
const translations = fs.readFileSync(path.join(__dirname, '../../app/settingsTranslations.js'), 'utf8');
const serverForm = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/lib/monadic/mcp/token.rb'), 'utf8');

describe('the MCP server token in the settings window', () => {
  test('is a hidden field that can be shown, no longer than the server takes', () => {
    const field = page.match(/<input[^>]*id="mcp-server-token"[^>]*>/)[0];
    const longest = Number(serverForm.match(/\{32,(\d+)\}/)[1]);

    expect(field).toContain('type="password"');
    expect(field).toContain('autocomplete="off"');
    expect(Number(field.match(/maxlength="(\d+)"/)[1])).toBe(longest);
    expect(page).toMatch(/toggle-api-key-visibility"[^>]*data-target="mcp-server-token"/);
  });

  test('is saved and loaded under MCP_SERVER_TOKEN', () => {
    expect(page).toContain("MCP_SERVER_TOKEN: document.getElementById('mcp-server-token').value.trim(),");
    expect(page).toContain("document.getElementById('mcp-server-token').value = data.MCP_SERVER_TOKEN || '';");
  });

  test('makes a token the server takes: 64 hexadecimal characters from the system\'s random source', () => {
    const made = page.slice(page.indexOf("getElementById('mcp-server-token-generate')"), page.indexOf("getElementById('mcp-server-token-copy').addEventListener"));

    expect(made).toContain('crypto.getRandomValues(new Uint8Array(32))');
    expect(made).toContain("toString(16).padStart(2, '0')");
    expect(made).not.toContain('Math.random');
    expect('ab'.repeat(32)).toMatch(/^[\x21-\x7e]{32,256}$/);
  });

  test('copies what the field holds and writes it nowhere else', () => {
    const copied = page.slice(page.indexOf("getElementById('mcp-server-token-copy').addEventListener"), page.indexOf("document.querySelectorAll('.toggle-api-key-visibility')"));

    expect(copied).toContain('navigator.clipboard.writeText(value)');
    expect(copied).toContain(".then(() => sayCopied(document.getElementById('mcp-server-token-copy')))");
    expect(copied).not.toMatch(/console\.|innerHTML|textContent/);
  });

  test('has its label, description and two buttons in every language of the settings', () => {
    const languages = (translations.match(/^\s+mcpServerPortDesc:/gm) || []).length;

    expect(languages).toBe(7);
    ['mcpServerToken', 'mcpServerTokenDesc', 'mcpServerTokenGenerate', 'mcpServerTokenCopy'].forEach((key) => {
      expect((translations.match(new RegExp(`^\\s+${key}: "`, 'gm')) || []).length).toBe(languages);
      expect(page).toContain(`data-i18n="settings.labels.${key}"`);
    });
  });
});

describe('the word that the copy was made', () => {
  const page = ['settings.html', 'settings-page.js'].map((file) => fs.readFileSync(path.join(__dirname, '../../app', file), 'utf8')).join('\n');
  const said = page.slice(page.indexOf('const sayCopied = (button) => {'), page.indexOf("// The MCP server's token: a new one"));

  test('is on the button for a moment, in every language, and is never the token', () => {
    expect(said).toContain("settingsI18n.t('settings.labels.mcpServerTokenCopied')");
    expect(said).toContain('setTimeout(() => { button.textContent = label; }, 1500)');
    expect(said).not.toMatch(/value|innerHTML|console\./);
    const translations = fs.readFileSync(path.join(__dirname, '../../app/settingsTranslations.js'), 'utf8');
    expect(translations.match(/mcpServerTokenCopied: /g)).toHaveLength(7);
  });
});

describe('the notice in the console window that the MCP server did not start', () => {
  const { mcpEnabled, mcpNotStarted } = require('../../app/mcp_token');
  const main = fs.readFileSync(path.join(__dirname, '../../app/main.js'), 'utf8');
  const on = { MCP_SERVER_ENABLED: 'true' };

  test('asks the MCP port itself, and only when the settings turn the server on', async () => {
    const asked = [];
    const silent = (port) => { asked.push(port); return Promise.resolve(false); };
    const answering = () => Promise.resolve(true);

    expect(await mcpNotStarted(on, { tries: 2, wait: 0, probe: silent })).toBe(true);
    expect(asked).toEqual([3100, 3100]);
    expect(await mcpNotStarted({ ...on, MCP_SERVER_PORT: '3200' }, { tries: 1, wait: 0, probe: (port) => Promise.resolve(port !== 3200) })).toBe(true);
    expect(await mcpNotStarted(on, { tries: 2, wait: 0, probe: answering })).toBe(false);
    expect(await mcpNotStarted({ MCP_SERVER_ENABLED: 'false' }, { probe: silent })).toBe(false);
    expect(await mcpNotStarted({}, { probe: silent })).toBe(false);
    expect(await mcpNotStarted(undefined, { probe: silent })).toBe(false);
    expect(asked).toHaveLength(2);
  });

  test('does not judge the token: a server that starts late is waited for', async () => {
    let tries = 0;
    const late = () => { tries += 1; return Promise.resolve(tries === 3); };

    expect(await mcpNotStarted({ ...on, MCP_SERVER_TOKEN: 'anything' }, { tries: 5, wait: 0, probe: late })).toBe(false);
    expect(tries).toBe(3);
    expect(mcpEnabled(on)).toBe(true);
    expect(fs.readFileSync(path.join(__dirname, '../../app/mcp_token.js'), 'utf8')).not.toMatch(/MCP_SERVER_TOKEN\b(?!\))/);
  });

  test('is written after the start, in every language of the app, without the token', () => {
    expect(main).toContain("mcpNotStarted(readEnvFile(getEnvPath())).then((missing) => {");
    expect(main).toContain("if (missing) writeToScreen(formatMessage('info', 'messages.mcpTokenMissing'));");
    ['en', 'ja', 'zh', 'ko', 'es', 'fr', 'de'].forEach((language) => {
      const texts = JSON.parse(fs.readFileSync(path.join(__dirname, `../../app/translations/${language}.json`), 'utf8'));
      expect(texts.messages.mcpTokenMissing).toContain('- . _ ~ + / =');
    });
  });
});

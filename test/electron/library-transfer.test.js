// Importing and exporting the Library from the app, on real files: what is
// asked, and that no file of the user's is lost whatever happens on the way.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createLibraryTransfer } = require('../../app/library_transfer');

const PLAIN = 'monadic-qdrant.tar.gz';
const ENCRYPTED = `${PLAIN}.enc`;

describe('importing and exporting the Library', () => {
  let dataDir;
  let status;
  let ran;
  let said;

  const files = () => Object.fromEntries(fs.readdirSync(dataDir).sort().map((name) => [name, fs.readFileSync(path.join(dataDir, name), 'utf8')]));
  const put = (given) => Object.entries(given).forEach(([name, text]) => fs.writeFileSync(path.join(dataDir, name), text));

  // A command that is done writes or reads its file; encryption is a prefix.
  const transfer = (more = {}) => createLibraryTransfer({
    fs,
    dataDir,
    randomHex: () => '0123456789abcdef',
    t: (key) => key,
    ask: async () => 0,
    showError: (text) => said.push(text),
    passphrase: async () => 'secret',
    encrypt: async (from, to, secret) => fs.writeFileSync(to, `${secret}:${fs.readFileSync(from, 'utf8')}`),
    decrypt: async (from, to, secret) => {
      const text = fs.readFileSync(from, 'utf8');
      if (!text.startsWith(`${secret}:`)) throw new Error('wrong passphrase');
      fs.writeFileSync(to, text.slice(secret.length + 1));
    },
    run: async (command, file = PLAIN) => {
      if (command === 'export-db') put({ [file]: 'library' });
      ran.push([command, file, fs.readFileSync(path.join(dataDir, file), 'utf8')]);
      return true;
    },
    isStopped: () => status === 'Stopped',
    openWindow: () => {},
    say: (key, text) => said.push(key || text),
    ...more
  });

  beforeEach(() => {
    dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'library-transfer-'));
    status = 'Stopped';
    ran = [];
    said = [];
  });

  afterEach(() => {
    fs.rmSync(dataDir, { recursive: true, force: true });
  });

  const both = { [PLAIN]: 'plain', [ENCRYPTED]: 'secret:from encrypted' };

  test('the encrypted file is imported, and a plain one beside it stays', async () => {
    put(both);
    await transfer().importDocumentDB();
    expect(ran).toEqual([['import-db', 'monadic-qdrant-temp-0123456789abcdef.tar.gz', 'from encrypted']]);
    expect(files()).toEqual(both);
  });

  test('a plain file alone is imported as it is', async () => {
    put({ [PLAIN]: 'plain' });
    await transfer().importDocumentDB();
    expect(ran).toEqual([['import-db', PLAIN, 'plain']]);
  });

  test.each([
    ['is cancelled', { ask: async () => 1 }],
    ['gets no passphrase', { passphrase: async () => null }],
    ['gets a wrong passphrase', { passphrase: async () => 'wrong' }],
    ['is overtaken by a start at the question', { ask: async () => { status = 'Starting'; return 0; } }],
    ['is overtaken by a start at the passphrase', { passphrase: async () => { status = 'Starting'; return 'secret'; } }],
    ['is overtaken by a start while decrypting', { decrypt: async (_from, to) => { status = 'Starting'; fs.writeFileSync(to, 'x'); } }]
  ])('an import that %s runs nothing and leaves the files', async (_name, more) => {
    put(both);
    await transfer(more).importDocumentDB();
    expect(ran).toEqual([]);
    expect(files()).toEqual(both);
  });

  test('an encrypted export leaves no plain file of its own, and keeps the user\'s', async () => {
    put({ [PLAIN]: 'plain', [ENCRYPTED]: 'old' });
    await transfer().exportDocumentDB();
    expect(files()).toEqual({ [PLAIN]: 'plain', [ENCRYPTED]: 'secret:library' });
    expect(said.at(-1)).toContain('dialogs.exportDbEncryptedSuccess');
  });

  test.each([
    ['did not run', { run: async () => false }],
    ['ended partway', { run: async (_command, file) => { put({ [file]: 'half' }); return false; } }],
    ['could not be encrypted', { encrypt: async () => { throw new Error('full'); } }]
  ])('an export that %s keeps both files and does not say it was done', async (_name, more) => {
    put(both);
    await transfer(more).exportDocumentDB();
    expect(files()).toEqual(both);
    expect(said.join()).not.toContain('Success');
  });

  test('a plain export is the choice\'s own, and cancelling makes none', async () => {
    await transfer({ ask: async () => 2 }).exportDocumentDB();
    expect(ran).toEqual([]);
    await transfer({ ask: async () => 1 }).exportDocumentDB();
    expect(ran).toEqual([['export-db', PLAIN, 'library']]);
  });

  test('a second one is not begun before the first has ended, its encryption too', async () => {
    let encrypted;
    const ask = jest.fn(async () => 0);
    const one = transfer({ ask, encrypt: (from) => new Promise((done) => { encrypted = () => done(fs.readFileSync(from)); }) });
    const first = one.exportDocumentDB();
    await new Promise((done) => setTimeout(done, 20));
    const before = files();
    await one.importDocumentDB();
    await one.exportDocumentDB();
    expect(ask).toHaveBeenCalledTimes(1);
    expect(files()).toEqual(before);
    encrypted();
    await first;
    await transfer({ ask, passphrase: async () => { throw new Error('closed'); } }).importDocumentDB();
    await one.importDocumentDB();
    expect(ask).toHaveBeenCalledTimes(3);
  });

  test('says so when a plain file of its own could not be removed', async () => {
    const stuck = { ...fs, unlinkSync: () => { throw Object.assign(new Error('busy'), { code: 'EBUSY' }); } };
    await transfer({ fs: stuck }).exportDocumentDB();
    expect(said.at(-1)).toContain('[ERROR]: dialogs.dbTemporaryLeft monadic-qdrant-temp-0123456789abcdef.tar.gz');
  });

  test('a folder that is not there yet is nothing to report', async () => {
    put({ [PLAIN]: 'plain' });
    const none = { ...fs, readdirSync: () => { throw Object.assign(new Error('none'), { code: 'ENOENT' }); } };
    await transfer({ fs: none }).exportDocumentDB();
    expect(said.join()).not.toContain('ERROR');
  });

  test('removes its own file, and says what it could not see, when the folder cannot be listed', async () => {
    put({ [PLAIN]: 'plain' });
    const unlisted = { ...fs, readdirSync: () => { throw new Error('not allowed'); } };
    await transfer({ fs: unlisted }).exportDocumentDB();
    expect(files()).toEqual({ [PLAIN]: 'plain', [ENCRYPTED]: 'secret:library' });
    expect(said).toContain('[ERROR]: not allowed');
  });

  test('nothing is asked while it is not stopped', async () => {
    status = 'Running';
    put(both);
    const ask = jest.fn();
    await transfer({ ask }).importDocumentDB();
    await transfer({ ask }).exportDocumentDB();
    expect(ask).not.toHaveBeenCalled();
  });

  test('a plain file left by an app that ended meanwhile is removed next time', async () => {
    put({ 'monadic-qdrant-temp-fedcba9876543210.tar.gz': 'left', 'monadic-qdrant-temp-fedcba9876543211.tar.gz.part': 'left', 'monadic-qdrant-temp-mine.tar.gz': 'mine' });
    await transfer().exportDocumentDB();
    expect(Object.keys(files())).toEqual([ENCRYPTED, 'monadic-qdrant-temp-mine.tar.gz'].sort());
  });
});

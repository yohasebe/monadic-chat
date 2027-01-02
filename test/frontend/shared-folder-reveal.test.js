// Showing an entry of the shared folder from the shared folder page: only
// from the app's own pages, only by a relative path, only in the folder the
// page listed, and never through a link. Run against a real folder.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { ROOT_ID_FILE, sharedPathParts, createRevealHandler, createOpenHandler } = require('../../app/shared_folder_reveal');

const ROOT_ID = 'a'.repeat(32);
const appContents = {};
const fromApp = { sender: appContents, senderFrame: { url: 'http://localhost:4567/' } };

describe('shared folder reveal', () => {
  let root;
  let shell;
  let reveal;

  beforeEach(() => {
    root = fs.mkdtempSync(path.join(os.tmpdir(), 'shared-reveal-'));
    fs.writeFileSync(path.join(root, ROOT_ID_FILE), ROOT_ID);
    fs.mkdirSync(path.join(root, 'conversations', 'chat'), { recursive: true });
    fs.writeFileSync(path.join(root, 'image.png'), 'x');
    fs.symlinkSync(os.tmpdir(), path.join(root, 'elsewhere'));
    shell = { openPath: jest.fn(async () => ''), showItemInFolder: jest.fn() };
    reveal = createRevealHandler({
      resolveRoot: () => root,
      isAppUrl: (url) => url.startsWith('http://localhost:4567/'),
      isAppSender: (event) => event.sender === appContents,
      shell,
      fs,
      platform: 'darwin'
    });
  });

  afterEach(() => {
    fs.rmSync(root, { recursive: true, force: true });
  });

  it('shows a folder or a file in its folder', async () => {
    await expect(reveal(fromApp, { rootId: ROOT_ID, path: 'conversations/chat' })).resolves.toEqual({ ok: true });
    expect(shell.showItemInFolder).toHaveBeenCalledWith(path.join(root, 'conversations', 'chat'));
    await expect(reveal(fromApp, { rootId: ROOT_ID, path: 'image.png' })).resolves.toEqual({ ok: true });
    expect(shell.showItemInFolder).toHaveBeenCalledWith(path.join(root, 'image.png'));
    expect(shell.openPath).not.toHaveBeenCalled();
  });

  // A folder shaped like a macOS app is opened (run) by the system: it is
  // only shown, like any other folder.
  it.each([32, 64, 65, 4096])('accepts only ID files within the byte limit (%i bytes)', async (size) => {
    fs.writeFileSync(path.join(root, ROOT_ID_FILE), ROOT_ID.padEnd(size, ' '));
    const result = await reveal(fromApp, { rootId: ROOT_ID, path: 'image.png' });
    expect(result.ok).toBe(size <= 64);
    expect(shell.showItemInFolder).toHaveBeenCalledTimes(size <= 64 ? 1 : 0);
  });

  it('refuses an ID file swapped for a link before it is opened', async () => {
    const idPath = path.join(root, ROOT_ID_FILE);
    const replacement = path.join(root, 'other-id');
    fs.writeFileSync(replacement, ROOT_ID);
    const open = fs.openSync;
    const spy = jest.spyOn(fs, 'openSync').mockImplementation((target, ...args) => {
      if (target === idPath) {
        fs.unlinkSync(idPath);
        fs.symlinkSync(replacement, idPath);
      }
      return open(target, ...args);
    });
    try {
      expect((await reveal(fromApp, { rootId: ROOT_ID, path: 'image.png' })).ok).toBe(false);
      expect(shell.showItemInFolder).not.toHaveBeenCalled();
    } finally {
      spy.mockRestore();
    }
  });

  it('bounds ID reads and closes the file when reading fails', async () => {
    const read = jest.spyOn(fs, 'readSync').mockImplementation(() => { throw new Error('unreadable'); });
    const close = jest.spyOn(fs, 'closeSync');
    try {
      expect((await reveal(fromApp, { rootId: ROOT_ID, path: 'image.png' })).ok).toBe(false);
      expect(read).toHaveBeenCalledTimes(1);
      expect(read.mock.calls[0][3]).toBeLessThanOrEqual(65);
      const fd = read.mock.calls[0][0];
      expect(close).toHaveBeenCalledWith(fd);
      expect(() => fs.fstatSync(fd)).toThrow();
    } finally {
      read.mockRestore();
      close.mockRestore();
    }
  });

  it('never opens a folder, which could be an app', async () => {
    fs.mkdirSync(path.join(root, 'Tool.app', 'Contents', 'MacOS'), { recursive: true });
    await expect(reveal(fromApp, { rootId: ROOT_ID, path: 'Tool.app' })).resolves.toEqual({ ok: true });
    expect(shell.openPath).not.toHaveBeenCalled();
    expect(shell.showItemInFolder).toHaveBeenCalledWith(path.join(root, 'Tool.app'));
  });

  it('refuses a request from another page', async () => {
    const other = { senderFrame: { url: 'http://evil.example/' } };
    expect((await reveal(other, { rootId: ROOT_ID, path: 'image.png' })).ok).toBe(false);
    expect(shell.showItemInFolder).not.toHaveBeenCalled();
  });

  it("refuses a file of the shared folder shown at the app's address", async () => {
    for (const url of ['http://localhost:4567/data/page.html', 'http://localhost:4567/monadic/data/page.html']) {
      const sharedFile = { sender: appContents, senderFrame: { url } };
      expect((await reveal(sharedFile, { rootId: ROOT_ID, path: 'image.png' })).ok).toBe(false);
    }
    expect(shell.showItemInFolder).not.toHaveBeenCalled();
  });

  it("refuses a page at the app's address in another window", async () => {
    const otherWindow = { sender: {}, senderFrame: { url: 'http://localhost:4567/' } };
    expect((await reveal(otherWindow, { rootId: ROOT_ID, path: 'image.png' })).ok).toBe(false);
    expect(shell.showItemInFolder).not.toHaveBeenCalled();
  });

  it('refuses when the folder here is not the one listed', async () => {
    const result = await reveal(fromApp, { rootId: 'b'.repeat(32), path: 'image.png' });
    expect(result.ok).toBe(false);
    expect(shell.showItemInFolder).not.toHaveBeenCalled();
  });

  it('refuses a path through a link', async () => {
    expect((await reveal(fromApp, { rootId: ROOT_ID, path: 'elsewhere' })).ok).toBe(false);
    expect(shell.openPath).not.toHaveBeenCalled();
  });

  it('refuses paths that could leave the folder', async () => {
    for (const p of ['/etc', '..', 'a/../..', 'a//b', 'a\\b', 'a\0b', '', 'missing']) {
      expect((await reveal(fromApp, { rootId: ROOT_ID, path: p })).ok).toBe(false);
    }
    expect(shell.openPath).not.toHaveBeenCalled();
    expect(shell.showItemInFolder).not.toHaveBeenCalled();
  });

  it('refuses Windows names that resolve to something else', () => {
    for (const p of ['C:', 'file.txt:stream', 'trailing.', 'trailing ', 'CON', 'nul.txt', 'LPT1']) {
      expect(sharedPathParts(p, 'win32')).toBeNull();
    }
    expect(sharedPathParts('nul.txt', 'darwin')).toEqual(['nul.txt']);
  });
});

// The ${SHARED} token and other absolute paths from the app's pages.
describe('opening the shared folder itself', () => {
  let root;
  let shell;
  const open = (event, more = {}) => createOpenHandler({
    resolveRoot: () => root,
    isAppUrl: (url) => url.startsWith('http://localhost:4567/'),
    isAppSender: (e) => e.sender === appContents,
    shell,
    fs,
    platform: 'darwin',
    ...more
  })(event, '/etc');

  beforeEach(() => {
    root = fs.mkdtempSync(path.join(os.tmpdir(), 'shared-open-'));
    shell = { openPath: jest.fn(async () => ''), showItemInFolder: jest.fn() };
  });

  afterEach(() => {
    fs.rmSync(root, { recursive: true, force: true });
  });

  it('opens this computer\'s folder, whatever the page sends', async () => {
    expect(await open(fromApp)).toEqual({ ok: true });
    expect(shell.openPath.mock.calls).toEqual([[root]]);
    expect(shell.showItemInFolder).not.toHaveBeenCalled();
  });

  it('says so when the folder does not open', async () => {
    shell.openPath.mockResolvedValue('no application');
    expect(await open(fromApp)).toEqual({ ok: false, error: 'no application' });
  });

  it('opens nothing for another page or another window', async () => {
    const others = [
      { sender: appContents, senderFrame: { url: 'https://example.com/' } },
      { sender: appContents, senderFrame: { url: 'http://localhost:4567/data/page.html' } },
      { sender: {}, senderFrame: { url: 'http://localhost:4567/' } },
      { sender: appContents }
    ];
    for (const event of others) expect(await open(event)).toEqual({ ok: false, error: 'not from the app' });
    expect(shell.openPath).not.toHaveBeenCalled();
    expect(shell.showItemInFolder).not.toHaveBeenCalled();
  });

  it('shows a link in its parent and does not follow it', async () => {
    const link = `${root}-link`;
    fs.symlinkSync(root, link);
    try {
      expect(await open(fromApp, { resolveRoot: () => link })).toEqual({ ok: true });
      expect(shell.openPath).not.toHaveBeenCalled();
      expect(shell.showItemInFolder).toHaveBeenCalledWith(link);
    } finally {
      fs.unlinkSync(link);
    }
  });
});

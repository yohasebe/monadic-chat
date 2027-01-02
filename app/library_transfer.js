// Importing and exporting the Library (Actions menu and settings window):
// what is asked, and the encrypted form of the file. monadic.sh does the
// work on the data. The plain file of an encrypted import or export has a
// name of its own, so that no file of the user's is written over or removed.
const path = require('path');

const PLAIN = 'monadic-qdrant.tar.gz';
const ENCRYPTED = `${PLAIN}.enc`;
// with what monadic.sh has written of it so far
const TEMPORARY = /^monadic-qdrant-temp-[0-9a-f]{16}\.tar\.gz(\.part)?$/;

// deps: { fs, dataDir, randomHex, ask(name, options) -> the button's number,
// t, showError, passphrase(options) -> text or null, encrypt(plain, enc,
// passphrase), decrypt(enc, plain, passphrase), run(command, ...args) ->
// whether it was done, isStopped, openWindow, say }
function createLibraryTransfer(deps) {
  const { fs, dataDir, t } = deps;
  const at = (name) => path.join(dataDir, name);
  const temporaryName = () => `monadic-qdrant-temp-${deps.randomHex()}.tar.gz`;

  // Removes files of its own, and says which could not be.
  function remove(...names) {
    for (const name of names) {
      try {
        fs.unlinkSync(at(name));
      } catch (err) {
        if (err.code !== 'ENOENT') deps.say(null, `[ERROR]: ${t('dialogs.dbTemporaryLeft')} ${name}`);
      }
    }
  }

  // The temporary files of an app that ended meanwhile.
  function removeLeft() {
    try {
      remove(...fs.readdirSync(dataDir).filter((name) => TEMPORARY.test(name)));
    } catch (err) {
      if (err.code !== 'ENOENT') deps.say(null, `[ERROR]: ${err.message}`);
    }
  }

  // One import or export at a time, from the questions to the last file.
  let busy = false;
  const alone = (work) => async () => {
    if (busy || !deps.isStopped()) return;
    busy = true;
    try {
      await work();
    } finally {
      busy = false;
    }
  };

  async function importLibrary() {
    deps.openWindow();
    // Replaces the saved conversations and PDFs for good.
    const go = await deps.ask('importDb', { buttons: ['dialogs.importDbContinue', 'dialogs.cancel'], defaultId: 1, cancelId: 1 });
    if (go !== 0) return;

    // The encrypted file is preferred: a plain one beside it may be older.
    const encrypted = fs.existsSync(at(ENCRYPTED));
    if (!encrypted && !fs.existsSync(at(PLAIN))) {
      deps.showError(t('dialogs.documentDbNotFound'));
      return;
    }
    if (!encrypted) {
      if (deps.isStopped()) await deps.run('import-db');
      return;
    }

    const passphrase = await deps.passphrase({
      title: t('dialogs.importDbPassphraseTitle'),
      hint: t('dialogs.importDbPassphraseHint'),
      confirmRequired: false
    });
    if (passphrase === null || !deps.isStopped()) return; // or started meanwhile
    deps.openWindow();
    deps.say('dialogs.importDbDecryptingMessage');
    removeLeft();
    const name = temporaryName();
    try {
      try {
        await deps.decrypt(at(ENCRYPTED), at(name), passphrase);
      } catch (err) {
        deps.say(null, '[ERROR]: ' + ((err && err.message) || t('dialogs.importDbDecryptFailed')));
        return;
      }
      if (deps.isStopped()) await deps.run('import-db', name);
    } finally {
      remove(name, `${name}.part`);
    }
  }

  async function exportLibrary() {
    deps.openWindow();
    // A plain export has every saved conversation and PDF in the clear.
    const choice = await deps.ask('exportDb', {
      buttons: ['dialogs.exportDbEncrypted', 'dialogs.exportDbPlain', 'dialogs.cancel'], defaultId: 0, cancelId: 2
    });
    if (choice === 1) {
      if (deps.isStopped()) await deps.run('export-db');
      return;
    }
    if (choice !== 0) return;

    const passphrase = await deps.passphrase({
      title: t('dialogs.exportDbPassphraseTitle'),
      hint: t('dialogs.exportDbPassphraseHint'),
      confirmRequired: true
    });
    if (passphrase === null || !deps.isStopped()) return;
    removeLeft();
    const name = temporaryName();
    try {
      if (!await deps.run('export-db', name)) return; // monadic.sh said why
      deps.say('dialogs.exportDbEncryptingMessage');
      await deps.encrypt(at(name), at(ENCRYPTED), passphrase);
      deps.say(null, '[HTML]: <p>' + t('dialogs.exportDbEncryptedSuccess') + '</p><hr />');
    } catch (err) {
      deps.say(null, '[HTML]: <p>' + t('dialogs.exportDbEncryptedFailed') + ' (' + ((err && err.message) || 'unknown') + ')</p><hr />');
    } finally {
      remove(name, `${name}.part`);
    }
  }

  return { importDocumentDB: alone(importLibrary), exportDocumentDB: alone(exportLibrary) };
}

module.exports = { createLibraryTransfer };

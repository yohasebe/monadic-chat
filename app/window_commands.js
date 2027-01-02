// Which commands each of the app's own windows may give (ipc 'command').
const path = require('path');
const { fileURLToPath } = require('url');

const COMMANDS = {
  console: ['start', 'stop', 'restart', 'browser', 'sharedfolder', 'settings', 'exit'],
  settings: ['start', 'stop', 'restart', 'build', 'build_ruby_container', 'build_python_container',
    'build_user_containers', 'build_privacy_container', 'build_extractor_container',
    'open-jupyter', 'stop-jupyter', 'import-db', 'export-db']
};

function isFile(url, file) {
  try {
    return path.relative(file, fileURLToPath(url)) === '';
  } catch (_) {
    return false; // not a file's address
  }
}

// pages: { console: { window, file }, settings: { window, file } }, as they
// are now. Only the window's own page in its top frame may give a command.
function mayCommand(event, command, pages) {
  return Object.entries(COMMANDS).some(([name, commands]) => {
    const { window, file } = pages[name];
    return commands.includes(command) && !!window && !window.isDestroyed() &&
      event.sender === window.webContents && !!event.senderFrame &&
      event.senderFrame === event.sender.mainFrame &&
      isFile(event.senderFrame.url, file);
  });
}

module.exports = { COMMANDS, mayCommand };

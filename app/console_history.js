// What the console window shows, kept in the main process: the recent
// messages and the current state. A console page that loads again (a reload,
// or a window opened later) is given this and shows the same as before.

// Messages, replayed in order. A clear empties the list; a reset starts it.
const MESSAGE_CHANNELS = new Set([
  'command-output',
  'display-network-url',
  'pull-progress',
  'update-download-progress',
  'clear-messages',
  'reset-display-to-initial'
]);

// State, of which only the latest value counts.
const STATE_CHANNELS = {
  'update-status-indicator': 'status',
  'docker-desktop-status-update': 'dockerStatus',
  'engine-name': 'engineName',
  'update-version': 'version',
  'update-busy': 'updateBusy',
  'update-controls': 'controls'
};

// Statuses in which the server can have been verified as started.
const STARTED_STATUSES = new Set(['Running', 'Ready']);

// Lines updated in place: a newer entry replaces the one still in progress.
function inProgress(entry) {
  if (entry.channel === 'update-download-progress') return true;
  if (entry.channel === 'pull-progress') return !(entry.args[0] && entry.args[0].done);
  return false;
}

function createConsoleHistory({ limit = 500, now = Date.now } = {}) {
  let entries = [];
  const state = { serverStarted: false };

  function record(channel, ...args) {
    if (Object.prototype.hasOwnProperty.call(STATE_CHANNELS, channel)) {
      state[STATE_CHANNELS[channel]] = args[0];
      if (channel === 'update-status-indicator' && !STARTED_STATUSES.has(args[0])) {
        state.serverStarted = false;
      }
      return;
    }
    if (!MESSAGE_CHANNELS.has(channel)) return;
    if (channel === 'clear-messages') {
      entries = [];
      return;
    }
    if (channel === 'reset-display-to-initial') entries = [];
    if (channel === 'display-network-url') state.serverStarted = true;
    const entry = { channel, args, at: now() };
    if (inProgress(entry)) {
      const earlier = entries.findIndex((e) => e.channel === channel && inProgress(e));
      if (earlier !== -1) entries.splice(earlier, 1);
    }
    entries.push(entry);
    if (entries.length > limit) entries.splice(0, entries.length - limit);
  }

  function snapshot() {
    return { entries: entries.slice(), state: { ...state } };
  }

  return { record, snapshot };
}

// Keys that reload a page: Cmd/Ctrl+R (with or without Shift) and F5.
function isReloadInput(input) {
  if (!input || input.type !== 'keyDown') return false;
  if (input.key === 'F5') return true;
  return (input.meta || input.control) && !input.alt && String(input.key).toLowerCase() === 'r';
}

module.exports = { createConsoleHistory, isReloadInput };

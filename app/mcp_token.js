// The MCP server takes requests only with a token the user sets
// (MCP_SERVER_TOKEN); without one of the right form it does not start. What
// a token is, the server decides (lib/monadic/mcp/token.rb): whether it
// started is asked of the server itself, not judged from the settings.
const http = require('http');

function mcpEnabled(settings) {
  return String((settings || {}).MCP_SERVER_ENABLED).trim() === 'true';
}

// Whether anything answers HTTP on the MCP port of this computer. Any
// answer counts (without a token the server answers 401); none does not.
function answers(port) {
  return new Promise((resolve) => {
    const asked = http.get({ host: '127.0.0.1', port, path: '/health', timeout: 2000 }, (answer) => {
      answer.resume();
      resolve(true);
    });
    asked.once('timeout', () => asked.destroy());
    asked.once('error', () => resolve(false));
  });
}

// True when the settings turn the MCP server on and it does not answer.
async function mcpNotStarted(settings, { tries = 5, wait = 1000, probe = answers } = {}) {
  if (!mcpEnabled(settings)) return false;
  const port = Number((settings || {}).MCP_SERVER_PORT) || 3100;
  for (let tried = 0; tried < tries; tried += 1) {
    if (await probe(port)) return false;
    if (tried < tries - 1) await new Promise((resolve) => setTimeout(resolve, wait));
  }
  return true;
}

module.exports = { mcpEnabled, mcpNotStarted };

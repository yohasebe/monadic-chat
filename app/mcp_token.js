// The MCP server takes requests only with a token the user sets
// (MCP_SERVER_TOKEN); without one it does not start. What a token is, the
// server decides (lib/monadic/mcp/token.rb): this only tells settings that
// turn the server on and give it nothing.
function mcpTokenMissing(settings) {
  const given = settings || {};
  return String(given.MCP_SERVER_ENABLED).trim() === 'true' && String(given.MCP_SERVER_TOKEN || '').trim() === '';
}

module.exports = { mcpTokenMissing };

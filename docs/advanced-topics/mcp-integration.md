# MCP (Model Context Protocol) Integration

## Overview

Monadic Chat exposes a Model Context Protocol (MCP) server called **Monadic Conduit**. It lets MCP-compatible clients and agentic CLI tools use Monadic Chat's capabilities — multi-provider model access, a local Library, audio/image/video analysis, and audio/image/video/music generation — over a standard JSON-RPC 2.0 interface.

Conduit publishes a small, stable set of capability tools in the `monadic_*` namespace. Instead of re-exposing every app's individual tools, it provides reusable building blocks and leaves orchestration to the calling client. Conduit uses your own API keys, runs locally, and keeps your data on your machine. Every tool that spends provider tokens is gated by a token budget.

## Configuration

Enable the MCP server by adding the following to `~/monadic/config/env`:

```bash
MCP_SERVER_ENABLED=true
MCP_SERVER_PORT=3100
MCP_SERVER_TOKEN=<your token>

# Optional: token budget ceiling for provider-spending tools (default 1,000,000)
CONDUIT_TOKEN_BUDGET=1000000
```

In the packaged application the server runs inside the Ruby container, and port 3100 is published to the host loopback (`127.0.0.1`) only. The published port is fixed in the Ruby container's `compose.yml`, so in the packaged application keep `MCP_SERVER_PORT` at 3100. In development mode (`rake server:debug`) the server runs on the host directly and uses `MCP_SERVER_PORT`.

MCP clients send the token in `MCP_SERVER_TOKEN` with every request. Use 32 to 256 letters, digits and `- . _ ~ + / =`, or a 1Password reference (clients are given the token itself, not the reference); **Generate** under **Settings** → **Services** makes one. Without a token the server does not start. A change takes effect the next time Monadic Chat starts.

## Protocol Details

- **Version**: 2025-06-18
- **Transport**: HTTP (JSON-RPC 2.0)
- **Endpoint**: `http://localhost:3100/mcp`
- **Health check**: `http://localhost:3100/health`
- **Authorization**: `Authorization: Bearer <your token>` on every request, the health check included
- **Server Name**: monadic-chat

## Connecting a stdio client

Clients that support HTTP (streamable-HTTP) MCP can connect to `http://localhost:3100/mcp` directly. Set the header `Authorization: Bearer <your token>` in the client.

Some MCP clients speak only the **stdio** transport — they launch a subprocess and exchange JSON-RPC over stdin/stdout. A bridge script, `mcp_stdio_bridge.rb` (shipped with the Ruby service under `scripts/`), forwards stdio to the HTTP endpoint so those clients can use Conduit too.

Register it in your client as a **command-based (stdio) MCP server**. The exact registration syntax varies by client, so consult your MCP client's own documentation; the command to run, with your host's Ruby, is:

```bash
ruby /path/to/mcp_stdio_bridge.rb
```

Give the client the token as the environment variable `MCP_SERVER_TOKEN` of that command: the bridge sends it with every request.

The bridge uses only the Ruby standard library and honors `MCP_SERVER_HOST` / `MCP_SERVER_PORT`. It sends the token only to a server on the same computer (`127.0.0.1` or `localhost`). The Monadic app must be running with the MCP server enabled.

## Capability Surface

Conduit exposes the following `monadic_*` tools. Each tool's full input schema is available through `tools/list`.

**Inspection (read-only, no cost)**
- `monadic_status` — backend identity, provider configuration, dependent-container readiness, and the current token budget
- `monadic_list_models` — providers, models, and their capabilities (context window, vision, tool use, etc.)

**Query**
- `monadic_query` — a single-provider, context-aware query, with optional Library grounding and privacy masking
- `monadic_parallel_query` — **generate**: the same prompt sent to several providers concurrently to compare fresh, independent answers
- `monadic_second_opinion` — **grade**: ask one or more providers to score (1–10) and critique a response you already have
- `monadic_confidence` — **assess by agreement**: fan a question out to several distinct providers and judge how much their independent answers agree, returning a confidence level (high/medium/low), the points of agreement and disagreement, and a recommendation (trust/verify/escalate). At most three providers are chosen from those with a key, Meta after the others; name them in `providers` to choose yourself

**Library** (the same [Library](../apps/knowledge-base.md) the web interface uses)
- `monadic_search_library` — semantic search over the Library
- `monadic_list_library` — list the entries of the Library
- `monadic_import_library` — import text, or a file in the shared folder (PDF, Markdown, Word, Excel, PowerPoint, source code), as an entry

These tools read every entry. The chat tools `monadic_query`, `monadic_parallel_query` and `monadic_confidence` use the Library only when their `library` argument is given (any value, such as `all`); it searches every entry. They search on your computer and send the passages found to the provider with the question; without the argument, nothing from the Library is sent.

**Analysis (input)**
- `monadic_analyze_image` — describe or answer questions about an image
- `monadic_transcribe_audio` — speech-to-text transcription
- `monadic_analyze_audio` — qualitative analysis of audio (e.g. music critique)
- `monadic_analyze_video` — frame extraction, vision analysis, and audio transcription of a video

**Generation (each output is saved in a folder of its own under `mcp/` in the shared folder `~/monadic/data`; the result gives its path)**
- `monadic_speak` — text-to-speech
- `monadic_generate_code` — code generation via the code agent of the provider you name (`openai`, `anthropic` or `xai`)
- `monadic_generate_image` — image generation
- `monadic_generate_video` — video generation (text-to-video or image-to-video)
- `monadic_generate_music` — music generation

**Autonomous agent**
- `monadic_agent` — a bounded, tool-using agent that searches, reads, and reasons over read-only tools to accomplish a task, then writes a self-contained final answer

**Background jobs**
- `monadic_submit` — run another tool as a background job and return a job id immediately
- `monadic_poll` — check a job's status, progress, and result
- `monadic_cancel` — cancel a running job
- `monadic_jobs` — list known jobs

## Available Methods

### Initialize Session
```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "method": "initialize",
  "params": {
    "clientInfo": {
      "name": "your-client",
      "version": "1.0.0"
    }
  }
}
```

### List Available Tools
```json
{
  "jsonrpc": "2.0",
  "id": 2,
  "method": "tools/list",
  "params": {}
}
```

### Call a Tool
```json
{
  "jsonrpc": "2.0",
  "id": 3,
  "method": "tools/call",
  "params": {
    "name": "monadic_query",
    "arguments": {
      "provider": "openai",
      "message": "Summarize the theory of relativity in one sentence."
    }
  }
}
```

A tool result is returned as both human-readable `content` text and a machine-readable `structuredContent` object.

## Cost Control

Tools that call a provider spend tokens against a shared budget enforced by Conduit. The platform reserves the estimated cost **before** the call and refuses it if the budget would be exceeded, so a runaway client is stopped rather than trusted. The remaining budget is reported by `monadic_status` and included in each spending tool's result. The ceiling is configured with `CONDUIT_TOKEN_BUDGET` and resets when the server restarts. Library tools use a local embeddings model and are not budget-gated.

The `monadic_agent` tool is additionally bounded by a tool-call cap and a wall-clock limit (default 300 seconds, configurable with `CONDUIT_AGENT_WALL_CLOCK`) on top of the token budget, so a single agent run cannot loop or stall indefinitely.

## Background Jobs

Long-running tools run only as background jobs: `monadic_generate_code`, `monadic_generate_image`, `monadic_generate_video`, `monadic_generate_music`, `monadic_analyze_video` and `monadic_agent`. Called directly, they return `success: false` with a message to use `monadic_submit`. Submit the tool with `monadic_submit`, then call `monadic_poll` with the returned job id to read its status, periodic progress, and final result. A running job can be stopped with `monadic_cancel`. Up to 3 jobs run at the same time. `monadic_submit` refuses a job whose required arguments are missing or empty, with an Invalid params error, before it starts.

```json
{
  "jsonrpc": "2.0",
  "id": 4,
  "method": "tools/call",
  "params": {
    "name": "monadic_submit",
    "arguments": {
      "tool": "monadic_generate_image",
      "arguments": { "prompt": "a watercolor fox" }
    }
  }
}
```

## Client Implementation Example

A minimal Ruby client:

```ruby
require 'net/http'
require 'json'

class MCPClient
  def initialize(url = "http://localhost:3100/mcp")
    @url = url
    @id = 0
  end

  def call_method(method, params = {})
    @id += 1
    request = {
      "jsonrpc" => "2.0",
      "id" => @id,
      "method" => method,
      "params" => params
    }

    uri = URI.parse(@url)
    http = Net::HTTP.new(uri.host, uri.port)
    req = Net::HTTP::Post.new(uri.path)
    req.content_type = "application/json"
    req["Authorization"] = "Bearer #{ENV.fetch('MCP_SERVER_TOKEN')}"
    req.body = request.to_json

    JSON.parse(http.request(req).body)
  end
end

client = MCPClient.new
puts client.call_method("tools/list")
```

## Error Handling

The server uses standard JSON-RPC 2.0 error codes:
- `-32700`: Parse error
- `-32600`: Invalid request
- `-32601`: Method not found
- `-32602`: Invalid params
- `-32603`: Internal error

A tool that fails in a way it handles (a missing file, a refused budget, a provider error) returns a result with `success: false` and an `error` message. Invalid arguments return `-32602` ("Invalid params"), and an unexpected error inside a tool returns `-32603` ("Tool execution failed").

```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "error": {
    "code": -32602,
    "message": "Unknown tool: example_tool"
  }
}
```

## Security

- In the packaged app the server's port is published only on `127.0.0.1`, so it is not reachable from the local network.
- Every request must show the token set in `MCP_SERVER_TOKEN`; any other request is answered with 401.
- All provider calls use your own API keys, and generated files stay on your machine under `~/monadic/data`.
- The token budget is a hard ceiling that stops runaway spending.
- Requests must be `application/json` and must not come from a web page: a request that carries an `Origin` header, or names a host other than `localhost`, `127.0.0.1` or `[::1]`, is refused. MCP clients send neither.

## Known Limitations

- The `resources` and `prompts` MCP methods are not implemented.
- Library tools require the Qdrant and embeddings containers.
- `monadic_analyze_video` requires the Python container for frame extraction.
- Generation and analysis tools require an API key for the relevant provider.
- `monadic_analyze_image`, `monadic_transcribe_audio`, `monadic_analyze_video`, and `monadic_generate_code` require a `provider` argument. The request, and the file if there is one, is sent only to that provider; there is no automatic choice of another provider that has a key.
- `monadic_transcribe_audio` transcribes the whole file at once (up to 25 MB). With `timestamps: true` (OpenAI, Google Gemini or xAI Grok), each line starts with the time in the recording, recordings up to 50 minutes are taken without the 25 MB limit, AAC and Opus files included, and the transcript (`transcript.json`) and subtitles (`.vtt`, `.srt`) are saved under `transcriptions/` in the shared volume; the result names them by their paths there. This way must run in the background (`monadic_submit`), returns at most 32 KB of text (`truncated` says when it was cut; the saved transcript is complete), and needs the current Python container.

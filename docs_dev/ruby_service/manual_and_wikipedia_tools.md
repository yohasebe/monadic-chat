# The Manual and Wikipedia Tools

Two shared tool groups let the AI read Monadic Chat's manual and Wikipedia in every app: `manual` (`lib/monadic/shared_tools/manual.rb`) and `wikipedia` (`lib/monadic/shared_tools/wikipedia.rb`), registered in `shared_tools/registry.rb`. They are not in `Registry::SAFE_GROUPS`, so MCP does not reach them. Installing the help database from the UI is described in `docs_dev/developer/help_system_internal.md`.

## Wiring

- `MonadicDSL.inject_source!` (`dsl.rb`, `SOURCE_GROUPS`) adds both groups to every app with visibility `always`, unless the app already has the group or a tool of the same name.
- The app's desk (`Workbench::Desk`, keys `help` and `wikipedia`, default `true`) closes a group with `false` (`Desk.closed_tool_names`).
- `WIKIPEDIA_IN_CHATS` (`Monadic::WikipediaSetting`) closes the `wikipedia` group in every app (`ProgressiveToolManager.closed_tool_names`).
- A closed tool is not offered (`offer_tools!`), and `ToolDispatchGuard` refuses a call of it.
- Live Conversation offers them while its tools are on (`STS_APP_TOOL_GROUPS`).
- In a tainted chat (`Privacy::Taint`) both groups stay offered. Their arguments are not in `Privacy::Words::RESTORED_ARGUMENTS`, so they keep their placeholders.

## Manual

| Tool | What it does |
|---|---|
| `search_manual(query:, limit: 5)` | Passages of the pages that match: at most `CHUNKS_PER_PAGE` per page, `MAX_LIMIT` pages, `RESULT_CHARS` in all, each with `path` and `url` |
| `read_manual_page(path:, offset: 0)` | One page, `PAGE_CHARS` at a time, with `next_offset`; `path` must be a key of the installed `help_docs` exactly |

- Every read runs inside `Monadic::Help.installation.with_search` (`Manual.with_database`). An unavailable index returns `{error, code, state, action}` (`Manual::ACTION` names where the user installs it); no exception text reaches the model.
- `include_internal` is always false; `DEBUG_MODE` is not read.
- `Manual.turn_refusal` allows `SEARCHES_PER_TURN` searches per message (`RequestContext` request id) and answers a repeated query with a notice.
- `url` is made on the server (`Manual.url_for`, documentation site).

## Wikipedia

| Tool | What it does |
|---|---|
| `search_wikipedia(query:, language: "en")` | `SEARCH_RESULTS` results with title, description, excerpt (tags stripped) and url |
| `read_wikipedia_article(title:, language: "en", offset: 0)` | The article as plain text, `ARTICLE_CHARS` at a time, with `next_offset` |

- The host is `https://<language>.wikipedia.org`, made from a checked language code (`LANGUAGE`).
- Requests go straight to a public address of that host, without a proxy, with a descriptive `USER_AGENT`. Redirects are followed only on the same host.
- The body size (`MAX_BYTES`) and time (`OPEN_TIMEOUT`, `READ_TIMEOUT`, `DEADLINE`) are bounded. A 429's `Retry-After` is waited for once, up to `RETRY_WAIT_MAX`.
- An error carries the status only.

## Help Database

- Qdrant collections `help_docs` (one point per document) and `help_items` (one point per chunk), defined in `VectorStore::Schema`.
- Embeddings from the embeddings service (`intfloat/multilingual-e5-base`); no API key is needed for search.
- The dump `docker/services/ruby/help_data/help_db.json` is baked into the Ruby image at `/monadic/help_data/help_db.json` (`HELP_DATA_DUMP` overrides the path). The user installs it into Qdrant from the UI (`POST /help/database/install`).
- The read methods are in `lib/monadic/utils/help_embeddings.rb` (`find_closest_text_multi`, `list_titles`, `get_text_snippets`); without `include_internal` they leave out internal entries themselves.

### Building the Dump

`scripts/utilities/process_documentation.rb`, run through Rake:

```bash
rake help:build           # docs/ only; this is what ships
rake help:rebuild         # delete the dump, then build
rake help:stats           # dump path, embedding model, points per collection
rake help:export          # print the dump path
rake help:build_internal  # also docs_dev/; never packaged
```

- Only files tracked by git are indexed; `docs/ja`, `docs/zh` and `docs/ko` are skipped.
- `HELP_CHUNK_SIZE` (3000 characters) and `HELP_OVERLAP_SIZE` (500) set the chunking.
- Every build processes the whole corpus.
- `scripts/help_dump_guard.rb` (`HelpDumpGuard`) refuses to package a dump with internal points.

## Endpoints

`EMBEDDINGS_URL` and `QDRANT_URL` override the service URLs (`Monadic::Embeddings::Endpoint`, `Monadic::VectorStore::Endpoint`).

## Specs

`spec/unit/shared_tools/manual_spec.rb`, `spec/unit/shared_tools/wikipedia_spec.rb`, `spec/unit/workbench/desk_sources_spec.rb`, `spec/unit/help/tools_spec.rb`.

# Research Assistant Variants

Research Assistant has OpenAI, Claude, Gemini, Grok, Mistral, Cohere and DeepSeek variants (`apps/research_assistant/research_assistant_<provider>.mdsl`). Each is Chat of the same provider (`based_on`) with the parts of `research_assistant_prompt.rb` added to its prompt and the tools of `research_assistant_tools.rb`.

## Settings by Variant

| Variant | Web search | Progress tools | Code agent |
|---|---|---|---|
| OpenAI | Native (`websearch true`) | yes | `openai_code_agent` (conditional) |
| Claude | Native (`websearch true`) | yes | — |
| Gemini | Native (`websearch true`) | yes | — |
| Grok | Native (`websearch true`) | yes | `grok_code_agent` (conditional) |
| Mistral | Mistral web search (`websearch true`) | yes | — |
| Cohere | Tavily (on when `TAVILY_API_KEY` is set) | yes | — |
| DeepSeek | DeepSeek Search API (`websearch true`) | — | — |

- "Progress tools": `load_research_progress`, `save_research_progress`, `add_finding`, `add_research_topics`, `add_search`, `add_sources`, `add_research_notes`, on Session State (`MonadicSessionState`).
- All variants import `file_operations`, `python_execution`, `file_reading`, `planning` and `parallel_dispatch` (always visible), and `image_analysis` (conditional). Web search is Chat's: the vendor helper offers it and tells of it.
- All variants set `context_size 30`. The Claude variant sets its own `context_management` (tool results are cleared from 50,000 input tokens).
- The DeepSeek variant keeps no research notes, and its prompt allows one call per tool per user message.

## Web Search Paths

- OpenAI, Claude, Grok: the provider's own web search, through the vendor helper. For Claude, `ANTHROPIC_NATIVE_WEBSEARCH=false` turns the native search off.
- Gemini: with function declarations in the request, the helper adds the `gemini_web_search` function instead of `google_search` grounding (see [gemini_tool_continuation_fix.md](../docs/gemini_tool_continuation_fix.md)).
- Cohere: the Tavily tools, offered by the vendor helper.
- DeepSeek: `deepseek_search` and `deepseek_fetch`, offered by the vendor helper (see [deepseek_architecture.md](../vendors/deepseek_architecture.md)).
- Mistral: `mistral_web_search`, offered by the vendor helper; each call is a one-shot Conversations API request with the `web_search` tool (`Monadic::SharedTools::MistralSearch`).

`dispatch_parallel_tasks` uses the same split for its sub-calls (see [parallel_dispatch_websearch.md](../parallel_dispatch_websearch.md)).

## Related Documentation

- [DeepSeek Architecture](../vendors/deepseek_architecture.md)
- [Monadic Mode (server side)](../monadic_architecture.md)
- [OpenAI Code Agent](openai_code_agent.md)

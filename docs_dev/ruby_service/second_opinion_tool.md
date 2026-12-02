# The Second Opinion Tool

The shared tool group `second_opinion` (`lib/monadic/shared_tools/second_opinion.rb`, registered in `shared_tools/registry.rb`) lets the AI offer a second opinion from another provider; the user agrees on the reply's card. The rest is under `lib/monadic/second_opinion/` and `lib/monadic/second_opinion.rb`. It is not in `Registry::SAFE_GROUPS`, so MCP does not reach it.

## Wiring

- `MonadicDSL.inject_source!` (`dsl.rb`, `SOURCE_GROUPS`) adds the group to every app with visibility `always`.
- `ProgressiveToolManager.closed_tool_names` closes it through:
  - the app's desk (`Workbench::Desk`, key `second_opinion`, default `true`)
  - the Taint sink `second_opinion: :no_words` (`SINK_TOOL_GROUPS`): a tainted chat and a chat with a word table
  - `SecondOpinion.closed_tool_names`: both tools while `SECOND_OPINION_IN_CHATS` is `false` (`SecondOpinion::Setting`) or no other provider has a key; `ask_second_opinion` in every turn but one whose message accepted an offer; `offer_second_opinion` in that turn; both once the opinion ran
- A closed tool is not offered (`offer_tools!`), and `ToolDispatchGuard` refuses a call of it.
- Live Conversation's speech bridge (`STS_TOOLS`) does not offer it.

## Offer and acceptance (`Offers`)

One offer per chat, in memory only.

| State | Set by |
|---|---|
| `:made` | `offer_second_opinion`, in the reply's turn (`RequestContext`) |
| `:pending` | `SecondOpinion.reply_kept` (`html_handler.rb`): tied to the reply's `mid`, with the `Payload` digest and summary |
| `:accepted` | `SecondOpinion.receive` (`streaming_handler.rb`), before the message's request is built |
| `:used` | `ask_second_opinion`, once |

- The page gets `second_opinion_offer {mid, offer_id, provider, model, focus, sends}` after the reply is kept. The reply keeps `second_opinion {provider, model, focus, state}` (`offered`, `accepted`, `declined`), without the id.
- The Ask chip (`public/js/monadic/second-opinion.js`) sends the next user message with `second_opinion_accept`. `handle_ws_streaming` takes the field out before the parameters are merged; nothing else reads it.
- `Offers.receive` accepts only when:
  - the id matches the chat's pending offer
  - the offer was made in an earlier request
  - the last message before this one is the offer's reply
  - the chat is still the session's, `SecondOpinion.available?` holds, and the provider is still a target
  - `Payload.build` still gives the digest
- Any other user message, a turn the user did not send, a Load, and leaving the chat take the offer away.

## Targets (`Targets`)

- Providers in `ORDER` that are offered (`ModelSpec.provider_offered?`) and have a key (`ProviderConfig::PROVIDER_INFO` `api_key`).
- The app's own provider is left out by its standard key (`ProviderConfig`), so every alias counts. Ollama is never a target.
- An app with no known provider has none. The model is `SystemDefaults.get_default_model`, fixed when the offer is made.

## What is sent (`Payload`)

- Built from `session[:messages]`, anchored at the reply's `mid`:
  - the reply
  - the user message before it
  - up to `EARLIER` earlier messages (roles `user`/`assistant`, active, same app, not `type: search`, `text` only)
  - the focus (`FOCUS_CHARS`)
- At most `CHARS`: earlier messages are dropped first, then the question and the reply are cut with `CUT`.
- A message in the window with `images`, `image`, `attachments`, `workbench_pictures` or `artifacts` refuses it (`Payload::Refused`). `check_turn!` checks the message being answered before an offer is made.

## Evaluation (`Evaluator`)

- `Evaluator.opinion`: one user message (`prompt`), no system prompt or tools. The output limit is `MAX_TOKENS`, with `reasoning_effort: none`.
- The texts go through `Privacy::Words.hide_texts` when the chat has a word table, and `Outbound.chat_session!` otherwise.
- The provider's helper comes from `helper_for` (`ProviderConfig` helper module). Errors are scrubbed (`ErrorFormatter.scrub_identifiers`).
- The comments end with the evaluator line. The log line carries the provider, model and outcome only.
- `ask_second_opinion` waits `TIMEOUT` seconds. `Offers.record_result` keeps the answer for the reply of its turn, which stores it as `second_opinion_result {provider, model, validity, text}`; the page draws the text unchanged as Markdown through `MarkdownRenderer.render` and `sanitizeModelHtml`, as it draws replies.
- MCP `monadic_second_opinion` calls `Evaluator.client_opinion` with the client's texts only (`NOT_FOR_A_CHAT`, temperature `CLIENT_TEMPERATURE`, OpenAI by default).
- `SecondOpinionAgent` (the Second Opinion app) also uses `Evaluator.opinion`.

## Export and import

`second_opinion` and `second_opinion_result` are in `PRIVACY_EXPORT_MESSAGE_KEYS`. Export and import keep them through `SecondOpinion.clean_state` / `clean_result` (string fields only; no id).

# Past Chats for the AI

The `past_chats` tool group (`history_search`, `history_read`, `lib/monadic/shared_tools/past_chats.rb`) lets the AI search the kept chats and read one it found.

## When It Is Allowed

- `Monadic::History::InChats.on?` reads `HISTORY_IN_CHATS` (off unless `"true"`).
- While it is off, `history_search` makes an offer in place of searching (`Monadic::HistoryConsent`). The reply gets a chip, and the user's press sends the next message with the offer's id (`history_accept`). The model cannot allow it.
- The permission is held in memory for the one chat (`Monadic::Consent::ChatGrant`, shared with `CodeRunConsent`). It is not kept, copied or imported with the chat.
- A chat with a word table cannot be allowed (`Taint`, `:past_chats`).
- The tools are not offered in Live Conversation, over MCP, or to subagents, and refuse to run outside a reply to a message.
- `Monadic::History::OutsideText` notes the replies that have read text from outside (the tools in `TOOLS`, a tool a provider runs itself, a look at the browser). Both tools refuse for the rest of such a reply. A new tool that returns such text belongs in `TOOLS`.

## What Is Given

`Monadic::History::Recall` holds the limits:

- A search gives numbers, not ids. `history_read` takes a number of a search of the same chat.
- Only the text of the user's and the assistant's messages is read, a part at a time. `SecretRedactor.redact_values` runs on it when it is given.
- Chats with a word table are left out. A chat with a message to or from Ollama, or to an app whose provider is not known, is given only to a local model. So is a chat with an app of the user's folder: the same name may have been of another provider when the chat was kept (`MonadicDSL::BuiltInApps`).

## What Is Kept

- `Monadic::History::Readings` keeps `history_readings` with the message: the chat's id and the first and last message given. It is recorded before the text is given; when it cannot be, nothing is given.
- The page asks for the titles (`HISTORY_READINGS`) each time it draws them. A removed chat has none.
- `workbench_loggable` writes the length of what the tools gave, in place of the text. Search words are not logged.

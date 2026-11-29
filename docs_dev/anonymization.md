# Anonymization (Word Tables)

Each chat may keep a word table: the words the user chose to hide, each with a type and a placeholder (`<<PERSON_1>>`). The table covers the conversation's text only: what the chat sends to AI models is masked, and the placeholders in what comes back are put back. The work screen, the browser, images, files, speech and the system prompt are not anonymized, and nothing refuses a request for holding a word. User documentation: `docs/advanced-topics/anonymization.md`.

## Pieces

| Piece | File | Role |
|---|---|---|
| `WordTable` | `lib/monadic/utils/privacy/word_table.rb` | The table: active words, words kept as they are, placeholder ids, revision; `to_h` / `from_h` with validation |
| `Words` | `lib/monadic/utils/privacy/words.rb` | The chat's table (`table`, `start!`, `marked?`), hiding (`hide_texts`, `snapshot`), putting back (`restore_reply`), export masking (`masking`), import (`file_table`), candidates from the finder (`candidates`) |
| `WordForms` | `lib/monadic/utils/privacy/word_forms.rb` | The one rule of where a word is, however it is written (case, width, unseen characters, separators) |
| `Outbound` | `lib/monadic/utils/privacy/outbound.rb` | The chat's active words (`terms_of`), whether a text holds one (`holds_word?`), `chat_session!` |
| `ChatRequestScope` | `lib/monadic/workspace/chat_request_scope.rb` | Refuses an upload that names a tab the server does not know, before the body is read |
| Word-table handler | `lib/monadic/utils/websocket/word_table_handler.rb` | `WORDS_FIND` (asks the Privacy container for candidates) and `WORDS_CHANGE` (the user's decisions) |
| Page | `public/js/monadic/word-table.js` | The panel, the status, and holding a send until the user decides |

## Where Words Are Hidden

- Vendor helpers call `hide_words_in_request!` (`base_vendor_helper.rb`) on the request body; the reply is put back with the snapshot it was sent with.
- Second opinions, Verify, AI User, context extraction and title suggestions hide their texts with one snapshot (`Words.hide_texts`) and put the answer back with it.
- Speech reads the reply as the chat shows it (placeholders put back).
- Tool arguments are restored only for the names in `Words::RESTORED_ARGUMENTS`.
- Live Conversation stays closed for a chat with a table (`sts_privacy_active?`).

## Keeping the Table

- The mark (`Words::MARK_KEY`) lives in the session; the table lives in memory (`Words::TABLES`) and in the chat's history row (`lib/monadic/history`). A chat whose mark has no readable table sends nothing.
- The connection's saved state keeps only the chat id, the app name and the mark (`WebSocketHelper.fetch_http_session_state`).
- Export (`privacy_handler.rb`): restored content carries `word_table`; masked content replaces the active words everywhere in the file and checks that none is left.
- Import (`session_routes.rb`): `Words.file_table` reads a native `word_table`, or converts a file's `registry` / `terms`.

## MDSL

`privacy do` is accepted and ignored with a warning (`MonadicDSL::SimplifiedAppDefinition#privacy`).

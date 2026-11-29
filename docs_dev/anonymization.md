# Anonymization (Word Tables)

Each chat may keep a word table: the words the user chose to hide, each with a type and a placeholder (`<<PERSON_1>>`). The table covers the conversation's text only: what the chat sends to AI models is masked, and the placeholders in what comes back are put back. Nothing refuses a request for holding a word; instead a chat that hides a word is tainted, and the ways out that masking does not cover are closed for it (below). User documentation: `docs/advanced-topics/anonymization.md`.

## Pieces

| Piece | File | Role |
|---|---|---|
| `WordTable` | `lib/monadic/utils/privacy/word_table.rb` | The table: active words, words kept as they are, placeholder ids, revision; `to_h` / `from_h` with validation |
| `Words` | `lib/monadic/utils/privacy/words.rb` | The chat's table (`table`, `start!`, `marked?`), hiding (`hide_texts`, `snapshot`), putting back (`restore_reply`), export masking (`masking`), import (`file_table`), candidates from the finder (`candidates`) |
| `WordForms` | `lib/monadic/utils/privacy/word_forms.rb` | The one rule of where a word is, however it is written (case, width, unseen characters, separators) |
| `Outbound` | `lib/monadic/utils/privacy/outbound.rb` | The chat's active words (`terms_of`), whether a text holds one (`holds_word?`), `chat_session!` |
| `Taint` | `lib/monadic/utils/privacy/taint.rb` | The label of a tainted chat (`taint!`, `tainted?`) and the table of sinks (`SINKS`, `allows?`) |
| `ChatRequestScope` | `lib/monadic/workspace/chat_request_scope.rb` | Refuses an upload that names a tab the server does not know, or a tainted chat's tab, before the body is read |
| Word-table handler | `lib/monadic/utils/websocket/word_table_handler.rb` | `WORDS_FIND` (asks the Privacy container for candidates) and `WORDS_CHANGE` (the user's decisions; hiding only in an app with `anonymize true`) |
| Taint handler | `lib/monadic/utils/websocket/taint_handler.rb` | The page's messages refused for a tainted chat (`TAINT_MESSAGE_SINKS`), and the taint event (`taint_chat!`) |
| Page | `public/js/monadic/word-table.js` | The panel, the status, holding a send until the user decides, the dialog before the first hidden word, and the body class `chat-tainted` |

## Where Words Are Hidden

- Vendor helpers call `hide_words_in_request!` (`base_vendor_helper.rb`) on the request body; the reply is put back with the snapshot it was sent with.
- Second opinions, Verify, AI User, context extraction and title suggestions hide their texts with one snapshot (`Words.hide_texts`) and put the answer back with it.
- Tool arguments are restored only for the names in `Words::RESTORED_ARGUMENTS`.

## Tainted Chats

- A chat is tainted when `WORDS_CHANGE` confirms a word to hide (`taint_chat!`); words left as they are do not taint it, and taking every word off does not clear it. The label is `Taint::SESSION_KEY` in the session (not in `Chats::KEPT_KEYS`, so a new chat starts clean) and the chat id in `Taint::CHATS` (in memory), for code that has only the id.
- The taint event deletes the chat's history row with a tombstone (`History::Store#delete`), discards its workbench (`Workbench::Retention.discard`), and stops reading aloud and dictation; Live Conversation was stopped when the table began.
- Each way out asks `Taint.allows?(chat, sink)`. `SINKS` says what each sink needs: `:clean` (not tainted) or `:no_words` (not tainted and no word table).

| Sink | Needs | Where it is asked |
|---|---|---|
| `:history` | `:clean` | `History.record` |
| `:files` | `:clean` | `Folders.ensure_for_chat!`, `ChatRequestScope`, `ProgressiveToolManager.visible_tools` (file_operations), `keep_notes`, `TurnState::Notes.refresh` |
| `:work_screen` | `:clean` | `Workbench::Store#chat_dir(make: true)`, `Board.for` / `existing` / `begin_reply`, `visible_tools` (workbench, documents), `WORK_SCREEN_TOKEN` and `WORKBENCH_*` messages |
| `:speech` | `:clean` | `TTS` / `PLAY_TTS` messages, `handle_ws_tts`, `handle_ws_play_tts`, `start_tts_playback`, auto speech in `handle_ws_streaming` |
| `:voice_input` | `:clean` | `AUDIO*` messages, `handle_audio_message`, `handle_audio_chunk`, `handle_audio_commit` |
| `:library` | `:no_words` | `LIBRARY_CONVERSATION_DRAFT`, `LIBRARY_FROM_WORKBENCH`, `Library::ConversationDraft.put` |
| `:live_conversation` | `:no_words` | `sts_privacy_active?` |

- The page hides the controls of the closed sinks with the body class `chat-tainted` (`monadic.css`), keeps the side column off the work screen and the Library (`LayoutController.setPane`), and does not play speech in the browser (`ttsSpeak`, `handleWebSpeech`). The server's checks are the rule.

## Keeping the Table

- The mark (`Words::MARK_KEY`) lives in the session; the table lives in memory (`Words::TABLES`) and in the chat's history row (`lib/monadic/history`). A chat whose mark has no readable table sends nothing.
- The connection's saved state keeps only the chat id, the app name, the mark and the taint label (`WebSocketHelper.fetch_http_session_state`).
- Export (`privacy_handler.rb`): restored content carries `word_table`; masked content replaces the active words everywhere in the file and checks that none is left. Both carry `"tainted": true` for a tainted chat.
- Import (`session_routes.rb`): `Words.file_table` reads a native `word_table`, or converts a file's `registry` / `terms`. A file with `"tainted": true`, or a table with active words, stages `tainted`; `handle_ws_import_apply` taints the new chat and keeps none of the file's images.

## MDSL

`anonymize true` in `features` offers hiding words (default false; `MonadicDSL.finalize_anonymize!` refuses it with a `work_screen` mode or `auto_speech true`). The page shows the Anonymize button by the body class `app-cap-anonymize`; `WORDS_CHANGE` refuses to hide a word in another app.

`privacy do` is accepted and ignored with a warning (`MonadicDSL::SimplifiedAppDefinition#privacy`).

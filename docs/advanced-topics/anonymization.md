# Anonymization

## Overview

**Anonymize** replaces the words you choose (names, organizations, addresses and the like) with placeholders such as `<<PERSON_1>>` in the text a chat sends to AI providers. Replies come back with the words put back, so you read and write the conversation as usual.

Each chat keeps its own list of words to hide. Names are found by the Privacy container, which runs on this computer; you decide which words are hidden.

**Anonymize** is shown in Chat, which works with text alone.

## Hiding Words :id=hiding-words

1. Write your message, then click **Anonymize** beside the message box.
2. The panel **Words to hide in this chat** shows the message with the names found in it highlighted, and lists them with their types. To leave a word as it is, click **×** (**Do not hide**) beside it; to change its type, choose another in its menu.
3. To add a word that was not found, select it in the text of the panel, choose its type, and click **Hide selected words**.
4. Click **Hide these words**, then send the message.

The first time a chat hides a word, a dialog says what closes for the chat (see [A Chat That Hides Words](#chat-hides-words)); the word is hidden when you confirm.

A word is hidden wherever it occurs in the chat. The status beside the message box shows how many words are hidden (**Hidden: n**); click it to open the panel again, change a word's type, or stop hiding a word. A word you chose not to hide is listed under **Not hidden:** and is not offered again; click it (**Offer this word again**) to put it back.

A word is also found written otherwise: in other upper or lower case, in full-width or half-width characters, with invisible characters inside it, and with its parts joined by a space of any kind, a line break, `_`, `-`, a dash or `・`, or by nothing (`Ada Lovelace` also finds `ada_lovelace` and `AdaLovelace`). Written otherwise, it is not found inside a longer word of Latin letters (`Ann` finds `ANN` but not `annual`); as it is written, it is found anywhere. Every form is replaced by the word's placeholder, and the AI's reply shows the word as you added it.

A change applies to what the chat sends from then on.

!> **What is anonymized.** Only the text of the conversation the chat sends to AI models, and the words put back in their replies. The browser, images, files and their contents, the system prompt, names not in the list, and what was sent before a word was hidden are not covered. The logs and a **Restored** export keep the original words. Anonymization makes the provider see placeholders instead of the listed words; it does not make a conversation safe to share.

## A Chat That Hides Words :id=chat-hides-words

Once a chat hides a word, it stays a chat that hides words, also after every word is taken off the list:

- Reading aloud (**Auto speech** and the **Start TTS** icon of a response), voice input, the [work screen](../basic-usage/web-interface.md#work-screen), the Library and Live Conversation are not available.
- The AI is not offered the tools that read or write files, run code or commands, show items on the work screen or write documents, and files cannot be attached.
- The AI can still read Monadic Chat's manual and Wikipedia ([The Manual and Wikipedia in Apps](../basic-usage/basic-apps.md#manual-and-wikipedia)).
- The chat is removed from the [chat history](../basic-usage/web-interface.md#chat-history-panel) and is not kept there. It is lost when the server restarts; use **Export** to keep it.

A new chat (**Reset**, another app, or a chat opened from the history or imported from a file of a chat that did not hide words) starts without these limits.

## Where the Words Are Hidden

The words are hidden in what a chat sends:

- the chat's own requests to its model, including earlier messages and tool results
- second opinions and AI User suggestions
- the results of the Library search, as they go to the model
- the words the AI searches Wikipedia for and the article titles it reads

A system message that holds a hidden word is refused when you write it.

A chat whose list cannot be read (for example after the server was restarted) sends nothing.

## Voice and Live Conversation

Voice input and Live Conversation (speech-to-speech) send the voice as it is, so they are not available in a chat that hides words. Live Conversation is not available either in a chat whose list only holds words left as they are.

## Library :id=knowledge-base

A chat that hides words cannot be saved to the Library: the Library would keep the words, and a search from another chat would send them. Neither can a chat whose list only holds words left as they are. Use **Export** to keep such a chat.

## Export and Import :id=export

The **Export** dialog offers these options.

- **Encryption**: encrypt the file with AES-256-GCM (Argon2id key derivation) using a passphrase you provide. Passphrases need at least 8 characters, and the confirmation must match.
- **Content** (shown for a chat that hides words): **Restored** writes the conversation with the original words and the chat's list of words, so an imported chat goes on hiding them. **Masked** writes the conversation with the hidden words replaced by their placeholders everywhere in the file, and holds neither the original words nor the list.
- **Include terminal output** includes recent commands, code and output by default. Clear it before sharing if the output contains private information. Masked exports and chats that hide words always omit these runs.

For a chat that hides words the dialog starts with **Masked**. Choosing **Restored** without encryption shows a warning, and the file name ends in `-PRIVATE`.

The file also holds the images of the work screen the chat sent to the AI (the images it looked at, the pictures sent with messages, and the images sent for an image edit), as they were sent, in either kind of file: **Masked** replaces words in the text only, not in images. An image that was removed or changed in the chat's folder (`sent/`) is left out, and the dialog says how many. The dialog says how much the images take in the file, and warns when that nears what a file may hold; a chat also warns once when the images it sent pass that mark. When the images are too large to save, the dialog says so and no file is written. Importing the file puts its images in the new chat's folder.

A file of a chat that hides words says so, **Masked** or **Restored**. Importing it makes a chat that hides words, also when the file holds no list.

To open an export, use **Import** (and the passphrase for an encrypted file). If the import reports hidden words, open **Anonymize** and check the list.

To back up or restore the whole Library (every chat saved to it and every PDF), use **Export Document DB** and **Import Document DB** in the console's [Actions menu](../basic-usage/console-panel.md#actions-menu).

## Finding Names :id=finding-names

Names are found by the Privacy container (Microsoft Presidio with spaCy models), which runs on this computer and starts with Monadic Chat. When it is not running, **Anonymize** starts it and says that the name finder is starting; try again in a moment. You can always select words yourself in the panel.

The finder reads the message in the sidebar's conversation language, or, with **Automatic**, in the language it detects. English is always available. To find names in other languages, open **Actions → Install Options** and turn them on under **Name Finder — Additional Languages** (German, Spanish, French, Italian, Japanese, Dutch, Portuguese, Chinese); the change applies when you save, without a rebuild.

The finder does not find every name. In Japanese, a name of 2 to 12 kanji or katakana followed by an honorific (さん, 様, 氏, 先生, くん, 君, ちゃん, 殿) is found whole, in addition to what the language model finds; names written in hiragana, names with no honorific and uncommon names may be missed. Add such words yourself.

## Configuration Reference

Settings stored in `~/monadic/config/env`:

| Variable | Values | Default | Description |
|---|---|---|---|
| `PRIVACY_FILTER` | `true` / `false` | `true` | Set to `false` to not download or start the Privacy container. Names are then not found automatically; you can still select words yourself. |
| `PRIVACY_LANGS` | comma-separated language codes | `en` | Languages the Privacy container loads. When you save in **Actions → Install Options**, English is added automatically; if you edit the file directly, include `en`. Supported codes: `en`, `de`, `es`, `fr`, `it`, `ja`, `nl`, `pt`, `zh`. |
| `PRIVACY_DEV_PORT` | port number | `8001` | Used in development mode only, to reach the Privacy container from the host. |

After editing `PRIVACY_FILTER` or `PRIVACY_LANGS` in the file directly, restart Monadic Chat.

## Custom Apps

**Anonymize** is shown only in an app whose `features` block has `anonymize true` (see [Monadic DSL](./monadic_dsl.md)). Such an app works with text alone: it cannot have a `work_screen` mode or `auto_speech true`.

A `privacy do` block in an app's MDSL has no effect, and the server prints a warning when the app is loaded. Remove it. An app without `library_save false` and `library_search false` in its `features` block can save to and search the Library.

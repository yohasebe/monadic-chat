# Own Instructions (Additional System Prompt)

A chat's own instructions are a text the user writes for the chat. The page names the field "Additional system prompt". The code names the value `own_instructions`.

## Where the rules are

- `lib/monadic/own_instructions.rb` (`Monadic::OwnInstructions`): the key, the limit, which apps take the value, what is kept, saved and restored.
- `lib/monadic/turn_settings.rb`: the value a message is answered with (`TurnSettings.accepted`).
- `lib/monadic/utils/system_prompt_injector.rb` (`with_own_instructions`): where the value enters a provider's system prompt.
- `lib/monadic/utils/websocket/sts_stream_handler.rb` (`sts_begin`, `sts_instructions_of`): the value of a Live conversation.
- `public/js/monadic/own-instructions.js`: the field.

## Which apps take them

An app takes own instructions when its definition has `features do allow_own_instructions true end`. `based_on` does not pass the setting on. In any other app the value is dropped wherever it arrives.

## Where the value is kept

| Place | Meaning |
| --- | --- |
| `session[:parameters]["own_instructions"]` | The value a next message is answered with |
| A user message | The value that message was answered with |
| The chat's first system message | The value the chat began with |

In what is kept, no key means no instructions. History, files and export carry all three (`OwnInstructions.kept`, `restore!`).

## How a message is answered

1. `handle_ws_streaming` refuses a message whose value is not a text or is over the limit (`refused?`). In an app that does not take the value it is dropped, not refused.
2. `TurnSettings.accepted` settles the value: the message's own when it names one (an empty text removes it); a message without the key keeps the chat's. The app is the one the message names (`app_of`).
3. Once the message is accepted, `keep!` writes the value to the chat's parameters and `base!` makes sure the chat begins with a system message that has a text.
4. Each provider helper calls `SystemPromptInjector.augment` when it builds the body of a request. For a request that answers the message, the value follows the base prompt under `OwnInstructions::HEADING`, with the chat's hidden words replaced (`text_as_sent`). A failed replacement stops the request.

A request that is not the answer of the message (a tool's own query, MCP, Second Opinion) gets no value: `RequestContext#settings_for` returns the settled settings only for the chat's own parameters Hash.

## A Live conversation

A Live conversation is from a Start the server takes to its Stop (`session[STS_SPAN]`: the value, the name the page gave the conversation, and where its messages begin). The record is not kept for a tab that connects again.

1. `sts_begin` tells the page the conversation stopped, and settles nothing, when the Start cannot be taken: a value that is not a text or is over the limit, no API key, a model that just failed (`sts_start_refusal`). Otherwise it settles the value as a message does, calls `base!`, writes the value to the chat's parameters (`keep!`), tells the page `accepted`, and then makes the bridge.
2. `sts_instructions_of` builds the bridge's instructions once: the text of the chat's first system message, then the value under `OwnInstructions::HEADING`. The joined text is kept in the bridge only.
3. The value stays the same until the Stop. A Start during the conversation changes nothing. A bridge torn down by `UPDATE_PARAMS` for another model or `tts_voice` in the same app is made again with the same value (`keep_span`); every other teardown ends the conversation.
4. In an app that takes own instructions, audio alone opens no bridge.
5. Each user message of the conversation holds the value. At the Stop, user messages with different values are not folded into one.
6. What the page is told of the conversation (`sts_session`) carries its name. The page acts on a notice of the conversation running or of one it stopped and has no answer for yet, and on one without a name.

A chat that hides words has no Live conversation, so no word is replaced here.

## The app's prompt

In an app that takes own instructions the system prompt is the app's. The page's `initial_prompt` is not taken from a message or from `UPDATE_PARAMS` (`settings_of`), and `SYSTEM_PROMPT` puts the app's prompt whatever the page sent. A chat taken from the history or a file keeps the prompt it was saved with, and the page shows that one (`show_prompt_of!`).

## The page

The field's text goes with every message and with the start of a chat (`intoParams`). The page takes the chat's value only from the parameters the server sends (`fromServer`). `sentWith` marks the value as the chat's once a message has gone; `notAccepted` takes that back when the server refuses the message. A Live conversation's Start carries the text as it is at the press, and `sentWith` runs when the server says `accepted`. The Anonymize panel shows and searches a value no message has gone with yet.

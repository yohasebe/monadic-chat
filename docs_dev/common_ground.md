# Common Ground

What the user and the AI agreed on for a chat: its purpose and the user's standing wishes. The code names it `common_ground`.

## Where the rules are

- `lib/monadic/common_ground.rb` (`Monadic::CommonGround`): the form of a change, where a passage is in the user's message (`locate`), what is kept, saved and restored.
- `lib/monadic/common_ground/fold.rb` (`Fold`): what holds, computed from the messages.
- `lib/monadic/common_ground/reply.rb` (`Reply`): what a reply asks to change, settled when the reply is kept.
- `lib/monadic/common_ground/prompt.rb` (`Prompt`): what a provider is given.
- `lib/monadic/common_ground/view.rb` (`View`): what the page shows, and its buttons.
- `lib/monadic/shared_tools/common_ground.rb`: the tool `update_common_ground`.
- `lib/monadic/utils/websocket/common_ground_handler.rb`: the messages between the page and the server.
- `public/js/monadic/common-ground.js`: the lines under the replies and the list in the information pane.

## Which apps keep it

An app keeps it when its definition has `features do common_ground true end`. `based_on` does not pass the setting on. The tool is added to such an app.

## Where it is kept

A message holds the changes made with it in `ground_changes`. Nothing else is stored: what holds is `Fold.new(messages)`, so deleting messages gives the state the remaining ones make. A change points to the user's words by the message's `mid`, the version of its text (`text_rev`), a start and a length. Only a proposal in the AI's words, and nothing else, holds a text.

| Status of an item | Meaning |
| --- | --- |
| `active` | Given to the AI |
| `edited` | The message its words are from was edited |
| `file` | Read from a file, and not yet confirmed |

## How a reply changes it

1. `common_ground_begins` fixes the list the model is given for the whole reply (`TurnSettings#common_ground`) and begins a `Reply`. The user's message is found by its `request_id`; its `mid` changes when the provider's helper records it.
2. The tool leaves candidates (`Reply.take`). Its result holds neither the user's words nor whether they were kept.
3. When the reply is kept, `Reply.seal` turns the candidates into changes. They become proposals when the passage is doubtful (`locate`), when the message came with something else to read, or when the reply read a text that is not the user's. Every tool that is not in `Reply::OWN_WORDS` counts as such a text: put a tool there only if its results hold nothing but the server's own words and the state notes, which each request holds anyway.
4. A reply that was stopped or failed changes nothing.

## The page

The server sends the whole list (`common_ground`) whenever it may have changed. Each button carries the `version` of the list it was drawn from, and the server refuses it when the list is another one.

## Trying a model

`spec/evaluation/common_ground/` has cases in two sets (`tuning.json` for working on the wording, `held_out.json` for the last check) and `run.rb`, which asks a model of Chat each case once and says what the model chose, what the server refused, and whether the user is asked. A case with something only a person can tell is given as `to_check`, not as right. Each case is a paid reply. `spec/unit/common_ground/cases_spec.rb` checks the cases without a model. Results are not committed.

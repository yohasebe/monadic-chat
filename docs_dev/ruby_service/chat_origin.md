# The App a Chat Goes On In

`Monadic::ChatOrigin` (`lib/monadic/chat_origin.rb`) decides which app a chat put back in a session goes on in. The page shows what the server decided.

## When it is decided

`ChatOrigin.settle!(session, from:)` runs on a chat before it is put in a session, saved or shown: `put_history_chat` (`:history`) and `handle_ws_import_apply` (`:file`) settle it before they touch the tab's chat, and a new connection settles what the tab saved (`:tab`). It reads the names as they were kept.

- Every app the chat names (its settings, its messages, `origin`) is of one provider, or the chat is only shown.
- The chat's app is there, and of that provider: the chat stays in it.
- It is not there: the chat goes on in the Chat of the provider that comes with Monadic Chat, with that app's prompt. A model that app does not offer is replaced by its default. An app that was removed (`AppNames::REMOVED`) is one that is not there; one merged into another (`AppNames.merged`) is that other app.
- It is not there, and no provider is known or the provider has no Chat here: the chat is only shown.
- The settings of the chat name another app than the last one in `origin`: the chat is only shown.

The provider is the one kept with the chat (`provider`), or that of the app there is, of the chat's `group` or of the app's name. A name that is not a provider's tells nothing (`ProviderConfig.key_for`), a model never tells it, and a group that tells another provider than the app has leaves the chat only shown. A removed app is of the provider it is known to have been of; where a custom app of another provider has its name now, it tells nothing.

The session is changed whole or not at all. When settling raises, the chat is as it was put in, is only shown, is not saved, and is settled again by the next connection.

## What is kept

- `session[:origin]`: the app, group and provider the chat was with, and the apps it went on in since (`continued`). It goes into the history and into files, and is never given to or taken from the page. `inferred` marks a chat that was kept without its provider.
- Messages keep the app name they were written under. `continued_in` marks all others than those of the app the chat goes on in; it is made again at every settling and is not saved.
- The app state and the unlocked tools of the former app stay under its name.
- A chat opened from the history in place of its app, or only shown, is not written back until what was said or hidden in it changes (`opened!`, `as_opened?`). A change of settings, or one that is refused, does not save it.

## A chat that is only shown

`session[:_chat_goes_on]` is the verdict. It is not saved, and a chat with messages and no verdict counts as only shown. `refused_while_shown?` (`websocket/shown_chat_handler.rb`) refuses every message of the page that `TAKEN_WHILE_SHOWN` does not name in full, before it is dispatched: a new kind of message is refused until it is added there. The page is told with `shown_only` in `parameters`, shows all messages, and asks before it begins a new chat (`window.sessionAppGone`).

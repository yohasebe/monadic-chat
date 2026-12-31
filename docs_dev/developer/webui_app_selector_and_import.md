# Web UI App Selector and Import Notes, SSOT Policy (Developer Reference)

## App Selector (Web UI) Specification

- Custom menu (overlay): A custom dropdown (`#custom-apps-dropdown`) and overlay (`#app-select-overlay`) are displayed on top of the `#apps` select element.
  - The `#apps` value is treated as the source of truth, and the custom menu follows it (highlighting, group expansion, etc.).
  - Icon display is handled by `updateAppSelectIcon(appValue)`. It tries `apps[appValue].icon` → failsafe retrieval from custom menu → fallback to generic icon.
- Initial state: Candidates are built after receiving APPS_LIST via WebSocket.
  - Default auto-selection: (1) `window.lastApp` if it is enabled, (2) `ChatOpenAI`, (3) any enabled `*Chat*` app, (4) the first enabled app. Steps 2-4 are skipped while an import is in progress or when a valid selection exists.

- Choosing another app while there is a chat opens `#appChangeConfirmation`. Until the session's messages are there (`window.messagesAwaited`), and from the request for another chat to its messages (`window.chatAwaited`), the app stays as it is. While another chat is awaited no setting is told to the server either; a request that may have ended halfway is followed by `LOAD` (`endAwaitedChat`).

## Import Processing Notes (UI Interaction)

- A chat taken in (`from_import`: a file, the history) shows its app with the settings it was made with (`takeInSettings` in `ws-app-data-handlers.js`). The prompts are the app's present ones, except in an app with `allow_own_instructions`.
- Where its app is not there, or is of another provider than the chat's `group` (`hasAppOf`), another of its provider takes its place (`appInPlaceOf` in `utilities.js`). With none, the chat is only shown (`window.sessionAppGone`): going on in the app shown asks first and begins a new chat, so that no chat reaches another provider. The provider is the chat's `group`, or else the one its app's name ends with (the history keeps no `group`); its model tells it only where there is neither. While a chat is being opened or fetched again, Start, Send, AI User and a live start do nothing (`asksForGoneApp`).
- While a chat is taken in, `window.isProcessingImport` keeps Auto Speech and Start from assistant off; `handlePastMessages` clears it.
- Common pitfalls:
  - If provider/group is carried over in params, incorrect labels/menus may be displayed on next app switch. In normal flow, `apps[appValue].group` is the source of truth and params.group is synced to it; the apps definition itself is never overwritten (only handled limitedly during import if necessary).

## SSOT Policy in Helper Files

- SSOT (model_spec.js) is the primary source of truth. Feature detection should reference the spec whenever possible, falling back to legacy logic only when undefined.
  - Representative examples: `tool_capability`, `supports_streaming`, `vision_capability`, `supports_pdf`, `supports_web_search`, `reasoning_effort`, `supports_thinking`, `beta_flags`, etc.
- Recommended fallback strategy:
  1) If defined in spec, use it
  2) Provider defaults (safe default values)
  3) If still unknown, fail safe (disable)
- Logging: when EXTRA_LOGGING is enabled, log the applied capabilities, disabled parameters, selected endpoint, and source (spec/default/fallback).

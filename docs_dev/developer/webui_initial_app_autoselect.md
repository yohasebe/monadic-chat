Title: Web UI start: the app shown and its settings

Overview
- On each connection and `LOAD` the server sends the app list (`apps`), the session's settings (`parameters`, possibly empty) and its messages (`past_messages`), in this order. The page sets itself up once, when it has both the list and the settings.

How it works
- `handleAppsMessage` builds the list and picks a candidate (`window.appAwaitingSettings`). Nothing is set up, kept or sent yet.
- `handleParametersMessage` calls `setUpShownApp(settings)`:
  - the session has an app: `proceedWithAppChange(app, { settings })` shows it with the session's settings laid over the app's definition (`KEPT_SETTINGS`), also over an app the page shows already (a reconnection), unless the form holds them (`showsSettings`). The server is not told again, not even of the model taken for one no longer offered: it goes with the next change or message;
  - no app: the page shows the candidate as it is defined, or keeps the app it shows already, and tells the server;
  - an app no longer in the list: the candidate is shown, and the server is told nothing until the user chooses an app (`window.sessionAppGone`). Starting or sending asks first, as a change of app does (`asksForGoneApp`).
- Settings that arrive while the page is still preparing itself wait in `window.settingsAwaitingPage`.
- `broadcastParamsUpdate` sends nothing until the settings of the present connection are taken (`window.settingsInSync`). An `UPDATE_PARAMS` with an app other than the session's begins a new chat on the server, so a candidate must never be sent.
- The app a reload comes back to is saved by `proceedWithAppChange`, after a change of app is confirmed.
- Imports and chats from the history (`from_import`) take their own path; see `webui_app_selector_and_import.md`.

Where to look
- `docker/services/ruby/public/js/monadic/ws-app-data-handlers.js`
- App change: `docker/services/ruby/public/js/monadic.js`
- Params loading: `docker/services/ruby/public/js/monadic/utilities.js`
- Test: `test/frontend/reload-browser.test.js` runs the whole page against a stand-in server.

Debugging hints
- Open DevTools console and look for `[TL]` entries: `apps_received`, `proceedWithAppChange_enter`, `loadParams_called_from_proceed`.

# Status Bar

`public/js/monadic/status-bar.js` draws `#status-bar`, the line at the foot of the page. It alone decides what the line shows.

## Saying Something

Call `setAlert(html, kind)` (`alert-manager.js`). The kind says what the message is, not its color:

| Kind | Meaning | Kept |
|---|---|---|
| `progress` | Work under way | Until the next progress or result |
| `success`, `info`, `secondary` | A result | Until the next progress or result |
| `warning`, `danger` | A notice the user has to see | Until closed, or `StatusBar.clear()` |
| `offline`, `stopped` | The page cannot talk to the server: it connects again by itself, or not | Until `StatusBar.online()` |
| `error` | A failure: a card in the conversation, and a short line in the bar | As a result |

`websocket.js` calls `StatusBar.online()` when a connection opens.

## What Shows

The first of these that applies:

1. the connection message; it is also written to each `.connection-band` (above the message box, and beside Start Session)
2. the work under way: the text of `#monadic-spinner` while it is shown, else the last `progress` while `#cancel_query` is shown
3. the newest notice
4. the last result

The handlers show and hide `#monadic-spinner` and `#cancel_query`; the bar observes both. Notices that are not shown are counted on `#status-notices`. The time runs while `#cancel_query` is shown.

Do not write to `#status-message` directly.

## The Desktop App's Buttons

`#app-tools`, at the end of the bar, holds the page's zoom and the console button. `app-tools.js` shows them, and `#reset-all`, only where the desktop app's bridge (`window.electronAPI`) is present.

## Height

`--status-bar-height` and `--page-height` (`tokens.css`) give the bar's height and the height between the two bars. Use `--page-height` for a column's height instead of subtracting from `100vh`.

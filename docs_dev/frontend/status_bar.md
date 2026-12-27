# Status Bar

`public/js/monadic/status-bar.js` draws `#status-bar`, the line at the foot of the page. It alone decides what the line shows.

## Saying Something

Call `setAlert(html, kind)` (`alert-manager.js`). The kind says what the message is, not its color:

| Kind | Meaning | Kept |
|---|---|---|
| `progress` | Work under way | Until the next progress or result |
| `success`, `info`, `secondary` | A result | Until the next progress or result |
| `warning`, `danger` | A notice the user has to see | Until closed, or `StatusBar.clear()` |
| `offline`, `stopped` | The page cannot talk to the server: it connects again by itself, or not. Shown in the panel above the bar | Until `StatusBar.online()` |
| `error` | A failure, shown as text in the panel above the bar | Until closed, `StatusBar.clearErrors()` or `StatusBar.clear()` |

`websocket.js` calls `StatusBar.online()` when a connection opens.

## What Shows

The first of these that applies:

1. that the page is connecting again, or is not connected
2. the work under way: the text of `#monadic-spinner` while it is shown, else the last `progress` while `#cancel_query` is shown
3. the newest notice
4. the last result

The handlers show and hide `#monadic-spinner` and `#cancel_query`; the bar observes both. Notices that are not shown are counted on `#status-notices`. The time runs while `#cancel_query` is shown.

Do not write to `#status-message` directly.

## The Panel Above the Bar

`#status-alarm` holds the connection message and the errors, newest first. They are shown nowhere else in the page. `StatusBar.fail(text, mid)` adds an error as plain text; `mid` is the message that failed by it, and `StatusBar.addToError(mid, text)` adds a line to that error while it is shown.

The bar writes the panel's height to `--status-alarm-height`, so the columns above end where the panel begins.

## The Desktop App's Buttons

`#app-tools`, at the end of the bar, holds the page's zoom and the console button. `app-tools.js` shows them, and `#reset-all`, only where the desktop app's bridge (`window.electronAPI`) is present.

## Height

`--status-bar-height`, `--page-foot` and `--page-height` (`tokens.css`) give the bar's height, the height of the bar with the panel above it, and the height left for the columns. Use `--page-height` for a column's height instead of subtracting from `100vh`.

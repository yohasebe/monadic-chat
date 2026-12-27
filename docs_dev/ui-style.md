# Web UI style rules

The values live in `docker/services/ruby/public/css/tokens.css`; the parts that use them in `monadic.css`, `buttons.css` and the other sheets next to it. Tests check the rules, so a new part follows them or fails.

## Roundings

| Token | Value | For |
|---|---|---|
| `--radius-mark` | 3px | A mark inside text or on a picture: inline code, a swatch, a handle, a checkbox |
| `--radius-control` | 6px | A control: button (`--btn-radius`), field, select, tab, chip, row button |
| `--radius-container` | 8px | A container: panel, card, list, dialog, the frame of an image, a whiteboard or a text |
| — | 999px or 50% | A pill (a tag, a switch) |

Bootstrap's roundings (`--bs-border-radius`, `-sm`, `-lg`) point at the same tokens, so `.rounded`, cards and small fields follow them. `test/frontend/radius-tokens.test.js` fails on any other rounding in the sheets (the print sheet keeps its own).

## Marks of what is chosen

What is chosen or shown now (a list row, the history's open chat) is on the accent's soft ground (`--pal-accent-soft`) with its tag; no band down its left edge. A quote keeps its left line: that is a quote, not a choice.

A choice of one among a few (layout, theme) is a group of tool buttons on one panel (`btn-panel`), the chosen one pressed (`aria-pressed`). A switch, checkbox or radio that is on is in the accent's fill (`--pal-accent-fill`) in both themes; one that is off shows its edge and its knob.

## Text and controls

- No text smaller than the body's; what does not fit goes in a tooltip or a popup.
- Buttons follow `buttons.css` (meaning by color, two heights); controls side by side are one height. A group (`btn-panel`) is as tall as a small button (`--group-h`), and its buttons fit inside it.
- A select is as wide as its longest choice; the field beside it gives up the room.
- Headings use `--text-secondary` in both themes, never a fixed grey.
- A code block is one box on the code ground (`--bg-code`); highlight.js colors it with the GitHub palette, GitHub Dark's in the dark theme (`syntax-themes.css`). Table cells read from the left.
- Nothing floats over the conversation in a wide column: the buttons to its top and end are in the column's bar (`column-jump.js`); in a column too narrow for them they float under the bar's right end.

## Items on the work screen

The desk shows Now and Latest (what the AI sees), each item open with a chevron that folds it to its head. Items are parted by a line with the same space above and below it (`--spacing-lg`). A text and a drawn document (Markdown, a table, a notebook) are as tall as what they hold and scroll with their place, never in a box of their own; a drawing narrower than its box is in the middle of it. An image, a drawing or a video sits in a frame as large as it (at most its own size and 70% of the window's height) whose bottom right corner is dragged; once dragged, it takes the frame's width, kept while the item is shown. A bar over an item (image, PDF, text, whiteboard tools) is of the panel's color, so only its rounded groups show.

## Tabs of the side column

Every tab (work screen, files, history, library) has the same head and list:

- At most two rows over the list. The first holds what the tab puts or takes in (grey outline buttons, an icon and a short name) on the left, and moving along the list (up, down) at its right end. The second finds and narrows: the search field takes the room, selects and icon buttons beside it are one height, and refresh is at its right end. A tab with nothing to put in has the second row only.
- The list sits in the panel itself, rows parted by a line; no box inside the panel.
- The panel's head says how many with `webUIi18n.count` (`ui.counts`: `items`, `itemsOf`, `atLeast`, `range`), so every list words it alike; a list with pages says its range under it, beside Previous and Next.

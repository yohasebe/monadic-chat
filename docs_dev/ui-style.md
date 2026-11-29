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
- Buttons follow `buttons.css` (meaning by color, two heights); controls side by side are one height.
- A select is as wide as its longest choice; the field beside it gives up the room.

## Items on the work screen

Items are parted by a line with the same space above and below it (`--spacing-lg`). A bar over an item (image, PDF, text, whiteboard tools) is of the panel's color, so only its rounded groups show.

# Mermaid Grapher

Mermaid Grapher has OpenAI, Claude, Gemini and Grok variants. Each is Chat of the same provider (`based_on`) with the `mermaid` group always visible and the instructions of `MermaidGrapher::PROMPT` (`apps/mermaid_grapher/mermaid_grapher_constants.rb`) added.

## Tool

`preview_mermaid(code:, filename:)` (`lib/monadic/shared_tools/mermaid.rb`) checks the code, draws it in a browser session of its own, returns a screenshot to the model, keeps the code as a `.mmd` file in the chat's folder and shows it on the work screen.

## Preview

`preview_mermaid`:

1. Normalizes the code and runs the static validation (the preview itself tests rendering).
2. Writes `mermaid_live_<time>_<hex>.html` to the shared folder.
3. Opens a session of its own through `ScratchBrowser` (`lib/monadic/shared_tools/scratch_browser.rb`), which takes a slot from `BrowserOwner` and closes the session when the preview returns.
4. Waits 3 seconds, then `--action check_render_error`: Mermaid's error graphic makes the tool fail with "Diagram render error".
5. `--action full_screenshot` saves `model_view_<time>_<hex>.png` (`ToolImageUtils::FOR_MODEL_PREFIX`), or several tiles for a tall diagram.
6. Returns the file names under `_image`, so the model sees the screenshot; an image of that name is removed once the vendor helper has read it, and the browser's own `browser_*.png` files when the session closes. No `gallery_html` is sent; the chat shows the diagram as SVG from the client-side `MarkdownRenderer`.

Afterwards the preview removes its own page, and pages and `model_view_*.png` files older than 600 seconds (`PREVIEW_IMAGE_MAX_AGE`) that earlier runs left.

## Normalization

`sanitize_mermaid_code` (Ruby):

- decode HTML entities; `\r\n` and U+2028/U+2029 become newlines; `\"` and literal `\n` are unescaped;
- Western dashes and minus signs (U+2010–2015, U+2212, U+FF0D) become `-`; curly and full-width quotes become `'` or `"`; `／` becomes `/`;
- inside `[…]`, blank lines are collapsed and line breaks become `<br/>`;
- trailing spaces and empty lines are removed.

`sanitizeMermaidSource` (`ws-content-renderer.js`) applies the newline, entity, dash and quote rules to the diagram shown in the chat.

Both leave the Japanese long-vowel mark (U+30FC) and corner brackets (「」) as they are; specs on both sides check this.

In the preview HTML only `&`, `<` and `>` are escaped (`escape_mermaid_code_for_html`).

## Labels

The system prompts tell the model to write node IDs and class names in English and labels in the user's language.

# Expressive Speech — Instruction Mode

In instruction mode the model writes a short voice directive (voice, tone, pacing, …) next to its reply. The directive is sent to the TTS engine and never shown. It is used for the `openai-instruction` family (provider value `openai-tts-4o`) and, together with inline markers, for the `gemini` family. Families and the marker mode: [`expressive_speech.md`](expressive_speech.md).

## Which Providers

| Check (`TtsMarkerVocabulary`) | True for |
|---|---|
| `instruction_mode?(provider)` | `openai-instruction` |
| `instruction_capable?(provider)` | `openai-instruction`, `gemini` |

In `model_spec.js`, TTS models carry `tts_family` (`ModelSpec.tts_family(model)`); which addendum and encoding apply is decided from the provider value by `TtsMarkerVocabulary`.

## What the Model Is Asked For

The `:expressive_speech` rule (priority 30) adds the addendum when Auto Speech is on, the app has not set `expressive_speech false`, and the session's `json` parameter is not set (a reply that is JSON as a whole has no place for the directive). The directive is a set of 3 to 6 lines taken from `INSTRUCTION_ATTRIBUTE_TEMPLATE` (Voice, Tone, Pacing, Emotion, Pronunciation, Pauses; the Gemini addendum also allows free-form lines), stays under 600 characters, and follows `INSTRUCTION_INTENSITY_GUIDANCE` (neutral wording for neutral content, vivid physical wording for strong emotion). The reply itself must be plain prose.

| Family | Addendum | Encoding |
|---|---|---|
| `openai-instruction` | `instruction_addendum` | `<<TTS:directive>>` at the start, then the reply |
| `gemini` | `hybrid_addendum_for` | optional `<<TTS:directive>>` at the start, plus inline markers |

`:plain_voice_enforcement` is not added for `openai-instruction`.

## Extraction

`Monadic::Utils::TtsInstructionExtractor` (`lib/monadic/utils/tts_instruction_extractor.rb`) never raises; when it finds nothing it returns the text unchanged with nil.

- `extract(text)` → `[reply, directive_or_nil]` (`SENTINEL_RE = /\A\s*<<TTS:(.*?)>>\s*/m`).
- `strip_from_history(text)` removes the leading block and one that begins a later paragraph (a model can write another after a tool).
- `possibly_sentinel_start?` / `try_consume_sentinel` support streaming.

In `streaming_handler.rb`:

- **Streaming**: with Auto Speech on and an instruction-capable provider, fragments are held back while the text could still be the start of `<<TTS:`. A complete block is dropped and the rest is forwarded; anything else is forwarded at once. The same is done for what follows a tool.
- **TTS**: `ReplySpeech` (`websocket/reply_speech.rb`) gives each part of the text once, without its directive, and the directive is passed to `start_tts_playback(..., instructions:)`. Without a directive, the reply is spoken without one.
  - Before a tool of `MonadicSharedTools::SayFirst` runs, what was written so far is spoken. With OpenAI, Claude and Grok this is as soon as the sentence of the call has come, while the rest of its arguments are still being written (`ToolRun#say_while_coming`). The call carries a sentence for the user (`say`), which `ToolRun` takes off the arguments and gives to the stream (`tool_says`); it is shown and kept as part of the reply unless the model wrote something itself since the tool before. Live sessions are not asked for it. Its frames carry `reply_continues`: the page keeps the spinner of the reply, and its errors are not sent.
  - After the reply completes, the rest is spoken, once the speech before it was sent. Cancel stops both, and stopping the first keeps the rest from starting.
  - `AUTO_TTS_MAX_BYTES` counts the whole reply. A text before a tool that does not fit is left for the end.

`html_handler.rb` runs `strip_from_history` before the assistant message is stored, so the next request does not carry the directive.

## TTS Request

`tts_api_request(..., instructions:)` (`lib/monadic/utils/tts_utils.rb`):

- **OpenAI** (`openai-tts-4o`, `openai-tts`, `openai-tts-hd`): `instructions` is added to the `/audio/speech` body when present.
- **Gemini**: the directive goes into the text, according to the model's `tts_style_directive` in `model_spec.js`:

| `tts_style_directive` | Prefix |
|---|---|
| not set | `"Say with this voice and style:\n<directive>\n\n"` |
| `bracket_cue` | `[<directive on one line>] ` |
| `omit` | none: the model is still asked for a directive (the addendum is chosen by the `gemini` family), and it is not sent |

  A model whose entry sets `tts_pace_prefix: true` also gets a spoken-pace instruction (such as `Speak quickly. `) before the text when the speed is not 1.0; the other Gemini models get none.

## Display

`DISPLAY_SANITIZE["openai-instruction"]` and `["gemini"]` (Ruby and JS) remove a leading `<<TTS:...>>` block; `sanitize_for_display` removes it for every other family as well.

## UI

- The Expressive Speech badge uses the tooltip `ui.expressiveSpeechInstructionsTooltip` for `openai-instruction`.
- `applyOpenAIVoiceGating` (`public/js/monadic.js`) shows the voices marked `data-tts-4o-only` only for `openai-tts-4o`; a hidden selected voice falls back to `alloy`. On switching to `openai-tts-4o`, the saved 4o voice (cookie `tts-voice-openai-4o`) or the `tts_default_voice` of `providerDefaults.openai.tts[0]` is selected.

## Tests

- `spec/unit/utils/tts_instruction_extractor_spec.rb`
- `spec/unit/utils/tts_marker_vocabulary_spec.rb`
- `spec/unit/utils/system_prompt_injector_spec.rb`
- `spec/unit/utils/tts_text_processors_spec.rb`, `spec/unit/utils/tts_registry_sync_spec.rb`
- `test/frontend/tts-tag-sanitizer.test.js`

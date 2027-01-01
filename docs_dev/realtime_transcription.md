# Realtime Streaming Transcription

Speech input can stream audio to OpenAI's Realtime transcription endpoint or Google's Live API and show the transcript while the user speaks. The public description is in `docs/basic-usage/message-input.md`. Other STT models use the batch path (`stt_api_request`).

## When the Streaming Path Is Used

`SttGate.isRealtimeSttEnabled()` (`public/js/monadic/stt-gate.js`) decides when Speech Input starts:

1. The selected STT model must be an OpenAI model (its `stt_provider` in `model_spec.js` is `openai` or absent) or declare `stt_provider: "gemini"`. A model without an entry is non-OpenAI when its name starts with one of `NON_OPENAI_STT_PREFIXES`, which match the Ruby fallback `ModelSpec.stt_provider_from_name`.
2. The model has `supports_realtime_streaming: true`, or `localStorage.stt_realtime` is `'1'` (development override, OpenAI models only).
3. If anything is missing (no `#stt-model`, no `window.modelSpec`, `localStorage` throws), the batch path is used.

The STT selector marks the streaming model with ⚡ (`views/index.erb`). When the selected chat model has `supports_speech_to_speech`, the same audio stream is used for the speech-to-speech session regardless of the STT model (`SttGate.isStsModelSelected()`).

If `startAudioStream()` fails, the client shows "Realtime STT unavailable; falling back to standard mode" and records with the batch path.

## Client

- `audio-pcm-encoder-worklet.js`: an `AudioWorkletProcessor` that resamples the microphone to mono at `SttGate.streamingInputRate()` (the model's `stt_input_rate`, otherwise 24 kHz), converts to Int16 little-endian and posts 100 ms chunks. It is loaded from its own URL (`/js/monadic/audio-pcm-encoder-worklet.js`), not from the bundle.
- `recording.js`, `startAudioStream()`: connects microphone → worklet → a muted gain node, and sends each chunk as

  ```json
  {"message": "AUDIO_CHUNK", "content": "<base64 PCM16>", "stt_model": "<model>", "lang_code": "<code or auto>", "chat_model": "<model>"}
  ```

  The STT model is the selected one, otherwise `providerDefaults.openai.audio_transcription[0]`. The silence detector only drives the waveform; silence does not stop the stream.
- **Stop** (or Enter while streaming, through a capture-phase `keydown` listener) sends `AUDIO_COMMIT` and tears down the audio graph.
- `ws-session-handler.js`:
  - `handleSTTPartial` writes into `#message-partial-overlay`: an invisible `.stt-mirror` span with the textarea's current text, then a `.stt-partial` span with the partial transcript. The textarea itself is not changed, so the user can type while speaking.
  - `handleSTT`: when the overlay is active, the final transcript is appended to the textarea (except in a speech-to-speech session) and the overlay is cleared; the rest (buttons, spinner, easy submit) is done by `handleSTTMessage` with `_alreadyAppended`. Without an active overlay, the transcript is appended as in the batch path.
  - `clearSTTPartialOverlay` is exported on `window.WsSessionHandler`.

## Server

`websocket.rb` routes `AUDIO_CHUNK`, `AUDIO_COMMIT` and `AUDIO_ABORT` through `route_audio_event`: to the speech-to-speech bridge when the chat model (from `chat_model`, checked against `model_spec.js`) supports speech-to-speech, otherwise to `lib/monadic/utils/websocket/audio_stream_handler.rb`.

### Recording

The first `AUDIO_CHUNK` puts a `Monadic::Utils::RealtimeSttRecording` (`lib/monadic/utils/realtime_stt_recording.rb`) in `session[:_realtime_stt]`; the handler only passes chunks and commands to it and its results to the tab (`send_or_broadcast`, `send_error`). A retired model in `stt_model` is replaced by its successor (`ModelSpec.resolve_deprecated_model`); an empty value uses `REALTIME_STT_DEFAULT_MODEL`.

One `Async` task handles everything of a recording from one inbox, in order: audio, stop, the provider's messages, the end of a connection, and time limits. A second task holds the connection and only reads. It takes a slot from a per-process semaphore whose size is `REALTIME_STT_MAX_CONCURRENT` from the config (default 8, read when the semaphore is first created), and opens the WebSocket over HTTP/1.1 (`alpn_protocols: ["http/1.1"]`).

`lib/monadic/utils/realtime_stt_wire.rb` holds what differs by provider: the address, the headers, the frames, and the translation of messages into events. OpenAI's setup omits `turn_detection` for models whose name starts with `gpt-realtime-whisper`, which reject the key, and sends `null` for the others. Gemini takes the recording as one activity (`automaticActivityDetection` disabled, `activityStart` before the first chunk, `activityEnd` at the stop).

| Event | OpenAI | Gemini | Action |
|---|---|---|---|
| `:ready` | `session.updated` | `setupComplete` | send the audio held until now |
| `:partial` | `…input_audio_transcription.delta` | `interimInputTranscription`, `inputTranscription` | send `{"type": "stt_partial", "content": <transcript so far>}` |
| `:final` | `…input_audio_transcription.completed` | — | send `{"type": "stt", "content": <transcript>, "logprob": null}` |
| `:turn_end` | — | `turnComplete`, `generationComplete` | give the result once no text came for `SETTLE`, or after `SETTLE_LIMIT` while there is none or a guess has no finished text |
| `:error` | `error` | `error` | the recording fails with `Realtime STT: <message>` |

- **Stop** (`AUDIO_COMMIT`): the audio still held is sent, then the end of the audio; the answer is awaited for `ANSWER_LIMIT`. Without any audio the client gets `No audio captured`.
- **Give up** (`AUDIO_ABORT`): the connection, or the wait for a slot, ends at once and nothing is sent to the client.
- **Silence**: Gemini answers silence with nothing, not even the end of the turn. When all the audio of a connection was quieter than `QUIET`, it ends with an empty transcript `SILENCE_LIMIT` after the end of the audio. Louder audio is given the whole `ANSWER_LIMIT`, and a result without its text is `incomplete`.
- **Several connections**: after `SESSION_SECONDS` of a provider that limits a session (Gemini), or when a connection that heard something is closed midway, the text is kept and the recording goes on in another connection. One result is given, at the stop. `"incomplete": true` marks a result that may lack some of the speech; the page says so and does not submit it by itself.
- **Failure**: a connection that heard nothing is not followed by another, nor one that reports an error. The rest of the recording is dropped. The result, at the stop, is the text heard until then, marked `incomplete`; without any, the reason is told at once and again at the stop.
- **Recording id**: each chunk carries the `recording_id` of its recording, so that a late chunk of one is not taken for the start of the next.
- **Limits**: `READY_LIMIT` for the slot and the setup, `WRITE_LIMIT` for one frame, `IDLE_LIMIT` without audio before the stop (the page is gone).

Only models that stream emit partial transcripts; others return a single `.completed` after the commit, so no partial transcript is shown.

## Capability Flag

`supports_realtime_streaming: true` in `model_spec.js` makes an STT model eligible. It is read by the JS gate and by `Monadic::Utils::ModelSpec.supports_realtime_streaming?`. `listModels` (`utilities.js`) keeps such models out of chat model lists.

`stt_file_model` names the model that takes a recording or a file when a streaming model is selected (`ModelSpec.stt_file_model`). `stt_interactions: true` marks a Google model that answers over the Interactions API (`lib/monadic/utils/gemini_transcription.rb`, which also holds the language codes).

`stt_language_list: true` marks a model that takes the expected languages as a list (`languages`) in place of the single `language`. Every OpenAI transcription request (file, realtime, Live, timed transcript) asks `ModelSpec.stt_language_param` for the field.

With `EXTRA_LOGGING`, each recognition leaves a `[STT]` line: the route, the provider, the requested and the used model, the language, and whether text came back. The text is not logged.

## Tests

- `test/frontend/ws-session-handler.test.js`: overlay handling in `handleSTTPartial`, `handleSTT`, `clearSTTPartialOverlay`
- `test/frontend/recording-stt-gate.test.js`: the gate, including which providers' models never stream
- `test/frontend/stt-gate-prefix-parity.test.js`: `NON_OPENAI_STT_PREFIXES` matches the Ruby prefixes
- `spec/unit/utils/websocket/audio_stream_handler_spec.rb`: `session.update` payload and the cap on connections
- `spec/unit/utils/websocket/realtime_stt_recording_spec.rb`: a recording against a stand-in provider
- `spec/unit/dsl/websocket_alpn_consistency_spec.rb`: every `Async::HTTP::Endpoint.parse` on a `wss://` URL sets HTTP/1.1 ALPN

# System Prompt Injection

`Monadic::Utils::SystemPromptInjector` (`lib/monadic/utils/system_prompt_injector.rb`) adds text to the system prompt and to user messages according to session settings.

## Contexts

| Context | Rules | Applied to | Separator |
|---|---|---|---|
| `:system` | `SYSTEM_INJECTION_RULES` | The system prompt | `"\n\n---\n\n"` (`DEFAULT_SEPARATOR`) |
| `:user` | `USER_INJECTION_RULES` | The user message | `"\n\n"` (`USER_MESSAGE_SEPARATOR`) |

Every chat provider helper calls `augment` for the system message. The OpenAI, Gemini, Cohere and Ollama helpers also call `augment_user_message`. The DeepSeek helper appends its JSON format prompt after the augmented system message, and the app's `prompt_suffix` to the last message.

## System Rules

Rules run in descending priority.

| Priority | Rule | Condition | Adds |
|---|---|---|---|
| 100 | `language_preference` | `session[:runtime_settings][:language]` is set | `LanguageConfig.system_prompt_for_language(lang)`; for `auto`, an instruction to answer in the language of the user |
| 90 | `autonomy` | `autonomy` parameter is `high` or `low` | `AUTONOMY_HIGH_PROMPT` / `AUTONOMY_LOW_PROMPT` |
| 80 | `websearch` | `options[:websearch_enabled]` (the request carries a search tool) and a non-empty `options[:websearch_prompt]` | The web search prompt |
| 70 | `library_rag` | `Library::InChats.on?` and the app has `library_search` | `LIBRARY_PROMPT`: when to consult the Library, `library_list`, the `mc:read` links |
| 65 | `vocabulary_variables` | The app declares `${TOKEN}` variables in a `vocabulary` block | The list of variables to use verbatim |
| 60 | `stt_diarization_warning` | The `stt_model` parameter contains `diarize` | `DIARIZATION_STT_PROMPT` (do not take a speaker's role) |
| 50 | `math` | Always | `MATH_PROMPT` (how formulas are written: `\( \)` in a line, `\[ \]` or `$$ $$` on their own) |
| 40 | `system_prompt_suffix` | Non-empty `options[:system_prompt_suffix]` | The suffix |
| 30 | `expressive_speech` | Auto Speech on, the app has not set `expressive_speech false`, the session's `json` parameter is not set, and the TTS provider is tag-aware or instruction-mode (`TtsMarkerVocabulary`) | `TtsMarkerVocabulary.prompt_addendum_for(provider)` |
| 29 | `plain_voice_enforcement` | Auto Speech on, no opt-out, and a TTS provider that is neither tag-aware nor instruction-mode | An instruction to write plain prose without speech markers |
| 30 | `work_screen` | The message is answered with a behavior (`Monadic::Behaviors.chosen`, `lib/monadic/behaviors.rb`): the one the app always works by (its `behavior` feature, whatever the message names), or the one the message names of those the app offers (its `behaviors` feature), in a chat with a work screen | How the chat keeps its work as a document on the work screen (`write_section`, `WORK_SCREEN_PROMPTS` by behavior): a draft revised, a text that grows part by part, or a goal with its progress. The same value closes `write_section` while no behavior calls it (`Behaviors.closed_tool_names`) |
| 20 | `capability_notes` | `CapabilityNotes.enabled_for?` the app | What the app's tools can do now (`CapabilityNotes.for_session`) |
| 15 | `chat_outputs` | A message of the chat has `workbench_made` | The files the chat's replies made and are still there, with their turns, the newest `CHAT_OUTPUTS_LISTED` (`Monadic::Workbench::Outputs.in_chat`); last, as it changes when a turn makes or loses a file |
| 14 | `state_notes` | An app's state notes page is there (`Monadic::TurnState::Notes.existing`: one for each part of the app that declares one) | Each page's path, and that it is read and not written: the state is changed with the app's tools |
| 13 | `app_state` | The app says what the model is given of its state (`Monadic::TurnState::ModelState.declaring_app`) | The app's state as its load tool gives it, or that there is none yet |
| 12 | `goal_document` | The work screen is used in the `goal` way, and a document of the chat has a `goal` or `progress` section | The newest `goal` and `progress` of each such document under its title (`Monadic::Workbench::Document.newest_sections`), as data; the document's path instead when they are over `GOAL_DOCUMENT_LIMIT` |

## User Rules

| Priority | Rule | Condition | Adds |
|---|---|---|---|
| 10 | `prompt_suffix` | Non-empty `options[:prompt_suffix]` | The suffix |

## API

```ruby
SystemPromptInjector.augment(base_prompt:, session:, options: {}, context: :system, separator: nil)
SystemPromptInjector.augment_user_message(base_message:, session:, options: {})
SystemPromptInjector.build_injections(session:, options: {}, context: :system)
# => [{ name: :rule_name, content: "text" }, ...]
```

- A rule whose condition or generator raises is skipped; the error is logged with `EXTRA_LOGGING=true`.
- Empty contents are dropped when the parts are joined.

## Adding a Rule

1. Add the prompt text as a constant. Use `<<~'PROMPT'` (single-quoted heredoc) when it contains backslashes, such as LaTeX; a double-quoted heredoc turns `\f` in `\frac` into a form feed.
2. Add `{ name:, priority:, condition: ->(session, options) { … }, generator: ->(session, options) { … } }` to `SYSTEM_INJECTION_RULES` or `USER_INJECTION_RULES`. Read session parameters with safe navigation (`session&.[](:parameters)&.[]("key")`).
3. If the rule needs a new option, pass it in the `options:` of the helpers' `augment` calls.
4. Add examples to `spec/unit/utils/system_prompt_injector_spec.rb`, for the rule on and off and for its place in the priority order.

## Related Files

- `docker/services/ruby/lib/monadic/utils/system_prompt_injector.rb`
- `docker/services/ruby/spec/unit/utils/system_prompt_injector_spec.rb`
- `docker/services/ruby/lib/monadic/utils/language_config.rb`
- `docker/services/ruby/lib/monadic/utils/tts_marker_vocabulary.rb`

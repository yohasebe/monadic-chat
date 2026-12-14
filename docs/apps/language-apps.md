# Language Learning Apps

Apps for practicing, translating, and interpreting languages, with speech synthesis and voice input for conversation practice.

## Language Practice

![Language Practice app icon](../assets/icons/language-practice.png ':size=40')

Practice a language in a conversation that the assistant starts. The assistant first asks which language you want to practice. The assistant's replies are read aloud. To answer by voice, press the Right Arrow key or click the voice input button to start speaking, and click the button again to finish; your speech is then sent.

The replies keep to the conversation. Corrections and advice on your language use are collected on the [work screen](../basic-usage/web-interface.md#work-screen) as the **Practice notes** page, together with the language you practice. With an Ollama model without the `tools` capability, the assistant only converses: there is no Practice notes page.

Language Practice supports the providers indicated in the [availability table](../basic-usage/basic-apps.md#app-availability). For the speech settings, see [Speech Panel](../basic-usage/web-interface.md#speech-settings-panel).


## Translate

![Translate app icon](../assets/icons/translate.png ':size=40')

Translate text into another language. The assistant first asks for the source and target languages. To fix the translation of a phrase, write the phrase followed by the translation you want in parentheses, like `original text(desired translation)`. These pairs are kept as the session's vocabulary and used in the following translations. A translation longer than a few sentences is shown on the [work screen](../basic-usage/web-interface.md#work-screen) beside the chat, showing its newest version (**Versions** lists the earlier ones); a short one is answered in the chat. The languages and vocabulary are also shown on the work screen as a page, `notes/translation-notes.md` in the chat's folder, made again when a turn changes them or is deleted; deleting the turn that added a vocabulary entry takes back that entry only.

Translate is available for the providers marked in the [availability table](../basic-usage/basic-apps.md#app-availability). How well each language is translated depends on the provider.


## Voice Interpreter

![Voice Interpreter app icon](../assets/icons/voice-chat.png ':size=40')

Translate your speech into another language and hear the translation. The assistant first asks for the target language, then translates what you say and reads only the translation aloud. Everything you say is translated, a question or a request included; the assistant does not answer or act on it, except when you ask for another target language. The languages and each phrase with its translation are collected on the [work screen](../basic-usage/web-interface.md#work-screen) as the **Interpreter notes** page.

Voice Interpreter follows the provider availability shown in the [availability table](../basic-usage/basic-apps.md#app-availability). For the speech settings, see [Speech Panel](../basic-usage/web-interface.md#speech-settings-panel).

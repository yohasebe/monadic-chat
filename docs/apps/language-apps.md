# Language Learning Apps

Apps for practicing, translating, and interpreting languages, with speech synthesis and voice input for conversation practice.

## Language Practice

![Language Practice app icon](../assets/icons/language-practice.png ':size=40')

Practice a language by talking with a teacher who hears your voice. It works as [Live Conversation](./chat-apps.md#live-conversation) does: press `Start`, speak, and press `End` to finish. The teacher asks which language you are learning, and whether you want a conversation or to repeat after the teacher.

- **Corrections**: the teacher corrects one thing at a time, by voice, and lets you say it again. When you have said an example well, or after three tries, the teacher goes on to another. Ask to stay with an example to practice it longer.
- **Explanations**: they are in the **Conversation Language**, or in the language of the interface when it is Automatic. You can ask a question in that language at any time; the language you practice stays the same.
- **Pronunciation**: the teacher says what it heard and what to try, or that it could not tell. It gives no scores.
- **Your speech**: your cards show the wave and the length of what you said. The wave is no judgment of your pronunciation. It is saved in the history and in exports; your voice is not. `Show text` shows the text recognized automatically, which can differ from what you said.
- **Asking in writing**: write a word or a sentence on the whiteboard of the [work screen](../basic-usage/web-interface.md#work-screen) and ask about it by voice. With GPT-Live this needs the `Tools` toggle.
- **Summary**: ask for one, and the teacher saves the sentences to use next time as a file. This needs the `Tools` toggle.
- **Pauses**: the app waits longer than Live Conversation before it takes your turn as finished. GPT-Live decides this by itself.
- **Voices on Meta**: each voice is made for one language, and the first one is for English. To practice or hear explanations in another language, you may need to choose another voice.

Language Practice is available for OpenAI, Google Gemini, Meta and xAI Grok. For the controls, the cost and what is sent to the provider, see [Live Conversation](./chat-apps.md#live-conversation). To practice by typing, or with another provider, ask [Chat](./chat-apps.md#chat), for example: "Talk with me in simple French, and correct one mistake in each of my messages."



## Translate

![Translate app icon](../assets/icons/translate.png ':size=40')

Translate text into another language. The assistant first asks for the source and target languages. To fix the translation of a phrase, write the phrase followed by the translation you want in parentheses, like `original text(desired translation)`. These pairs are kept as the session's vocabulary and used in the following translations. A translation longer than a few sentences is shown on the [work screen](../basic-usage/web-interface.md#work-screen) beside the chat, showing its newest version (**Versions** lists the earlier ones); a short one is answered in the chat. The languages and vocabulary are also shown on the work screen as a page, `notes/translation-notes.md` in the chat's folder, made again when a turn changes them or is deleted; deleting the turn that added a vocabulary entry takes back that entry only.

Translate is available for the providers marked in the [availability table](../basic-usage/basic-apps.md#app-availability). How well each language is translated depends on the provider.


## Voice Interpreter

![Voice Interpreter app icon](../assets/icons/voice-chat.png ':size=40')

Translate your speech into another language and hear the translation. The assistant first asks for the target language, then translates what you say and reads only the translation aloud. Everything you say is translated, a question or a request included; the assistant does not answer or act on it, except when you ask for another target language. The languages and each phrase with its translation are collected on the [work screen](../basic-usage/web-interface.md#work-screen) as the **Interpreter notes** page.

Voice Interpreter follows the provider availability shown in the [availability table](../basic-usage/basic-apps.md#app-availability). For the speech settings, see [Speech Panel](../basic-usage/web-interface.md#speech-settings-panel).

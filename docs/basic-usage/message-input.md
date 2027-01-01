# Message Input

After starting the server and selecting an app and configuring it, click the **Start Session** button to display the following screen.

![Buttons under the message box](../assets/images/figures/input-buttons.svg)

1. **Anonymize**: finds names in the message and lets you choose what to hide. See [Anonymize](#anonymize).
2. **Speech Input**: records your voice and writes what you said into the message. See [Speech Input](#speech-input).
3. **Send**: sends the message.
4. **Clear**: empties the message box.

The text of a document and of a web page are taken in from the [work screen](web-interface.md#work-screen): see [Reading Text from Document Files](#reading-text-from-document-files) and [Web Pages](#reading-text-from-urls). Files for the AI go on the work screen too: see [Files for the AI](#files-for-the-ai).

Enter a message in the text area and click the **Send** button to send it. For voice input, see [Speech Input](#speech-input) below.

?> To chat smoothly with the AI agent using voice input and speech synthesis, turn on **Auto speech** and **Easy submit** in the [Interaction panel](web-interface.md#interaction-panel) of the current settings. They are on by default in the [Voice Chat](../apps/chat-apps.md#voice-chat) app.

?> The **Role** selector sets the role of the message. Normally, select **User**. **User (to add to past messages)** and **Assistant (to add to past messages)** add a message to the conversation without sending it, and **System (to provide additional direction)** adds an instruction. For more information, see the [FAQ](../faq/faq-user-interface.md).

![The Role selector](../assets/images/figures/role-selector.svg)

1. **User**: an ordinary message, sent to the AI.
2. **User (to add to past messages)**: added to the conversation as your message, without being sent.
3. **Assistant (to add to past messages)**: added to the conversation as the AI's reply, without being sent.
4. **System (to provide additional direction)**: added to the conversation as an instruction.

## Files for the AI :id=files-for-the-ai

The message box is for what you say to the AI. Files you want to look at together (images, PDFs, documents, audio, video, MIDI) go on the [work screen](web-interface.md#work-screen), the desk between you and the AI: click **File** at the top of the work screen, or drop files there. Each file is kept in the chat's folder, and the AI is told with your next message what is on the work screen and what is in view; it looks at a file when your question needs it.

- **Images**: the AI looks at the image as it is. To point at a part of it, mark it on the work screen before you send.
- **PDFs and documents**: the AI reads their text; with models that read files, a whole PDF (or, with OpenAI, a Word, Excel or PowerPoint document) is given as it is.
- **Audio, video and MIDI** (up to 2 GB each): the AI describes a video and transcribes speech on the work screen when you ask (see [Video and Audio](ai-tools.md#video-audio)), and apps that analyze music, such as Music Tutor and Music Analyst, take the file on the work screen.
- **Images for a new image, video or music**: image generators edit the image on the work screen, and Video Generator and Music Generator start from the images you ask them to use.

A model that reads images but cannot use tools cannot look at the work screen itself: with each message, it is given the image or the part of the PDF page you have in view of the item you chose.

When you send again a message of an earlier chat that was sent with files, those files are put on the work screen.

## Reading Text from Document Files :id=reading-text-from-document-files

Put the document on the [work screen](web-interface.md#work-screen) (**File**, or open it from the shared folder). The AI reads its text when your question needs it. Supported file formats include PDF, Word files (`.docx`), Excel files (`.xlsx`), PowerPoint files (`.pptx`), and various text files (`.txt`, `.md`, `.html`, etc). A file you put is kept in the chat's folder (`conversations/…/inputs/`).

## Web Pages :id=reading-text-from-urls

Click **Browser** at the top of the [work screen](web-interface.md#work-screen) to open the chat's browser there, type an address in its address bar (`https://` is added when you leave out `http://` or `https://`), and press Enter. In an app that has browser tools, or that can look at the work screen, the assistant reads the page from there. An address that serves a PDF (up to 64 MB) is put on the work screen as a file instead: it is kept in the chat's folder (`inputs/`), as a file you put there, and shown as a PDF. One page can be opened in the work screen in a turn, whether it opens in the browser or as a PDF; the AI can likewise open one page in a reply.

**Take in the page's text** in the browser item's menu puts the main text of the page as the browser shows it, with the page's title and address, into the message box, to read and send as your message. Navigation, hidden parts and what is typed in the page's fields are not taken in.

## Anonymize :id=anonymize

Click **Anonymize** beside the message box to choose words (such as names) that the chat replaces with placeholders in what it sends. The button is shown in apps that work with text alone. Only text is covered: images, file contents, files and pages that code or the browser reads, names not chosen and what was already sent are not. Once a chat hides a word, reading aloud, Speech Input, the work screen and the Library are not available in it, and it is not kept in the chat history. See [Anonymization](../advanced-topics/anonymization.md).

## Speech Input :id=speech-input

?> **Note:** Voice input is supported in Chrome, Edge, and Safari browsers.

To use voice input, click the **Speech Input** button to start voice input, and click the **Stop** button to end voice input. Voice input is not available on iPhone and iPad. After voice input ends, the voice is converted to text via the Speech-to-Text API and displayed in the text area.

[Live Conversation](../apps/chat-apps.md#live-conversation) and [Language Practice](../apps/language-apps.md#language-practice) do not use this path, nor the speech-to-text model chosen for it: they have neither text input nor a Speech Input button, and the microphone streams while the conversation is on.

![Voice input](../assets/images/figures/voice-input.svg)

1. What you said is written into the message box.
2. The confidence of the last transcription, when the speech-to-text model returns one.
3. While recording, the **Speech Input** button reads **Stop**. Click it to end the recording.
4. The level of your voice.

With speech-to-text models that report it, **Last Speech-to-Text p-value** is displayed after voice input: the confidence of the transcription, on a scale from 0 to 1. The closer it is to 1, the more confident the result.

## Speech-to-Text Model Selection :id=speech-to-text-model-selection

Select the Speech-to-Text model in the web UI's Speech panel. Models are available from several providers — see the [Speech Panel](/basic-usage/web-interface.md#speech-settings-panel) for them (each option is enabled when its provider's API key is set).

## Realtime Streaming Transcription :id=realtime-streaming-transcription

A streaming mode is available for the entries marked ⚡ in the Speech-to-Text Model dropdown, **GPT Realtime Whisper** and **Gemini Transcribe Live 1**. They write live partial transcripts during recording. When one of them is selected, Speech Input behaves differently from the standard batch path:

- As you speak, a live preview of the accumulated transcript appears in the message text area as **grey text**. The preview updates every few hundred milliseconds.
- You can keep typing in the text area while recording. The grey preview follows your typed cursor — your typed text is never overwritten by partials.
- When you click **Stop**, the final transcript is appended to whatever you had in the text area, and the grey preview clears.
- **Easy submit** sends the message once, with the final transcript only — not with intermediate partials.
- If the connection is interrupted during the recording, the text heard so far is kept. A notice says that a part may be missing, and **Easy submit** does not send it.

![Live transcript in the message box](../assets/images/figures/realtime-text.svg)

1. The text you typed.
2. The live preview of what is being heard, in grey.
3. Stops the recording.

**When to use streaming vs batch.** Streaming mode gives immediate visual feedback during long utterances and is well-suited for live note-taking or dictation flows. The standard batch path is more cost-efficient for short utterances, and every other model in the dropdown uses it.

**Cost note.** Realtime transcription is billed by the provider of the model, at a higher rate than its batch transcription. Refer to each provider's pricing page for current rates.

**Provider support.** Realtime streaming transcription is available with OpenAI and Google. Other STT models on the dropdown use the batch path. This transcription feature is separate from the spoken conversation in [Live Conversation](../apps/chat-apps.md#live-conversation) and [Language Practice](../apps/language-apps.md#language-practice).

!> **Anonymization.** Audio captured by Speech Input is sent as it is to the provider of the Speech-to-Text model you selected; [Anonymization](../advanced-topics/anonymization.md) hides words only in the text a chat sends, and Speech Input is not available in a chat that hides words. If your audio contains words you do not want to send to that provider, type the message instead of dictating it.

## Text-to-Speech Playback

**Playback controls**<br />
Click the **Start TTS** icon on any AI response to listen to synthesized speech, and **Stop TTS** to halt playback (hover over the icons to see their names). **Cancel** stops the response being written and its speech, including speech still being generated. What was written so far stays as a card marked **Stopped midway**, with the files that finished tools made; what a tool had begun is discarded. When nothing was written or made, no card is added. To have the rest written, ask the AI to go on.

**Auto speech**<br />
When **Auto speech** is on in the Interaction panel, AI responses are read aloud automatically when they end. What the AI writes before it makes an image, a video or music is read at once, while it is being made. Useful for voice conversations when combined with **Easy submit**.

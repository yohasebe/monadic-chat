# Writing & Document Apps

Apps that help you draft and produce written content — from novels and emails to speeches and Office documents.

## Novel Writer

![Novel Writer app icon](../assets/icons/novel-writer.png ':size=40')

Co-write a novel with the assistant. The assistant first asks for the genre, the language of the story, its approximate length, and any characters or settings you have in mind. It then writes the story one section at a time, following your directions, and offers options for what comes next. The story is shown on the [work screen](../basic-usage/web-interface.md#work-screen) beside the chat as one text, every section in order with a mark between them; the chat says which section was written, and the line under the reply opens the story at that section. Ask for a section to be rewritten and the new version takes its place; delete that turn and the earlier version comes back. Each turn's section is kept as a file of its own in the chat's folder, and the whole story is `documents/<title>.md` there. The story's settings and characters a turn changed go back as they were when that turn is deleted, and the amount written is counted from the story itself. The story's notes (plot, summary, characters, progress) are shown on the work screen as a page of their own, `notes/story-notes.md` in the chat's folder, made again from the conversation whenever a turn changes them or is deleted; each part says the turn that changed it last.


## Mail Composer

![Mail Composer app icon](../assets/icons/mail-composer.png ':size=40')

Draft emails with the assistant. It first asks what kind of email you want, then drafts it from your requests. Each draft is shown on the [work screen](../basic-usage/web-interface.md#work-screen) beside the chat, showing its newest version; earlier versions stay with the turns that wrote them (**Versions** lists them), and deleting the turn of a revision shows the version before it again. The chat says what changed. Mail Composer has web search.


Mail Composer supports each provider shown in the [availability table](../basic-usage/basic-apps.md#app-availability).


## Speech Draft Helper

![Speech Draft Helper app icon](../assets/icons/speech-draft-helper.png ':size=40')

Draft speeches with the assistant. Ask it to write a speech on a topic, or give it a draft to improve: type it in the chat, or put a text file, a Word document, or a PDF on the [work screen](../basic-usage/web-interface.md#work-screen). The speech can be saved as an audio file, kept in the chat's folder and played on the work screen beside the chat: MP3 with OpenAI and ElevenLabs voices, and the format the API returns (usually WAV) with Gemini voices. OpenAI reads the speech unless you name another service.

A recording of a speech can be transcribed as well: put an audio file on the [work screen](../basic-usage/web-interface.md#work-screen) (MP3, M4A, WAV, OGG, Opus, FLAC, WebM or AAC) and ask about it (see [Video and Audio](../basic-usage/ai-tools.md#video-audio)). The speech in the recording is found first and transcribed segment by segment, so each line of the transcript starts with the time in the recording of the speech it holds (for example `[01:02–01:06]`). Recordings up to 50 minutes are transcribed; the 25 MB limit of transcribing a whole file at once does not apply (a file on the work screen can be up to 2 GB). The transcript is saved as `transcript.json` in the chat's folder (`conversations/` in the shared folder), with WebVTT and SRT subtitle files. Timed transcripts need an up-to-date Python container. If the container is older than the app, the recording is transcribed without times (up to 25 MB), with a note to rebuild the container with **Actions → Build Python Container**.


## Document Generator :id=document-generator

![Document Generator app icon](../assets/icons/document-generator.png ':size=40')

Generate Excel spreadsheets, PowerPoint presentations, Word documents, and PDFs. The files are saved in the chat's folder, and the chat gives one line with the path. A PDF is also shown on the [work screen](../basic-usage/web-interface.md#work-screen) beside the chat; open the other files from the [Files](../basic-usage/web-interface.md#shared-folder-panel) tab or the shared folder.

**Key Features:**
- **Excel (.xlsx)**: Data tables, charts, formulas, multiple sheets
- **PowerPoint (.pptx)**: Slides with layouts
- **Word (.docx)**: Documents with headings, lists, and tables
- **PDF**: Formatted documents

Document Generator is [Chat](chat-apps.md) with the document skills of Claude. It is available for Claude and needs an Anthropic API key.

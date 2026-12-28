# What the AI Can Use

This page describes what the AI in a chat sees and can use. It is written for you and for the AI: the AI reads it as part of Monadic Chat's manual (see [The Manual and Wikipedia in Apps](basic-apps.md#manual-and-wikipedia)). What a chat offers depends on its app and on Settings, and the tools below need a model that can call tools.

## The Sidebar :id=sidebar

The sidebar beside the conversation has five tabs: **Information** (the app, the models and the statistics), **Work screen**, **Files** (the shared folder), **History** (the kept chats) and **Library**. The work screen is shared with the AI. The AI does not see the other tabs; it reaches files of the shared folder and the Library through its tools. See [Sidebar Panels](web-interface.md#info-panel).

## The Work Screen and Its Tabs :id=tabs

The [work screen](web-interface.md#work-screen) is a desk you and the AI share. It has four tabs, one in front at a time:

- **Files**: the files you and the AI put out, the newest on top. They are kept by turn: what was placed in the present turn (Now) and what the last turn that placed files put there (Latest). When a turn that placed files ends, its files become Latest, and what was in Latest is put away; a turn that placed none moves nothing.
- **Whiteboard**: the chat's whiteboard. One is open at a time, and it stays from turn to turn.
- **Browser**: the browser the AI uses in the chat. It stays open from turn to turn until it closes.
- **Terminal**: each run of code or a command the AI made in its newest reply that ran any: what ran, the folder it ran in and what it printed, oldest first. You read it, and select lines in it to point at them (see [Work screen](web-interface.md#work-screen-pointing)); ask in the conversation for something to be run. In an app that does not run code, it says so. It comes forward with the work screen on the screen you asked from when the AI runs something, unless you are typing. When the reply ends and what it ran left files, the **Files** tab comes forward. In Chat and Coding Assistant, the AI runs code only once you allow it in the chat: its reply asks, with **Allow this** and **Set aside**. Code runs in the Python container, where it can read and change the shared folder, install packages and reach the network; allowed once, the AI runs code for the rest of the chat. Typing "yes" does not allow it. In Live Conversation, the question appears under the conversation's controls, with **Allow in this conversation** and **Not now**, and allowing it, or starting Live Conversation in a chat already allowed, starts the Python container when it is not running; saying "yes" does not allow it, and the question goes after 60 seconds, when you next speak or when the conversation stops. A chat allowed in Live Conversation is allowed in typed Chat too, and the other way round. The chat keeps the latest 50 runs, up to 120,000 characters of input and output combined. Open a past turn to read the runs of the latest reply that had run any by then. Export includes them by default. Clear **Include terminal output** to leave them out. Masked exports omit them, and a chat that hides words keeps none. After a server restart, the apps ask for permission again.

Each file shows who placed it (`You` or `AI`). The layers button on a message's card shows the work screen as that turn left it, in the same tabs. From there you can return a file to the present work screen, return the whiteboard to the state it was in, and open a page of the browser again.

With each message, the AI is told what is on the work screen: the name, path and status of each item (the whiteboard and the browser with their tab), the tab you had in front and, in **Files**, the file you had chosen there, what is in view, and what changed since the last message (who did what to which item). It is not told what the items show: when its answer depends on that, it looks at the item, without being asked. The browser it looks at only when the conversation is about its page or after it opened or pressed something there, and not while you operate it; a look sends a picture of the page, one you are signed in to as well, to the AI provider, with whatever you have typed in the page. When the AI works on a tab (draws on the whiteboard, uses the browser, shows or writes a file), that tab comes to the front.

## What Each App Offers :id=per-app

Every app offers the following, unless its [`desk` block](../advanced-topics/monadic_dsl.md#desk) leaves something out:

| What | What the AI can do | Default |
|------|--------------------|---------|
| The browser | Open web pages in the browser on the work screen, press their links and, with your agreement, their buttons, scroll, go back and forward, and look at it (see [The Browser](#browser)) | On |
| The whiteboard | Draw on the whiteboard and look at it | On |
| Files | Show files, images, PDFs and Library items on the work screen; put them, point at them, look at them, put them away and find them | On |
| The manual | Search Monadic Chat's manual and read its pages | On |
| Wikipedia | Search Wikipedia and read its articles | On |
| A second opinion | Offer a second opinion from another provider, asked when you press its button (see [A Second Opinion](#second-opinion)) | On |
| Video and audio | Describe a video and transcribe the speech of a video or an audio file you put on the work screen, on the chat's own provider (see [Video and Audio](#video-audio)) | On |

With Cohere, the AI looks at the whiteboard and does not draw on it.

Among the built-in apps, Voice Interpreter offers none of the table, only its own tools for translating; Live Conversation and Language Practice leave out the second opinion, and offer the rest while their **Tools** switch is on, but with GPT-Live and on Meta they also leave out the manual, Wikipedia, and video and audio (see [Live Conversation](../apps/chat-apps.md#live-conversation)); Image Generator, Video Generator, Music Generator and AutoForge leave out the second opinion; the other apps offer everything in the table. Video and audio is offered only by apps on OpenAI, Claude, Gemini and Grok, with the provider's API key. Settings narrow this further for every app: Wikipedia is left out while **Wikipedia, in chats** is off, the second opinion while **Second opinion, in chats** is off, and the Library and web search follow their switches under **Sources the AI can use** (General). Apps add tools of their own, such as running code or drawing diagrams (see [Tool Groups](../advanced-topics/tool-groups.md)). A tool that is left out is not offered to the AI, and a call of it is refused.

## In a Chat That Hides Words :id=hidden-words

Once a chat hides words with [Anonymization](../advanced-topics/anonymization.md):

- The work screen, reading aloud, voice input, the Library and Live Conversation are closed, and the chat is not kept in the history.
- The AI is not offered the tools that read or write files, show items on the work screen, write documents, use the browser or analyze video and audio.
- The manual and Wikipedia (while it is on in Settings) stay open. The manual is searched on this computer; a Wikipedia search sends the placeholders, not the hidden words.
- No second opinion is offered, and one offered before the chat hid a word can no longer be asked for.

## The Browser :id=browser

The AI uses the browser on the work screen as you do, except that it does not type:

- **Open a page**: it opens a web address there, starting the browser when none is open.
- **Press a link**: it presses a link in view by its text, as the page shows it. A link that opens a new window opens in the same one.
- **Press a button**: only with your agreement. Anything that is not a plain link is a button, including a form's submit button. The AI's reply then names the button it would press, with two choices: **Allow this** and **Set aside**. **Allow this** sends your next message, and in the turn of that message the AI presses the button once, if the page still shows it in the same place. **Set aside** closes the offer; nothing is pressed and the AI does not answer. Typing "yes" does not agree, and any other message, a Reset or loading the page again takes the offer away.
- **Scroll** the page, and go **back** and **forward** in the browser's history.

The AI cannot type into a page, choose from a list or use the keyboard. It does not open or press anything that leads to a local or private network (such as `localhost` or `192.168.x.x`); you can open such a page from the address bar, and while it is shown the AI neither acts on the browser nor reads it. Its steps start no downloads and open no file chooser.

The AI's steps act in the same browser as yours, with the pages you signed in to there. While you operate the browser, its steps are refused until you stop. A short mark shows where the AI pressed, and the Browser tab comes to the front after each step. The AI is told the page's address (without the part after `?` or `#`) and title; to see the page, it looks at the browser. One reply takes at most 30 steps in the browser.

In Live Conversation, the AI opens pages, presses links, scrolls and goes back and forward; with GPT-Live it presses neither links nor buttons. For a button, the question appears above the browser on the work screen, with the site's name, the button's name and the same two choices. **Allow this** has the button pressed once, when the browser still shows the same page and button; the AI then goes on. Saying "yes" aloud does not agree. The question goes away after 60 seconds, with your next utterance, when the page changes, and when the conversation stops.

## Video and Audio :id=video-audio

The AI can analyze a video or an audio file you put on the work screen, when you ask about what it shows or says. Only a file you put there yourself is analyzed, not one the AI opened, downloaded or made. The file goes only to the chat's own provider.

- **Video**: frames are taken to cover the scenes and visible changes, up to 50 (20 with Claude), and described with their times by the provider's default vision model. Brief events between the frames can be missed. For a video longer than 10 minutes, ask for a detailed or thorough analysis: it is described in up to 5 parts of up to 10 minutes, with 16 frames each, which takes longer and costs more.
- **Speech**: the speech of a video or an audio file is transcribed with the provider's own speech-to-text (the chat's speech-to-text model when it is that provider's). Each line starts with its time in the file, for example `[01:02–01:06]`. Sounds other than speech are not transcribed.

| Provider | Video | Audio |
|----------|-------|-------|
| OpenAI, Gemini, Grok | Frames described, speech transcribed | Speech transcribed |
| Claude | Frames described; speech not transcribed (no speech-to-text) | Not analyzed |
| Mistral, Cohere, DeepSeek, Meta, Ollama | Not offered | Not offered |

Videos (MP4, M4V, MOV, WebM, MKV, AVI or MPEG, with a video track) up to 50 minutes long and 4096 pixels on each side, and recordings (MP3, M4A, WAV, OGG, Opus, FLAC, WebM or AAC) up to 50 minutes, are analyzed. The format must match the file extension; a file that does not meet these conditions is not analyzed, and the reason is given.

- **On the work screen**: the transcript is put in **Files** as the AI's Markdown file, each line with its time, and a video's player shows it as subtitles.
- **A part**: ask about a part of a file, for example "from 1:30 to 2:45", and only that part is analyzed; the times stay those of the whole file.
- **The frame shown**: asked about what a video shows where you paused it, the AI looks at the one frame its player shows, as it looks at an image (with a model that takes images). Nothing else of the video is sent.
- **The features of music**: in Chat on OpenAI, Claude, Gemini, Meta and Grok, asked for the tempo, key, time signature, chords or sections of an audio or MIDI file on the work screen, the AI measures them on this computer: the file stays here, and the measured values (and a MIDI file's track names) go to the AI. It needs the optional **Music Analysis** package (**Actions → Install Options**, then rebuild the Python container).
- **A critique of a performance**: in Chat on Gemini, asked for a critique or an evaluation of a recording you put on the work screen, the AI has Gemini listen to it and write one: the recording goes to Gemini in a request of its own, once. Asking again about the same recording and the same focus in the same chat gives the critique already made; nothing is sent again.

An analysis sends one request with the frames (up to five in a detailed analysis) and the audio for speech-to-text, so it costs more than a reply. The AI runs it only when you ask, and a detailed analysis only when you ask for one. Asking again about the same file, or the same part of it, in the same chat uses the frames and the transcript already made; only a new question about the picture sends the frames again. The AI is given up to 40,000 characters of the transcript. The frames, the transcript (`transcript.json`) and subtitle files (WebVTT and SRT) are kept in the chat's folder (`conversations/` in the shared folder), like other files the chat made.

The analysis is not offered in a chat that hides words, in Voice Interpreter, in a voice conversation with GPT-Live or on Meta, or in an app whose `desk` block sets `media false` or `files false`; the frame shown can be looked at wherever the AI can look at the work screen, Live Conversation included. The analysis needs an up-to-date Python container; with an older one, the AI says to rebuild it with **Actions → Build Python Container**.

## Diagrams :id=diagrams

In Chat on OpenAI, Claude, Gemini, Meta and Grok, ask for a diagram, and the work screen shows it drawn. The AI makes one of these kinds, each a file in the chat's folder:

- **A draw.io diagram** (`.drawio`), when you ask for a diagram you can edit, for example "Make an editable diagram of this sign-up flow". You can open the file in draw.io.
- **A Mermaid diagram** (`.mmd`), for example "Draw a sequence diagram of this exchange". Before it is shown, the code is drawn in a browser in the Selenium container; when Mermaid reports an error, the AI corrects the code and tries again. The AI looks at an image of the drawing to check it. The first diagram can take a moment while that browser starts.
- **A syntax tree** (`.svg`), in Chat on OpenAI and Claude, for example "Draw the syntax tree of 'The cat sat on the mat'". The AI analyzes the sentence, in any language, and the tree is drawn from its bracket notation, which the reply also shows.
- **A LaTeX/TikZ diagram** (`.svg`, with its `.tex` source), in Chat on OpenAI and Claude, for a diagram that needs exact layout or drawing: a mind map, a Venn diagram, a timeline, a scientific or 3D figure. It is compiled in the Python container, which can take a few minutes, and is offered only when that container was built with LaTeX (**Actions → Install Options**).

To change a diagram, say what to change ("add a box for email confirmation after Sign up"). The AI reads the diagram on the work screen (for a syntax tree or a TikZ diagram, its source in the chat) and makes a new file with the change; the earlier file is kept.

The tools are opened only when you ask for a diagram. They are not offered in a chat that hides words, or in an app whose `desk` block sets `diagrams false` or `files false`. [Mermaid Grapher](../apps/diagram-apps.md#mermaid-grapher), [DrawIO Grapher](../apps/diagram-apps.md#drawio-grapher), [Syntax Tree](../apps/diagram-apps.md#syntax-tree) and [Concept Visualizer](../apps/diagram-apps.md#concept-visualizer) make the same diagrams as apps of their own.

## Chords, Scales and Backing Tracks :id=scores

In Chat on OpenAI, Claude, Gemini, Meta and Grok, ask to hear a chord, a scale, an interval or a chord progression ("Play Dm7, G7, Cmaj7") and the AI writes it as a score on the work screen, where you see the notes and play them. Ask for a backing track, with a melody if you like, and it arranges the progression for chords and bass in one of five styles (pop, jazz, rock, bossa, ballad), with a melody in one of five (lyrical, rhythmic, jazz, latin, gentle).

The score is written on this computer, in the Python container, which is started when the first one is asked for; nothing is sent to a provider to make it. Each tool carries its own knowledge: the chord, scale and interval tools know the names of 17 scales and 17 intervals and the voicings of a chord, and the backing track tool knows how each style plays and how a melody is built from the chords.

The tools are opened only when you ask to hear something. They are not offered in a chat that hides words, or in an app whose `desk` block sets `media false` or `files false`. For lessons in music theory, where the AI explains and suggests what to practise, use the [Music Tutor](../apps/music-apps.md#music-tutor) app.

## Images :id=images

In Chat on OpenAI, Gemini, Grok or Meta, ask for a picture ("Make an image of a red fox in the snow"), and the AI has the image model of that provider (OpenAI, Gemini, xAI or Meta) make it: a description goes in a request of its own, and the image appears on the work screen as a file in the chat's folder. You can name the image model, the size or proportions, and the quality or resolution.

To change a picture on the work screen, ask for the change ("Make the sky a sunset"): the image goes to the same model with your words, and a new image appears beside the first, which stays as it is. Name further images on the work screen to combine them or use them as references. Draw on the image with the whiteboard to mark where the change goes.

A request that fails is not sent again, to that model or to another; ask once more to try again.

The tools are opened only when you ask for a picture or for a change to one. They are not offered in a chat that hides words, or in an app whose `desk` block sets `files false`. [Image Generator](../apps/image-generator.md) has the same tools open from the start.

## Videos and Music :id=videos-music

In Chat on Gemini, Grok or Meta, ask for a video ("Make a short video of waves at sunset"), and the AI has the video model of that provider make it: a description goes in a request of its own, and the video appears on the work screen as a file in the chat's folder. You can name the proportions and the length, and have it start from an image on the work screen. Meta keeps a video for 30 days, and it cannot be deleted from Monadic Chat; the description and image given stay with Meta for a time it does not publish.

In Chat on Gemini, ask for music ("Make a short piano piece for a rainy morning"), and the AI has Google's music model make a song or a short instrumental; the track appears on the work screen with its lyrics. Images on the work screen can set its mood.

A request that fails is not sent again; ask once more to try again. The tools are opened only when you ask for a video or music. They are not offered in a chat that hides words, or in an app whose `desk` block sets `files false`. To choose among models, use the Video Generator or Music Generator app.

## Speech Files :id=speech-files

In Chat on OpenAI, ask for an audio file of a text file on the work screen ("Make an audio file of talk.md"), and the AI has OpenAI's audio model read it aloud: the text goes in parts, each in a request of its own, and the audio appears on the work screen as one MP3 file in the chat's folder.

The file is a `.txt` or `.md` file of at most 10,000 characters, read as it is written. To have a reply or a passage read, ask the AI to put it on the work screen as a text file first. To choose a voice, name it when you ask.

A part is asked for once. If a part is not read as written, or you stop the answer, the parts after it are not sent and no file is made; asking again starts from the beginning. A file made earlier in the chat from the same text and voice is shown again without sending anything.

The tool is opened only when you ask for an audio file of a text. It is not offered in a chat that hides words, or in an app whose `desk` block sets `files false`.

## A Second Opinion :id=second-opinion

The AI can offer a second opinion on its answer from another provider you have an API key for. The other provider checks the answer and comments on it; its text is shown on the reply's card as it came, headed by the provider and model.

How it goes:

1. When an independent check would help (an answer with consequences, or one it is not sure of), or when you ask for one, the AI offers it. Its reply then names the provider and model, what the AI wants checked and how much text is sent, with two choices: **Send as shown** and **Set aside**.
2. **Send as shown** sends your next message. Only that press agrees: typing "yes" does not, and any other message, a Reset or loading the page again takes the offer away. If you agree in words, the AI asks you to press the button. **Set aside** closes the offer; nothing is sent and the AI does not answer.
3. In the turn of that message, the AI asks the other provider once and answers with its comments in view. The provider's text stays in its own panel, separate from the AI's own view, and is kept with the conversation and its export.

Which provider answers: one you have a key for, never the chat's own provider, and not Ollama. The AI can name one; otherwise the first of OpenAI, Claude, Gemini, Grok, DeepSeek, Mistral, Cohere and Meta that has a key. Its default model is used.

What is sent, built by Monadic Chat from the conversation (the AI does not write it): the reply, the message it answers, up to six earlier text messages of the conversation and what the AI wants checked, 20,000 characters at most. The system prompt, tool results, files, images and what is on the work screen are not sent. No second opinion is offered for an exchange with images or attached files.

It is not offered in a chat that hides words, in Live Conversation, in an app whose `desk` block leaves it out, or while **Second opinion, in chats** is off in Settings (General).

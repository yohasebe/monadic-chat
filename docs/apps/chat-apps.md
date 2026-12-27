# Chat & Assistant Apps

General-purpose conversation and assistant apps: chat, voice conversation, and assistants for math and research. In these apps the AI can also read Monadic Chat's manual and Wikipedia (see [The Manual and Wikipedia in Apps](../basic-usage/basic-apps.md#manual-and-wikipedia)), and offer a second opinion from another provider (see [A Second Opinion](../basic-usage/ai-tools.md#second-opinion)).

## Chat

![Chat app icon](../assets/icons/chat.png ':size=40')

Have a conversation with the AI, which responds with appropriate emojis. Web search is available for models that support tool calling; whether a provider uses its built-in search or the Tavily API (requires a `TAVILY_API_KEY`) is shown in the [Provider Capabilities table](../basic-usage/basic-apps.md#provider-capabilities).

<span id="chat-plus"></span>Chat keeps notes of the conversation when you ask it to ("keep notes of this conversation"); they are off until then, and you can ask it to stop. While they are on, after each reply these lists are updated from that exchange and shown on the [work screen](../basic-usage/web-interface.md#work-screen) as the **Context** page; the reply does not wait for them, and the work screen's tab shows a mark while they are updated:

- **Topics**: The topics discussed so far.
- **People**: The people mentioned in the conversation.
- **Notes**: Key facts and preferences to remember.

While the notes are on, the lists are made with one more request per reply to the same provider and model. Ask the AI to forget or remove an item, or to clear the lists, and its reply removes it from the saved lists; the conversation itself keeps what was said. Deleting a turn takes back what that turn added to the lists, and deleting the turn that switched the notes on switches them off. With an Ollama model without the `tools` capability, the lists are not kept.

With `Browser` at the top of the work screen, you can open a web page on the work screen and read its text into your message from its menu, with any provider.

Ask for a Jupyter notebook ("do this analysis in a notebook") and the AI makes one, runs it and shows it on the work screen with its results, once you allow running code in the chat. Say what to change and it changes the cells and runs the notebook again. Name a cell by the number the work screen shows. The notebook is in the chat's folder (`conversations/…/work/`) and opens in [JupyterLab](../docker-integration/jupyterlab.md); the AI can change any notebook in that folder. A notebook of your own that you put on the work screen is read, not changed or run.

Availability for this app follows the [App Availability by Provider](../basic-usage/basic-apps.md#app-availability) table.


## Voice Chat :id=voice-chat

![Voice Chat app icon](../assets/icons/voice-chat.png ':size=40')

Chat with the AI using your voice. Your speech is transcribed with the **Speech-to-Text Model** selected in the Speech panel, and the replies are read aloud with the **Text-to-Speech Provider** selected there. The default output is the browser's built-in Web Speech API, which needs no API key; OpenAI, ElevenLabs, Gemini, Mistral, and xAI Grok voices can be selected instead. The chat provider and the speech providers can be combined freely, for example Claude for the conversation and xAI Grok for the voice.

Voice Chat has the tools of [Chat](#chat) of the same provider. Ask by voice for a diagram, a file or code to run, and the result is shown on the work screen while the reply says briefly what is there. Before code runs in a chat for the first time, allow it with the button in the chat.

While you speak, a waveform is shown. When the speech-to-text model returns a confidence value, a p-value is shown after you stop; see [Speech Input](../basic-usage/message-input.md#speech-input).

Voice Chat supports the providers indicated in the [availability table](../basic-usage/basic-apps.md#app-availability). For the speech settings, see [Speech Panel](../basic-usage/web-interface.md#speech-settings-panel).

**Expressive Speech**: When Auto Speech is on and a compatible text-to-speech provider is selected, an ✨ **Expressive Speech** badge appears under the Text-to-Speech Provider menu, and the replies are spoken with expressive cues (pauses, laughter, voice directions) that do not appear in the text. How this is done depends on the provider; see [Speech Panel](../basic-usage/web-interface.md#speech-settings-panel).

For a continuous, hands-free conversation that streams audio directly to the provider's realtime speech-to-speech API, see [Live Conversation](#live-conversation) below.


## Live Conversation :id=live-conversation

Talk with the AI in a continuous, hands-free voice conversation. Unlike [Voice Chat](#voice-chat) — which runs speech recognition, the language model, and speech synthesis as three separate steps — Live Conversation streams audio directly to the provider's realtime speech-to-speech API, so responses start sooner and the exchange flows without button presses.

Four variants are available, one per provider: OpenAI, xAI Grok, Google Gemini, and Meta. A variant can be selected only when its provider's API key is configured.

![Live Conversation controls](../assets/images/figures/live-conversation.svg)

1. **Voice**: the assistant's voice.
2. **Speed**: the playback speed (GPT-Realtime models of OpenAI only).
3. **Cards while talking**: shows the conversation as cards during the conversation.
4. **Tools**: lets the assistant call tools during the conversation.
5. **Turn detection**: how the end of your utterance is decided (GPT-Realtime models of OpenAI only).
6. **Start**: opens the conversation; the same button ends it.

**Models on OpenAI**: The OpenAI variant starts with GPT-Live, and its GPT-Realtime models are in the model selector. With GPT-Live, one model talks with you, and a second one of OpenAI works for it: it searches the web and calls the tools while the conversation goes on. GPT-Live has one voice, and no speed or turn detection settings. What this page says of GPT-Live differs from the other models in these points:

- **Tools**: it can tell the time, search the web, list the Library, look at the work screen, write, put a file, point and draw there, and open pages, scroll and go back and forward in its browser. It does not run code, press links or buttons, or make images, videos, music and audio files; choose a GPT-Realtime model for these.
- **The `Tools` toggle**: with it off, the second model is not used, and the assistant does not look at the work screen either. Turning it off during a conversation stops further calls. A conversation started with it off has no tools until you end it and start again with it on.
- **Stopping**: saying "stop" does not stop a tool that is running; `End` does. What it was making goes to the chat's trash.
- **Going on**: when you start again in a chat, the assistant is given the latest part of the conversation so far, within **Max Context Size**.
- **Session length**: it ends after 2 minutes of silence, and after 30 minutes in all.
- **What OpenAI keeps**: OpenAI stores the replies of the second model, which can hold what the tools read and images of the work screen, for 30 days by default. Monadic Chat deletes them when the conversation ends. Some may stay: those of a conversation cut off because the app quit or the network failed, and one that began just as the conversation ended. You can see them in the logs of the OpenAI platform.

**Meta**: One model talks with you, and Meta's chat model works for it while the conversation goes on, with the tools Monadic Chat gives it. The points on **Tools**, **The `Tools` toggle**, **Stopping**, **Going on** and **Session length** above apply here too. Besides:

- **Voices**: each voice is made for one language. Japanese voices are andes, cinder, hawk, lamp, magnolia, orchard, pier, podium, robin, spring and swan.
- **What Meta keeps**: Meta publishes no period for which it keeps a voice conversation, and Monadic Chat cannot delete it. The requests to the chat model ask that they not be stored.
- **Cost**: Meta bills by the minute of connection, and the chat model's work besides. No estimate is shown.

**How it works**: Click `Start` to open the conversation, then speak naturally; the bars beside the button move with the sound that reaches the conversation. The end of each utterance is detected automatically (voice activity detection) and the turn proceeds on its own. Click `End` to close the session. There is no text input in this app. Headphones are recommended: with speakers, the assistant's voice feeds back into the microphone and can trigger unintended turns.

**Voice and speed**: Pick the assistant's voice from the selector in the app's control row (the text-to-speech settings in the Speech panel do not apply here). The number of available voices is 10 for the GPT-Realtime models of OpenAI (default: alloy), 26 for xAI (default: eve), 30 for Gemini (default: Kore), and 30 for Meta (default: jade). A playback speed slider (0.25–1.5) is available for the GPT-Realtime models only. Your voice choice is remembered per provider.

**Turn detection** (GPT-Realtime models only): Choose how the end of your utterance is decided. The default judges by silence; the "by meaning" modes (patient / balanced / quick) ask the model to wait until your point sounds complete instead. How much difference this makes depends on the language and on how you speak, so try both. The choice is remembered and applies from the next session.

**Display**: During a conversation, the default live view shows two zones — the partner's previous utterance and the one in progress. Check `Cards while talking` to show the conversation as cards during the conversation instead. The setting applies only while a session is running: once it ends, the display always returns to the card list, where the conversation can be edited, saved, and loaded like any other.

In the live view the sentence the assistant is currently speaking is highlighted, so you can follow the voice in the text — useful when the reply is long, since the text arrives well ahead of the audio. The highlight follows the audio itself, pauses while a tool is running, and stops where the speech stopped if you interrupt. It is not shown in the card display.

**Tools** (on by default): With the `Tools` toggle on, the assistant can call tools during the conversation: current time, Python code execution, Library search, web search (the provider's own search; xAI also searches X), Wikipedia, Monadic Chat's manual, reading and writing files of the shared folder, diagrams (draw.io and Mermaid; a sentence's syntax tree with OpenAI), and music examples (a chord, a scale, an interval, a progression, a backing track, and the tempo, key and chords of an audio or MIDI file). An image from a description (made by the image model of the conversation's provider), a video (Gemini and xAI) and a song or a clip (Gemini), each made by that provider's model, and, with OpenAI, a LaTeX/TikZ diagram and a text file of the work screen read aloud into an audio file are made while the conversation goes on, one at a time: the result comes in a card of its own when it is ready, and the assistant says so in a word unless you are speaking; stopping the conversation or turning the toggle off ends the one being made. The analysis of a video or audio file you put on the work screen (and, with Gemini, the critique of a recording) runs the same way: a transcript it makes comes in a card of its own, and the assistant tells you what it found. Turning the toggle on or off during a conversation takes effect from then on. Library search, web search and Wikipedia are offered only while **Sources the AI can use** in Settings allows them. Python and Library are available only while their respective containers are running. A turn that used tools stays on a single card, with a 🛠 badge naming the tool at the paragraph boundary where it was called (red on failure); the status line shows "Using ..." while a call runs.

**The work screen**: The assistant can look at the [work screen](../basic-usage/web-interface.md#work-screen) during the conversation. When you talk about something you are looking at there ("this", "the list", "what I marked"), it looks at the item your tab shows: the lines of a text file in view, the text of a PDF's page and the text you selected in it. Among several files, it looks at the one you chose, or, when that one is out of view, at the one most in view as you began to speak; it can also look at another file of the desk when you name it ("the first image"). If you marked a part of the page, it also gets the text inside the mark. The OpenAI and Google Gemini variants also see the part of the page in view, with the mark; the xAI Grok variant is told where the mark is instead. The assistant can also write on the work screen: ask it to keep a list, notes or a plan you build together, and it shows it there as a document, rewriting it as you add or change items; it can also put a table or a page of notes there as a file. Deleting the turn takes back what it wrote in that turn. The assistant can also point you at lines of a text file or text of a PDF there, marking them, and draw on a whiteboard there to explain with a diagram. Looking, writing, pointing and drawing need no switch and are not counted among the tools of **Tools**. With **Tools** on, the assistant can also show a file of the shared folder on the work screen, put an item of the work screen away, and find an item that was put away by its name.

**Session behavior**: The conversation stops automatically after a period of silence (default: 3 minutes). Gemini sessions have a 15-minute connection limit; when it is reached, the app reconnects automatically and the conversation continues. It is not available in a chat that [hides words](../advanced-topics/anonymization.md), since audio reaches the provider directly. The conversation can be saved to the Library like other conversations. Thinking-process display is not available, because realtime models do not emit a reasoning trace.

**Cost**: While connected, billing accrues during silent time as well, and the rate differs considerably between providers — check each provider's pricing page before a long session. A running cost estimate based on actual usage is shown at the top of the window.


## Math Tutor

![Math Tutor app icon](../assets/icons/math-tutor.png ':size=40')

Explore math-related questions and answers. The app uses [KaTeX](https://katex.org/) to render beautiful mathematical notation in its responses.

Math Tutor leads you a step at a time and can run Python code to calculate. The goal you are working toward and your progress (the problems solved, the concepts covered, the areas to practice, and notes) are kept as one document on the work screen, written again after each step. The graphs and diagrams its code draws are saved in the chat's folder and shown on the [work screen](../basic-usage/web-interface.md#work-screen) beside the chat; the math itself stays in the chat.

!> **Caution:** LLMs can make mistakes in calculations with many steps or complex logic. Check the results, and ask the app to calculate with Python when accuracy matters.


## Research Assistant

![Research Assistant app icon](../assets/icons/research-assistant.png ':size=40')

An assistant for academic and scientific research. It searches the web, reads and analyzes the sources, and keeps the topics, findings, sources, and searches of the session, shown on the work screen as the **Research notes** page (with DeepSeek it keeps no research notes). Use it to find current information, check facts, and summarize a topic. It also has the tools of [Chat](#chat) of the same provider. Charts and other files its Python code makes are saved in the chat's folder and shown on the [work screen](../basic-usage/web-interface.md#work-screen) beside the chat; the reply names them with their paths.

Research Assistant availability matches the [availability table](../basic-usage/basic-apps.md#app-availability). Whether web search uses the provider's own search or the Tavily API (requires `TAVILY_API_KEY`) is shown in the [Provider Capabilities table](../basic-usage/basic-apps.md#provider-capabilities). To read a web page into your message, see [Web Pages](../basic-usage/message-input.md#reading-text-from-urls).

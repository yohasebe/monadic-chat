# Basic Apps

The following basic apps are available. You can select any of the basic apps and adjust the behavior of the AI agent by changing parameters or rewriting the initial prompt. The adjusted settings can be exported/imported to/from an external JSON file.

Most basic apps support multiple AI providers. See the table below for specific app availability by provider.

For information on how to develop your own apps, refer to the [App Development](../advanced-topics/develop_apps.md) section.

## App Availability by Provider :id=app-availability

The table below shows which apps are available for which AI model providers.


| App | OpenAI | Claude | Cohere | DeepSeek | Google Gemini | Meta | xAI Grok | Mistral | Ollama |
|-----|:------:|:------:|:------:|:--------:|:------:|:------:|:----:|:-------:|:------:|
| Chat | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Voice Chat | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Live Conversation | ✅ | | | | ✅ | ✅ | ✅ | | |
| Math Tutor | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | |
| Research Assistant | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | |
| Language Practice | ✅ | | | | ✅ | ✅ | ✅ | | |
| Translate | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Voice Interpreter | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Novel Writer | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Image Generator | ✅ | | | | ✅ | | ✅ | | |
| Video Generator | | | | | ✅ | | ✅ | | |
| Music Generator | | | | | ✅ | | | | |
| Mail Composer | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Mermaid Grapher | ✅ | ✅ | | | ✅ | ✅ | ✅ | | |
| DrawIO Grapher | ✅ | ✅ | | | ✅ | ✅ | ✅ | | |
| Syntax Tree | ✅ | ✅ | | | | | | | |
| Concept Visualizer | ✅ | ✅ | | | | | | | |
| Speech Draft Helper | ✅ | | | | | | | | |
| Code Interpreter | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | |
| Coding Assistant | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Jupyter Notebook | ✅ | ✅ | | | ✅ | ✅ | ✅ | | |
| Auto Forge | ✅ | ✅ | | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Music Tutor | ✅ | ✅ | | | ✅ | ✅ | ✅ | | |
| Music Analyst | | | | | ✅ | | | | |
| Document Generator | | ✅ | | | | | | | |

## The Library in Apps :id=kb-by-app

A conversation can be kept in the [Library](../apps/knowledge-base.md) as a document, and apps search all of the Library. The AI searches when you ask it to or when it clearly helps, not on every turn; **Sources the AI can use** in the General section of Settings turns this off. Live Conversation and Language Practice search only while their **Tools** switch is on; with GPT-Live and on Meta, they list the Library and do not search it (see [Live Conversation](../apps/chat-apps.md#live-conversation)). A chat that hides words cannot be saved in any app ([Anonymization](../advanced-topics/anonymization.md#knowledge-base)). To keep a conversation as a file, use **Export**. To see what is kept in the Library, open the **Library** tab of the sidebar.

## The Manual and Wikipedia in Apps :id=manual-and-wikipedia

The AI can read two sources beside the conversation: Monadic Chat's manual and Wikipedia. Every app offers them, except Voice Interpreter, where they would get in the way. The AI reads them when you ask it to or when it clearly helps, and gives links to the pages it read. They need a model that can call tools; in Live Conversation and Language Practice, also the **Tools** switch. These two apps do not offer them with GPT-Live or on Meta.

- **The manual**: the AI searches this documentation and reads its pages, to answer questions about Monadic Chat, including what it can do itself (see [What the AI Can Use](ai-tools.md)). It reads the help data installed from **Help Data** in the **Actions** section of the settings window, and searches it on this computer. What it finds goes to the AI you are using, as the rest of the chat does. Without the help data the AI cannot read the manual: install it there first. See [Help System](../advanced-topics/help-system.md).
- **Wikipedia**: the AI searches Wikipedia and reads articles, in the language edition it chooses (English unless the question calls for another). The search words and article titles go to Wikipedia. Turn it off with **Wikipedia, in chats** under **Sources the AI can use** in the General section of Settings.

In a chat that [hides words](../advanced-topics/anonymization.md), the AI can still read both; a Wikipedia search sends the placeholders, not the hidden words.


## Provider Capabilities Overview :id=provider-capabilities

| Provider | Vision Support | Tool/Function Calling | Web Search |
|----------|----------------|----------------------|------------|
| OpenAI | ✅ | ✅ | ✅ Native |
| Claude | ✅ | ✅ | ✅ Native |
| Gemini | ✅ | ✅ | ✅ Native |
| Mistral | ✅ | ✅ | ✅ Native |
| Cohere | ✅ | ✅ | ✅ Tavily |
| xAI Grok | ✅ | ✅ | ✅ Native |
| DeepSeek | ✅ | ✅ | ✅ Native |
| Meta | ✅ | ✅ | ✅ Native |
| Ollama | Model-dependent | Model-dependent | ✅ Tavily |

## App Categories

Each app is documented in detail on its own page. Follow the links below for descriptions, key features, and usage tips.

### Chat & Assistant Apps :id=chat-assistant-apps

General-purpose conversation apps, from standard and voice chat to math tutoring and web-based research. See [Chat & Assistant Apps](../apps/chat-apps.md).

- Chat
- Voice Chat
- Live Conversation
- Math Tutor
- Research Assistant

### Language Learning Apps

Apps for practicing languages in spoken conversation, translating text, and interpreting speech into another language. See [Language Learning Apps](../apps/language-apps.md).

- Language Practice
- Translate
- Voice Interpreter

### Writing & Document Apps

Apps for co-writing novels, drafting emails and speeches, and generating Office documents (Excel, PowerPoint, Word, PDF). See [Writing & Document Apps](../apps/writing-apps.md).

- Novel Writer
- Mail Composer
- Speech Draft Helper
- Document Generator

### Image Generator

Generate images from text descriptions, and edit images with natural-language instructions. See [Image Generator](../apps/image-generator.md).

### Video Generator

Create videos from text descriptions or from an image. See [Video Generator](../apps/video-generator.md).

### Music Generator

Generate music from text descriptions — full songs with vocals and lyrics, or fast instrumental clips. See [Music Generator](../apps/music-generator.md).

### Diagram & Visualization Apps

Create diagrams from natural-language descriptions using Mermaid.js, Draw.io, RSyntaxTree, and LaTeX/TikZ, with live browser previews and visual self-verification. See [Diagram & Visualization Apps](../apps/diagram-apps.md).

- Mermaid Grapher
- DrawIO Grapher
- Syntax Tree
- Concept Visualizer

### Coding & Notebook Apps

Write and execute code in a sandboxed Docker environment, manage files in the shared folder, and build Jupyter Notebooks. See [Coding & Notebook Apps](../apps/coding-apps.md).

- Code Interpreter
- Coding Assistant
- Jupyter Notebook

### Music Tutor & Music Analyst

Learn music theory hands-on with playable examples and backing tracks, and evaluate recorded performances with measured features and interpretive critique. See [Music Tutor & Music Analyst](../apps/music-apps.md).

- Music Tutor
- Music Analyst

### Auto Forge

Builds single-file web applications and command-line tools from your description. See [Auto Forge](../apps/auto_forge.md).

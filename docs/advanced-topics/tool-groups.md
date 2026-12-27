# Tool Groups

## Overview

Tool groups are sets of related tools that several apps share. An app imports a group with `import_shared_tools`, and the app's description shows which groups it uses.

## Tool Group Badges

The app's description area shows the tool groups as badges, in up to three rows:

- **Tools (Always)**: groups whose tools are sent to the model from the start
- **Tools (Conditional)**: groups that stay hidden until the model asks for them with `request_tool`
- **Capabilities**: features of the app, such as web search or the Library

The two rows of tools are closed at first and show the number of their groups; click a row's heading to open or close it.

Each badge has the group's icon and name. Hover over a badge to see its description and the number of tools. A conditional group whose requirements are not met is not shown.

## Available Tool Groups

The lists of apps below name the built-in apps that import each group.

### Groups Without Requirements

#### Jupyter Operations (12 tools)
- Create and manage Jupyter notebooks
- Add cells to notebooks
- Execute code in JupyterLab
- List and retrieve notebook contents

**Apps using this**: Jupyter Notebook

#### Notebooks (2 tools)
- Make a Jupyter notebook of text and code cells in the chat's work folder, and run it
- Change cells of a notebook made in the chat, and run it again

Each run starts a new kernel in the chat's Python environment, runs the cells from the top and stops at the first one that raises an error. The notebook is shown on the work screen with what its cells gave. A notebook you bring is read, not changed or run.

**Apps using this**: Chat and the apps based on it, once the user allows running code in the chat

#### Python Execution (4 tools)
- Execute Python code in the Python container
- Check the Python environment and packages
- Install Python libraries

Each run is shown in the work screen's Terminal tab.

**Apps using this**: Code Interpreter, Jupyter Notebook, Math Tutor, Research Assistant; Chat and Coding Assistant once the user allows it in the chat (unless a `desk` sets `terminal false`)

#### File Operations (3 tools)
- Read files of the chat, or files you put in the shared folder
- Write or append to files in the chat's work folder (`conversations/…/work/`), whatever place the AI names; the result gives the path each file was saved at
- List files of the chat's work folder, or of a folder you made in the shared folder

These tools do not read, write or list other chats' folders.

**Apps using this**: Every app gets this group automatically.

#### File Reading (3 tools)
- Read text files from the shared folder
- Extract text from PDF files
- Extract text from Office documents (Word, Excel, PowerPoint)

**Apps using this**: Code Interpreter, Jupyter Notebook, Research Assistant

#### Planning (1 tool)
- Propose a plan for a task with several steps
- The plan is shown to the user for approval before the work starts

**Apps using this**: Most apps that use tools, for example Code Interpreter, Coding Assistant, Research Assistant, Jupyter Notebook, and AutoForge (OpenAI, Grok)

#### Parallel Python Execution (1 tool)
- Execute 2-5 independent Python code snippets in parallel
- Each snippet runs in its own process, and the results are collected together
- Progress is shown in the temporary card while it runs

**Apps using this**: Code Interpreter

#### Parallel Dispatch (1 tool)
- Dispatch 2-5 independent sub-tasks to run in parallel as separate API calls
- Each sub-agent runs as a text-only call; the results are collected and combined
- Sub-agents search the web when the call asks for it and the chat may search (**Sources the AI can use** in Settings, and the app's `websearch true`). The search uses the provider's own search, or the Tavily API for providers without it; see the [Provider Capabilities table](../basic-usage/basic-apps.md#provider-capabilities)
- Progress is shown in the temporary card while it runs

**Apps using this**: Research Assistant

#### Verification (1 tool)
- Record the result of checking the work before presenting it to the user
- Statuses: passed, issues found, fixed
- The tool loop stops when the status is passed or fixed, or after 3 attempts
- The status is shown in the temporary card while it runs

**Apps using this**: Code Interpreter, Jupyter Notebook, AutoForge (OpenAI, Grok)

#### App Creation (3 tools)
- List the Monadic Chat apps
- Get detailed information about an app
- Create a basic app template file

**Apps using this**: No built-in app; custom apps can use it through `import_shared_tools` or `reachable_skills`

#### Session Context (4 tools)
- Get, update, and clear the conversation context (topics, people, notes)
- Remove specific items from the context
- The context is kept as a page in the chat's folder; see [State Notes](./monadic-mode.md#state-notes)

**Apps using this**: Chat

### Groups With Requirements

#### Video Analysis (1 tool)
**Requires**: an app on OpenAI, Anthropic, Gemini, or xAI, with that provider's API key

- Analyze video content with a multimodal model
- Describe the video from its frames
- Frames are sent only to the app's own provider. The audio track is transcribed when that provider offers speech-to-text (OpenAI, Gemini, xAI); otherwise the description says that the audio was not transcribed

**Apps using this**: Apps that import it (none of the built-in apps)

#### Web Search (4 tools)
**Requires**: `TAVILY_API_KEY`

- Search the web and fetch pages through Tavily, with citations
- Fetch the content of a URL and save it to the shared folder (only from public addresses, connected directly: this fetch does not use proxy settings)

The search tools of this group return results through Tavily. A provider's own web search is a separate feature, used while **Sources the AI can use** in Settings allows web search, and works without this group; see the [Provider Capabilities table](../basic-usage/basic-apps.md#provider-capabilities). Without `TAVILY_API_KEY`, the search tools of this group return no results.

**Used by**: the `monadic_agent` tool of the MCP server, and user-defined apps that import it

#### Audio Transcription (1 tool)
**Requires**: an app on OpenAI, Gemini, or xAI, with that provider's API key

- Transcribe audio files with speech-to-text
- The audio is sent only to the app's own provider; apps on other providers do not offer this tool

**Apps using this**: Apps that import it (none of the built-in apps)

#### Image Analysis (1 tool)
**Requires**: an app on OpenAI, Anthropic, Gemini, xAI, Mistral, Cohere, or DeepSeek, with that provider's API key

- Describe the contents of an image file with the model's vision capability
- The image is sent only to the app's own provider

**Apps using this**: Code Interpreter, Research Assistant

#### Library Search (1 tool)
**Requires**: the Library (Qdrant and embeddings containers)

- Search the Library for passages relevant to a query
- Returns passages with citations that link back to the conversation or document

**Apps using this**: Added to the apps that can search the Library; used while **Sources the AI can use** in Settings allows it

#### Manual (2 tools)
**Requires**: the help data, installed from **Help Data** in the **Actions** section of the settings window (Qdrant and embeddings containers)

- Search Monadic Chat's manual: passages of the pages that match, each with its link
- Read a page of the manual by its path, a part at a time
- Read on this computer; nothing is sent outside. When the help data is not installed, the tools say how to install it

**Apps using this**: Every app, unless its `desk` sets `help false` (Voice Interpreter does). See [The Manual and Wikipedia in Apps](../basic-usage/basic-apps.md#manual-and-wikipedia)

#### Wikipedia (2 tools)
**Requires**: **Wikipedia, in chats** on under **Sources the AI can use** in Settings

- Search Wikipedia in a language edition (English unless another is given)
- Read an article as plain text, a part at a time
- The search words and article titles go to Wikipedia

**Apps using this**: Every app, unless its `desk` sets `wikipedia false` (Voice Interpreter does)

#### Browser (4 tools)
**Requires**: the work screen (Selenium and Python containers, started when a page is opened)

- Open a web page in the work screen's browser
- Press a link by its text; press a button only after the user presses `Allow this` on the reply
- Scroll the page, and go back and forward in its history
- Pages on a local or private network are not opened or pressed

**Apps using this**: Every app, unless its `desk` sets `browser :look` or `browser :off` (Voice Interpreter sets `:look`). See [The Browser](../basic-usage/ai-tools.md#browser)

#### Media (1 tool)
**Requires**: an app on OpenAI, Anthropic, Gemini, or xAI, with that provider's API key

- Analyze a video or an audio file the user put on the work screen, named by its item id
- Describe a video from its frames and transcribe its speech; transcribe an audio file. Speech is transcribed only with the provider's own speech-to-text (not on Anthropic)
- The file goes only to the app's own provider. See [Video and Audio](../basic-usage/ai-tools.md#video-audio)

**Apps using this**: Every app on those providers, unless its `desk` sets `media false` or `files false` (Voice Interpreter, Language Practice and Live Conversation set `media false`)

#### Music Features (1 tool)
**Requires**: Chat on OpenAI, Anthropic, Gemini, or xAI; a Python container built with the Music Analysis package (started when a file is measured)

- Measure the tempo, key, time signature, chords and sections of an audio or MIDI file on the work screen, named by its item id, in the Python container; the file stays on this computer, and the measured values go to the model
- Opened with `request_tool("music_features")` when the user asks about those features

**Apps using this**: Chat on those providers, unless a `desk` sets `media false` or `files false`. See [Video and Audio](../basic-usage/ai-tools.md#video-audio)

#### Music Examples (4 tools)
**Requires**: Chat on OpenAI, Anthropic, Gemini, or xAI; the Python container (started when a score is asked for)

- Write a chord, a scale, an interval or a chord progression as a score in ABC notation, kept in the chat's folder and shown on the work screen, which draws and plays it; the score is written in the Python container, and nothing is sent to a provider to make it
- Knowledge in the tools: the names of chords, 17 scales and 17 intervals, six voicings and the instruments, as the choices of their arguments
- Opened with `request_tool("music_examples")` when the user asks to hear one

**Apps using this**: Chat on those providers, unless a `desk` sets `media false` or `files false`; Music Tutor, where they are open from the start. See [Chords, Scales and Backing Tracks](../basic-usage/ai-tools.md#scores)

#### Backing Track (1 tool)
**Requires**: Chat on OpenAI, Anthropic, Gemini, or xAI; the Python container (started when a score is asked for)

- Write a backing track for a chord progression (chords and bass, with a melody when asked) as a score, kept and shown as above
- Knowledge in the tool: five styles of accompaniment, and five styles of melody with what each sounds like, written by the generator from the chords' tones and scales
- Opened with `request_tool("backing_track")` when the user asks for a backing track or a melody over chords

**Apps using this**: Chat on those providers, unless a `desk` sets `media false` or `files false`; Music Tutor, where it is open from the start. See [Chords, Scales and Backing Tracks](../basic-usage/ai-tools.md#scores)

#### Music Critique (1 tool)
**Requires**: Chat on Gemini, with the Gemini API key

- Send a recording the user put on the work screen, named by its item id, to Gemini for an interpretive critique of the music and the performance
- A call asks Gemini once. A critique made earlier in the chat for the same recording and focus is given again without asking
- Opened with `request_tool("music_critique")` when the user asks for a critique

**Apps using this**: Chat on Gemini, unless a `desk` sets `media false` or `files false`. See [Video and Audio](../basic-usage/ai-tools.md#video-audio)

#### Image Creation (2 tools)
**Requires**: Chat on OpenAI, Gemini, xAI or Meta

- Have the image model of the chat's own provider make one new image from a description and show it on the work screen
- Takes the image model and the options of the provider: size, quality, background, format and compression (OpenAI); proportions and resolution (Gemini); proportions and quality (xAI); size (Meta)
- Have the same model make one new image from an image item of the work screen (or a whiteboard drawn on one) changed as described; the item's image is sent, with further items named (16 images in all on OpenAI, 14 on Gemini, 5 on xAI, 10 on Meta), and the items stay as they are
- A call makes one request; a request that fails is not sent again, to that model or to another
- Opened with `request_tool("image_creation")` on OpenAI, `request_tool("image_creation_gemini")` on Gemini, `request_tool("image_creation_xai")` on xAI and `request_tool("image_creation_meta")` on Meta when the user asks for a picture or to change one on the work screen

**Apps using this**: Chat on OpenAI, Gemini, xAI and Meta, unless a `desk` sets `files false`. See [Images](../basic-usage/ai-tools.md#images)

#### Video Creation (1 tool)
**Requires**: an app on Gemini, xAI or Meta

- Have the video model of the app's own provider make one new video from a description, or from the description and one image item of the work screen, and show it on the work screen
- Takes proportions and a length in seconds; on xAI also a resolution
- A call makes one request; a request that fails is not sent again
- Opened with `request_tool("video_creation_gemini")` on Gemini, `request_tool("video_creation_xai")` on xAI and `request_tool("video_creation_meta")` on Meta when the user asks for a video

**Apps using this**: Chat on Gemini, xAI and Meta, unless a `desk` sets `files false`. See [Videos and Music](../basic-usage/ai-tools.md#videos-music)

#### Music Creation (1 tool)
**Requires**: an app on Gemini

- Have Google's music model make one new track from a description, a full song or a short instrumental, and show it on the work screen with its lyrics
- Takes up to 10 image items of the work screen whose mood shapes the music
- A call makes one request; a request that fails is not sent again
- Opened with `request_tool("music_creation_gemini")` when the user asks for music

**Apps using this**: Chat on Gemini, unless a `desk` sets `files false`. See [Videos and Music](../basic-usage/ai-tools.md#videos-music)

#### Speech File (1 tool)
**Requires**: Chat on OpenAI

- Have OpenAI's audio model read a `.txt` or `.md` file of the work screen aloud into one MP3 file and show it on the work screen
- The text goes to the audio model in parts; a part is asked for once, and the first part that is not read ends the run with no file
- Opened with `request_tool("speech_file")` when the user asks for an audio file of a text

**Apps using this**: Chat on OpenAI, unless a `desk` sets `files false`. See [Speech Files](../basic-usage/ai-tools.md#speech-files)

#### Draw.io (1 tool)
**Requires**: Chat on OpenAI, Anthropic, Gemini, or xAI

- Check a draw.io diagram's XML, repairing what it can, keep it as a `.drawio` file in the chat's folder and show it on the work screen
- Opened with `request_tool("drawio")` when the user asks for an editable diagram; how to write the XML is in the tool's description, so it is sent only once the group is open

**Apps using this**: Chat on those providers, unless a `desk` sets `diagrams false` or `files false`. See [Diagrams](../basic-usage/ai-tools.md#diagrams)

#### Mermaid (1 tool)
**Requires**: Chat on OpenAI, Anthropic, Gemini, or xAI; the Selenium and Python containers, started when a diagram is checked

- Draw Mermaid code in a browser to check it; when it draws, keep it as a `.mmd` file in the chat's folder and show it on the work screen. The model is given an image of the drawing
- Opened with `request_tool("mermaid")` when the user asks for a diagram; how to write the code is in the tool's description, so it is sent only once the group is open

**Apps using this**: Chat on those providers, unless a `desk` sets `diagrams false` or `files false`. See [Diagrams](../basic-usage/ai-tools.md#diagrams)

#### Syntax Tree (1 tool)
**Requires**: Chat on OpenAI or Anthropic

- Check the labeled bracket notation of a sentence's syntax tree, draw it with RSyntaxTree as an SVG file in the chat's folder and show it on the work screen; optionally keep its LaTeX (forest) source
- Opened with `request_tool("syntax_tree")` when the user asks for a syntax tree; the notation is in the tool's description, so it is sent only once the group is open

**Apps using this**: Chat on those providers, unless a `desk` sets `diagrams false` or `files false`. See [Diagrams](../basic-usage/ai-tools.md#diagrams)

#### TikZ (1 tool)
**Requires**: Chat on OpenAI or Anthropic; a Python container built with LaTeX (started when a diagram is compiled)

- Compile TikZ code in the Python container, keep the SVG and its LaTeX source in the chat's folder and show the SVG on the work screen
- Opened with `request_tool("tikz")` when the user asks for such a diagram; how to write the code is in the tool's description, so it is sent only once the group is open

**Apps using this**: Chat on those providers, unless a `desk` sets `diagrams false` or `files false`. See [Diagrams](../basic-usage/ai-tools.md#diagrams)

Groups that need a capability the provider lacks (image, video or audio input) are not added to apps on that provider.

## Understanding Tool Availability

### Why Some Tools Are Unavailable

1. **Containers**: Some tools need Docker containers (Selenium, Python)
2. **API keys**: Some tools need a specific API key
3. **Provider capabilities**: Some tools need image, video or audio input

### Error Messages

When a tool cannot run, the error message says what is missing (for example, "Selenium container is not running") and how to fix it (for example, wait for the container to start, or run **Actions → Build All** if the Selenium image is missing).

## Creating Apps with Tool Groups

In your own MDSL apps, you can import tool groups instead of defining each tool. See [Monadic DSL](monadic_dsl.md).

### Example

```ruby
app "MyCustomAppOpenAI" do
  llm do
    provider "openai"
    model "<model-id>"
  end

  # Import Python execution tools
  import_shared_tools :python_execution, visibility: "always"

  # Import web search tools (hidden until the model asks for them)
  import_shared_tools :web_search_tools, visibility: "conditional"
end
```

The default visibility is `"conditional"`.

## Dynamic Skills (reachable_skills)

An app does not have to declare every tool it might use. With `reachable_skills`, an app declares tool groups it may acquire during a conversation. The tools stay hidden until the model needs them.

How it works:

1. The hidden groups are shown to the model as a short menu (each group's name and a one-line description).
2. When the model needs a group, it asks for it by name (`request_tool("web_search_tools")`).
3. The whole group is unlocked, and its tools can be used for the rest of the conversation. The groups that run code (`python_execution`, `parallel_python_execution`, `notebooks`) open only once the user allows it on the reply that asks.

```ruby
app "MyAssistantOpenAI" do
  llm do
    provider "openai"
    model "<model-id>"
  end

  # Groups the app can reach for when the conversation calls for them.
  reachable_skills :web_search_tools, :image_analysis

  # Or reach for the curated pool of safe groups in one line:
  # reachable_skills :safe
end
```

`reachable_skills :group_a, :group_b` is the same as importing each group with `import_shared_tools :group_a, visibility: "conditional"`. `reachable_skills :safe` expands to Web Search, File Reading, Image Analysis, Video Analysis, Audio Transcription, Session Context, Verification and Planning. None of them writes files; Session Context changes the chat's own notes.

Acquired skills are kept when a session is exported and restored when it is imported, so a saved conversation resumes with the same tools.

## Troubleshooting

### Tool Group Remains Unavailable

If a tool group stays unavailable after the containers it needs have started:

1. **Reload the web interface**: availability is checked when the app list is built
2. **Restart Monadic Chat**: Stop, then Start
3. **Check the containers**: run `docker ps`, or read the messages in the console panel
4. **Check the logs**: container logs may show why a container did not start

### Tools Not Working as Expected

If tools are available but do not work:

1. **Check the shared folder**: make sure the files can be read
2. **Check the API keys**: make sure they are valid and have credit
3. **Check the container logs**: look for errors in the container output
4. **Restart Monadic Chat**

## Related Documentation

- [Monadic DSL](monadic_dsl.md) - Creating custom apps
- [Docker Integration](../docker-integration/basic-architecture.md) - Container management
- [Shared Folder](../docker-integration/shared-folder.md) - File operations

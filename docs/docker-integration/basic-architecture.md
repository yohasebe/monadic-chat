# Basic Architecture

Monadic Chat runs a set of Docker containers alongside the language model APIs. The AI agent can run commands, execute code, and work with files in these containers, so it can do things that an API alone cannot.

Both you and the AI agent can use the containers. You can ask the agent in natural language to install a command, run it, and return the result.

The shared folder connects your computer and the containers: you place files there for the agent, and the agent saves the files it produces there.

![Monadic Chat architecture](../assets/images/figures/architecture.svg)

## Local Operation :id=local-operation

- All components run on one computer: the containers, the web server, and the user interface
- Every port is bound to `127.0.0.1` (localhost), so Monadic Chat is reachable only from that computer
- Each browser tab is an independent conversation session (see [Multi-Tab Session Management](../advanced-topics/advanced-configuration.md#multi-tab-sessions))

## Container Engine :id=container-engine

Monadic Chat uses the engine that the `docker` command uses: the one named by `DOCKER_CONTEXT`, otherwise by `DOCKER_HOST`, otherwise the current Docker context (`docker context use`). The console names the engine and the context at startup, and the status bar shows the engine's name.

- **Docker Desktop**, or **Docker Engine** on Linux, is the standard setup. When Docker Desktop is the chosen engine and is not running, Monadic Chat starts it.
- Other engines that the `docker` command can use also work. On macOS, Monadic Chat has been checked with **Podman** and with **Colima** (Docker Engine in a Lima virtual machine). Such an engine needs:
  - the `docker` command with its `compose` and `buildx` plugins
  - the engine running before you press **Start** (Monadic Chat starts only Docker Desktop)
  - memory for the containers: 8 GB for the engine's virtual machine runs all of them
  - your home folder shared with the engine, so that `~/monadic` reaches the containers
- Only an engine on this computer is used: a context or `DOCKER_HOST` that points to `ssh://` or `tcp://` is refused.
- Each engine keeps its own images. After you switch engines, the first **Start** downloads and builds them again.

Installing and setting up each engine is described in its own documentation.

## Standard Docker Containers :id=standard-containers

### Ruby Container (`monadic-chat-ruby-container`) :id=ruby-container
Runs the Monadic Chat server and the web interface. Every app needs it.
- **Ports**: 4567 (web interface); 3100 (MCP server, used when `MCP_SERVER_ENABLED=true`)
- **Mounted folders**: `/monadic/data` (shared folder), `/monadic/config`, `/monadic/log`

### Python Container (`monadic-chat-python-container`) :id=python-container
Runs Python code, command-line tools, and JupyterLab for the apps.
- **Port**: 8889 (JupyterLab, when installed)
- **Used by**: Code Interpreter, Jupyter Notebook, Research Assistant, Math Tutor, Concept Visualizer, Mermaid Grapher, Auto Forge, video and audio analysis, and Library file imports
- Optional components (LaTeX, extra Python libraries, ImageMagick) are added with **Actions → Install Options**. See [Python Container](python-container.md).

### Selenium Container (`monadic-chat-selenium-container`) :id=selenium-container
Runs a Chromium browser that the apps control to open web pages and take screenshots.
- **Ports**: none on the host. WebDriver (4444) is reached only from the other containers, and the browser is seen on the work screen
- **Used by**: the browser on the work screen, Auto Forge, Mermaid Grapher

### Qdrant Container (`monadic-chat-qdrant-container`) :id=qdrant-container
Runs the [Qdrant](https://qdrant.tech) vector database. It stores the Library and the help data. See [Vector Database](vector-database.md).

### Embeddings Container (`monadic-chat-embeddings-container`) :id=embeddings-container
Converts text into vectors with the `intfloat/multilingual-e5-base` model, for searching the Library and the help data. It runs on the CPU and needs no API key.

### Privacy Container (`monadic-chat-privacy-container`) :id=privacy-container
Finds names for [Anonymization](../advanced-topics/anonymization.md), which replaces the words you choose with placeholders in the text a chat sends. It runs locally and needs no API key.

### Extractor Container (`monadic-chat-extractor-container`) :id=extractor-container
Present only when the Library Quality Pack is installed (**Actions → Install Options → Install Library Quality Pack**). It extracts text from PDFs with [Docling](https://github.com/docling-project/docling), including layout analysis and OCR, when files are imported into the Library. Without it, the Python container extracts the text of PDFs without OCR, so scanned, image-only PDFs yield no text.

## Which Apps Need Which Containers :id=container-requirements

### Minimal Setup :id=minimal-setup
These apps use only the Ruby container (plus Qdrant and Embeddings, which always run):
- Chat
- Voice Chat
- Mail Composer
- Coding Assistant
- Language Practice
- Novel Writer
- Translate

### Extended Functionality :id=extended-functionality

**Python Container**:
- Code execution (Code Interpreter, Jupyter Notebook)
- Diagrams with LaTeX (Concept Visualizer)
- Video and audio analysis (see [Video and Audio](../basic-usage/ai-tools.md#video-audio))
- Library file imports (PDF and Office files)

**Selenium Container**:
- The browser on the work screen (see [The Browser](../basic-usage/ai-tools.md#browser)), and testing the web applications Auto Forge makes
- Diagram previews (Mermaid Grapher)

**Qdrant + Embeddings Containers**:
- Library
- Monadic Chat's manual for the AI

?> To add your own containers, see [Adding Docker Containers](../advanced-topics/adding-containers.md).

## Ollama Integration (Native) :id=ollama-integration

Monadic Chat can use [Ollama](https://ollama.com) for local LLMs. Ollama runs on your computer, not in a container, and uses its GPU (Metal on macOS, CUDA on Linux and Windows). Install it from [https://ollama.com/download](https://ollama.com/download) and download models with `ollama pull <model>`. See [Using Ollama](../advanced-topics/ollama.md).

## Container Network Architecture :id=network-architecture

### Network Configuration :id=network-configuration
- **Networks**: `monadic-chat-network` and `monadic-chat-core-network` (both bridge)
- The Python and Selenium containers are on `monadic-chat-network`; the Qdrant, embeddings, Privacy and Extractor containers are on `monadic-chat-core-network`; the Ruby container is on both
- Containers on the same network reach one another by container name; the Python and Selenium containers do not reach the Qdrant, embeddings, Privacy and Extractor containers
- The Python and Selenium containers reach services that listen on this computer, such as Ollama: a service that asks for no credential answers code the AI runs

### Container Startup :id=container-dependencies
- When you press Start, Monadic Chat starts the Ruby, Python, Selenium, Qdrant, Embeddings, and Privacy containers, and the Extractor container when it is installed
- The web interface opens as soon as the Ruby container is ready; the Library and help search become available when Qdrant and Embeddings have finished starting (the first start takes longer while the embedding model loads). Help search also needs the help data, installed from **Help Data** in the **Actions** section of the settings window
- If a container an app needs has stopped, Monadic Chat starts it again when you select the app

### Shared Data Volumes :id=shared-volumes
- **Shared folder**: `~/monadic/data` is mounted at `/monadic/data` in the Ruby, Python, Selenium, and Extractor containers
- **Configuration and logs**: `/monadic/config` and `/monadic/log` are mounted only in the Ruby container
- Qdrant keeps its data in the Docker volume `monadic-chat-qdrant-data`

### Time Zone :id=time-zone
The Ruby, Python and Selenium containers follow the time zone of your computer. The dates and times the AI is given, such as today's date and when a file was changed, are your local ones, and web pages opened in the browser on the work screen can read the name of your time zone (such as `Asia/Tokyo`), as in any browser. After the time zone of your computer changes, quit and start Monadic Chat: the three containers are made again, and packages you installed by hand in the Python container are gone ([Python Container](python-container.md) tells how to keep them).

## Updates and Rebuilds :id=rebuilding-process

- After an app update, the first Start rebuilds the Ruby container (this reuses the build cache, so it is quick) and updates the other containers whose definitions changed in the update
- **Actions → Build Ruby Container** and **Actions → Build Python Container** rebuild from scratch, without the cache
- Start reports its progress in the console. A summary of each start is written to `~/monadic/log/docker_startup.log`

## Startup Health Check :id=startup-health

At Start, Monadic Chat waits until the Ruby container reports that it is healthy. If it reports a failure, Monadic Chat rebuilds the Ruby container once and starts it again; the console then shows this as an informational message.

- How long it waits is set by `START_HEALTH_TRIES` (default `20`) and `START_HEALTH_INTERVAL` (seconds, default `2`) in `~/monadic/config/env`. With neither set, it waits 40 seconds at most between its checks, which are half a second apart for the first 4 seconds and 2 seconds apart after that; with one set, the other is its default
- `FORCE_RUBY_REBUILD_NO_CACHE=true` in `~/monadic/config/env` makes every Ruby rebuild skip the cache

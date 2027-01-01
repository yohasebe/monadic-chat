# Using Ollama

## Setup

Monadic Chat connects to Ollama running on your computer, outside Docker. Ollama uses the GPU of the computer (Metal on macOS, CUDA on Linux).

### 1. Install Ollama

Download and install Ollama for your operating system:

- **macOS**: [Download from ollama.com](https://ollama.com/download/mac)
- **Windows**: [Download from ollama.com](https://ollama.com/download/windows)
- **Linux**: `curl -fsSL https://ollama.com/install.sh | sh`

### 2. Pull a Model

After installation, pull at least one model:

```bash
ollama pull <model-name>
```

Available models are listed in the [Ollama Library](https://ollama.com/library). For the tool features of Monadic Chat, choose a model with the `tools` capability; see [Model Capabilities](#model-capabilities).

The default model (see [Technical Details](#technical-details)) takes about 13 GB of memory in addition to what Docker uses; check the memory a model you choose needs on its Ollama Library page. Smaller models do not always call the tools: a reply can say that it saved a file or updated the work screen when it did not.

### 3. Start Ollama

Ollama must be running when you use the Ollama apps. On macOS and Windows, the Ollama app starts at login. On Linux, start it yourself if it is not running:

```bash
ollama serve
```

!> **Linux users**: Ollama listens only on `127.0.0.1` by default. Monadic Chat's backend runs in a Docker container and reaches the host through `host.docker.internal`, which is not `127.0.0.1` on Linux. Start Ollama with `OLLAMA_HOST=0.0.0.0 ollama serve`, or turn on **"Expose Ollama to the network"** in the Ollama app settings. This is not needed on macOS or Windows.

### 4. Start Monadic Chat

Start Monadic Chat as usual. The Ollama apps are in the Ollama group. If Ollama is not running, the apps cannot be chosen: start it, then reload the page.

## Adding Language Models

Manage models with the `ollama` command:

```bash
# List installed models
ollama list

# Pull a model
ollama pull <model-name>

# Remove a model
ollama rm <model-name>
```

Installed models appear in the model menu of the Ollama apps. The menu is read again from Ollama each time an Ollama app is chosen, so a model added while Monadic Chat is running appears when you choose the app again.

## Model Capabilities :id=model-capabilities

Monadic Chat reads each model's capabilities from Ollama's `/api/show` endpoint and adapts the interface:

| Capability | What it enables |
|------------|-----------------|
| **vision** | Image input. The image button appears only for these models. |
| **tools** | Tool calling: web search, Library search, the conversation records of Chat, and the tool features of Coding Assistant and Mail Composer. |
| **thinking** | Reasoning output, shown in the thinking panel. The Show Thinking toggle turns it on and off. |

Structured output (generation constrained by a JSON schema) works with every model.

To see a model's capabilities:

```bash
ollama show <model-name>
```

When `/api/show` gives no answer for a model, Monadic Chat guesses from the model name (for example, a name containing `thinking` is treated as a thinking model, and a name containing `vision` or `-vl` as a vision model) and treats the model as able to call tools.

?> Some models produce reasoning on every request, even when Show Thinking is off; their names often contain `thinking`. They answer more slowly. If speed matters, choose a model whose thinking can be turned off.

## Models Without Tool Calling

When the selected model does not have the `tools` capability, the sidebar shows a yellow **No tool calling** indicator. Monadic Chat sends that model no tools: web search, Library search, the conversation records of Chat and the tool features of Coding Assistant and Mail Composer do not work with it. For plain conversation, such a model works without problems.

## Available Apps

The following apps are available in the Ollama group:

| App | Description |
|-----|-------------|
| **Auto Forge** | Builds web applications and command-line tools. Needs a model with the `tools` capability. The results depend on the model, its settings and the computer it runs on. See [Auto Forge](../apps/auto_forge.md). |
| **Chat** | General conversation. Keeps the topics, people and notes of the conversation on the work screen. Accepts images when a vision model is selected. |
| **Coding Assistant** | Help with programming, including file operations in the shared folder. |
| **Mail Composer** | Help with writing emails, including file operations in the shared folder. |
| **Voice Chat** | Conversation by voice. |

These apps are defined as for the other providers. Their tool features need a model with the `tools` capability; with a model without it, they hold a plain conversation.

## Technical Details :id=technical-details

- **Default model**: the model chosen when you open an Ollama app. To change it, set `OLLAMA_DEFAULT_MODEL` in `~/monadic/config/env`.
- **Connection**: The backend connects to `host.docker.internal:11434`, and to `localhost:11434` when that fails.
- **Context length**: Ollama drops the beginning of a request longer than the context its model is loaded with. Monadic Chat uses the length set in Ollama, and asks for 16,384 tokens when that is shorter, as far as the model allows. A longer context takes more memory. For long chats and for Auto Forge, set a longer one in the Ollama app's settings or with `OLLAMA_CONTEXT_LENGTH`.
- **Model list**: The list of models is read from Ollama when the web interface loads and each time an Ollama app is chosen.

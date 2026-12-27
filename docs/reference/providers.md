# Providers & Models

Monadic Chat is a multi-provider environment: the same apps and tools run on several AI providers, so a task can be reproduced with different models and the results compared. This page is an overview and index — each linked page is the authoritative reference for its topic.

## Supported Providers

Chat providers, each with its own vendor adapter:

- **OpenAI** — chat, code generation, vision, image generation, speech-to-text, and text-to-speech
- **Anthropic Claude** — chat, code generation, and vision
- **Google Gemini** — chat, vision, image generation, video generation, music generation, speech-to-text, and text-to-speech
- **Mistral AI** — chat, code generation, vision, text-to-speech, and speech-to-text
- **Cohere** — chat, vision, and speech-to-text
- **xAI Grok** — chat, code generation, vision, image generation, video generation, text-to-speech, and speech-to-text
- **DeepSeek** — chat and vision (with a model that cannot see images, a request with an image switches to a vision model)
- **Meta** — chat, vision, image and video generation, speech recognition, and live voice conversation
- **Ollama** — chat with local models on your own machine. Ollama runs natively on the host OS (not in a Docker container); vision and tool-calling support depend on the installed model. See [Using Ollama](/advanced-topics/ollama.md).

Audio service:

- **ElevenLabs** — text-to-speech voices, Scribe speech-to-text, and ElevenLabs Music in Music Generator; not a chat provider

For providers without a native web search capability, web search is provided through the **Tavily** API — see [Comparing Providers](#comparing-providers) below.

## API Key Setup

Each cloud provider and service requires its own API key; Ollama runs on your computer and needs none (see [Using Ollama](/advanced-topics/ollama.md)). Enter keys in the **API Keys** category of the **Settings** window (**Open → Settings**) or write them directly to `~/monadic/config/env` — the panel and the file edit the same configuration. The full list of key variables is in the [Configuration Reference](/reference/configuration.md#api-keys), and the panel itself is described in [Console Panel](/basic-usage/console-panel.md).

The apps and UI options for each provider become selectable once its key is configured. You can start with a single key and add more providers later.

**Meta**: use a key of the Meta Model API, not a Muse Code subscription. The service is for people aged 18 or over and is not available in every country. Monadic Chat asks Meta not to store the replies; Meta can keep content for a time for safety checks, and publishes no period. The models offered are only those Meta says it does not train on.

What you send to have images, videos and transcripts made can also stay with Meta for a time it does not publish; a video is kept for 30 days. Meta does not allow the image or voice of a real person to be made without that person's consent, and does not offer video in the US states of Illinois and Texas.

## Choosing and Pinning Models

The model an app uses is resolved in this order (highest priority first):

1. An explicit `model` in the app's `llm` block — apps that need a fixed model pin it there
2. Environment variables in `~/monadic/config/env` — per-provider `*_DEFAULT_MODEL` variables such as `OPENAI_DEFAULT_MODEL`
3. `providerDefaults` in `model_spec.js` — the default model set shipped with the app

See [Configuration Priority](/reference/configuration.md#configuration-priority) and the `*_DEFAULT_MODEL` variable table in [Model Settings](/reference/configuration.md#model-settings).

In the web UI, the Model dropdown shows a curated list by default; the **All** toggle reveals every available model from the provider. See [Model Selection in the UI](/reference/configuration.md#model-selection-in-the-ui).

## Comparing Providers :id=comparing-providers

Several features make cross-provider comparison a first-class workflow:

- **Same app, different providers** — most basic apps are available for multiple providers, so an identical task can be run on each. See [App Availability by Provider](/basic-usage/basic-apps.md#app-availability).
- **Capability differences** — vision, tool calling, and web search support vary by provider. The [Provider Capabilities Overview](/basic-usage/basic-apps.md#provider-capabilities) table also shows which providers use native web search and which use Tavily.
- **A second opinion** — in a chat, the AI can offer to have its answer evaluated by another provider. See [A Second Opinion](/basic-usage/ai-tools.md#second-opinion).
- **Programmatic experiments via MCP** — the Conduit MCP server exposes `monadic_parallel_query` (the same prompt sent to several providers concurrently), `monadic_second_opinion` (cross-provider grading and critique), and `monadic_confidence` (agreement-based confidence assessment). See [MCP Integration](/advanced-topics/mcp-integration.md#capability-surface).

## Local and Offline Options

- **Ollama** runs open-weight models entirely on your own machine — see [Using Ollama](/advanced-topics/ollama.md).
- The **Library** (document import and RAG) uses a local Qdrant vector database with local embedding inference; importing and searching documents requires no provider API key. See [Library](/apps/knowledge-base.md) and [Vector Database](/docker-integration/vector-database.md).

# Help System

The AI reads Monadic Chat's documentation as its manual in every app that offers it (see [The Manual and Wikipedia in Apps](../basic-usage/basic-apps.md#manual-and-wikipedia)). This page describes the help data the manual is read from.

## Overview :id=overview

The documentation is converted into vectors by a multilingual embedding model that runs on your computer, and stored in Qdrant. No API key is needed to install the help data or to search it.

## Features :id=features

- **Local-only retrieval**: Both embedding inference and vector storage run on your machine; no provider API key is needed for help search
- **Multilingual**: The help data holds the English documentation; questions in Japanese and many other languages find it too, and the AI is given the names of buttons and settings in your interface language
- **Passages and pages**: A search returns passages of the pages that match, with each page's link; the AI then reads a whole page when it needs to
- **Bundled data**: The help data is built from the documentation when Monadic Chat is packaged, and ships inside the Ruby image. It is installed when you choose to
- **Public content only**: The shipped database and the installation feature use public documentation only

## Requirements :id=requirements

- Running `monadic-chat-qdrant-container` (vector storage)
- Running `monadic-chat-embeddings-container` (embedding model)

Both containers start automatically with Monadic Chat. The AI reads the manual with a model that can call tools. Installing the help data and searching it do not require an API key.

## Usage :id=usage

### Accessing Help :id=accessing-help

1. Start Monadic Chat and ensure all containers are running
2. Install the bundled data from **Help Data** in the **Actions** section of the settings window. It works without an API key
3. Once installation is complete, ask questions about Monadic Chat in any app that offers the manual, in any language

The help data is opt-in: starting or rebuilding Monadic Chat does not install or replace the help data. **Help Data** shows the installation status and progress. When the help data is not installed, the main window says so after startup.

When the bundled data is newer than the installed data, **Help Data** offers an update. Use its update button to replace the installed help data; the installed help stays searchable until the replacement begins. When the version of the installed data cannot be verified, it asks you to reinstall.

The install, update, reinstall, and retry buttons start their operation without a confirmation dialog. Help search is unavailable during replacement. **The Library and the chat history are left as they are.** If installation fails, try again from **Help Data**.

### Common Questions :id=common-questions

- "How do I generate graphs?" → The AI reads the pages on Math Tutor and Mermaid Grapher
- "How can I work with PDFs?" → The AI reads how to keep a PDF in the Library
- "What can you do on the work screen?" → The AI reads [What the AI Can Use](../basic-usage/ai-tools.md)

## Building the Help Database :id=building-help-database

The help data ships with each release, so users do not build it. Developers regenerate it with:

```bash
# Build the help database from docs/* (this is what ships)
rake help:build

# Rebuild from scratch (deletes existing dump first)
rake help:rebuild

# Show statistics for the current dump
rake help:stats

# Print the path of the database dump
rake help:export

# Developers only: also index docs_dev/*. The resulting dump is rejected
# by packaging and the help data installer.
rake help:build_internal
```

The build pipeline starts the embeddings container if it is not already running, processes documentation files, and writes a JSON dump to `docker/services/ruby/help_data/help_db.json`. This dump is baked into the Ruby Docker image at build time.

## Architecture :id=architecture

### Storage :id=storage

Help data is stored locally in Qdrant, separately from the Library and the chat history. The index covers both complete documents and their text fragments so searches can return relevant sections. Updating help data replaces only the help index.

### Build-Time Pipeline :id=build-time-pipeline

1. **Documentation processing**:
   - `rake help:build` runs `scripts/utilities/process_documentation.rb`
   - The script chunks each markdown file (default 1500 chars per chunk, 200 chars of overlap), between lines, so that lists, tables and code keep their form
   - The page's title and headings are kept with each fragment and searched with its text

2. **Embedding generation**:
   - Each chunk is sent to the embeddings container as a "passage"
   - The service adds the `passage:` prefix the model expects and returns L2-normalized 768-dimensional vectors
   - Each document also gets a vector that is the mean of its items' vectors

3. **JSON dump output**:
   - The processed data is written to `docker/services/ruby/help_data/help_db.json`
   - The Ruby Docker image bakes the dump in at build time

### Runtime Pipeline :id=runtime-pipeline

1. **Installation**:
   - The user starts installation from **Help Data** in the settings window
   - Monadic Chat checks the bundled data, replaces the previous help index, and verifies the result
   - Search becomes available after installation completes; later starts use the installed data
   - Newer bundled data is offered as an update and is installed only when the user chooses to

2. **Search**:
   - User questions are embedded with the `query:` prefix using the same model
   - Qdrant returns the most similar items via HNSW search
   - The AI gets at most two passages of a page and a limited number of characters per search, and searches at most three times per message; it reads a whole page by its path

## Configuration Variables :id=configuration-variables

These variables are read from `~/monadic/config/env`.

Used by the installation:

- `HELP_DATA_DUMP`: The JSON dump used by the installation (default: `/monadic/help_data/help_db.json` inside the Ruby container). Changing the path does not install the data, and a path in the shared folder is ignored

Used only when building the help data with `rake help:build`:

- `HELP_CHUNK_SIZE`: Characters per chunk (default: 1500). The embedding model reads 512 tokens: the rest of a longer chunk is not searched
- `HELP_OVERLAP_SIZE`: Characters shared by adjacent chunks (default: 200)

Example:
```
HELP_CHUNK_SIZE=1000
```

## Development :id=development

### Adding Documentation :id=adding-documentation

1. Add or modify markdown files in the `docs/` directory
2. Run `npm run build:names` to update the names of buttons and settings given with the manual
3. Run `rake help:build` to regenerate the JSON dump
4. Rebuild and recreate the Ruby container so it uses the new dump
5. Open **Help Data** in the settings window and install or update the help data

Rebuilding alone does not change the running help database. Internal notes under `docs_dev/` are excluded from the shipped database. `rake help:build_internal` generates a development dump, but both packaging and the help data installer reject internal content, including when `DEBUG_MODE=true`.

### Processing Details :id=processing-details

- **Section parsing**: Markdown headings of all six levels are tracked, and chunks carry their hierarchical heading path. A heading's `:id=` becomes the link to its section
- **Changelog**: only the newest release is included
- **Language filtering**: When processing English docs, files under `/ja/`, `/zh/`, `/ko/` are excluded so each language is built separately
- **Internal docs**: `docs_dev/*.md` is included only by `rake help:build_internal`. `rake help:build` passes `--public-only`, which wins over `DEBUG_MODE` so a developer environment cannot leak internal docs into a release dump

## Performance Notes :id=performance-notes

### Search Quality :id=search-quality

- Ask with specific terms for better matches

## Limitations :id=limitations

- The AI reads the manual with a model that can call tools, which needs its provider's API key (or Ollama); installation and search require no API key
- Search quality differs between languages

## Troubleshooting :id=troubleshooting

### Common Issues :id=common-issues

1. **Help search is unavailable or returns no results**
   - Check the status under **Help Data** in the settings window and install or reinstall if it asks you to
   - Wait for an active installation to finish; if it fails, try again
   - Verify both containers are running: `docker ps | grep -E 'qdrant|embeddings'`

2. **Poor search results**
   - Install an available help data update
   - Check whether the documentation has enough detail to answer the question
   - For documentation developers, adjust chunk size, regenerate the dump with `rake help:rebuild`, and follow [Adding Documentation](#adding-documentation) to install it

3. **Build fails with "embeddings_service did not become ready"**
   - Verify that the embeddings image was built: `docker images | grep monadic-embeddings`
   - Inspect container logs: `docker logs monadic-chat-embeddings-container`
   - Wait for the model to finish loading before retrying the build

4. **Help Data asks for an action**
   - Open **Help Data** in the settings window
   - Install if no data is installed, update when offered, or reinstall if the previous version cannot be verified
   - Restarting or rebuilding the container does not replace the help data; use the button under **Help Data**

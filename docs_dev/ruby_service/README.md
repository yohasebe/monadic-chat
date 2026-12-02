# Ruby Service Documentation

This section contains internal documentation for Monadic Chat's Ruby backend service.

## Contents

### Architecture
- [Monadic Architecture](monadic_architecture.md) - Core service architecture overview
- [Model Specification Maintenance](modelspec_extension_architecture.md) - Maintaining `model_spec.js` and its Ruby accessors

### Development
- [Development Guide](development.md) - Ruby service development workflow
- [Path Handling Guide](path_handling_guide.md) - File path management patterns
- [Streaming Best Practices](streaming_best_practices.md) - Server-Sent Events and streaming implementation

### Features
- [Language Aware Apps](language_aware_apps.md) - Multi-language application support
- [Thinking/Reasoning Display](thinking_reasoning_display.md) - Internal reasoning process visualization
- [Progressive Tool Disclosure](progressive_tool_disclosure.md) - Dynamic tool availability management
- [The Manual and Wikipedia Tools](manual_and_wikipedia_tools.md) - Help database, build tasks and the two source tool groups
- [The Second Opinion Tool](second_opinion_tool.md) - Offer, acceptance and evaluation of a second opinion in chats
- [Apps Tools Inventory](apps_tools_inventory.md) - Comprehensive inventory of shared tool groups and custom tools across all apps

### Testing
- [Testing](testing/) - Ruby service testing documentation

### Vendors
- [Vendors](vendors/) - Provider adapter behavior

### Apps
- [Apps](apps/) - Application-specific documentation

### Scripts
- [Scripts](scripts/) - Utility scripts documentation

### API Documentation
- [Docs](docs/) - Notes on individual components

## Overview

The Ruby service is the core backend of Monadic Chat, a Sinatra (Rack) application served by Falcon. Key components include:

- **Rack Application** (`config.ru`, `lib/monadic.rb`) - HTTP/WebSocket server
- **WebSocket Server** (`lib/monadic/utils/websocket.rb` + `websocket/` sub-modules) - Real-time bidirectional communication
- **Vendor Adapters** (`lib/monadic/adapters/vendors/`) - AI provider integrations
- **MDSL Engine** (`lib/monadic/dsl.rb`) - App definition language processor
- **Applications** (`apps/`) - Built-in apps

## Key Technologies

- **Sinatra / Rack** - Web application framework
- **Falcon** - Async-based web server (one process: `-n 1` in the container, `--count 1` in development)
- **Async** - Asynchronous I/O framework
- **Async::WebSocket** - WebSocket support for Async
- **Qdrant** - Vector database for embeddings, with a local embeddings service (`multilingual-e5-base`)

## Related Documentation

Core systems:
- [Logging](/logging.md)
- [Error Handling](/error_handling.md)
- [WebSocket Progress Broadcasting](/websocket_progress_broadcasting.md)
- [Token Counting](/token_counting.md)
- [Type Conversion Policy](/type_conversion_policy.md)

See also:
- `docs/advanced-topics/code_structure.md` - Public code organization reference
- `docs_dev/developer/development_workflow.md` - Development best practices

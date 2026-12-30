# Monadic Chat Internal Documentation

## Overview

This is the internal developer documentation for Monadic Chat. It contains technical details about the implementation, architecture, and development workflow that are not relevant to end users.

**For user-facing documentation**, see the [Public Documentation](https://yohasebe.github.io/monadic-chat/).

## Documentation Structure

### Getting Started
New to the codebase? Start here:
- **[Debug Mode & Local Docs](server-debug-mode.md)** - How to run the development server and access local documentation
- **[Docs Link Checker](docs-link-checker.md)** - Validate all documentation links to prevent 404 errors
- **[CHANGELOG Style](changelog_style.md)** - How release entries are written
- **[Common Issues](common-issues.md)** - Troubleshooting guide for common development problems

### Architecture
High-level system design and component relationships:
- **[Docker Architecture](docker-architecture.md)** - Container orchestration and service configuration
- **[Docker Build Caching](docker-build-caching.md)** - Build optimization and caching strategies
- **[Electron Build](electron-build.md)** - Desktop app packaging for all platforms
- **[Frontend Architecture](frontend/)** - JavaScript architecture and UI components

### Core Systems
Implementation details of key features:
- **[System Prompt Injection](system_prompt_injection.md)** - Unified dynamic prompt augmentation system
- **[Logging](logging.md)** - Debug and trace logging configuration
- **[Error Handling](error_handling.md)** - Error detection and recovery strategies
- **[WebSocket Progress Broadcasting](websocket_progress_broadcasting.md)** - Real-time progress updates
- **[Token Counting](token_counting.md)** - Token usage tracking and optimization
- **[Type Conversion Policy](type_conversion_policy.md)** - Data type handling conventions

### Testing & Quality
Test infrastructure and procedures:
- **[Test Runner](test_runner.md)** - Unified test runner documentation
- **[Test Quick Reference](test_quickref.md)** - Quick reference for running tests
- **[Testing Guide](testing.md)** - Testing philosophy and best practices
- **[Anti-Pattern Lints](developer/anti_pattern_lints.md)** - CI lint rules and the safe helpers they pair with
- **[Tool Dispatch](developer/tool_dispatch.md)** - Which tool calls run and how they are called

### Feature Documentation
In-depth documentation of specific features:
- **[Auto Forge Internals](auto_forge_internals.md)** - Auto Forge architecture: projects, the check of a page, running an application
- **[SSOT Normalization](ssot_normalization_and_accessors.md)** - Model specification normalization

### Frontend & Backend
Component-specific documentation:
- **[Frontend](frontend/)** - JavaScript modules and UI components
- **[Safe WebSocket Send](frontend/safe_ws_send.md)** - The one way to send WebSocket messages
- **[Status Bar](frontend/status_bar.md)** - What the line at the foot of the page shows
- **[Header Menus](frontend/header_menus.md)** - The header's menus and the speech settings by the message box
- **[Backend](ruby_service/)** - Ruby service implementation
- **[Python Service](python_service/)** - Python service (JupyterLab & tools)
- **[MDSL](mdsl/)** - Monadic DSL documentation

## Documentation Guidelines

### Internal vs External Documentation

**Use Internal docs (`docs_dev/`) for:**
- Implementation details, mechanisms, and rules in force (no history or design rationale)
- Internal APIs and data flows
- Development workflows and debugging
- Test procedures and infrastructure

**Use External docs (`docs/`) for:**
- User-facing features and functionality
- Installation and setup instructions
- Basic usage guides and tutorials
- Public API documentation
- User troubleshooting guides

### Keeping Documentation Current

All documentation should reflect the **current implementation only**:

- **No historical content** - Don't document past changes, old behaviors, or migration notes
  - Exception: `CHANGELOG.md` is the only place for version history
  - Remove phrases like "Previously...", "Changed from...", "Used to be..."

- **No future content** - Don't document planned features, TODOs, or unresolved issues
  - Keep future enhancements in the git-ignored `tmp/memo/`, not in the repository
  - Remove "Future Enhancements", "TODO", "Coming soon", "Planned features" sections
  - Remove "not yet implemented", "under development" notes

- **Current state only** - Describe what exists now, not what was or will be
  - Known limitations are OK (they describe current constraints)
  - Experimental features should not be in stable documentation

- **Active maintenance** - Update docs as you change code, removing obsolete content

- **Single source of truth** - Each topic has one authoritative document

### Content Placement

**Internal docs (`docs_dev/`):**
- ✅ Implementation details, mechanisms, and rules in force
- ✅ Technical constraints and current limitations
- ✅ Development workflows and debugging guides
- ❌ TODO items, unresolved issues, pending decisions
- ❌ Future enhancements, work-in-progress proposals

**Temporary notes (`tmp/memo/`):**
- ✅ Future enhancement ideas
- ✅ TODO lists and unresolved issues
- ✅ Implementation ideas being explored
- ✅ Work-in-progress notes
- **Lifecycle**: Delete or migrate to proper docs once resolved

**Public docs (`docs/`):**
- ✅ User-facing features and stable APIs
- ✅ Usage guides and tutorials
- ✅ Known limitations that affect users
- ❌ Implementation details
- ❌ Development workflows
- ❌ Experimental or unstable features

## Local Documentation Access

When running in debug mode (`rake server:debug`), both internal and external documentation are available locally:
- Internal docs: http://localhost:4567/docs_dev/
- External docs: http://localhost:4567/docs/

See **[Debug Mode & Local Docs](server-debug-mode.md)** for details.

## Quick Links

- [Public Documentation](https://yohasebe.github.io/monadic-chat/) - User-facing docs
- [GitHub Repository](https://github.com/yohasebe/monadic-chat) - Source code
- [Common Issues](common-issues.md) - Troubleshooting for developers
- [Test Runner](test_runner.md) - How to run tests

## Note

This documentation is in active development alongside the codebase. If you find any discrepancies between the docs and the code, the code is the source of truth. Please update the docs to match!

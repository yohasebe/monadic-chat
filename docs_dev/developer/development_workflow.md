# Development Workflow

This document provides guidelines for developers contributing to the Monadic Chat project.

?> This document is for developers of Monadic Chat itself, not for developers of Monadic Chat applications.

## Testing :id=testing

### Running Tests :id=running-tests

```bash
# Ruby specs (run from docker/services/ruby)
rake spec

# Run JavaScript tests
npm test
```

### Test Structure :id=test-structure
- JavaScript tests: `test/frontend/`
- Ruby tests: `docker/services/ruby/spec/`
- No-mock UI tests live under `test/frontend/no-mock/`; run them with `npm run test:no-mock` (see `docs_dev/frontend/no_mock/README.md` for setup details).

!> **Important:** Do not place test scripts in `apps/{app_name}/test/` directories

#### All Tests
```bash
rake test  # Ruby, JavaScript and Python tests
```

### Test Organization :id=test-organization

Tests are organized to minimize duplication and improve maintainability:

- **Unit Tests** (`spec/unit/`): Fast, isolated tests with no external dependencies
- **Integration Tests** (`spec/integration/`): 
  - `app_helpers_integration_spec.rb` - Helper modules and app functionality
- **System Tests** (`spec/system/`): App validation and MDSL verification
- **E2E Tests** (`spec/e2e/`): Full workflow tests with real API calls

## Debug System :id=debug-system

Monadic Chat uses a unified debug system controlled via configuration variables in `~/monadic/config/env`:

### Debug Categories :id=debug-categories
- `all`: All debug messages
- `app`: General application debugging
- `embeddings`: Text embeddings operations
- `tts`: Text-to-Speech operations
- `drawio`: DrawIO grapher operations
- `ai_user`: AI user agent
- `web_search`: Web search operations (includes Tavily)
- `api`: API requests and responses
- `mdsl`: MDSL loading

### Debug Levels :id=debug-levels
- `none`: No debug output (default)
- `error`: Only errors
- `warning`: Errors and warnings
- `info`: General information
- `debug`: Detailed debug information
- `verbose`: Everything including raw data

### Usage Examples :id=debug-usage-examples

Add these settings to your `~/monadic/config/env` file:

```
# Enable web search debug output
MONADIC_DEBUG=web_search
MONADIC_DEBUG_LEVEL=debug

# Enable multiple categories
MONADIC_DEBUG=api,web_search,mdsl

# Enable all debug output
MONADIC_DEBUG=all
MONADIC_DEBUG_LEVEL=verbose

# API debugging
MONADIC_DEBUG=api
```

### Error Handling :id=error-handling-improvements
- **Error Pattern Detection**: System automatically detects repeated errors and stops after 3 similar occurrences
- **UTF-8 Encoding**: All responses are properly handled with fallback encoding replacement
- **Infinite Loop Prevention**: Tool calls are limited to prevent "Maximum function call depth exceeded" errors
- **Graceful Degradation**: Missing API keys result in clear error messages, not crashes

## MDSL Development Tools :id=mdsl-development-tools

### MDSL Development Best Practices :id=mdsl-best-practices

#### File Structure
Apps are defined in MDSL (Monadic Domain Specific Language):

- **App Definition**: `app_name_provider.mdsl` (e.g., `chat_openai.mdsl`)
- **Tool Implementation**: `app_name_tools.rb` (e.g., `chat_tools.rb`)
- **Shared Constants**: `app_name_constants.rb` (optional)

#### Tool Implementation Pattern

When developing MDSL applications, always implement the facade pattern for custom tools:

```ruby
# app_name_tools.rb
class AppNameProvider < MonadicApp
  def custom_method(param:, options: {})
    # 1. Input validation
    raise ArgumentError, "Parameter required" if param.nil?
    
    # 2. Call underlying implementation
    result = perform_operation(param, options)
    
    # 3. Return structured response
    { success: true, data: result }
  rescue StandardError => e
    { success: false, error: e.message }
  end
end
```

#### Empty Tools Block Issue

**Important**: Empty `tools do` blocks in MDSL files can cause "Maximum function call depth exceeded" errors. Always either:

1. **Define tools explicitly** in the MDSL file:
```ruby
tools do
  define_tool "fetch_text_from_pdf", "Extract text from PDF" do
    parameter :pdf, "string", "PDF filename", required: true
  end
end
```

2. **Create a companion tools file** that inherits standard tools:
```ruby
# app_name_tools.rb
class AppNameProvider < MonadicApp
  # Inherits standard tools from MonadicApp
end
```

#### Common Development Issues

**Missing Method Errors:**
- Symptom: `undefined method 'method_name' for an instance of AppName`
- Solution: Create facade methods in `*_tools.rb` file with proper validation

**Maximum function call depth exceeded:**
- Symptom: Error when running app with empty `tools do` block
- Solution: Add explicit tool definitions or create `*_tools.rb` file


**Tool Verification:**
```bash
# Check if tools are properly implemented in Ruby
grep -n "def " apps/your_app/your_app_tools.rb

# Verify tool definitions in MDSL
grep -A5 "tools do" apps/your_app/your_app_provider.mdsl
```

#### Provider-Specific Considerations :id=provider-considerations

- **Function Limits**: Up to 20 function calls per turn
- **Code Execution**: All providers use `run_code` for code execution
- **Array Parameters**: OpenAI requires `items` property for array parameters

## Setup Scripts :id=managing-setup-scripts

`~/monadic/config/pysetup.sh` and `~/monadic/config/rbsetup.sh` run at the end of the Python and Ruby image builds. They are passed as BuildKit secrets: `docker build --secret id=pysetup|rbsetup,src=…`, and for compose builds `secrets: … environment: MONADIC_PYSETUP_CONTENT` / `MONADIC_RBSETUP_CONTENT`, set only around `compose build`. Nothing is copied into the repository or the build context, so there is nothing to reset before committing. See `docs_dev/docker-build-caching.md`.

## Development Environment Setup :id=development-environment-setup

### Running Monadic Chat for Development :id=running-for-development

For development purposes, you can run Monadic Chat without the Electron app using one of three methods:

#### Method 1: Rake with Auto-start (Recommended for Initial Setup)

```bash
rake server:debug
```

This command:
- Starts Docker Desktop if needed and waits for the Docker daemon
- Performs comprehensive setup: API key checks, vendor asset downloads, process cleanup
- Starts the server in debug mode with `EXTRA_LOGGING=true`
- Does NOT start the Ruby container - uses host Ruby runtime instead
- Starts the existing Qdrant, embeddings, Python and Selenium containers
- Loads custom apps and helpers from the shared folder only when the shell sets `MONADIC_LOAD_USER_CODE=true`
- Uses files from `docker/services/ruby/` directly on the host
- Serves the web UI at `http://localhost:4567`, to a browser that was let in: open it with `rake server:open` (the address typed into a browser that was not let in, or was let in before the server started again, is refused)

**Best for:**
- First time starting the development server
- Starting from a clean state
- When you want everything automated

#### Method 2: Shell Script (Recommended for Development)

```bash
./bin/dev_server.sh
```

This is the **recommended method for day-to-day development**:
- Simple and fast startup
- Includes Docker daemon check for safety
- No extra setup steps (assumes Docker Desktop is already running)
- Direct execution without Rake overhead

**Best for:**
- Regular development workflow
- When Electron app is already running
- Quick server restarts during development

**Prerequisites:**
- Docker Desktop must be running (either via Electron app or manually)
- Run `electron .` in another terminal first, or ensure Docker Desktop is started manually

#### Method 3: Skip Docker Check (Advanced)

```bash
SKIP_DOCKER_CHECK=true ./bin/dev_server.sh
```

Fastest startup by skipping Docker daemon verification.

**Best for:**
- Repeated restarts during debugging
- When you're certain Docker is running
- High-frequency development iterations

**Warning:** Only use when Docker Desktop is definitely running.

### Recommended Development Workflow

**Initial Setup:**
```bash
# Terminal 1: Start Electron (leave running)
electron .

# Terminal 2: Start development server
./bin/dev_server.sh
```

**During Development:**
```bash
# Terminal 2: Restart server as needed
Ctrl+C                    # Stop server
./bin/dev_server.sh       # Restart quickly
```

**Or use the all-in-one approach:**
```bash
# Single terminal (Electron auto-starts in background)
rake server:debug
```

### What This Setup Provides

This setup allows you to:
- Edit Ruby code and see changes immediately without rebuilding containers
- Use your local Ruby development tools (debuggers, linters, etc.)
- Test changes quickly in the browser interface
- Keep other required services running in containers

### Local Development with Containers :id=local-development-containers
When developing locally while using container features:
- **Ruby container**: Can be stopped to use local Ruby environment
- **Other containers**: Must remain running for apps that depend on them
- **Python container**: Required for apps like Concept Visualizer that use LaTeX
- **Syntax Tree**: Runs the `rsyntaxtree` command on the host (see `docs_dev/common-issues.md`)
- **Paths**: Automatically adjusted via `Monadic::Utils::Environment` module

### Testing Apps with Container Dependencies :id=testing-container-dependencies
For apps that require specific containers (e.g., Concept Visualizer needs Python container for LaTeX):
1. Ensure required containers are running: `./docker/monadic.sh check`
2. If developing locally, stop only the Ruby container
3. Run your local Ruby code - it will communicate with other running containers
4. Container paths (`/monadic/data`) are automatically mapped to host paths (`~/monadic/data`)

### Docker Compose Project Consistency :id=docker-compose-consistency
When working with Docker Compose commands, always use the project name flag to ensure consistency:
```bash
docker compose -p "monadic-chat" [command]
```
This is especially important for packaged Electron apps to maintain proper container management.


## For Users :id=for-users

Users who want to customize their containers should place custom scripts in:
- `~/monadic/config/pysetup.sh` for Python customizations
- `~/monadic/config/rbsetup.sh` for Ruby customizations

These scripts run when the images are built on the computer; they stay in `~/monadic/config` and are not kept in the images.

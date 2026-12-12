#!/bin/bash

# Development server launcher for Monadic Chat
# This script starts support containers and runs the Ruby server locally
#
# PREREQUISITES:
#   Docker Desktop must be running before executing this script.
#
#   RECOMMENDED: Run 'electron .' in another terminal first, which will
#   automatically start and manage Docker Desktop. Then run this script.
#
#   Alternatively: Start Docker Desktop manually from Applications, wait
#   for it to fully initialize, then run this script.

set -e  # Exit on error

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
RUBY_DIR="$PROJECT_ROOT/docker/services/ruby"

echo "Starting Monadic Chat development server..."
echo

# Check if Docker daemon is responding (unless SKIP_DOCKER_CHECK is set)
if [ -z "$SKIP_DOCKER_CHECK" ]; then
  if ! docker info > /dev/null 2>&1; then
    echo "========================================================================"
    echo "⚠️  Docker daemon is not responding"
    echo "========================================================================"
    echo
    echo "RECOMMENDED: Run 'electron .' in another terminal to manage Docker."
    echo "Then run this script again."
    echo
    exit 1
  fi

  echo "✅ Docker daemon is responding"
  echo
else
  echo "⏭️  Skipping Docker daemon check (SKIP_DOCKER_CHECK is set)"
  echo
fi

# Stop Ruby container if running (we'll run it locally)
if docker ps -a --format '{{.Names}}' | grep -q '^monadic-chat-ruby-container$'; then
  echo "Stopping Ruby container (will run locally instead)..."
  docker container stop monadic-chat-ruby-container > /dev/null 2>&1 || true
fi

# Start support containers
SUPPORT_CONTAINERS=(
  "monadic-chat-qdrant-container"
  "monadic-chat-embeddings-container"
  "monadic-chat-python-container"
  "monadic-chat-selenium-container"
)

for container in "${SUPPORT_CONTAINERS[@]}"; do
  if docker ps -a --format '{{.Names}}' | grep -q "^${container}$"; then
    if ! docker ps --format '{{.Names}}' | grep -q "^${container}$"; then
      echo "Starting ${container}..."
      docker container start "$container"
    else
      echo "✓ ${container} is already running"
    fi
  else
    echo "⚠️  ${container} does not exist. Run 'electron .' and press Start to build containers first."
  fi
done

echo
echo "========================================================================"
echo "Starting local Falcon server in DEBUG mode..."
echo "🔧 Debug features enabled:"
echo "   - Static file caching disabled (changes reflect immediately)"
echo "   - Extra logging enabled"
echo "   - Local documentation available"
echo
echo "Open the application in the browser with: rake server:open"
echo "Press Ctrl+C to stop the server"
echo "========================================================================"
echo

# Change to Ruby directory and start Falcon server
cd "$RUBY_DIR"

# Set macOS fork safety environment variable for Falcon
export OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES

# Enable debug mode for static file cache control
export DEBUG_MODE=true

# The server takes requests that carry a secret only. Started here, without
# the app, it gets a new one for this run, kept in the state folder for this
# user only. The file stays after the server stops: the next start replaces
# it, and nothing takes the old one.
mkdir -p "$HOME/monadic/state"
MONADIC_APP_SECRET_FILE="$HOME/monadic/state/app-secret"
export MONADIC_APP_SECRET_FILE
ruby -r ./lib/monadic/utils/local_request_gate -e 'Monadic::Utils::LocalRequestGate::AppSecret.make(ARGV[0])' "$MONADIC_APP_SECRET_FILE"

# Start Falcon in foreground with single worker for debugging (allows Ctrl+C to stop gracefully)
exec bundle exec falcon serve -b http://127.0.0.1:4567 -c config.ru --count 1

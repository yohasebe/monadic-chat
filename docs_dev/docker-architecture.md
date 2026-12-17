# Docker Architecture & Container Management

## Container Structure

Monadic Chat uses multiple Docker containers for different functionalities.
The authoritative service set is the `docker/services/` directory (one
subdirectory per service, each with its own Dockerfile + compose file,
included from `docker/services/compose.yml`):

- **Ruby** (`monadic-chat-ruby-container`): Main application server (Falcon/Rack, one worker)
- **Qdrant** (`monadic-chat-qdrant-container`): Vector database for embeddings (Help system, the Library)
- **Embeddings** (`monadic-chat-embeddings-container`): Local embedding service (`multilingual-e5-base`)
- **Python** (`monadic-chat-python-container`): JupyterLab, Python tools & script execution
- **Selenium** (`monadic-chat-selenium-container`): Web automation for capture/search
- **Privacy** (`monadic-chat-privacy-container`): finds names for Anonymization (word tables)
- **Extractor** (`monadic-chat-extractor-container`): Document extraction service (Docling + RapidOCR)

Native Ollama is not a container: the Ruby service reaches the host's
Ollama via `host.docker.internal:11434`.

### Packages used by chat code

`Workspace::Packages` checks the caller’s chat, epoch and permission and locks the ledger workspace during setup and installation. The Python image creates a system-site-packages venv at the final path under `.packages/py`. The owner record binds the folder to the chat and workspace. The image ID keys the runtime cache. A compatible Python build change refreshes the copied interpreters in place. An incomplete venv or a change in Python major/minor version, SOABI or CPU architecture rebuilds only `py`. The tool result asks the AI to reinstall Python packages. Cleanup removes retired environments after the completion marker is written and resumes on the next setup after an interruption.

Only chat code and shell runs, including parallel and Live runs, and the language package installers receive the chat environment. It includes the venv, Ruby gems when available, and the npm global prefix. This selects defaults for a process. Code can still write shared files. Bundled tools and apt use the image environment. Only validated calls to `lib_installer` mark an installation attempt. The terminal keeps the package manager when known.

### Storage and inference containers

`monadic-chat-qdrant-container` does storage only (the Qdrant image).
`monadic-chat-embeddings-container` does inference only (Python and
sentence-transformers, with the embedding model baked into the image).
Both are base services. Stateless ML inference runs in its own container,
as the Privacy container does.

## Container Lifecycle

### Development Mode (`rake server:debug`)
- Ruby container NOT used (local Ruby environment; the Ruby container is stopped)
- Peer containers (Qdrant, embeddings, Python, etc.) started as needed
- Useful for Ruby code iteration

### Production Mode
- All containers managed by Docker Compose (`docker/services/compose.yml`)
- Ruby app runs inside the Ruby container

### Container Startup (Compose Profiles)

Start runs `docker compose … ${ALL_PROFILES_UP} up -d`. `ALL_PROFILES_UP` is
`python` and `selenium`, plus `privacy` when `PRIVACY_FILTER` is not false
(default true) and `extractor` when `EXTRACTOR_SERVICE` is true.

| Container | Profile | Started |
|-----------|---------|---------|
| Ruby | (none) | At Start |
| Qdrant | (none) | At Start (base service) |
| Embeddings | (none) | At Start (base service) |
| Python | `python` | At Start |
| Selenium | `selenium` | At Start |
| Privacy | `privacy` | At Start when `PRIVACY_FILTER` is not false |
| Extractor | `extractor` | At Start when `EXTRACTOR_SERVICE=true` |

When an app needs a service that is not running, it is started on demand.
The `ContainerDependencies` module (`lib/monadic/utils/container_dependencies.rb`) determines
which services each app needs based on MDSL settings (tool groups, jupyter flag).

Manual startup: `monadic.sh ensure-service <name>` (e.g. `python`, `selenium`, `privacy`)

**Exception — Full lifecycle operations include all profiles**: `build` (Build All), `update`,
`down_docker_compose`, `stop_docker_compose`, and `remove_containers` must operate on every
service regardless of on-demand startup. Two profile sets exist (defined once at the top of
`monadic.sh`; consult those definitions for the current lists): `ALL_PROFILES_UP` is
flag-gated and used for start/build/pull, while `ALL_PROFILES_DOWN` is unconditional and used
for stop/down/remove — feature flags gate startup, never teardown, so a container started
while a flag was on is still stopped after the flag is turned off.
`docker/services/ruby/spec/unit/compose_profile_completeness_spec.rb` pins both sets against the `profiles:` keys
in the compose files.

### Prebuilt Service Images (ghcr.io)

The **embeddings**, **privacy**, **extractor**, **selenium**, and
**qdrant** images are NOT built locally: they are published as multi-arch
(linux/amd64 + linux/arm64) manifests to ghcr.io by
`.github/workflows/publish-images.yml` and pulled on demand. Their content is user-independent: language and OCR
selection are runtime environment variables (`PRIVACY_LANGS` /
`EXTRACTOR_LANGS` / `EXTRACTOR_OCR`, injected via compose `environment:`). The **python** default image (all install options off) is also
published and doubles as the `--cache-from` source for option-enabled
local builds. qdrant is a version-pinned mirror of the upstream image
(see `docker/services/qdrant/Dockerfile` for the pin and bump procedure).
User machines pull service images only from ghcr.io; Docker Hub is used
only for the base images of the local Ruby and option-enabled Python builds.

Key mechanics:

- The services' `compose.yml` files declare `image: ghcr.io/yohasebe/monadic-<name>:latest`
  with **no `build:` section**, so every `docker compose up` / `pull` path
  (production start, `ensure-service`, rake test/help tasks) pulls instead
  of building. Layer-diff downloads make refreshes cheap.
- `monadic.sh ensure-service embeddings|privacy|extractor|qdrant|selenium`
  pulls the image when missing before reporting `*_NOT_BUILT`.
- `build_privacy_container` / `build_extractor_container` pull in
  production and build locally only in development (`MONADIC_DEV=true`),
  via the per-service `compose.build.yml` overlay. The overlay resolves
  its build context through `MONADIC_ROOT_DIR` (exported by `monadic.sh`)
  because relative paths in `-f` overlay files resolve against the first
  compose file's directory, which varies between invocation paths.
- The full build (`build_docker_compose`) pulls embeddings, qdrant and
  selenium (+ privacy/extractor when enabled) before building the
  locally-built images with `--no-cache`, and the image verification step
  fails the build when a required pull did not produce an image.
- Tag policy: only dev pushes build. They publish `:dev`, which dev-branch
  CI consumes (`MONADIC_IMAGE_TAG=dev` in specs.yml), and `:dev-<commit sha>`,
  which stays with that commit. `:latest` (the default consumed by user
  installs) and the version tag move only through `workflow_dispatch`,
  which copies a checked `:dev-<sha>` manifest unchanged (see
  `docs_dev/release_procedure.md`, Service images). Main pushes publish
  nothing. Users can pin or switch tags via `MONADIC_IMAGE_TAG` in
  `~/monadic/config/env`.
- The ghcr.io packages must be public for anonymous pulls to work.
- `remove_legacy_prebuilt_images` (called on start) deletes local
  `yohasebe/monadic-privacy|embeddings|extractor`, `yohasebe/selenium` and
  `qdrant/qdrant` images.

### Restart Policies

All containers use the Docker default restart policy (`no`): lifecycle is
owned by Electron/Compose, which also avoids blocking Docker Resource
Saver. On-demand containers have no independent lifecycle.

### Python image build (verified promotion)
- Rebuild is invoked via `docker/monadic.sh build_python_container`.
- No install options and no `~/monadic/config/pysetup.sh`: the prebuilt `ghcr.io/yohasebe/monadic-python` image is pulled. Otherwise it is built locally with `--cache-from` that image; `--no-cache` only with `FORCE_REBUILD`.
- Build (or pull) to a temporary tag → health checks → retag only on success. `pysetup.sh` (and `rbsetup.sh` for Ruby) reach the build as BuildKit secrets; see [Docker Build Caching](docker-build-caching.md).
- On failure, the current image is preserved.
- Logs are overwritten on each build: `~/monadic/log/docker_build_python.log`, `python_health.json`, `python_meta.json`.

## Container Commands

```bash
# View running containers
docker ps | grep monadic

# View container logs
docker logs monadic-chat-ruby-container -f

# Enter container shell
docker exec -it monadic-chat-ruby-container /bin/bash

# Restart specific container
docker restart monadic-chat-python-container

# Clean rebuild (compose)
docker compose --project-directory docker/services -f docker/services/compose.yml down
docker compose --project-directory docker/services -f docker/services/compose.yml build --no-cache
docker compose --project-directory docker/services -f docker/services/compose.yml up -d
```

## Volume Mounts

- `~/monadic/data` → `/monadic/data` (shared data)
- `~/monadic/config` → `/monadic/config` (API keys, settings)
- `~/monadic/log` → `/monadic/log` (logs)
- The engine's socket → `/var/run/docker.sock` (Ruby only; `monadic.sh` sets `MONADIC_DOCKER_SOCK` from the engine). The Ruby service runs with `security_opt: label=disable` because an engine that applies SELinux labels (Podman) otherwise blocks it from that socket, and the socket already gives it the engine, so the label confines nothing more.

## Port Mappings (defaults)

Host-published ports (see each service's `compose.yml` for the authoritative list):

- 4567: Ruby web server
- 8889: JupyterLab (Python container)
- 7900: noVNC (WebDriver 4444 and the VNC server are reached only inside the container network)
- 11434: Ollama API (native on host, not a container)

Qdrant, embeddings, Privacy, and Extractor expose no host ports and ask no
credential; they are on `monadic-chat-core-network` only, which the Ruby
container shares. The Python and Selenium containers are on
`monadic-chat-network` only (with the Ruby container) and do not reach them.
`keep_inner_services_apart` in `docker/monadic.sh` asks the engine which
networks each of the four is on. Before the services are brought up (start,
`ensure-service`) every one is judged first; a container not on the core
network alone is then stopped and removed under the id it was judged by, to
be made anew from the present files. On `ensure-service` a running one is
moved only when it is the service asked for. Nothing is removed while any
container cannot be judged or moved, and one the engine does not tell about
is never removed. After the bring-up of a start, a build or an
`ensure-service` the check is made again (`start-selenium`, which brings up
no inner service, and `refresh-service`, which brings Privacy up from the
present files, make no check). When a
check fails, nothing is reported as started: a start or build stops the
services, and `ensure-service` stops what it set running and answers
`NETWORKS_NOT_APART`. What was done is in
`~/monadic/log/network_check.log`. Inside the Ruby container,
`ContainerDependencies.start_existing_container` restarts a stopped one only
when it is on the core network alone.
`spec/unit/two_networks_spec.rb` holds the layout.

The development overrides (`compose.dev.yml`) publish the ports of Qdrant,
embeddings, Privacy and Extractor on `127.0.0.1` for a Ruby server run on
the host. On Docker Desktop a container reaches those through
`host.docker.internal`, so in development the Python and Selenium
containers reach them that way (measured for 6333; the others follow from
the same files); the separation holds for the normal files
only.

The two networks do not cover what listens on the host itself. On Docker
Desktop a container reaches a service bound to the host's `127.0.0.1`
through `host.docker.internal`: the Ruby server's ports ask for a secret or
a token, while a native Ollama (11434) asks for nothing.

Every published port is bound to `127.0.0.1` in the compose files themselves,
so it is reachable from this machine only, whatever the environment of the
process that runs `docker compose`. Nothing on the web server checks who
connects. `test/electron/local-binding.test.js` holds this.

## Troubleshooting

### Container won't start
```bash
# Check logs (example for Ruby)
docker logs monadic-chat-ruby-container --tail 100

# Recreate via compose (project directory is docker/services)
docker compose --project-directory docker/services -f docker/services/compose.yml down
docker compose --project-directory docker/services -f docker/services/compose.yml build --no-cache
docker compose --project-directory docker/services -f docker/services/compose.yml up -d
```

### Port conflicts
```bash
# Find process using port
lsof -i :4567

# Change port in the service's compose.yml if needed
```
### Slow rebuilds / cache misses
- The Python Dockerfile is split into a base pip layer and per-option layers (one RUN per library) to leverage cache.
- Toggling options or LaTeX/ImageMagick only re-executes the affected layers, avoiding full rebuilds.

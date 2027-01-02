#!/bin/bash

# Add the folders a Docker CLI is installed in (Docker Desktop, Homebrew,
# other Docker-compatible runtimes) to the PATH
export PATH=${PATH}:/usr/local/bin:/opt/homebrew/bin:~/.docker/bin

# Read version from version.rb (reliable source in both dev and packaged app)
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
VERSION_FILE="${SCRIPT_DIR}/services/ruby/lib/monadic/version.rb"

if [ -f "$VERSION_FILE" ]; then
  # Extract version from Ruby file: VERSION = "1.0.0-beta.4"
  export MONADIC_VERSION=$(grep 'VERSION = ' "$VERSION_FILE" | sed -E 's/.*VERSION = "([^"]+)".*/\1/')
else
  # Fallback: try package.json (development environment)
  PACKAGE_JSON="${SCRIPT_DIR}/../package.json"
  if [ -f "$PACKAGE_JSON" ]; then
    if command -v jq >/dev/null 2>&1; then
      export MONADIC_VERSION=$(jq -r '.version' "$PACKAGE_JSON" 2>/dev/null)
    else
      export MONADIC_VERSION=$(grep '"version"' "$PACKAGE_JSON" | sed -E 's/.*"version": "([^"]+)".*/\1/')
    fi
  fi
fi

# Verify version was read successfully
if [ -z "$MONADIC_VERSION" ]; then
  echo "ERROR: Failed to read version from version.rb or package.json"
  exit 1
fi

export HOST_OS=$(uname -s)

# True when this computer's list of time zones has $1, or there is no list.
_zoneinfo=/usr/share/zoneinfo
zone_known() {
  [ ! -d "${_zoneinfo}" ] || [ -f "${_zoneinfo}/$1" ]
}

# Time zones by their former and present names. Browsers and Node.js still
# answer with the former, which newer systems (and containers) do not know.
ZONES_RENAMED="Africa/Asmera=Africa/Asmara
America/Buenos_Aires=America/Argentina/Buenos_Aires
America/Catamarca=America/Argentina/Catamarca
America/Cordoba=America/Argentina/Cordoba
America/Godthab=America/Nuuk
America/Indianapolis=America/Indiana/Indianapolis
America/Jujuy=America/Argentina/Jujuy
America/Louisville=America/Kentucky/Louisville
America/Mendoza=America/Argentina/Mendoza
Asia/Calcutta=Asia/Kolkata
Asia/Katmandu=Asia/Kathmandu
Asia/Rangoon=Asia/Yangon
Asia/Saigon=Asia/Ho_Chi_Minh
Atlantic/Faeroe=Atlantic/Faroe
Europe/Kiev=Europe/Kyiv
Pacific/Enderbury=Pacific/Kanton
Pacific/Ponape=Pacific/Pohnpei
Pacific/Truk=Pacific/Chuuk"

# Puts the time zone $1 in _settled, by its present name; fails when it is not
# one. This computer may know a renamed zone by either name only.
settle_zone() {
  local pair
  [ "${#1}" -le 64 ] || return 1
  [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)*$ ]] || return 1
  for pair in ${ZONES_RENAMED}; do
    [ "$1" = "${pair%=*}" ] || [ "$1" = "${pair#*=}" ] || continue
    zone_known "${pair%=*}" || zone_known "${pair#*=}" || return 1
    _settled="${pair#*=}"
    return 0
  done
  zone_known "$1" && _settled="$1"
}

# The time zone a link such as /etc/localtime points to.
zone_of_link() {
  local target
  target=$(readlink "$1") || return 1
  [[ "${target}" == */zoneinfo/* ]] || return 1
  target="${target##*/zoneinfo/}"
  target="${target#posix/}"
  echo "${target#right/}"
}

# The containers' clock follows the user's time zone (TZ in the compose
# files): the app's answer first, then this computer's own setting.
_settled=UTC
for _zone in "${MONADIC_TZ}" "${TZ#:}" "$(zone_of_link /etc/localtime)" "$(head -n 1 /etc/timezone 2>/dev/null)"; do
  settle_zone "${_zone}" && break
done
export MONADIC_TZ="${_settled}"
unset _zone _settled _zoneinfo

RETRY_INTERVAL=4
RETRY_COUNT=20
DOCKER_CHECK_INTERVAL=1

# REPORTING=--verbose
REPORTING=

# Compose profiles (see profiles: keys in docker/services/*/compose.yml).
#
# Two distinct sets, per the principle "feature flags gate startup, never
# teardown":
#
# ALL_PROFILES_UP — flag-gated set for start/build/pull. Opt-in services
# (privacy, extractor) are included only when their flag is on, so disabled
# features are never pulled or started.
ALL_PROFILES_UP="--profile python --profile selenium"
if [[ "${PRIVACY_FILTER:-true}" == "true" ]]; then
  ALL_PROFILES_UP="${ALL_PROFILES_UP} --profile privacy"
fi
# Extractor (Library Quality Pack) is opt-in. Including its profile
# here makes the standard lifecycle cover it: started with `up -d`,
# stopped/removed with everything else, and pulled during the full build.
# Without this, nothing started the container after an app restart and the
# Library import quality path silently fell back to pdfplumber.
if [[ "${EXTRACTOR_SERVICE:-false}" == "true" ]]; then
  ALL_PROFILES_UP="${ALL_PROFILES_UP} --profile extractor"
fi
#
# ALL_PROFILES_DOWN — unconditional set for stop/down/remove. A container
# started while a flag was on must still be stopped after the flag is turned
# off, so teardown must never depend on current flag values (otherwise the
# container is orphaned and keeps running outside the managed lifecycle).
# Covered by spec/unit/compose_profile_completeness_spec.rb, which checks this
# line against the profiles: keys in docker/services/*/compose.yml.
ALL_PROFILES_DOWN="--profile python --profile selenium --profile privacy --profile extractor"

# Define the path to the root directory
ROOT_DIR=$(cd "$(dirname "$0")" && pwd)
HOME_DIR=$(eval echo ~${SUDO_USER})

# Exported for the compose.build.yml overlays (explicit local builds of the
# prebuilt services), whose build contexts are interpolated from this var.
export MONADIC_ROOT_DIR="${ROOT_DIR}"

# A value carried with a console message (data-p-NAME, filling {{NAME}} in
# its translation in the app), as text for an HTML attribute.
attr_text() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e "s/'/\&#39;/g" -e 's/"/\&quot;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

# The user's setup scripts reach the Ruby and Python image builds as build
# secrets: the scripts are read from ~/monadic/config and are not copied into
# the build contexts or left in the images. docker build gets --secret from
# set_setup_script_build_flags; compose builds read the contents from the
# environment (export_setup_script_contents), because compose may not read a
# secret file from outside the build context.
setup_script_sha() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}
for _name in pysetup rbsetup; do
  _file="${HOME_DIR}/monadic/config/${_name}.sh"
  _upper=$(echo "${_name}" | tr '[:lower:]' '[:upper:]')
  if [ -s "${_file}" ]; then
    export "MONADIC_${_upper}_FILE=${_file}"
    export "MONADIC_${_upper}_SHA=$(setup_script_sha "${_file}")"
  else
    unset "MONADIC_${_upper}_FILE" "MONADIC_${_upper}_SHA"
  fi
done
unset _name _file _upper

# Puts the setup scripts' contents in the environment for one compose build;
# unset_setup_script_contents removes them again right after it.
export_setup_script_contents() {
  if [ -n "${MONADIC_PYSETUP_FILE}" ]; then
    export MONADIC_PYSETUP_CONTENT="$(cat "${MONADIC_PYSETUP_FILE}")"
  fi
  if [ -n "${MONADIC_RBSETUP_FILE}" ]; then
    export MONADIC_RBSETUP_CONTENT="$(cat "${MONADIC_RBSETUP_FILE}")"
  fi
}
unset_setup_script_contents() {
  unset MONADIC_PYSETUP_CONTENT MONADIC_RBSETUP_CONTENT
}

# Sets SETUP_BUILD_FLAGS (an array, so paths with spaces stay one word) to
# the `docker build` flags that pass one setup script (pysetup or rbsetup).
set_setup_script_build_flags() {
  local upper
  upper=$(echo "$1" | tr '[:lower:]' '[:upper:]')
  local file_var="MONADIC_${upper}_FILE" sha_var="MONADIC_${upper}_SHA"
  SETUP_BUILD_FLAGS=()
  if [ -n "${!file_var}" ]; then
    SETUP_BUILD_FLAGS=(--secret "id=$1,src=${!file_var}" --build-arg "${upper}_SHA=${!sha_var}")
  fi
}

# Runtime settings consumed by compose interpolation — NOT build args.
# PRIVACY_LANGS/EXTRACTOR_LANGS/EXTRACTOR_OCR select languages at runtime
# (all models are baked into the images); MONADIC_IMAGE_TAG selects the
# prebuilt image tag (default latest; :<version> for pinning, :dev for
# the dev-branch builds). Electron passes them via the process env; for
# CLI/dev invocations (e.g. `ensure-service` shelled out from a host
# Ruby process) fall back to ~/monadic/config/env so containers start
# with the user's selection instead of the defaults.
for _key in PRIVACY_LANGS EXTRACTOR_LANGS EXTRACTOR_OCR MONADIC_IMAGE_TAG; do
  if [ -z "$(eval echo "\$${_key}")" ] && [ -f "${HOME_DIR}/monadic/config/env" ]; then
    _line=$(grep -E "^${_key}=" "${HOME_DIR}/monadic/config/env" | tail -n1 | tr -d '\r' || true)
    if [ -n "$_line" ]; then
      _val=${_line#*=}; _val=${_val%\"}; _val=${_val#\"}
      export ${_key}="${_val}"
    fi
  fi
done
unset _key _line _val

# Path to the user's config env file (KEY=VALUE lines, quotes optional).
CONFIG_ENV_FILE="${HOME_DIR}/monadic/config/env"

# Single source of truth for the Python container build options.
# Adding a new PYOPT_*/INSTALL_*/IMGOPT_* requires:
#   1. Append to PY_OPTIONS below
#   2. Add the matching ARG declaration + RUN conditional in
#      docker/services/python/Dockerfile (and the compose.yml ARG
#      passthrough)
#   3. Add the matching entry in app/install_options.config.js
#   4. Add the HTML checkbox row in app/settings.html
# See docs_dev/install_options_ssot.md for the full checklist.
PY_OPTIONS=(INSTALL_LATEX PYOPT_NLTK PYOPT_SPACY PYOPT_GENSIM PYOPT_LIBROSA PYOPT_MEDIAPIPE PYOPT_TRANSFORMERS PYOPT_PLOTLY_STATIC PYOPT_JUPYTERLAB IMGOPT_IMAGEMAGICK)

# Read a boolean KEY (quotes trimmed, normalized to "true"/"false").
# Checks environment variables first (passed by Electron), then falls back
# to the config file. Falls back to $2 (default "false") when unset.
read_cfg_bool() {
  local key="$1"; local defval="${2:-false}"
  local val=""

  # Using eval for indirect variable reference for better compatibility
  val=$(eval echo "\$${key}")

  if [ -z "$val" ] && [ -f "$CONFIG_ENV_FILE" ]; then
    local line=$(grep -E "^${key}=" "$CONFIG_ENV_FILE" | tail -n1 || true)
    if [ -n "$line" ]; then
      val=${line#*=}
      val=${val%\"}; val=${val#\"}
    fi
  fi

  if [ -n "$val" ]; then
    val=$(echo "$val" | tr '[:upper:]' '[:lower:]')
    case "$val" in
      true|1|yes|on) echo "true";;
      false|0|no|off|"") echo "false";;
      *) echo "$defval";;
    esac
    return
  fi
  echo "$defval"
}

# Record the build-options snapshots for python/privacy/extractor. Called
# after every successful build path (per-container builds and the full
# build) so the Settings UI option-diff always has a baseline. These files
# are an option-diff baseline ONLY — "built or not" is derived from the
# docker image store (see the image-status subcommand), never from their
# existence.
write_build_options_snapshots() {
  local log_dir="${HOME_DIR}/monadic/log"
  mkdir -p "${log_dir}"
  local key
  : > "${log_dir}/python_build_options.txt"
  for key in "${PY_OPTIONS[@]}"; do
    echo "${key}=$(read_cfg_bool "$key" false)" >> "${log_dir}/python_build_options.txt"
  done
  echo "PRIVACY_FILTER=$(read_cfg_bool "PRIVACY_FILTER" true)" > "${log_dir}/privacy_build_options.txt"
  echo "EXTRACTOR_SERVICE=$(read_cfg_bool "EXTRACTOR_SERVICE" false)" > "${log_dir}/extractor_build_options.txt"
}

# Define the full path to docker-compose
DOCKER=$(command -v docker)

# If docker not found and we're in an Electron app, try harder to find it
if [ -z "$DOCKER" ]; then
  # Check if we can find docker using 'which' command
  DOCKER=$(which docker 2>/dev/null)
fi

# If still not found, default to 'docker' and let the system handle it
if [ -z "$DOCKER" ]; then
  DOCKER="docker"
fi

# ---------------- Which Docker engine ----------------
# The engine is the one the Docker CLI chooses here (DOCKER_CONTEXT, then
# DOCKER_HOST, then the current context), resolved once and fixed for the
# rest of this run: every docker and docker compose call below goes to it,
# whatever changes meanwhile. Only a local socket is used: the shared folder
# is bind-mounted, and a remote engine would not see it.
#   RUNTIME_ORIGIN   context | DOCKER_CONTEXT | DOCKER_HOST
#   RUNTIME_CONTEXT  the context name (empty for DOCKER_HOST)
#   RUNTIME_ENDPOINT unix:///... (npipe:// on Windows' own CLI)
#   RUNTIME_DESKTOP  1 when the endpoint is Docker Desktop's
#   RUNTIME_REFUSED  why it is not used, or empty
resolve_runtime() {
  RUNTIME_ORIGIN=""
  RUNTIME_CONTEXT=""
  RUNTIME_ENDPOINT=""
  RUNTIME_DESKTOP=0
  RUNTIME_REFUSED=""
  if [ -n "${DOCKER_CONTEXT:-}" ]; then
    RUNTIME_ORIGIN="DOCKER_CONTEXT"
    RUNTIME_CONTEXT="${DOCKER_CONTEXT}"
  elif [ -n "${DOCKER_HOST:-}" ]; then
    RUNTIME_ORIGIN="DOCKER_HOST"
    RUNTIME_ENDPOINT="${DOCKER_HOST}"
  else
    RUNTIME_ORIGIN="context"
    RUNTIME_CONTEXT=$("${DOCKER}" context show 2>/dev/null)
  fi
  if [ -n "${RUNTIME_CONTEXT}" ]; then
    RUNTIME_ENDPOINT=$("${DOCKER}" context inspect "${RUNTIME_CONTEXT}" --format '{{.Endpoints.docker.Host}}' 2>/dev/null)
  fi
  case "${RUNTIME_ENDPOINT}" in
    unix://*|npipe://*) ;;
    "") RUNTIME_REFUSED="no engine is configured for the Docker CLI" ;;
    *) RUNTIME_REFUSED="the Docker CLI points to a remote engine (${RUNTIME_ENDPOINT%%://*}), which cannot see the shared folder" ;;
  esac
  case "${RUNTIME_CONTEXT}:${RUNTIME_ENDPOINT}" in
    desktop-linux:*|*:unix://*/.docker/run/docker.sock|*:npipe:*docker_engine*) RUNTIME_DESKTOP=1 ;;
  esac
  if [ -z "${RUNTIME_REFUSED}" ]; then
    export DOCKER_HOST="${RUNTIME_ENDPOINT}"
    unset DOCKER_CONTEXT
  fi
}

# The socket of that engine as its containers see it, for the Ruby
# container's mount (not the CLI's socket: a VM-based engine forwards
# that one from inside the VM). Podman serves its API from the socket its
# own service names; the others serve /var/run/docker.sock.
runtime_mount_socket() {
  local components sock
  components=$("${DOCKER}" version --format '{{range .Server.Components}}{{.Name}} {{end}}' 2>/dev/null)
  if [[ "${components}" == *Podman* ]] && command -v podman >/dev/null 2>&1; then
    sock=$(podman info --format '{{.Host.RemoteSocket.Path}}' 2>/dev/null)
    sock="${sock#unix://}"
    [ -n "${sock}" ] && { echo "${sock}"; return; }
  fi
  echo "/var/run/docker.sock"
}

# Whether this script runs in a container: the file Docker or Podman puts
# in every container.
in_container() {
  [[ -f "/.dockerenv" || -f "/run/.containerenv" ]]
}

# A line for the app: which engine, from where, and whether it answers.
runtime_report() {
  local answers=0 engine="" product="" first=""
  if [ -z "${RUNTIME_REFUSED}" ] && "${DOCKER}" info >/dev/null 2>&1; then
    answers=1
    engine=$("${DOCKER}" version --format '{{.Server.Platform.Name}}' 2>/dev/null | tr -d '\r')
    # The name the engine gives itself, for display only: its first
    # component, "<Name> Engine" (Podman), or plain "Engine" (Docker).
    first=$("${DOCKER}" version --format '{{range .Server.Components}}{{.Name}}{{"\n"}}{{end}}' 2>/dev/null | head -n 1 | tr -d '\r')
    product="${first% Engine}"
    { [ -z "${product}" ] || [ "${product}" = "${first}" ]; } && product="Docker"
  fi
  printf 'origin=%s\ncontext=%s\nendpoint=%s\ndesktop=%s\nanswers=%s\nengine=%s\nproduct=%s\nrefused=%s\n' \
    "${RUNTIME_ORIGIN}" "${RUNTIME_CONTEXT}" "${RUNTIME_ENDPOINT}" "${RUNTIME_DESKTOP}" "${answers}" "${engine}" "${product}" "${RUNTIME_REFUSED}"
}

resolve_runtime

# Don't escape spaces - we'll quote the variable when using it


normalize_path() {
  local path="$1"
  echo "${path}" | sed 's|//|/|g'
}

safe_rm() {
  local target="$1"
  rm -f "$target" 2>/dev/null || {
    if command -v sudo >/dev/null 2>&1; then
      sudo rm -f "$target" 2>/dev/null || echo "[WARN] Unable to remove $target"
    else
      echo "[WARN] Unable to remove $target (insufficient permissions)"
    fi
  }
}

# Empties a log file in place, so a server that keeps it open goes on
# writing to the same file. A link is removed rather than followed.
safe_truncate() {
  local target="$1"
  if [ -L "$target" ]; then
    safe_rm "$target"
    return
  fi
  [ -f "$target" ] || return 0
  : > "$target" 2>/dev/null || {
    if command -v sudo >/dev/null 2>&1; then
      sudo truncate -s 0 "$target" 2>/dev/null || echo "[WARN] Unable to empty $target"
    else
      echo "[WARN] Unable to empty $target (insufficient permissions)"
    fi
  }
}

safe_touch() {
  local target="$1"
  touch "$target" 2>/dev/null || {
    if command -v sudo >/dev/null 2>&1; then
      if sudo touch "$target"; then
        sudo chown "$(id -u)":"$(id -g)" "$target" 2>/dev/null || true
      else
        echo "[WARN] Unable to touch $target"
      fi
    else
      echo "[WARN] Unable to touch $target (insufficient permissions)"
    fi
  }
}

# ---------------- Build concurrency lock ----------------
LOCK_DIR="${HOME_DIR}/monadic/log/build.lock.d"
# Treat a lock older than this as stale (seconds). Default: 2 hours
: "${STALE_LOCK_MAX_SECS:=7200}"

acquire_build_lock() {
  # Try to acquire a simple directory lock; handle stale locks
  if mkdir "${LOCK_DIR}" 2>/dev/null; then
    echo $$ > "${LOCK_DIR}/pid" 2>/dev/null || true
    date +%s > "${LOCK_DIR}/timestamp" 2>/dev/null || true
    return 0
  else
    # If a lock exists, check staleness
    if [ -d "${LOCK_DIR}" ]; then
      # Determine the last modification time of the lock directory
      now=$(date +%s)
      if [ -f "${LOCK_DIR}/timestamp" ]; then
        ts=$(cat "${LOCK_DIR}/timestamp" 2>/dev/null || echo 0)
      else
        # Fallback to filesystem mtime
        if command -v stat >/dev/null 2>&1; then
          case "$(uname -s)" in
            Darwin) ts=$(stat -f %m "${LOCK_DIR}" 2>/dev/null || echo 0); ;;
            *)      ts=$(stat -c %Y "${LOCK_DIR}" 2>/dev/null || echo 0); ;;
          esac
        else
          ts=0
        fi
      fi
      age=$(( now - ts ))
      if [ "$age" -gt "$STALE_LOCK_MAX_SECS" ]; then
        # Consider it stale; remove and acquire
        rm -rf "${LOCK_DIR}" 2>/dev/null || true
        if mkdir "${LOCK_DIR}" 2>/dev/null; then
          echo $$ > "${LOCK_DIR}/pid" 2>/dev/null || true
          date +%s > "${LOCK_DIR}/timestamp" 2>/dev/null || true
          echo "[HTML]: <p data-i18n-key='console.staleBuildLock' data-p-age='$(attr_text "${age}")'><i class='fa-solid fa-circle-info' style='color:#61b0ff;'></i> Previous build lock was stale (age ${age}s). Continuing with a fresh build.</p>"
          return 0
        fi
      fi
    fi
    # Informational UI message (not a warning)
    echo "[HTML]: <p data-i18n-key='console.buildInProgress'><i class='fa-solid fa-circle-info' style='color:#61b0ff;'></i> Another build is in progress. Please wait until it finishes.</p>"
    return 1
  fi
}

release_build_lock() {
  rm -rf "${LOCK_DIR}" 2>/dev/null || true
}

# Prints 1 when Docker answers, "denied" when the daemon is there but this
# user may not use its socket (Linux without docker-group membership, the
# Omarchy default), and 0 otherwise. The distinction comes from Docker's own
# error text rather than from inspecting the socket ourselves.
check_if_docker_desktop_is_running() {
  local err
  if err=$("${DOCKER}" info 2>&1 >/dev/null); then
    echo "1"
  elif printf '%s' "$err" | grep -qi "permission denied"; then
    echo "denied"
  else
    echo "0"
  fi
}

# Function to log Docker container startup status
docker_start_log() {
  local log_file="${HOME_DIR}/monadic/log/docker_startup.log"
  local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
  local containers=$("${DOCKER}" ps --filter "name=monadic-chat" --format "{{.Names}}")

  mkdir -p "$(dirname "${log_file}")"

  echo "=== Monadic Chat Container Startup Log ===" > "${log_file}"
  echo "Timestamp: ${timestamp}" >> "${log_file}"
  echo "Monadic Chat Version: ${MONADIC_VERSION}" >> "${log_file}"
  echo "----------------------------------------" >> "${log_file}"

  # Compatibility marker no longer used. Rely on runtime health below.

  local all_containers_running=true
  for container in ${containers}; do
    local status=$(${DOCKER} inspect --format='{{.State.Status}}' "${container}")
    local health_status=$(${DOCKER} inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}N/A{{end}}' "${container}")
    local uptime=$(${DOCKER} inspect --format='{{.State.StartedAt}}' "${container}")

    echo "Container: ${container}" >> "${log_file}"
    echo "Status: ${status}" >> "${log_file}"
    echo "Health: ${health_status}" >> "${log_file}"
    echo "Started At: ${uptime}" >> "${log_file}"
    echo "----------------------------------------" >> "${log_file}"

    if [[ "${status}" != "running" ]]; then
      all_containers_running=false
    fi
  done

  if ${all_containers_running}; then
    echo "Summary: All containers started successfully" >> "${log_file}"
  else
    echo "Summary: Some containers failed to start" >> "${log_file}"
    # Emit a styled message consistent with app UI (icon + normal text, no red inline text)
    echo "[HTML]: <p data-i18n-key='console.someContainersFailed'><i class='fa-solid fa-circle-exclamation' style='color:#DC4C64;'></i> Some containers failed to start. Check docker_startup.log for details.</p>"
    fi
}

# Whether the Ruby server answers. The server takes requests that carry the
# app's secret only, so the question is put inside its container, where the
# health check can read it.
ruby_answers() {
  ${DOCKER} exec monadic-chat-ruby-container sh /monadic/scripts/ruby-healthcheck.sh >/dev/null 2>&1
}

# How often the server is asked whether it is ready, and how many seconds
# apart: HEALTH_TRIES, HEALTH_INTERVAL (HEALTH_NOTE for the log). With neither set in
# ~/monadic/config/env, the first HEALTH_QUICK waits are half a second long
# (a built server is ready within seconds); all of them make the same 40
# seconds as the defaults do.
read_health_settings() {
  local env_file="${HOME_DIR}/monadic/config/env" t="" s=""
  if [ -f "$env_file" ]; then
    t=$(grep -E '^START_HEALTH_TRIES=' "$env_file" | cut -d= -f2 | tr -d '\r')
    s=$(grep -E '^START_HEALTH_INTERVAL=' "$env_file" | cut -d= -f2 | tr -d '\r')
  fi
  echo "$t" | grep -Eq '^[0-9]+$' || t=""
  echo "$s" | grep -Eq '^[0-9]+$' || s=""
  HEALTH_TRIES="${t:-20}"
  HEALTH_INTERVAL="${s:-2}"
  HEALTH_QUICK=0
  HEALTH_NOTE="tries=${HEALTH_TRIES}, interval=${HEALTH_INTERVAL}s"
  if [ -z "$t$s" ]; then
    HEALTH_QUICK=8
    HEALTH_TRIES=26
    HEALTH_NOTE="tries=26, interval=0.5s for the first 8, then 2s"
  fi
}

wait_for_ruby_ready() {
  local HEALTH_TRIES HEALTH_INTERVAL HEALTH_QUICK
  read_health_settings
  local tries=0
  while [ $tries -lt $HEALTH_TRIES ]; do
    local state=$(${DOCKER} inspect --format='{{.State.Health.Status}}' monadic-chat-ruby-container 2>/dev/null)
    if [ "$state" = "healthy" ]; then
      return 0
    fi
    # As a fallback, try an HTTP probe if running locally
    if ruby_answers; then
      return 0
    fi
    tries=$((tries+1))
    if [ $tries -le $HEALTH_QUICK ]; then
      sleep 0.5
    else
      sleep "$HEALTH_INTERVAL"
    fi
  done
  return 1
}

set_docker_compose() {
  # The engine's own socket for the Ruby container's mount (compose.yml),
  # always from the engine: a value inherited from the environment is not
  # used, so the mount has one source.
  MONADIC_DOCKER_SOCK="$(runtime_mount_socket)"
  export MONADIC_DOCKER_SOCK
  # Every way a container is started goes through here, and stops when the
  # code folders are not right. Taking containers down ("teardown") does not
  # stop, so that it stays a way to recover.
  if [[ "${1:-}" != "teardown" ]]; then
    in_container || ensure_code_dirs || exit 1
  fi
  local home_paths=("${HOME_DIR}/monadic/data/services" "~/monadic/data/services")

  for i in "${!home_paths[@]}"; do
    home_paths[$i]=$(eval echo "${home_paths[$i]}")
    home_paths[$i]=$(normalize_path "${home_paths[$i]}")
  done

  # Add app-specific service directories (~/monadic/data/apps/*/services)
  local apps_dir=$(eval echo "~/monadic/data/apps")
  if [ -d "$apps_dir" ]; then
    for app_svc in "$apps_dir"/*/services; do
      [ -d "$app_svc" ] && home_paths+=("$(normalize_path "$app_svc")")
    done
  fi

  # Remove non-existent paths and empty strings
  home_paths=($(printf "%s\n" "${home_paths[@]}" | sort -u | grep -v '^$'))

  local compose_user=""
  for home_path in "${home_paths[@]}"; do
    while IFS= read -r file; do
      if [ ! -z "$file" ]; then
        file=$(normalize_path "$file")
        compose_user+="  - ${file}"$'\n'
      fi
    done < <(find "${home_path}" -name "compose.yml" 2>/dev/null)
  done

  if [[ -z "${compose_user}" ]]; then
    COMPOSE_MAIN="${ROOT_DIR}/services/compose.yml"
  else
    cat <<EOF >"${HOME_DIR}/monadic/config/compose.yml"
include:
  - "${ROOT_DIR}/services/ruby/compose.yml"
  - "${ROOT_DIR}/services/qdrant/compose.yml"
  - "${ROOT_DIR}/services/embeddings/compose.yml"
  - "${ROOT_DIR}/services/python/compose.yml"
  - "${ROOT_DIR}/services/selenium/compose.yml"
  - "${ROOT_DIR}/services/privacy/compose.yml"
  - "${ROOT_DIR}/services/extractor/compose.yml"
${compose_user}

networks:
  monadic-chat-network:
    driver: bridge
  monadic-chat-core-network:
    driver: bridge

volumes:
  data:
EOF
    COMPOSE_MAIN="${HOME_DIR}/monadic/config/compose.yml"
  fi

  # Check for compose.override.yml
  COMPOSE_OVERRIDE="${ROOT_DIR}/services/compose.override.yml"
  if [[ -f "${COMPOSE_OVERRIDE}" ]]; then
    COMPOSE_FILES="-f \"${COMPOSE_MAIN}\" -f \"${COMPOSE_OVERRIDE}\""
  else
    COMPOSE_FILES="-f \"${COMPOSE_MAIN}\""
  fi

  # JupyterLab's port is published only when JupyterLab is installed.
  if [[ "$(read_cfg_bool PYOPT_JUPYTERLAB false)" == "true" ]]; then
    COMPOSE_FILES="${COMPOSE_FILES} -f \"${ROOT_DIR}/services/python/compose.jupyterlab.yml\""
  fi

  # Dev mode overlays: when Ruby runs on the host (rake server:debug), it
  # talks to the supporting containers over loopback, so we must expose
  # their ports. In production these stay internal to the Docker network.
  if [[ "${MONADIC_DEV:-false}" == "true" ]]; then
    COMPOSE_FILES="${COMPOSE_FILES} -f \"${ROOT_DIR}/services/qdrant/compose.dev.yml\""
    COMPOSE_FILES="${COMPOSE_FILES} -f \"${ROOT_DIR}/services/embeddings/compose.dev.yml\""
    if [[ "${PRIVACY_FILTER:-true}" == "true" ]]; then
      COMPOSE_FILES="${COMPOSE_FILES} -f \"${ROOT_DIR}/services/privacy/compose.dev.yml\""
    fi
    if [[ "${EXTRACTOR_SERVICE:-false}" == "true" ]]; then
      COMPOSE_FILES="${COMPOSE_FILES} -f \"${ROOT_DIR}/services/extractor/compose.dev.yml\""
    fi
  fi
  
  # Debug: log the compose files being used
  echo "[DEBUG] COMPOSE_MAIN='${COMPOSE_MAIN}'" >&2
  echo "[DEBUG] COMPOSE_FILES='${COMPOSE_FILES}'" >&2
  
  # Ensure COMPOSE_FILES is not empty
  if [ -z "${COMPOSE_FILES}" ]; then
    echo "[ERROR] COMPOSE_FILES is empty!" >&2
    COMPOSE_FILES="-f \"${ROOT_DIR}/services/compose.yml\""
    echo "[DEBUG] Using fallback COMPOSE_FILES='${COMPOSE_FILES}'" >&2
  fi
}

# The Ruby container bind-mounts ~/monadic/state and ~/monadic/library.
# Create them here, owned by the user: left to Docker, a missing source is
# created as root on Linux and the server run from the host could not write
# its ledger or the Library's files there.
ensure_state_dir() {
  local dir
  for dir in state library; do
    if in_container; then
      mkdir -p "/monadic/${dir}"
    else
      mkdir -p "${HOME_DIR}/monadic/${dir}" && chmod 700 "${HOME_DIR}/monadic/${dir}"
    fi
  done
}

# Function to ensure data directory exists
# The shared folder's apps and helpers (code the Ruby side loads) are
# mounted read-only into the containers where model-written code runs.
# They are made here, as the user, before any of those containers starts:
# a missing bind source would be created by Docker instead.
ensure_code_dirs() {
  local name dir
  for name in apps helpers services; do
    dir="${HOME_DIR}/monadic/data/${name}"
    if [[ -L "${dir}" ]]; then
      # A linked folder could point anywhere, and it is mounted read-only
      # into the containers where it really is: not started on it.
      echo "[HTML]: <p data-i18n-key='console.codeFolderIsLink' data-p-name='$(attr_text "${name}")' data-p-dir='$(attr_text "${dir}")'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i> The ${name} folder in the shared folder (${dir}) is a link. Replace it with a real folder (move the files into it) and start again.</p>"
      return 1
    fi
    if ! mkdir -p "${dir}"; then
      echo "[HTML]: <p data-i18n-key='console.codeFolderNotCreated' data-p-name='$(attr_text "${name}")' data-p-dir='$(attr_text "${dir}")'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i> Could not create the ${name} folder in the shared folder (${dir}).</p>"
      return 1
    fi
  done
}

ensure_data_dir() {
  local container_type="$1"
  local data_dir
  local log_dir
  local config_dir

  if in_container; then
    data_dir="/monadic/data"
    log_dir="/monadic/log"
    config_dir="/monadic/config"
  else
    data_dir="${HOME_DIR}/monadic/data"
    log_dir="${HOME_DIR}/monadic/log"
    config_dir="${HOME_DIR}/monadic/config"
  fi

  mkdir -p "${data_dir}"
  mkdir -p "${log_dir}"
  mkdir -p "${config_dir}"
  ensure_state_dir
  in_container || ensure_code_dirs || exit 1

  # Empty the logs (a running server keeps writing to the same files)
  safe_truncate "${log_dir}/command.log"
  safe_truncate "${log_dir}/jupyter.log"
  safe_truncate "${log_dir}/extra.log"

  safe_touch "${config_dir}/env"

  # The setup scripts themselves are passed to the builds as secrets (see
  # set_setup_script_build_flags); here only the notices are shown.
  if [ -n "${MONADIC_RBSETUP_FILE}" ]; then
    if [[ "$container_type" == "ruby" || "$container_type" == "" ]]; then
      echo "[HTML]: <p data-i18n-key='console.customRubySetup'><i class='fa-solid fa-gem' style='color:#CC342D;'></i> Custom Ruby setup script (rbsetup.sh) detected and will be used.</p>"
    fi
  fi

  # Only show Python setup message when building Python container or all containers
  if [ -n "${MONADIC_PYSETUP_FILE}" ]; then
    if [[ "$container_type" == "python" || "$container_type" == "" ]]; then
      echo "[HTML]: <p data-i18n-key='console.customPythonSetup'><i class='fa-brands fa-python' style='color:#3776AB;'></i> Custom Python setup script (pysetup.sh) detected and will be used.</p>"
    fi
  fi

}


# The files of the page that are made, not downloaded: the image has no
# Node.js to make them. Run from the source, they are made here before the
# image is built; the packaged app brings them.
make_page_files() {
  local root="${ROOT_DIR}/.."
  local vendor="${ROOT_DIR}/services/ruby/public/vendor"
  if [ ! -f "${root}/scripts/build_js_bundle.mjs" ] || ! command -v node >/dev/null 2>&1; then
    return 0
  fi
  local names="js"
  [ -f "${vendor}/js/maxgraph.bundle.js" ] || names="${names} maxgraph"
  [ -f "${vendor}/vega/vega-worker.mjs" ] || names="${names} vega"
  local name
  for name in ${names}; do
    if ! (cd "${root}" && npm run --silent "build:${name}") >/dev/null 2>&1; then
      echo "[WARNING] npm run build:${name} failed. Run 'npm ci' and build again."
    fi
  done
}

# Function to build Ruby container only
build_ruby_container() {
  local _lock_acquired=false
  if acquire_build_lock; then _lock_acquired=true; fi
  if [ "${_lock_acquired}" != true ]; then
    return 1
  fi
  local log_file="${HOME_DIR}/monadic/log/docker_build.log"
  
  # Create directory if it doesn't exist
  mkdir -p "$(dirname "${log_file}")"

  # Reference assets_list.sh from the Ruby service directory
  mkdir -p "${ROOT_DIR}/services/ruby/bin/"
  
  # build Ruby image only (use cache by default)
  local dockerfile="${ROOT_DIR}/services/ruby/Dockerfile"
  # Compute gems fingerprint for labeling
  local gems_hash
  if [ -f "${ROOT_DIR}/services/ruby/Gemfile" ] && [ -f "${ROOT_DIR}/services/ruby/Gemfile.lock" ] && [ -f "${ROOT_DIR}/services/ruby/monadic.gemspec" ] && [ -f "${ROOT_DIR}/services/ruby/rsyntaxtree/Gemfile.lock" ]; then
    gems_hash=$(cat "${ROOT_DIR}/services/ruby/Gemfile" "${ROOT_DIR}/services/ruby/Gemfile.lock" "${ROOT_DIR}/services/ruby/monadic.gemspec" "${ROOT_DIR}/services/ruby/rsyntaxtree/Gemfile.lock" | sha256sum | awk '{print $1}')
  else
    gems_hash="unknown"
  fi
  make_page_files

  # Optional no-cache for diagnostics or user-requested force rebuild
  local build_extra=""
  if [ "${FORCE_REBUILD:-false}" = "true" ] || [ "${FORCE_RUBY_REBUILD_NO_CACHE}" = "true" ]; then
    build_extra="--no-cache"
    echo "[INFO] Force rebuild requested, using --no-cache" | tee -a "${log_file}"
  fi
  set_setup_script_build_flags rbsetup
  # --load: a builder that runs in its own container (an engine without
  # BuildKit, such as Podman) keeps the image only in its cache otherwise.
  DOCKER_BUILDKIT=1 ${DOCKER} build --load ${build_extra} "${SETUP_BUILD_FLAGS[@]}" \
    --build-arg GEMS_FINGERPRINT="${gems_hash}" \
    -f "${dockerfile}" \
    -t yohasebe/monadic-chat:${MONADIC_VERSION} \
    "${ROOT_DIR}/services/ruby" 2>&1 | tee "${log_file}"
  # A failed build is not recorded as built (the next start tries again),
  # and an older image is not tagged as this version's.
  if [ "${PIPESTATUS[0]}" -ne 0 ]; then
    echo "[ERROR] Ruby image build failed. See ${log_file}." | tee -a "${log_file}"
    release_build_lock
    return 1
  fi

  "${DOCKER}" tag yohasebe/monadic-chat:${MONADIC_VERSION} yohasebe/monadic-chat:latest

  # Don't call build_docker_compose here to avoid rebuilding the same container again
  # build_docker_compose

  # Save container version information to prevent unnecessary full rebuilds
  # on next start. It records every service's version, so a caller updating
  # several (DEFER_VERSION_SAVE=true) saves once, after all of them worked.
  [ "${DEFER_VERSION_SAVE:-false}" = "true" ] || save_container_versions "silent"

  remove_older_images yohasebe/monadic-chat
  remove_project_dangling_images
  release_build_lock
}

# Function to build Python container only
# Puts the running container of a compose service on the image whose ID is
# given (taken right after the image was built or pulled, so a tag moved
# meanwhile is not taken for it). A restart keeps a container on the image
# it was created from, so a new image was not used until the container
# happened to be created again; this creates it again from the local image,
# never pulling or building one. Fails when the running container is not on
# that image afterwards. COMPOSE_FILES comes from set_docker_compose.
#   recreate_service_container LOG PROFILE SERVICE CONTAINER IMAGE_ID
recreate_service_container() {
  local log="$1" profile="$2" service="$3" container="$4" wanted="$5"
  [ -n "${wanted}" ] || return 1
  eval "\"${DOCKER}\" compose ${COMPOSE_FILES} -p \"monadic-chat\" --profile ${profile} up -d --force-recreate --no-deps --pull never --no-build ${service}" 2>&1 | tee -a "${log}"
  [ "${PIPESTATUS[0]}" -eq 0 ] || return 1
  local running
  running=$("${DOCKER}" inspect -f '{{.Image}}' "${container}" 2>/dev/null)
  [ "${running}" = "${wanted}" ]
}

recreate_python_container() {
  recreate_service_container "$1" python python_service monadic-chat-python-container "$2"
}

# After an image was built or pulled: a running container of the service is
# moved onto it (left alone when it already runs it). The image is in place
# either way; a container that could not be moved is reported, with what to
# do, and does not fail the build.
#   put_running_service_on_image LOG PROFILE SERVICE CONTAINER IMAGE_REF LABEL
put_running_service_on_image() {
  local log="$1" profile="$2" service="$3" container="$4" image="$5" label="$6"
  ${DOCKER} ps --format '{{.Names}}' | grep -qx "${container}" || return 0
  local wanted running
  wanted=$("${DOCKER}" image inspect -f '{{.Id}}' "${image}" 2>/dev/null)
  running=$("${DOCKER}" inspect -f '{{.Image}}' "${container}" 2>/dev/null)
  [ -n "${wanted}" ] && [ "${running}" = "${wanted}" ] && return 0
  echo "[HTML]: <p data-i18n-key='console.restartingForNewImage' data-p-name='$(attr_text "${label}")'>Restarting the ${label} container to use the new image...</p>" | tee -a "${log}"
  if recreate_service_container "${log}" "${profile}" "${service}" "${container}" "${wanted}"; then
    echo "[INFO] ${label} container now runs the new image" | tee -a "${log}"
  else
    echo "[WARNING] The ${label} container could not be moved to the new image. Restart Monadic Chat to use it." | tee -a "${log}"
    echo "[HTML]: <p data-i18n-key='console.newImageNotConfirmed' data-p-name='$(attr_text "${label}")'><i class='fa-solid fa-circle-exclamation' style='color:#FF7F07;'></i> The new ${label} image is in place, but the ${label} container could not be confirmed to run it. Restart Monadic Chat to use the new image.</p>"
  fi
}

# Whether a service's image is ready after building (development) or pulling
# it: a failed build fails, whatever older image is still there. A failed
# pull (offline, for one) keeps the image already installed, and says so;
# with none installed it fails.
#   service_image_ready STATUS IS_DEV IMAGE_REF LABEL LOG
service_image_ready() {
  local status="$1" dev="$2" image="$3" label="$4" log="$5"
  [ "${status}" -eq 0 ] && "${DOCKER}" image inspect "${image}" >/dev/null 2>&1 && return 0
  [ "${dev}" = "true" ] && return 1
  "${DOCKER}" image inspect "${image}" >/dev/null 2>&1 || return 1
  echo "[WARNING] The ${label} image could not be downloaded; the one already installed stays in use." | tee -a "${log}"
  echo "[HTML]: <p data-i18n-key='console.imageNotDownloaded' data-p-name='$(attr_text "${label}")'><i class='fa-solid fa-circle-exclamation' style='color:#FF7F07;'></i> The ${label} image could not be downloaded (check the network); the one already installed stays in use.</p>"
  return 0
}

# Start-up goes on with the images already installed when an update of
# them failed, and says so; the update is not recorded as done, so the
# next start tries it again.
report_image_update_failed() {
  echo "[HTML]: <p data-i18n-key='console.imagesNotUpdated'><i class='fa-solid fa-circle-exclamation' style='color:#FF7F07;'></i> Some container images could not be updated (see docker_build.log); starting with the ones already installed, which do not have this version's fixes. The update is tried again on the next start.</p>"
}

# Whether the image the server starts from checks who sends it requests. An
# image built before that check answers anyone. The image itself is asked:
# 0 it does, 1 it does not, anything else the question could not be put.
ruby_image_checks_requests() {
  "${DOCKER}" run --rm --entrypoint sh "yohasebe/monadic-chat:${MONADIC_VERSION:-latest}" \
    -c 'test -f /monadic/lib/monadic/utils/local_request_gate.rb' >/dev/null 2>&1
}

# Whether the running Ruby container has been handed the app's secret. Until
# then its server has not started, which is not a fault of its image.
ruby_has_app_secret() {
  "${DOCKER}" exec monadic-chat-ruby-container sh -c 'test -s /run/monadic-secrets/app' >/dev/null 2>&1
}

# Whether the Ruby container (the server) is running.
ruby_container_running() {
  [ "$("${DOCKER}" inspect --format '{{.State.Running}}' monadic-chat-ruby-container 2>/dev/null)" = "true" ]
}

# The container of an import or export: its name lets one run at a time.
LIBRARY_COPY_CONTAINER="monadic-chat-library-copy"
# Held while the Library's data is used, and how many seconds one waits for it
# (library_lock). Not in ~/monadic, which may be on a disk without locks.
LIBRARY_LOCK_FILE="/tmp/monadic-chat-library-$(id -u).lock"
LIBRARY_LOCK_TRIES=10
library_locked=false

# The services that take requests without asking who sends them are on the
# core network only (services/compose.yml). What the engine says a container
# is attached to decides, not the files it was made from; and what the
# engine does not say is not taken for apart.
INNER_SERVICES="qdrant embeddings privacy extractor"
CORE_NETWORK="monadic-chat-core-network"

# The name the engine gives this project's core network; empty when it has
# made none yet. Returns the engine's status, so a failure is told from none.
core_network_name() {
  "${DOCKER}" network ls --filter "label=com.docker.compose.project=monadic-chat" \
    --filter "label=com.docker.compose.network=${CORE_NETWORK}" --format '{{.Name}}' 2>/dev/null
}

# How the engine has container $1, the core network being named $2. Sets
# INNER_STATE, and for a container that is there INNER_ID and INNER_RUNNING:
#   none     there is no such container
#   apart    it is on the core network and on no other
#   other    it is on something else, or on more than one, or on none
#   unknown  the engine did not say, or said what cannot be read
inner_container_state() {
  local ids info running networks
  INNER_STATE=unknown
  INNER_ID=""
  INNER_RUNNING=""
  ids=$("${DOCKER}" ps -a --no-trunc --filter "name=^$1\$" --format '{{.ID}}' 2>/dev/null) || return
  if [ -z "${ids}" ]; then INNER_STATE=none; return; fi
  case "${ids}" in *[[:space:]]*) return ;; esac
  info=$("${DOCKER}" inspect --format '{{.State.Running}}{{range $name, $_ := .NetworkSettings.Networks}} {{$name}}{{end}}' "${ids}" 2>/dev/null) || return
  running="${info%% *}"
  case "${running}" in true|false) ;; *) return ;; esac
  networks="${info#"${running}"}"; networks="${networks# }"
  INNER_ID="${ids}"
  INNER_RUNNING="${running}"
  INNER_STATE=other
  case "${networks}" in ""|*[[:space:]]*) return ;; esac
  if [ -n "$2" ]; then
    [ "${networks}" = "$2" ] && INNER_STATE=apart
  elif printf '%s' "${networks}" | grep -Eqx "(.*[_-])?${CORE_NETWORK}"; then
    # An engine that labels no network: the one name decides.
    INNER_STATE=apart
  fi
}

# Looks at each inner container. One not on the core network alone (made
# before the networks were two, or left by development) fails the check,
# and so does one the engine does not tell about, which is not touched.
# With "move" ($1) such a container is first stopped and removed, by the
# id it was judged under, to be made anew when its service is next brought
# up (its data is in volumes); a running one only when no service is named
# ($2) or it is the one named. Nothing is removed while any container
# cannot be judged or moved. What is left is named in INNER_SERVICES_LEFT,
# and 1 is returned; what was done goes to a log.
keep_inner_services_apart() {
  local mode="${1:-check}" only="${2:-}" core service container
  local log="${HOME_DIR}/monadic/log/network_check.log"
  INNER_SERVICES_LEFT=""
  core=$(core_network_name) || core=$'\n'
  case "${core}" in *[[:space:]]*)
    INNER_SERVICES_LEFT=" ${INNER_SERVICES}"
    return 1 ;;
  esac
  # First every container is judged: with any that cannot be judged or
  # moved, nothing is removed. Those to move are kept with the id and the
  # state they were judged under, and only they are acted on.
  local to_move="" entry id
  for service in ${INNER_SERVICES}; do
    inner_container_state "monadic-chat-${service}-container" "${core}"
    case "${INNER_STATE}" in none|apart) continue ;; esac
    if [ "${INNER_STATE}" = other ] && [ "${mode}" = move ] \
       && { [ "${INNER_RUNNING}" = false ] || [ -z "${only}" ] || [ "${only}" = "${service}" ]; }; then
      to_move="${to_move} ${service}:${INNER_RUNNING}:${INNER_ID}"
      continue
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S') monadic-chat-${service}-container: ${INNER_STATE}; left as it is" >> "${log}" 2>/dev/null
    INNER_SERVICES_LEFT="${INNER_SERVICES_LEFT} ${service}"
  done
  [ -z "${INNER_SERVICES_LEFT}" ] || return 1

  # One found stopped is removed without a stop, which the engine refuses
  # when it runs by then; what the name holds afterwards is judged again.
  for entry in ${to_move}; do
    service="${entry%%:*}"
    id="${entry##*:}"
    container="monadic-chat-${service}-container"
    case "${entry}" in *:true:*) "${DOCKER}" stop "${id}" >> "${log}" 2>&1 ;; esac
    "${DOCKER}" rm "${id}" >> "${log}" 2>&1
    inner_container_state "${container}" "${core}"
    echo "$(date '+%Y-%m-%d %H:%M:%S') ${container}: not on the core network alone; after removing: ${INNER_STATE}" >> "${log}" 2>/dev/null
    case "${INNER_STATE}" in none|apart) continue ;; esac
    INNER_SERVICES_LEFT="${INNER_SERVICES_LEFT} ${service}"
  done
  [ -z "${INNER_SERVICES_LEFT}" ]
}

# The networks are not as they must be after the services came up: they are
# stopped, so that what is shown is what is so.
refuse_start_for_networks() {
  if ! stop_docker_compose >/dev/null 2>&1; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') the services could not be stopped after the check of the networks failed" \
      >> "${HOME_DIR}/monadic/log/network_check.log" 2>/dev/null
  fi
  report_inner_services_left
}

# After a bring-up that ended with status $1: the networks are checked
# whatever it was, and the services stopped when they are not as they must
# be. Returns 0 only when the bring-up and the check both went well.
after_bring_up() {
  if ! keep_inner_services_apart check; then
    refuse_start_for_networks
    return 1
  fi
  [ "$1" -eq 0 ]
}

# Brings one service ($1) up for `ensure-service`, unless it runs already
# or the engine does not say whether it does. Keeps the id of the container
# it then runs in, only when this call made it run: to be stopped by that
# id should the check after it fail.
STARTED_HERE=""
bring_up_one() {
  local id before log="${HOME_DIR}/monadic/log/network_check.log"
  if ! before=$("${DOCKER}" ps -q --no-trunc --filter "name=^monadic-chat-$1-container\$" 2>/dev/null); then
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1: the engine did not say whether it runs; not brought up" >> "${log}" 2>/dev/null
    return 1
  fi
  [ -z "${before}" ] || return 0
  if ! eval "\"${DOCKER}\" compose ${COMPOSE_FILES} -p \"monadic-chat\" --profile $1 up -d $1_service" 2>/dev/null; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1: its bring-up failed; a container of that name is not taken for this call's" >> "${log}" 2>/dev/null
    return 1
  fi
  id=$("${DOCKER}" ps -q --no-trunc --filter "name=^monadic-chat-$1-container\$" 2>/dev/null)
  STARTED_HERE="${STARTED_HERE} $1=${id}"
}

# Stops what this call set running, and nothing else. A container whose id
# is not known, or that does not stop, is noted by its service.
stop_started_here() {
  local entry id log="${HOME_DIR}/monadic/log/network_check.log"
  for entry in ${STARTED_HERE}; do
    id="${entry#*=}"
    if [ -z "${id}" ]; then
      echo "$(date '+%Y-%m-%d %H:%M:%S') ${entry%%=*}: its container is not known; not stopped after the check of the networks failed" >> "${log}" 2>/dev/null
    elif ! "${DOCKER}" stop "${id}" >/dev/null 2>&1; then
      echo "$(date '+%Y-%m-%d %H:%M:%S') ${entry%%=*}: could not be stopped after the check of the networks failed" >> "${log}" 2>/dev/null
    fi
  done
}

report_inner_services_left() {
  local reason="${INNER_SERVICES_LEFT# }"
  echo "[HTML]: <p data-i18n-key='console.servicesNotApart'><i class='fa-solid fa-circle-exclamation' style='color:#DC4C64;'></i> The networks of these services could not be confirmed, so Monadic Chat was not started.</p>"
  echo "[HTML]: <p><code>${reason}</code></p>"
  echo "[HTML]: <p data-i18n-key='console.fixAndStartAgain'>Fix the cause and press <b>Start</b> again.</p><hr />"
}

# Says that the server did not start, with what the engine said of it ($1:
# the file holding the engine's messages). The last error is the reason.
report_ruby_not_started() {
  local reason
  reason=$(grep -E 'Error response from daemon|^Error' "$1" 2>/dev/null | tail -n 1 | tr -d '\r' \
    | sed -e 's/^[[:space:]]*//' -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')
  echo "[HTML]: <p data-i18n-key='console.rubyNotStarted'><i class='fa-solid fa-circle-exclamation' style='color:#DC4C64;'></i> The Ruby container did not start, so Monadic Chat is not running.</p>"
  [ -n "${reason}" ] && echo "[HTML]: <p><code>${reason}</code></p>"
  echo "[HTML]: <p data-i18n-key='console.fixAndStartAgain'>Fix the cause and press <b>Start</b> again.</p><hr />"
}

build_python_container() {
  local _lock_acquired=false
  if acquire_build_lock; then _lock_acquired=true; fi
  if [ "${_lock_acquired}" != true ]; then
    return 1
  fi
  # Overwrite logs on each run (no per-run directories)
  local logs_dir="${HOME_DIR}/monadic/log"
  mkdir -p "${logs_dir}"
  local build_log="${logs_dir}/docker_build_python.log"
  local health_json="${logs_dir}/python_health.json"
  local meta_json="${logs_dir}/python_meta.json"
  : > "${build_log}"

  # Echo discovery hints for Electron to pick up paths
  echo "[BUILD_RUN_DIR] ${logs_dir}"

  # Resolve install options from user's env via the global read_cfg_bool;
  # the option list is the global PY_OPTIONS (SSOT, defined near the top
  # of this file).

  # Read current values into separate locals (kept as locals, not an
  # associative array, so they remain visible to the JSON/options-file
  # heredocs further down via "${!key}" style expansion).
  local key
  for key in "${PY_OPTIONS[@]}"; do
    local "${key}"="$(read_cfg_bool "$key" false)"
  done

  # Report option changes since the last build (informational — the cache
  # strategy below no longer depends on it: BuildKit keys conditional RUN
  # layers on their ARG values, and the prebuilt default image supplies
  # the heavy common layers via --cache-from).
  local prev_options_file="${logs_dir}/python_build_options.txt"
  local changed_options=""
  if [ -f "$prev_options_file" ]; then
    for key in "${PY_OPTIONS[@]}"; do
      local prev_val
      prev_val=$(grep "^${key}=" "$prev_options_file" 2>/dev/null | cut -d= -f2)
      if [ "${!key}" != "$prev_val" ]; then
        changed_options+="${key}(${prev_val}→${!key}) "
      fi
    done
    if [ -n "$changed_options" ]; then
      echo "[INFO] Install options changed: ${changed_options}" | tee -a "${build_log}"
    fi
  fi

  # All-defaults detection: with every option false, the CI-published
  # default image IS the desired image — pull it instead of building.
  local all_defaults=true
  for key in "${PY_OPTIONS[@]}"; do
    if [ "${!key}" = "true" ]; then all_defaults=false; break; fi
  done
  # The user's pysetup.sh runs in the build, so the prebuilt image is not enough.
  if [ -n "${MONADIC_PYSETUP_FILE}" ]; then
    all_defaults=false
  fi

  local build_args=
  for key in "${PY_OPTIONS[@]}"; do
    build_args+=" --build-arg ${key}=${!key}"
  done

  # Acquire the image into a temporary tag for atomic swap. Three paths:
  #   1. FORCE_REBUILD (menu manual build) → local --no-cache build, the
  #      documented clean-rebuild escape hatch.
  #   2. All options false → pull the prebuilt default image (seconds to
  #      minutes instead of a 15-30 min build). Falls back to a local
  #      build when the pull fails (offline).
  #   3. Any option true → local build with --cache-from the prebuilt
  #      default (pulled best-effort): its inline cache supplies the
  #      heavy apt + pip base layers, so the build only pays for the
  #      enabled option layers.
  local prebuilt_image="ghcr.io/yohasebe/monadic-python:${MONADIC_IMAGE_TAG:-latest}"
  local dockerfile="${ROOT_DIR}/services/python/Dockerfile"
  local ts=$(date +%Y%m%d_%H%M%S)
  local temp_tag="yohasebe/monadic-chat:python-build-${ts}"
  local image_ready=false
  local cache_flags=""

  if [ "${FORCE_REBUILD:-false}" = "true" ]; then
    echo "[INFO] Force rebuild requested by user, using --no-cache" | tee -a "${build_log}"
    cache_flags="--no-cache"
  elif [ "$all_defaults" = "true" ]; then
    echo "[HTML]: <p data-i18n-key='console.pythonPrebuiltNoOptions'><i class='fa-solid fa-cloud-arrow-down' style='color:#61b0ff;'></i> No install options selected — downloading the prebuilt Python image (~0.9 GB, one time) instead of building . . .</p>" | tee -a "${build_log}"
    # PIPESTATUS: the status of the command itself; tee's own (taken by
    # `if cmd | tee`) made a failed pull or build read as a success.
    ${DOCKER} pull "${prebuilt_image}" 2>&1 | tee -a "${build_log}"
    if [ "${PIPESTATUS[0]}" -eq 0 ]; then
      ${DOCKER} tag "${prebuilt_image}" "${temp_tag}"
      image_ready=true
    else
      echo "[WARN] Prebuilt image pull failed; falling back to local build" | tee -a "${build_log}"
    fi
  else
    # Best-effort cache source; the build works without it.
    if ! ${DOCKER} images -q "${prebuilt_image}" | grep -q .; then
      echo "[HTML]: <p data-i18n-key='console.pythonCacheDownload'><i class='fa-solid fa-cloud-arrow-down' style='color:#61b0ff;'></i> Downloading the default Python image (~0.9 GB, one time) to use as a build cache . . .</p>" | tee -a "${build_log}"
    fi
    ${DOCKER} pull "${prebuilt_image}" 2>&1 | tee -a "${build_log}" || true
    if ${DOCKER} images -q "${prebuilt_image}" | grep -q .; then
      cache_flags="--cache-from ${prebuilt_image}"
      echo "[INFO] Using prebuilt default image as build cache source" | tee -a "${build_log}"
    fi
  fi

  if [ "$image_ready" != "true" ]; then
    echo "[HTML]: <p data-i18n-key='console.pythonBuildStarting'>Starting Python image build (atomic) . . .</p>" | tee -a "${build_log}"
    # IMPORTANT: cache_flags must not be quoted so an empty value expands to nothing
    set_setup_script_build_flags pysetup
    DOCKER_BUILDKIT=1 ${DOCKER} build --load ${cache_flags} "${SETUP_BUILD_FLAGS[@]}" -f "${dockerfile}" ${build_args} -t "${temp_tag}" "${ROOT_DIR}/services/python" 2>&1 | tee -a "${build_log}"
    if [ "${PIPESTATUS[0]}" -ne 0 ]; then
      echo "[ERROR] Docker build failed" | tee -a "${build_log}"
      echo "[BUILD_COMPLETE] failed"
      release_build_lock
      return 1
    fi
  fi

  # Health checks (feature-aware)
  echo "[HTML]: <p data-i18n-key='console.healthChecks'>Running health checks . . .</p>" | tee -a "${build_log}"
  {
    echo "{"
    echo "  \"timestamp\": \"${ts}\"," 
         "\"monadic_version\": \"${MONADIC_VERSION}\"," 
         "\"host_os\": \"${HOST_OS}\"," 
         "\"options\": {\"INSTALL_LATEX\": ${INSTALL_LATEX}, \"IMGOPT_IMAGEMAGICK\": ${IMGOPT_IMAGEMAGICK}, \"PYOPT_NLTK\": ${PYOPT_NLTK}, \"PYOPT_SPACY\": ${PYOPT_SPACY}, \"PYOPT_GENSIM\": ${PYOPT_GENSIM}, \"PYOPT_LIBROSA\": ${PYOPT_LIBROSA}, \"PYOPT_MEDIAPIPE\": ${PYOPT_MEDIAPIPE}, \"PYOPT_TRANSFORMERS\": ${PYOPT_TRANSFORMERS}, \"PYOPT_PLOTLY_STATIC\": ${PYOPT_PLOTLY_STATIC}, \"PYOPT_JUPYTERLAB\": ${PYOPT_JUPYTERLAB}} ,"
    # LaTeX
    if [ "${INSTALL_LATEX}" = "true" ]; then
      ${DOCKER} run --rm "${temp_tag}" sh -lc 'pdflatex -version >/dev/null 2>&1'; LATEX_OK=$?
      echo "  \"latex\": ${LATEX_OK:-1} == 0 ? true : false," | sed 's/ == 0 ? true : false/,/g' >/dev/null
    fi
  } >/dev/null
  # Build structured JSON using python inside container for accurate booleans
  ${DOCKER} run --rm "${temp_tag}" sh -lc "python - <<'PY'
import json, shutil, os, importlib
res = { 'checks': {} }
res['checks']['latex'] = shutil.which('pdflatex') is not None
res['checks']['imagemagick'] = shutil.which('convert') is not None
mods = ['nltk','spacy','sklearn','gensim','librosa','mediapipe','transformers','kaleido']
res['checks']['python'] = { m: False for m in mods }
for m in mods:
  try:
    importlib.import_module(m)
    res['checks']['python'][m] = True
  except Exception:
    pass
print(json.dumps(res))
PY
" > "${health_json}" 2>/dev/null || echo '{"checks": {}}' > "${health_json}"

  # Build the meta.json "build_args" block from the same PY_OPTIONS
  # array that drove `--build-arg` so the two cannot drift.
  local meta_build_args=""
  local i
  for ((i = 0; i < ${#PY_OPTIONS[@]}; i++)); do
    local mk="${PY_OPTIONS[i]}"
    if [ ${i} -eq 0 ]; then
      meta_build_args+="    \"${mk}\": ${!mk}"
    else
      meta_build_args+=$',\n    "'"${mk}"'": '"${!mk}"
    fi
  done

  # Write meta.json
  cat > "${meta_json}" <<META
{
  "timestamp": "${ts}",
  "monadic_version": "${MONADIC_VERSION}",
  "host_os": "${HOST_OS}",
  "image_temp_tag": "${temp_tag}",
  "build_args": {
${meta_build_args}
  }
}
META

  # If everything looks good, retag atomically to version and latest
  echo "[HTML]: <p data-i18n-key='console.verifyingImage'>Verifying image . . .</p>" | tee -a "${build_log}"
  if ${DOCKER} run --rm "${temp_tag}" python -c "import sys; sys.exit(0)" >/dev/null 2>&1; then
    local built_image
    built_image=$("${DOCKER}" image inspect -f '{{.Id}}' "${temp_tag}" 2>/dev/null)
    "${DOCKER}" tag "${temp_tag}" yohasebe/python:${MONADIC_VERSION}
    "${DOCKER}" tag yohasebe/python:${MONADIC_VERSION} yohasebe/python:latest
    "${DOCKER}" rmi "${temp_tag}" >/dev/null 2>&1 || true
    echo "[HTML]: <p data-i18n-key='console.pythonUpdated'>Python image updated successfully.</p>" | tee -a "${build_log}"

    # Save current install options for future comparison — driven by
    # the same PY_OPTIONS array so order and coverage stay in sync.
    : > "${prev_options_file}"
    for key in "${PY_OPTIONS[@]}"; do
      echo "${key}=${!key}" >> "${prev_options_file}"
    done
    echo "[INFO] Saved build options to ${prev_options_file}" | tee -a "${build_log}"

    # A running Python container is created again from the new image
    local python_container_name="monadic-chat-python-container"
    if ${DOCKER} ps --format '{{.Names}}' | grep -q "^${python_container_name}$"; then
      echo "[HTML]: <p data-i18n-key='console.pythonRestarting'>Restarting Python container to use new image...</p>" | tee -a "${build_log}"
      set_docker_compose
      if recreate_python_container "${build_log}" "${built_image}"; then
        echo "[INFO] Python container now runs the new image" | tee -a "${build_log}"
      else
        # The image was built; only the running container is not on it yet.
        echo "[WARNING] The Python container could not be moved to the new image. Restart Monadic Chat to use it." | tee -a "${build_log}"
        echo "[HTML]: <p data-i18n-key='console.pythonNotConfirmed'><i class='fa-solid fa-circle-exclamation' style='color:#FF7F07;'></i> The new Python image was built, but the Python container could not be confirmed to run it. Restart Monadic Chat to use the new image.</p>"
      fi
    else
      echo "[INFO] Python container not running. New image will be used on next start." | tee -a "${build_log}"
    fi
  else
    echo "[ERROR] Health verification failed; keeping current image" | tee -a "${build_log}"
    "${DOCKER}" rmi "${temp_tag}" >/dev/null 2>&1 || true
    echo "[BUILD_COMPLETE] failed"
    echo "Please check the following log files under: ${logs_dir}"
    release_build_lock
    return 1
  fi

  # Cleanup older images but keep logs
  remove_older_images yohasebe/python
  remove_project_dangling_images

  echo "[BUILD_LOG] ${build_log}"
  echo "[HEALTH_JSON] ${health_json}"
  echo "[META_JSON] ${meta_json}"
  echo "Build logs are available under: ${logs_dir}"
  echo "[BUILD_COMPLETE] success"

  # Save container version information to prevent unnecessary full rebuilds on next start
  save_container_versions "silent"

  release_build_lock
}

# Ensure Ruby control-plane matches Python data-plane compatibility
ensure_ruby_compat_with_python() {
  local ruby_container_name="monadic-chat-ruby-container"
  local ruby_cp_ver=$(${DOCKER} inspect --format='{{range .Config.Env}}{{println .}}{{end}}' ${ruby_container_name} 2>/dev/null | grep '^MONADIC_COMPAT_VERSION=' | cut -d= -f2)
  ruby_cp_ver=${ruby_cp_ver:-none}

  # Desired (target) version is taken from the Python Dockerfile in the working copy
  local python_dockerfile="${ROOT_DIR}/services/python/Dockerfile"
  local target_ver=$(grep -E '^ENV[[:space:]]+MONADIC_COMPAT_VERSION=' "$python_dockerfile" | sed -E 's/.*MONADIC_COMPAT_VERSION="?([^"\n]+)"?.*/\1/' | tail -n1)
  target_ver=${target_ver:-unknown}

  if [ -z "$target_ver" ] || [ "$target_ver" = "unknown" ]; then
    return 0
  fi

  if [ "$ruby_cp_ver" != "$target_ver" ]; then
    echo "[HTML]: <p data-i18n-key='console.rubyCompatRebuild' data-p-expected='$(attr_text "${target_ver}")' data-p-actual='$(attr_text "${ruby_cp_ver}")'><i class='fa-solid fa-gem'></i> Rebuilding Ruby container for compatibility (expected=${target_ver}, actual=${ruby_cp_ver}).</p>"
    build_ruby_container || report_image_update_failed
  fi
}

# Function to build Selenium container.
# Production: the image is prebuilt and user-independent — pull (or
# refresh) it from ghcr.io instead of building. Development
# (MONADIC_DEV=true): build locally via the explicit build overlay.
build_selenium_container() {
  local _lock_acquired=false
  if acquire_build_lock; then _lock_acquired=true; fi
  if [ "${_lock_acquired}" != true ]; then
    return 1
  fi
  local log_file="${HOME_DIR}/monadic/log/docker_build.log"

  # Create directory if it doesn't exist
  mkdir -p "$(dirname "${log_file}")"

  set_docker_compose
  local fetched
  if [[ "${MONADIC_DEV:-false}" == "true" ]]; then
    echo "Building Selenium container..." | tee -a "${log_file}"
    eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} -f \"${ROOT_DIR}/services/selenium/compose.build.yml\" -p monadic-chat --profile selenium build selenium_service" 2>&1 | tee -a "${log_file}"
    fetched=${PIPESTATUS[0]}
  else
    echo "[HTML]: <p data-i18n-key='console.seleniumDownload'><i class='fa-solid fa-cloud-arrow-down' style='color:#61b0ff;'></i> Downloading the prebuilt browser automation image (~1.5 GB on first download) . . .</p>"
    eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} -p monadic-chat --profile selenium pull selenium_service" 2>&1 | tee -a "${log_file}"
    fetched=${PIPESTATUS[0]}
  fi

  if service_image_ready "${fetched}" "${MONADIC_DEV:-false}" "ghcr.io/yohasebe/monadic-selenium:${MONADIC_IMAGE_TAG:-latest}" "browser automation" "${log_file}"; then
    echo "Selenium container built successfully" | tee -a "${log_file}"
    put_running_service_on_image "${log_file}" selenium selenium_service monadic-chat-selenium-container \
      "ghcr.io/yohasebe/monadic-selenium:${MONADIC_IMAGE_TAG:-latest}" "Selenium"

    # Restart Ruby container if it's running to update SELENIUM_AVAILABLE environment variable
    if ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-ruby-container$"; then
      echo "Restarting Ruby container to detect Selenium..." | tee -a "${log_file}"
      ${DOCKER} restart monadic-chat-ruby-container 2>&1 | tee -a "${log_file}"
      echo "Ruby container restarted." | tee -a "${log_file}"
    fi

    echo "Selenium container setup completed." | tee -a "${log_file}"
  else
    echo "Failed to build Selenium container" | tee -a "${log_file}"
    release_build_lock
    return 1
  fi

  remove_project_dangling_images
  release_build_lock
}

# Function to build user containers
build_user_containers() {
  local _lock_acquired=false
  if acquire_build_lock; then _lock_acquired=true; fi
  if [ "${_lock_acquired}" != true ]; then
    return 1
  fi
  local home_paths=("${HOME_DIR}/monadic/data/services" "~/monadic/data/services")
  for i in "${!home_paths[@]}"; do
    home_paths[$i]=$(eval echo "${home_paths[$i]}")
    home_paths[$i]=$(normalize_path "${home_paths[$i]}")
  done

  # Add app-specific service directories (~/monadic/data/apps/*/services)
  local apps_dir=$(eval echo "~/monadic/data/apps")
  if [ -d "$apps_dir" ]; then
    for app_svc in "$apps_dir"/*/services; do
      [ -d "$app_svc" ] && home_paths+=("$(normalize_path "$app_svc")")
    done
  fi

  # Remove non-existent paths and empty strings
  home_paths=($(printf "%s\n" "${home_paths[@]}" | sort -u | grep -v '^$'))

  # Written where the containers cannot reach (not the shared folder, where
  # code a model runs could swap it before the build reads it).
  local compose="${HOME_DIR}/monadic/config/compose_user.yml"
  mkdir -p "${HOME_DIR}/monadic/config"
  local found_compose_files=false

  local compose_user=""
  for home_path in "${home_paths[@]}"; do
    while IFS= read -r file; do
      if [ ! -z "$file" ]; then
        file=$(normalize_path "$file")
        compose_user+="  - ${file}"$'\n'
        found_compose_files=true
      fi
    done < <(find "${home_path}" -name "compose.yml" 2>/dev/null)
  done

  if [ "$found_compose_files" = false ]; then
    release_build_lock
    return 2  # Special return code for "no user containers found"
  fi

  local log_file="${HOME_DIR}/monadic/log/docker_build.log"
  
  # Create directory if it doesn't exist
  mkdir -p "$(dirname "${log_file}")"

  cat <<EOF >"${compose}"
include:
${compose_user}

networks:
  monadic-chat-network:
    driver: bridge
  monadic-chat-core-network:
    driver: bridge

volumes:
  data:
EOF

  # Execute docker compose build and redirect output to log file
  ${DOCKER} compose ${REPORTING} -f "${compose}" build --no-cache 2>&1 | tee "${log_file}"
  local build_status=${PIPESTATUS[0]}

  # remove compose_user.yml
  rm -f "${compose}"
  if [ "${build_status}" -ne 0 ]; then
    echo "[ERROR] User container build failed. See ${log_file}." | tee -a "${log_file}"
    release_build_lock
    return 1
  fi

  # User containers have their own image names, so we only clean up dangling images
  remove_project_dangling_images

  # Informational message only; orchestration will self-check on next Start
  echo "[HTML]: <p data-i18n-key='console.userContainersUpdated'><i class='fa-solid fa-circle-info' style='color:#61b0ff;'></i> User containers updated. On the next Start, the system will check orchestration health and refresh Ruby automatically if needed.</p>"
  release_build_lock
}

# Format tab-separated Docker disk usage as one HTML message.
format_docker_disk_usage() {
  # Build HTML table as a single string
  local html_table="<table class='disk-usage'>"
  html_table="${html_table}<tr>"
  html_table="${html_table}<th>TYPE</th>"
  html_table="${html_table}<th>TOTAL</th>"
  html_table="${html_table}<th>ACTIVE</th>"
  html_table="${html_table}<th>SIZE</th>"
  html_table="${html_table}<th>RECLAIMABLE</th>"
  html_table="${html_table}</tr>"

  # Preserve spaces within types and reclaimable values.
  local type total active size reclaimable
  while IFS=$'\t' read -r type total active size reclaimable; do
    [ -n "$type" ] || continue

    html_table="${html_table}<tr>"
    html_table="${html_table}<td>${type}</td>"
    html_table="${html_table}<td>${total}</td>"
    html_table="${html_table}<td>${active}</td>"
    html_table="${html_table}<td>${size}</td>"
    html_table="${html_table}<td>${reclaimable}</td>"
    html_table="${html_table}</tr>"
  done <<< "$1"

  html_table="${html_table}</table>"

  # Output the complete table as one HTML message
  echo "[HTML]: ${html_table}"
}

# Function to check Docker disk space and warn if insufficient
check_docker_disk_space() {
  echo "[HTML]: <p data-i18n-key='console.diskUsageCheck'>Checking Docker disk usage...</p>"

  local disk_data
  if disk_data=$(${DOCKER} system df --format '{{.Type}}\t{{.TotalCount}}\t{{.Active}}\t{{.Size}}\t{{.Reclaimable}}' 2>/dev/null) && [ -n "$disk_data" ]; then
    format_docker_disk_usage "$disk_data"

    # Note: We no longer warn based on reclaimable space, as it's not a reliable
    # indicator of available disk space. Docker will fail with clear error messages
    # if it actually runs out of space during builds.
  else
    # Older Docker versions may not support --format; continue without a table.
    echo "[HTML]: <p data-i18n-key='console.diskUsageUnknown'><i class='fa-solid fa-circle-info' style='color:#61b0ff;'></i>Unable to check Docker disk usage. Proceeding with build...</p>"
  fi
}

# Function to build Docker Compose with the option whether to use cache or not
build_docker_compose() {
  local _lock_acquired=false
  if acquire_build_lock; then _lock_acquired=true; fi
  if [ "${_lock_acquired}" != true ]; then
    return 1
  fi

  # Set trap to release lock on interrupt
  # Note: We don't exit here, just release lock and let the signal propagate
  trap 'release_build_lock' INT TERM

  # use or not use cache
  if [[ "$1" == "no-cache" ]]; then
    use_cache="--no-cache"
  else
    use_cache=""
  fi

  set_docker_compose
  remove_containers
  make_page_files
  
  # Create timestamp for log file
  local log_file="${HOME_DIR}/monadic/log/docker_build.log"
  
  # Create directory if it doesn't exist
  mkdir -p "$(dirname "${log_file}")"
  
  # Calculate gems fingerprint for Ruby container labeling
  local gems_fingerprint
  if [ -f "${ROOT_DIR}/services/ruby/Gemfile" ] && [ -f "${ROOT_DIR}/services/ruby/Gemfile.lock" ] && [ -f "${ROOT_DIR}/services/ruby/monadic.gemspec" ] && [ -f "${ROOT_DIR}/services/ruby/rsyntaxtree/Gemfile.lock" ]; then
    gems_fingerprint=$(cat "${ROOT_DIR}/services/ruby/Gemfile" "${ROOT_DIR}/services/ruby/Gemfile.lock" "${ROOT_DIR}/services/ruby/monadic.gemspec" "${ROOT_DIR}/services/ruby/rsyntaxtree/Gemfile.lock" | sha256sum | awk '{print $1}')
  else
    gems_fingerprint="unknown"
  fi
  export GEMS_FINGERPRINT="$gems_fingerprint"

  # Read install options for Python container build args (global read_cfg_bool)
  local INSTALL_LATEX=$(read_cfg_bool "INSTALL_LATEX" false)
  local PYOPT_NLTK=$(read_cfg_bool "PYOPT_NLTK" false)
  local PYOPT_SPACY=$(read_cfg_bool "PYOPT_SPACY" false)
  local PYOPT_GENSIM=$(read_cfg_bool "PYOPT_GENSIM" false)
  local PYOPT_LIBROSA=$(read_cfg_bool "PYOPT_LIBROSA" false)
  local PYOPT_MEDIAPIPE=$(read_cfg_bool "PYOPT_MEDIAPIPE" false)
  local PYOPT_TRANSFORMERS=$(read_cfg_bool "PYOPT_TRANSFORMERS" false)
  local PYOPT_PLOTLY_STATIC=$(read_cfg_bool "PYOPT_PLOTLY_STATIC" false)
  local PYOPT_JUPYTERLAB=$(read_cfg_bool "PYOPT_JUPYTERLAB" false)
  local IMGOPT_IMAGEMAGICK=$(read_cfg_bool "IMGOPT_IMAGEMAGICK" false)

  # Export install options and gems fingerprint as environment variables for compose.yml to reference
  export INSTALL_LATEX PYOPT_NLTK PYOPT_SPACY PYOPT_GENSIM PYOPT_LIBROSA PYOPT_MEDIAPIPE PYOPT_TRANSFORMERS PYOPT_PLOTLY_STATIC PYOPT_JUPYTERLAB IMGOPT_IMAGEMAGICK

  # Debug: log the actual command being executed
  local build_start_time=$(date '+%Y-%m-%d %H:%M:%S')
  echo "======================================" >> "${log_file}"
  echo "[BUILD START] ${build_start_time}" >> "${log_file}"
  echo "======================================" >> "${log_file}"
  echo "[DEBUG] DOCKER='${DOCKER}'" >> "${log_file}"
  echo "[DEBUG] COMPOSE_FILES='${COMPOSE_FILES}'" >> "${log_file}"
  echo "[DEBUG] REPORTING='${REPORTING}'" >> "${log_file}"
  echo "[DEBUG] use_cache='${use_cache}'" >> "${log_file}"
  echo "[DEBUG] Install options: INSTALL_LATEX=${INSTALL_LATEX} PYOPT_NLTK=${PYOPT_NLTK} PYOPT_SPACY=${PYOPT_SPACY} PYOPT_GENSIM=${PYOPT_GENSIM} PYOPT_LIBROSA=${PYOPT_LIBROSA} PYOPT_MEDIAPIPE=${PYOPT_MEDIAPIPE} PYOPT_TRANSFORMERS=${PYOPT_TRANSFORMERS} PYOPT_PLOTLY_STATIC=${PYOPT_PLOTLY_STATIC} PYOPT_JUPYTERLAB=${PYOPT_JUPYTERLAB} IMGOPT_IMAGEMAGICK=${IMGOPT_IMAGEMAGICK}" >> "${log_file}"
  echo "" >> "${log_file}"
  echo "[DISK USAGE BEFORE BUILD]" >> "${log_file}"
  ${DOCKER} system df >> "${log_file}" 2>&1 || echo "Unable to get disk usage" >> "${log_file}"
  echo "" >> "${log_file}"
  echo "[DEBUG] GEMS_FINGERPRINT='${gems_fingerprint}'" >> "${log_file}"
  echo "[DEBUG] Executing: GEMS_FINGERPRINT='${gems_fingerprint}' '${DOCKER}' compose ${REPORTING} ${COMPOSE_FILES} build ${use_cache}" >> "${log_file}"
  echo "======================================" >> "${log_file}"
  echo "" >> "${log_file}"

  # Pull the prebuilt service images BEFORE building. embeddings, qdrant,
  # selenium, privacy and extractor (when opted in) have no local build:
  # configuration (consumed directly); the python default image is pulled
  # best-effort as the --cache-from source for the compose-driven python
  # build (see cache_from in its compose.yml). The verification step after
  # the build fails when a required pull did not produce an image.
  local pull_services="embeddings_service qdrant_service selenium_service"
  local pull_note="<li data-i18n-key='console.imageEmbeddings'>text embeddings (~1.1 GB)</li><li data-i18n-key='console.imageVectorDb'>vector database (~0.3 GB)</li><li data-i18n-key='console.imageBrowser'>browser automation (~1.5 GB)</li>"
  if [[ "${PRIVACY_FILTER:-true}" == "true" ]]; then
    pull_services="${pull_services} privacy_service"
    pull_note="${pull_note}<li data-i18n-key='console.imagePrivacy'>privacy filter (~0.7 GB)</li>"
  fi
  if [[ "${EXTRACTOR_SERVICE:-false}" == "true" ]]; then
    pull_services="${pull_services} extractor_service"
    pull_note="${pull_note}<li data-i18n-key='console.imageLibraryPack'>Library Quality Pack (~1.3 GB)</li>"
  fi
  # Byte-level progress is not visible in this console (non-TTY pulls only
  # report per-layer milestones), so announce what is being downloaded and
  # its rough size up front to avoid a long silent wait.
  echo "[HTML]: <p data-i18n-key='console.serviceImagesDownload'><i class='fa-solid fa-cloud-arrow-down' style='color:#61b0ff;'></i> Downloading prebuilt service images. This happens once; later updates only fetch changed layers.</p><ul>${pull_note}</ul>"
  eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} ${ALL_PROFILES_UP} pull ${pull_services} 2>&1 | tee -a \"${log_file}\""
  echo "[HTML]: <p data-i18n-key='console.pythonCacheSource'><i class='fa-solid fa-cloud-arrow-down' style='color:#61b0ff;'></i> Downloading the default Python image (~0.9 GB) as a build cache source . . .</p>"
  ${DOCKER} pull "ghcr.io/yohasebe/monadic-python:${MONADIC_IMAGE_TAG:-latest}" 2>&1 | tee -a "${log_file}" || true

  # Execute docker compose build and redirect output to log file with or without cache
  # Include all profiles so profiled services (python, selenium) are also built
  local build_start_epoch=$(date +%s)
  # The pipe is outside eval: PIPESTATUS after `eval "a | tee"` is eval's
  # own status, which is tee's, so a failed build read as a success.
  export_setup_script_contents
  eval "GEMS_FINGERPRINT=\"${gems_fingerprint}\" \"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} ${ALL_PROFILES_UP} build ${use_cache}" 2>&1 | tee -a "${log_file}"
  local build_status=${PIPESTATUS[0]}
  unset_setup_script_contents
  local build_end_epoch=$(date +%s)
  local build_duration=$((build_end_epoch - build_start_epoch))

  # Log build completion status
  local build_end_time=$(date '+%Y-%m-%d %H:%M:%S')
  echo "" >> "${log_file}"
  echo "======================================" >> "${log_file}"
  echo "[BUILD END] ${build_end_time}" >> "${log_file}"
  echo "[BUILD DURATION] ${build_duration} seconds" >> "${log_file}"
  echo "[BUILD STATUS] Exit code: ${build_status}" >> "${log_file}"
  echo "======================================" >> "${log_file}"

  # Check if build succeeded
  if [ $build_status -ne 0 ]; then
    echo "[HTML]: <p data-i18n-key='console.composeBuildFailed' data-p-code='$(attr_text "${build_status}")'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i>Docker compose build failed with exit code ${build_status}.</p>"
    echo "[BUILD FAILED] Exit code: ${build_status}" >> "${log_file}"
    release_build_lock
    trap - INT TERM
    return 1
  fi

  # Verify all required images were created
  echo "" >> "${log_file}"
  echo "[IMAGE VERIFICATION]" >> "${log_file}"
  local all_images_exist=true
  for image in "yohasebe/monadic-chat" "yohasebe/python" "ghcr.io/yohasebe/monadic-embeddings" "ghcr.io/yohasebe/monadic-qdrant" "ghcr.io/yohasebe/monadic-selenium"; do
    if ! ${DOCKER} images | grep -q "${image}"; then
      all_images_exist=false
      echo "[HTML]: <p data-i18n-key='console.imageNotCreated' data-p-image='$(attr_text "${image}")'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i>Required image '${image}' was not created during build.</p>"
      echo "  ✗ ${image} - NOT FOUND" >> "${log_file}"
    else
      local image_info=$(${DOCKER} images "${image}" --format "{{.Repository}}:{{.Tag}} ({{.Size}})" | head -1)
      echo "  ✓ ${image_info}" >> "${log_file}"
    fi
  done

  if [ "$all_images_exist" = false ]; then
    echo "[RESULT] Image verification FAILED - some required images are missing" >> "${log_file}"
    release_build_lock
    trap - INT TERM
    return 1
  else
    echo "[RESULT] Image verification PASSED - all required images present" >> "${log_file}"
  fi

  "${DOCKER}" tag yohasebe/monadic-chat:${MONADIC_VERSION} yohasebe/monadic-chat:latest

  # Save container version information after building
  save_container_versions "silent"

  # The full build covers python/privacy/extractor too, so record the same
  # option snapshots the per-container builds write. Without this, a fresh
  # install that went through the full build had no baseline and the
  # Settings option-diff started from nothing.
  write_build_options_snapshots

  remove_older_images yohasebe/monadic-chat
  remove_project_dangling_images
  release_build_lock

  # Clear trap before returning
  trap - INT TERM
  return 0
}

# Function to calculate hash for Dockerfile
calculate_docker_hash() {
  local dockerfile_path="$1"
  # Handle both packaged app and development paths
  local alt_path="$(echo "$dockerfile_path" | sed 's/app\.asar/app/')"
  
  if [ -f "$dockerfile_path" ]; then
    shasum -a 256 "$dockerfile_path" | awk '{print $1}'
  elif [ -f "$alt_path" ]; then
    shasum -a 256 "$alt_path" | awk '{print $1}'
  else
    echo "file_not_found"
  fi
}

# The hash of everything that goes into the Python image: its Dockerfile and
# the files it copies (the scripts among them), so that a version whose
# scripts alone changed also makes the image again. compose.yml is not in
# the image; bytecode and Finder files are not part of the source.
calculate_python_image_hash() {
  local dir="${ROOT_DIR}/services/python"
  [ -d "${dir}" ] || dir="$(echo "${dir}" | sed 's/app\.asar/app/')"
  if [ ! -f "${dir}/Dockerfile" ]; then
    echo "file_not_found"
    return
  fi
  (cd "${dir}" && find . -type f ! -name 'compose.yml' ! -name '*.pyc' ! -name '.DS_Store' ! -path '*/__pycache__/*' -print0 \
    | LC_ALL=C sort -z | xargs -0 shasum -a 256) | shasum -a 256 | awk '{print $1}'
}

# Function to save container versions to JSON file in user's config directory
save_container_versions() {
  local config_dir="${HOME_DIR}/monadic/config"
  mkdir -p "$config_dir"
  
  local json_file="${config_dir}/container_versions.json"
  
  # The hash of what goes into the Python image
  local python_hash=$(calculate_python_image_hash)
  
  # Calculate hash for Selenium container Dockerfile
  local selenium_dockerfile="${ROOT_DIR}/services/selenium/Dockerfile"
  local selenium_hash=$(calculate_docker_hash "$selenium_dockerfile")
  
  # Calculate hash for embeddings container Dockerfile
  local embeddings_dockerfile="${ROOT_DIR}/services/embeddings/Dockerfile"
  local embeddings_hash=$(calculate_docker_hash "$embeddings_dockerfile")

  # Create JSON file with version information and hashes
  cat <<EOF > "$json_file"
{
  "version": "${MONADIC_VERSION}",
  "python_hash": "${python_hash}",
  "selenium_hash": "${selenium_hash}",
  "embeddings_hash": "${embeddings_hash}"
}
EOF
  
  if [[ "$1" != "silent" ]]; then
    echo "[HTML]: <p data-i18n-key='console.versionInfoSaved'>Container version information saved to config directory.</p>"
  fi
}

# Extract the string value of KEY from a flat JSON file. Tolerates
# arbitrary whitespace and key order; prints nothing when the key is
# missing or the file is malformed — callers compare against a freshly
# computed value, so a parse failure can only register as "changed"
# (an extra rebuild), never as "unchanged" (a skipped one). No jq/node
# dependency: this script runs on end-user hosts where neither is
# guaranteed. The only writer is save_container_versions above; if it
# ever emits nested JSON, replace this with a real parser.
json_string_value() {
  local file="$1" key="$2"
  sed -nE 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' "$file" 2>/dev/null | head -n1
}

# Function to check if Dockerfiles have changed since last build
# Sets global variables for individual container changes:
#   PYTHON_DOCKERFILE_CHANGED, SELENIUM_DOCKERFILE_CHANGED, EMBEDDINGS_DOCKERFILE_CHANGED
# Returns 0 (true) if any changes detected, 1 (false) otherwise
check_dockerfiles_changed() {
  local config_dir="${HOME_DIR}/monadic/config"
  local json_file="${config_dir}/container_versions.json"

  # Initialize change flags (global variables for use in start_docker_compose)
  PYTHON_DOCKERFILE_CHANGED=false
  SELENIUM_DOCKERFILE_CHANGED=false
  EMBEDDINGS_DOCKERFILE_CHANGED=false

  # Calculate current hashes
  local python_hash=$(calculate_python_image_hash)

  local selenium_dockerfile="${ROOT_DIR}/services/selenium/Dockerfile"
  local selenium_hash=$(calculate_docker_hash "$selenium_dockerfile")

  local embeddings_dockerfile="${ROOT_DIR}/services/embeddings/Dockerfile"
  local embeddings_hash=$(calculate_docker_hash "$embeddings_dockerfile")

  # If the file doesn't exist, consider everything changed
  if [ ! -f "$json_file" ]; then
    PYTHON_DOCKERFILE_CHANGED=true
    SELENIUM_DOCKERFILE_CHANGED=true
    EMBEDDINGS_DOCKERFILE_CHANGED=true
    return 0 # true - changes detected
  fi

  # Read stored hashes from JSON file (see json_string_value: parse
  # failures yield "" which never equals a real hash, so a malformed or
  # reshaped file can only cause an extra rebuild, never a skipped one)
  local stored_python_hash=$(json_string_value "$json_file" "python_hash")
  local stored_selenium_hash=$(json_string_value "$json_file" "selenium_hash")
  local stored_embeddings_hash=$(json_string_value "$json_file" "embeddings_hash")

  # Check each container individually
  if [[ "$stored_python_hash" != "$python_hash" ]]; then
    PYTHON_DOCKERFILE_CHANGED=true
  fi
  if [[ "$stored_selenium_hash" != "$selenium_hash" ]]; then
    SELENIUM_DOCKERFILE_CHANGED=true
  fi
  # Embeddings refresh depends only on its Dockerfile. The help dump is
  # copied into the Ruby image and does not affect the embeddings image.
  if [[ "$stored_embeddings_hash" != "$embeddings_hash" ]]; then
    EMBEDDINGS_DOCKERFILE_CHANGED=true
  fi

  # Return true if any changes detected
  if [[ "$PYTHON_DOCKERFILE_CHANGED" = true || "$SELENIUM_DOCKERFILE_CHANGED" = true || "$EMBEDDINGS_DOCKERFILE_CHANGED" = true ]]; then
    return 0 # true - changes detected
  fi

  # If we get here, no changes detected
  return 1 # false - no changes detected
}

# Function to start Docker Compose
# Migration cleanup: remove the pre-ghcr locally built service images
# (compose now references ghcr.io/yohasebe/monadic-*, so the old local
# tags are orphaned ~5GB of disk). `docker rmi` without -f fails
# harmlessly when a stopped container still references an image; the
# next start retries after `down` has removed those containers.
remove_legacy_prebuilt_images() {
  local ref
  # yohasebe/selenium (locally built) and qdrant/qdrant (upstream pull)
  # joined this list when both moved to ghcr.io prebuilt images
  # (monadic-selenium / monadic-qdrant) in beta.21.
  # Only the latest tag, the one those versions pulled or built.
  for ref in $(image_refs yohasebe/monadic-privacy yohasebe/monadic-embeddings yohasebe/monadic-extractor yohasebe/selenium qdrant/qdrant | grep ':latest$'); do
    echo "[INFO] Removing legacy local image ${ref} (replaced by ghcr.io prebuilt)"
    ${DOCKER} rmi "${ref}" >/dev/null 2>&1 || true
  done
}

start_docker_compose() {
  set_docker_compose
  remove_legacy_prebuilt_images
  ensure_state_dir

  # Wait until Docker is running
  local retries=0
  while ! ${DOCKER} info > /dev/null 2>&1; do
    if [ $retries -ge $RETRY_COUNT ]; then
      echo "Docker did not start. Please start Docker Desktop or the Docker-compatible runtime you use."
      # exit 1
    fi
    retries=$((retries + 1))
    echo "Waiting for Docker to start... (${retries}/${RETRY_COUNT})"
    sleep $RETRY_INTERVAL
  done

  library_begin || return 1
  library_unlock

  # get yohasebe/monadic-chat image tag (prefer version-format tags like X.Y.Z)
  # Use --format to get clean output, then filter for version-like tags
  local all_tags=$(${DOCKER} images --filter "reference=yohasebe/monadic-chat" --format "{{.Tag}}" 2>/dev/null | tr -d '\r')

  # First try to find a tag that looks like a version number (X.Y.Z or X.Y.Z-suffix)
  MONADIC_CHAT_IMAGE_TAG=""
  while IFS= read -r tag; do
    # Skip empty lines and 'latest' tag
    [ -z "$tag" ] || [ "$tag" = "latest" ] && continue
    # Check if tag matches version pattern (e.g., 1.0.0, 1.0.0-beta.1)
    if [[ "$tag" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]; then
      MONADIC_CHAT_IMAGE_TAG="$tag"
      break
    fi
  done <<< "$all_tags"

  # If no version-format tag found, use the first non-latest tag
  if [ -z "${MONADIC_CHAT_IMAGE_TAG}" ]; then
    MONADIC_CHAT_IMAGE_TAG=$(echo "$all_tags" | grep -v "^latest$" | head -1)
  fi

  if [ -z "${MONADIC_CHAT_IMAGE_TAG}" ]; then
    MONADIC_CHAT_IMAGE_TAG="None"
  fi

  if [[ "$1" != "silent" ]]; then
    echo "[HTML]: <p>Monadic Chat app v${MONADIC_VERSION} <i class='fa-solid fa-arrow-right-arrow-left'></i> Container image v${MONADIC_CHAT_IMAGE_TAG}</p>"
  fi

  # Check for all required containers and services
  local needs_full_rebuild=false
  local needs_selective_rebuild=false
  local needs_ruby_rebuild=false
  local needs_user_containers=false

  # Define the list of required containers - these names must match container_name in compose.yml files
  local required_containers=("monadic-chat-ruby-container" "monadic-chat-python-container" "monadic-chat-qdrant-container" "monadic-chat-embeddings-container" "monadic-chat-selenium-container")
  local missing_containers=()

  # Check if main image exists or needs update
  if ! ${DOCKER} images | grep -q "yohasebe/monadic-chat"; then
    echo "[IMAGE NOT FOUND]"
    echo "[HTML]: <p data-i18n-key='console.buildingAll'>Building all Monadic Chat containers. This may take a while...</p>"
    needs_full_rebuild=true
  elif [[ "${MONADIC_CHAT_IMAGE_TAG}" != *"${MONADIC_VERSION}"* ]]; then
    # On a version update, check whether the Python, Selenium or embeddings Dockerfile has changed
    if check_dockerfiles_changed; then
      # Selective rebuild: only rebuild containers with changed Dockerfiles
      local changed_list=""
      if [ "$PYTHON_DOCKERFILE_CHANGED" = true ]; then changed_list="${changed_list}Python "; fi
      if [ "$SELENIUM_DOCKERFILE_CHANGED" = true ]; then changed_list="${changed_list}Selenium "; fi
      if [ "$EMBEDDINGS_DOCKERFILE_CHANGED" = true ]; then changed_list="${changed_list}Embeddings "; fi
      echo "[HTML]: <p data-i18n-key='console.updateRebuildSome' data-p-from='$(attr_text "${MONADIC_CHAT_IMAGE_TAG}")' data-p-to='$(attr_text "${MONADIC_VERSION}")' data-p-list='$(attr_text "${changed_list}")'>App update detected (v${MONADIC_CHAT_IMAGE_TAG} → v${MONADIC_VERSION}). Rebuilding: Ruby ${changed_list}</p>"
      needs_selective_rebuild=true
    else
      echo "[HTML]: <p data-i18n-key='console.updateRebuildRuby' data-p-from='$(attr_text "${MONADIC_CHAT_IMAGE_TAG}")' data-p-to='$(attr_text "${MONADIC_VERSION}")'>App update detected (v${MONADIC_CHAT_IMAGE_TAG} → v${MONADIC_VERSION}). Only rebuilding Ruby container.</p>"
      needs_ruby_rebuild=true
    fi
  elif [[ "$1" != "silent" ]]; then
    echo "[HTML]: <p data-i18n-key='console.checkingIntegrity'>Checking container integrity...</p>"
  fi
  
  # If we haven't decided on a full rebuild, check individual containers
  if [ "$needs_full_rebuild" = false ] && [ "$needs_selective_rebuild" = false ] && [ "$needs_ruby_rebuild" = false ]; then
    for container in "${required_containers[@]}"; do
      # Use more reliable method to check for container existence
      if ! ${DOCKER} container ls --all --format "{{.Names}}" | grep -q "^${container}$"; then
        missing_containers+=("$container")
        echo "[HTML]: <p data-i18n-key='console.containerNotFound' data-p-name='$(attr_text "${container}")'>Container '$container' not found.</p>"
      fi
    done
    
    # If any containers are missing, do a full rebuild
    if [ ${#missing_containers[@]} -gt 0 ]; then
      echo "[HTML]: <p data-i18n-key='console.missingContainers'>Missing containers detected. Rebuilding all containers...</p>"
      needs_full_rebuild=true
    fi
  fi
  
  # Check for user containers
  if [[ "$COMPOSE_MAIN" != "${ROOT_DIR}/services/compose.yml" ]]; then
    # We have user compose files, check if they need to be built
    local home_paths=("${HOME_DIR}/monadic/data/services" "~/monadic/data/services")
    local user_compose_files=()

    for i in "${!home_paths[@]}"; do
      home_paths[$i]=$(eval echo "${home_paths[$i]}")
      home_paths[$i]=$(normalize_path "${home_paths[$i]}")
    done

    # Add app-specific service directories (~/monadic/data/apps/*/services)
    local apps_dir=$(eval echo "~/monadic/data/apps")
    if [ -d "$apps_dir" ]; then
      for app_svc in "$apps_dir"/*/services; do
        [ -d "$app_svc" ] && home_paths+=("$(normalize_path "$app_svc")")
      done
    fi

    # Find user compose files
    for home_path in "${home_paths[@]}"; do
      while IFS= read -r file; do
        if [ ! -z "$file" ]; then
          file=$(normalize_path "$file")
          user_compose_files+=("$file")
        fi
      done < <(find "${home_path}" -name "compose.yml" 2>/dev/null)
    done
    
    # If we have user compose files, inform but don't build automatically
    if [ ${#user_compose_files[@]} -gt 0 ]; then
      echo "[HTML]: <p data-i18n-key='console.userContainersFound'>User container configuration detected. Use 'Build User Containers' from the Actions menu to build them.</p>"
    fi
  fi
  
  # Build containers based on what we need
  if [ "$needs_full_rebuild" = true ]; then
    if ! build_docker_compose "no-cache"; then
      echo "[HTML]: <p data-i18n-key='console.checkLogFiles'>Please check the following log files in the log folder (Open &gt; Open Log Folder):</p><ul><li><code>docker_build.log</code></li></ul>"
      return 1
    fi
    if [[ "$1" != "silent" ]]; then
      echo "[HTML]: <p data-i18n-key='console.startingAll'>Starting all Monadic Chat containers...</p>"
    fi
  elif [ "$needs_selective_rebuild" = true ]; then
    # Selective rebuild: only rebuild containers with changed Dockerfiles (--no-cache)
    # Ruby is always rebuilt on version update
    local updated=true
    DEFER_VERSION_SAVE=true build_ruby_container || updated=false

    # Rebuild only the containers whose Dockerfiles have changed
    if [ "$PYTHON_DOCKERFILE_CHANGED" = true ]; then
      # A Dockerfile change ships with an app update whose CI run already
      # published a matching default image — pull it as the cache source
      # so the rebuild only pays for the user's enabled option layers
      # (cache_from in the python compose.yml).
      echo "[HTML]: <p data-i18n-key='console.pythonDockerfileChanged'><i class='fa-brands fa-python'></i> Rebuilding Python container (Dockerfile changed)... Downloading the updated default image as a cache source first.</p>"
      ${DOCKER} pull "ghcr.io/yohasebe/monadic-python:${MONADIC_IMAGE_TAG:-latest}" 2>&1 | tee -a "${HOME_DIR}/monadic/log/docker_build.log" || true
      export_setup_script_contents
      eval "\"${DOCKER}\" compose ${REPORTING} -f \"${ROOT_DIR}/services/python/compose.yml\" build python_service 2>&1" | tee -a "${HOME_DIR}/monadic/log/docker_build.log"
      [ "${PIPESTATUS[0]}" -eq 0 ] || updated=false
      unset_setup_script_contents
    fi
    if [ "$SELENIUM_DOCKERFILE_CHANGED" = true ]; then
      # Selenium is prebuilt too (compose.yml has no build section): pull it.
      echo "[HTML]: <p data-i18n-key='console.seleniumDockerfileChanged'><i class='fa-solid fa-globe'></i> Refreshing Selenium container image (Dockerfile changed)...</p>"
      eval "\"${DOCKER}\" compose ${REPORTING} -f \"${ROOT_DIR}/services/selenium/compose.yml\" --profile selenium pull selenium_service 2>&1" | tee -a "${HOME_DIR}/monadic/log/docker_build.log"
      [ "${PIPESTATUS[0]}" -eq 0 ] || updated=false
    fi
    if [ "$EMBEDDINGS_DOCKERFILE_CHANGED" = true ]; then
      # Embeddings is prebuilt: a Dockerfile change ships with an app update
      # whose CI run already published the matching image — pull it instead
      # of building locally.
      echo "[HTML]: <p data-i18n-key='console.embeddingsDockerfileChanged'><i class='fa-solid fa-database'></i> Refreshing Embeddings container image (Dockerfile changed)...</p>"
      eval "\"${DOCKER}\" compose ${REPORTING} -f \"${ROOT_DIR}/services/embeddings/compose.yml\" pull embeddings_service 2>&1" | tee -a "${HOME_DIR}/monadic/log/docker_build.log"
      [ "${PIPESTATUS[0]}" -eq 0 ] || updated=false
    fi

    if [ "${updated}" = true ]; then
      # Save updated container versions after selective rebuild
      save_container_versions "silent"
      if [[ "$1" != "silent" ]]; then
        echo "[HTML]: <p data-i18n-key='console.startingUpdatedImages'>Starting containers with updated images...</p>"
      fi
    else
      report_image_update_failed
    fi
  elif [ "$needs_ruby_rebuild" = true ]; then
    # Only rebuild Ruby container
    if build_ruby_container; then
      if [[ "$1" != "silent" ]]; then
        echo "[HTML]: <p data-i18n-key='console.startingUpdatedRuby'>Starting containers with updated Ruby container...</p>"
      fi
    else
      report_image_update_failed
    fi
  elif [[ "$1" != "silent" ]]; then
    echo "[HTML]: <p data-i18n-key='console.allAvailable'>All containers are available. Moving on...</p>"
  fi

  # Ensure Ruby gem dependencies are up to date (hash-based comparison only)
  # This check is skipped if we already did a full, selective, or Ruby rebuild above
  if command -v sha256sum >/dev/null 2>&1; then
    if [ "$needs_full_rebuild" != true ] && [ "$needs_selective_rebuild" != true ] && [ "$needs_ruby_rebuild" != true ]; then
      local gems_hash current_hash image_ref
      if [ -f "${ROOT_DIR}/services/ruby/Gemfile" ] && [ -f "${ROOT_DIR}/services/ruby/Gemfile.lock" ] && [ -f "${ROOT_DIR}/services/ruby/monadic.gemspec" ] && [ -f "${ROOT_DIR}/services/ruby/rsyntaxtree/Gemfile.lock" ]; then
        gems_hash=$(cat "${ROOT_DIR}/services/ruby/Gemfile" "${ROOT_DIR}/services/ruby/Gemfile.lock" "${ROOT_DIR}/services/ruby/monadic.gemspec" "${ROOT_DIR}/services/ruby/rsyntaxtree/Gemfile.lock" | sha256sum | awk '{print $1}')
        image_ref="yohasebe/monadic-chat:${MONADIC_VERSION}"
        if ! ${DOCKER} images --format '{{.Repository}}:{{.Tag}}' | grep -q "^${image_ref}$"; then
          image_ref="yohasebe/monadic-chat:latest"
        fi
        current_hash=$(${DOCKER} inspect --format '{{ index .Config.Labels "com.monadic.gems_hash" }}' "${image_ref}" 2>/dev/null || true)

        # Only rebuild if hash is missing or different - skip entirely if hashes match
        if [ -z "$current_hash" ]; then
          echo "[HTML]: <p data-i18n-key='console.gemsLayerNoHash'><i class='fa-solid fa-gem'></i> Updating Ruby gems layer (hash not found in image) . . .</p>"
          build_ruby_container || report_image_update_failed
        elif [ "$current_hash" != "$gems_hash" ]; then
          echo "[HTML]: <p data-i18n-key='console.gemsLayerChanged'><i class='fa-solid fa-gem'></i> Updating Ruby gems layer (Gemfile dependencies changed) . . .</p>"
          build_ruby_container || report_image_update_failed
        fi
        # If hashes match, skip build entirely - no docker build command is executed
      fi
    fi
  fi

  remove_older_images yohasebe/monadic-chat
  remove_project_dangling_images

  # When start is reached without a build (images mostly present), a
  # missing opt-in extractor image would be pulled silently by `up -d`
  # (its progress goes to stderr, invisible in the app console) — announce
  # the one-time download first.
  if [[ "${EXTRACTOR_SERVICE:-false}" == "true" ]] && ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-extractor"; then
    echo "[HTML]: <p data-i18n-key='console.libraryPackDownloadOnce'><i class='fa-solid fa-cloud-arrow-down' style='color:#61b0ff;'></i> Downloading the prebuilt Library Quality Pack image (~1.3 GB, one time) . . .</p>"
  fi

  # A server that does not check its requests is not started: its image is
  # built again, and the start ends here if that did not give one that does.
  ruby_image_checks_requests
  case $? in
    0) ;;
    1)
      echo "[HTML]: <p data-i18n-key='console.rubyImageNoRequestCheck'><i class='fa-solid fa-shield-halved'></i> The Ruby container's image does not check who sends it requests. Building it again...</p>"
      # The versions of the other services are not recorded by this build:
      # an update of theirs that failed above is tried again next time.
      DEFER_VERSION_SAVE=true build_ruby_container || report_image_update_failed
      if ! ruby_image_checks_requests; then
        echo "[HTML]: <p data-i18n-key='console.rubyNotStartedNoRequestCheck'><i class='fa-solid fa-circle-exclamation' style='color:#DC4C64;'></i> The server was not started: its image does not check who sends it requests. Build it with <b>Actions → Build Ruby Container</b>, then press <b>Start</b>.</p>"
        return 1
      fi
      ;;
    *)
      echo "[HTML]: <p data-i18n-key='console.rubyImageCheckFailed'><i class='fa-solid fa-circle-exclamation' style='color:#DC4C64;'></i> The server was not started: the Ruby container's image could not be examined. Press <b>Start</b> to try again.</p>"
      return 1
      ;;
  esac

  # The engine's messages (stderr) are kept: when the server's container
  # does not start, the last error is shown and the start ends here, without
  # waiting for a server that cannot answer.
  if ! keep_inner_services_apart move; then
    report_inner_services_left
    return 1
  fi

  # Looked at again, and nothing else from here until the services are up.
  library_begin || return 1

  local up_messages
  up_messages=$(mktemp)
  eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} ${ALL_PROFILES_UP} -p \"monadic-chat\" up -d" 2> "${up_messages}"
  library_unlock
  cat "${up_messages}" >&2
  if ! ruby_container_running; then
    # What did come up is held to the networks all the same.
    keep_inner_services_apart check || stop_docker_compose >/dev/null 2>&1
    report_ruby_not_started "${up_messages}"
    rm -f "${up_messages}"
    return 1
  fi
  rm -f "${up_messages}"

  if ! keep_inner_services_apart check; then
    refuse_start_for_networks
    return 1
  fi

  # Informational flow for smoother UX
  # Keep health check noise out of user-facing messages; log to output only
  echo "Checking orchestration health . . ."

  # Tuning knob (can be set in ~/monadic/config/env)
  AUTO_REFRESH_RUBY_ON_HEALTH_FAIL=${AUTO_REFRESH_RUBY_ON_HEALTH_FAIL:-true}

  # Single health probe controlled by START_HEALTH_TRIES/START_HEALTH_INTERVAL
  if ! wait_for_ruby_ready; then
    # Inspect current health status (fallback to HTTP probe)
    health_status=$(${DOCKER} inspect --format='{{.State.Health.Status}}' monadic-chat-ruby-container 2>/dev/null)
    if [ -z "${health_status}" ]; then
      if ruby_answers; then
        health_status="healthy"
      else
        health_status="unknown"
      fi
    fi

    # Only rebuild when explicitly unhealthy and auto-refresh is enabled. A
    # server that is still waiting for the app's secret has not started:
    # its image is not at fault, and a rebuild would not bring the secret.
    if ! ruby_has_app_secret; then
      echo "Ruby is waiting for the app's secret; not rebuilt" >> "${HOME_DIR}/monadic/log/docker_startup.log"
    elif [ "${health_status}" = "unhealthy" ] && [ "${AUTO_REFRESH_RUBY_ON_HEALTH_FAIL}" = "true" ]; then
      echo "[HTML]: <p data-i18n-key='console.rubyRefresh'><i class='fa-solid fa-gem' style='color:#61b0ff;'></i> Refreshing Ruby control-plane for consistency. This typically takes less than a minute.</p>"
      echo "Auto-rebuilt Ruby due to failed health probe" >> "${HOME_DIR}/monadic/log/docker_startup.log"
      # A failed rebuild is not a refresh: nothing is restarted on it.
      if build_ruby_container; then
        library_begin || return 1
        eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} ${ALL_PROFILES_UP} -p \"monadic-chat\" up -d"
        library_unlock
        if ! keep_inner_services_apart check; then
          refuse_start_for_networks
          return 1
        fi
        if wait_for_ruby_ready; then
          echo "Orchestration refreshed. Continuing startup . . ."
        fi
      else
        echo "Ruby rebuild after the failed health probe did not succeed" >> "${HOME_DIR}/monadic/log/docker_startup.log"
        report_image_update_failed
      fi
    fi
  fi

  # Final health summary to docker_startup.log
  {
    local startup_log="${HOME_DIR}/monadic/log/docker_startup.log"
    mkdir -p "$(dirname "${startup_log}")"
    read_health_settings
    # Probe one last time
    local state=$(${DOCKER} inspect --format='{{.State.Health.Status}}' monadic-chat-ruby-container 2>/dev/null)
    if [ "$state" != "healthy" ]; then
      if ruby_answers; then
        state="healthy"
      else
        state="unhealthy"
      fi
    fi
    echo "Final Health Summary: ${state} (${HEALTH_NOTE})" >> "${startup_log}"
  }

  # Ensure Selenium container is running if the image exists
  if ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-selenium"; then
    if ! ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-selenium-container$"; then
      echo "[HTML]: <p data-i18n-key='console.seleniumStarting'>Starting Selenium container...</p>"
      eval "\"${DOCKER}\" compose ${COMPOSE_FILES} -p \"monadic-chat\" --profile selenium up -d selenium_service"
      # Ruby detects Selenium dynamically via PageOpener.available? (TTL cache)
      # No restart needed — availability is checked on each tool invocation and UI load
    fi
  else
    echo "[HTML]: <p data-i18n-key='console.seleniumImageMissing'><i class='fa-solid fa-triangle-exclamation' style='color: #ff9800;'></i> <strong>Selenium container image not found.</strong></p>"
    echo "[HTML]: <p data-i18n-key='console.seleniumHowToDownload'>To download the Selenium image, first stop Monadic Chat, then run <strong>Actions → Build All</strong> from the menu (it is enabled only while stopped).</p>"
    echo "[HTML]: <p data-i18n-key='console.seleniumContinueWithout'>The system will continue without Selenium. Web scraping features will use Tavily API as fallback.</p><hr />"
  fi

  # Brief wait for container list to stabilize, then enumerate
  local wait_end=$((SECONDS + 5))
  while [ $SECONDS -lt $wait_end ]; do
    # Check if any monadic-chat container is still in 'restarting' state
    if ! ${DOCKER} ps --filter "name=monadic-chat" --format "{{.Status}}" 2>/dev/null | grep -qi "restarting"; then
      break
    fi
    sleep 0.5
  done

  local containers=$("${DOCKER}" ps --filter "name=monadic-chat" --format "{{.Names}}")

  if [[ "$1" != "silent" ]] && [[ -n "${containers}" ]]; then
    echo "[HTML]: <hr /><p data-i18n-key='console.runningContainers'><b>Running Containers</b></p>"
    echo "[HTML]: <p data-i18n-key='console.containerAccess'>You can directly access the containers using the following commands:</p>"
    list_containers="<ul>"
    for container in ${containers}; do
      list_containers+="<li><i class='fa-solid fa-copy'></i> <code class='command'>docker exec -it ${container} bash</code></li>"
    done
    list_containers+="</ul>"
    echo "[HTML]: ${list_containers}<hr />"
  fi
}

# Function to stop Docker Compose (includes all profiled services)
down_docker_compose() {
  eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} ${ALL_PROFILES_DOWN} -p \"monadic-chat\" down --remove-orphans"
}

# Define a function to stop Docker Compose (includes all profiled services)
stop_docker_compose() {
  # Use docker compose with project name to properly stop all containers.
  # Docker compose v2 stops containers in parallel by default.
  #
  # --timeout 2 (the default is 10) — Monadic Chat's containers release
  # quickly on SIGTERM (Falcon and Jupyter handle it cleanly in
  # well under a second). A 2s SIGTERM-to-SIGKILL grace window keeps the
  # total Restart-Now-to-relaunch duration predictable and inside the UX
  # threshold for "feels responsive". The value is not zero because we
  # still want databases to flush inflight writes gracefully before kill.
  eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} ${ALL_PROFILES_DOWN} -p \"monadic-chat\" stop --timeout 2"
}

# Function to stop a container
stop_container() {
  ${DOCKER} container stop -t 0 "$1" >/dev/null
}

# Download the latest version of Monadic Chat and rebuild the Docker image
update_monadic() {
  # Stop all Docker Compose services (including profiled services)
  eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} ${ALL_PROFILES_DOWN} down --remove-orphans"

  # Move to `ROOT_DIR` and download the latest version of Monadic Chat
  cd "${ROOT_DIR}" && git pull origin main

  # Build all Docker Compose services (including profiled services)
  export_setup_script_contents
  eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} ${ALL_PROFILES_UP} build --no-cache"
  local build_status=$?
  unset_setup_script_contents
  return ${build_status}
}

# Remove the Docker image and container
remove_containers() {
  set_docker_compose teardown
  # Stop all Docker Compose services with project name (including profiled services)
  eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} ${ALL_PROFILES_DOWN} -p \"monadic-chat\" down --remove-orphans"

  # Podman names an image it builds itself localhost/...
  local images=$(image_refs yohasebe/monadic-chat localhost/yohasebe/monadic-chat)
  local containers=$(${DOCKER} ps -a --filter "name=monadic-chat-" --format "{{.Names}}")

  # Remove the Docker images and containers of the monadic-chat project
  for image in ${images}; do
    ${DOCKER} rmi -f "${image}" >/dev/null
  done

  for container in ${containers}; do
    # Never stopped in the middle
    [ "${container}" = "${LIBRARY_COPY_CONTAINER}" ] || remove_container "${container}"
  done

  # ↓ remove legacy containers
  remove_container monadic-chat-web-container
  remove_container monadic-chat-container
  # ↑ remove legacy containers

  remove_project_dangling_images
  # An image that cannot be removed does not stop what follows.
  return 0
}

# The data of the Library (and of older versions). Uninstall only:
# remove_containers is shared with the rebuild paths, which keep the data.
DATA_VOLUMES="monadic-chat-qdrant-data monadic-chat-embeddings-models monadic-chat-pgvector-data"
remove_data_volumes() {
  local volume
  for volume in ${DATA_VOLUMES}; do
    remove_volume "${volume}"
  done
}

# Uninstall-only deep clean of service images. Deliberately NOT part of
# remove_containers: that function is shared with the rebuild paths (full
# build calls it first), where deleting the prebuilt service images would
# force a multi-GB re-download on every rebuild. Uninstall, however,
# must leave no images behind — docs/getting-started/uninstallation.md
# enumerates exactly these: the ghcr.io/yohasebe/monadic-* prebuilt repos
# and the legacy locally built yohasebe/monadic-* names.
remove_service_images() {
  # qdrant/qdrant, of old installs, is not ours alone
  remove_image $(service_image_names) qdrant/qdrant
}

service_image_names() {
  local name
  for name in monadic-embeddings monadic-privacy monadic-extractor monadic-python monadic-qdrant monadic-selenium; do
    echo "ghcr.io/yohasebe/${name} yohasebe/${name}"
  done
  # From before the ghcr.io unification
  echo "yohasebe/python localhost/yohasebe/python yohasebe/selenium yohasebe/pgvector"
}

# Whether the uninstall left nothing: what docker still has decides, not how
# each removal ended. Fails too if docker does not say.
nothing_left() {
  local containers volumes images volume
  containers=$(${DOCKER} ps -a --filter "name=monadic-chat-" --format '{{.Names}}' 2>/dev/null) &&
    volumes=$(${DOCKER} volume ls --format '{{.Name}}' 2>/dev/null) &&
    images=$(image_refs yohasebe/monadic-chat localhost/yohasebe/monadic-chat $(service_image_names)) || return 1
  for volume in ${DATA_VOLUMES}; do
    ! grep -q "^${volume}$" <<< "${volumes}" || return 1
  done
  [ -z "${containers}${images}" ]
}

# The images (repository:tag) of exactly the repositories named. Engines
# list and match names differently (Docker shortens docker.io names, Podman
# names them in full and matches a short name against any registry), so the
# list is read and compared here. Removing by name only untags: other tags
# of the same image stay.
image_refs() {
  local listed
  listed=$(${DOCKER} images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null) || return 1
  tr -d '\r' <<< "${listed}" | awk -v names="$*" '
    BEGIN { n = split(names, list, " "); for (i = 1; i <= n; i++) want[list[i]] = 1 }
    /:<none>$/ { next }
    {
      repo = $0; sub(/:[^:\/]*$/, "", repo)
      # docker.io/x/y is x/y; docker.io/library/z is z (one component only)
      short = repo; sub(/^docker\.io\//, "", short)
      if (short ~ /^library\/[^\/]+$/) sub(/^library\//, "", short)
      if ((repo in want) || (short in want)) print $0
    }'
}

# Removes the images of the repositories named (see image_refs)
remove_image() {
  local image
  for image in $(image_refs "$@"); do
    ${DOCKER} rmi -f "${image}" >/dev/null
  done
}

# Function to remove a container
remove_container() {
  if ${DOCKER} container ls --all --format "{{.Names}}" | grep -q "^$1$"; then
    ${DOCKER} container rm -f "$1" >/dev/null
  fi
}

# Function to remove a volume
remove_volume() {
  if ${DOCKER} volume ls --format '{{.Name}}' | grep -q "^$1$"; then
    ${DOCKER} volume rm "$1" >/dev/null
  fi
}

# Function to remove project-specific dangling images
remove_project_dangling_images() {
  local project_label="monadic-chat"
  ${DOCKER} images -f "dangling=true" -f "label=project=${project_label}" --format "{{.ID}}" | xargs -r "${DOCKER}" rmi -f
}

# Function to remove older images
remove_older_images() {
  local image_name="$1" ref
  local current=$(${DOCKER} image inspect --format '{{.Id}}' "${image_name}:${MONADIC_VERSION}" 2>/dev/null)
  # Without this version's image (its build failed), the older ones are
  # what is left to run: keep them.
  [ -z "${current}" ] && return 0
  # By name, not by ID: a tag the user gave the same image stays.
  for ref in $(image_refs "${image_name}" "localhost/${image_name}"); do
    [ "$(${DOCKER} image inspect --format '{{.Id}}' "${ref}" 2>/dev/null)" = "${current}" ] && continue
    ${DOCKER} rmi -f "${ref}" >/dev/null 2>&1 || true
  done
}

# function to start jupyter lab
run_jupyter() {
  local command="$1"
  local container_name="monadic-chat-python-container"
  if ${DOCKER} ps -a --format '{{.Names}}' | grep -q "^${container_name}$"; then
    start_docker_compose silent || return 1
  else
    echo "[HTML]: <p data-i18n-key='console.containerMissing' data-p-name='$(attr_text "${container_name}")'>Container '${container_name}' does not exist. Please build the container first.</p><hr />"
  fi

  local result=0
  ${DOCKER} exec "${container_name}" run_jupyter.sh "${command}" || result=$?
  if [ "${result}" -eq 0 ]; then
    if [ "${command}" == "run" ]; then
      echo "[HTML]: <p data-i18n-key='console.jupyterRunning'>JupyterLab is running.</p><hr />"
    else
      echo "[HTML]: <p data-i18n-key='console.jupyterStopped'>JupyterLab has been stopped.</p><hr />"
    fi
  elif [ "${result}" -eq 3 ]; then
    echo "[HTML]: <p data-i18n-key='console.jupyterNotInstalled'>JupyterLab is not in the Python container yet. Rebuild the Python container.</p><hr />"
    return 1
  else
    echo "[HTML]: <p data-i18n-key='console.jupyterFailed'>JupyterLab failed to start.</p><hr />"
    return 1
  fi
}

# The token of the JupyterLab that runs now, for the desktop app to open it.
# Nothing else is printed, and nothing is logged.
jupyter_token() {
  ${DOCKER} exec monadic-chat-python-container run_jupyter.sh token 2>/dev/null
}

# Export the Library to ~/monadic/data/monadic-qdrant.tar.gz: the Qdrant
# data volume under qdrant/ and the Library's original files under
# library/originals/. Stops the qdrant container temporarily so the on-disk
# state is consistent (Qdrant flushes WAL on shutdown), then restarts it.
export_db() {
  local volume_name="monadic-chat-qdrant-data" was_running file exported
  file=$(library_file "$1") || return 1

  library_begin || return 1
  if ! ${DOCKER} volume inspect "${volume_name}" >/dev/null 2>&1; then
    echo "[HTML]: <p data-i18n-key='console.qdrantVolumeMissing' data-p-name='$(attr_text "${volume_name}")'>Qdrant volume '${volume_name}' not found. Please start Monadic Chat first.</p><hr />"
    return 1
  fi

  # With the service stopped for a consistent snapshot, a one-shot alpine
  # container writes the volume and the Library's originals as a gzip
  # tarball into the shared data directory: under another name until whole.
  stop_library_service &&
    library_copy_run \
      -v "${volume_name}:/export/qdrant:ro" \
      -v "${HOME_DIR}/monadic/library:/export/library:ro" \
      -v "${HOME_DIR}/monadic/data:/dest" \
      alpine:latest \
      sh -c 'cd /export && set -- "$1" qdrant; file=/dest/$1; shift
        [ -d library/originals ] && set -- "$@" library/originals
        tar czf "$file.part" "$@" && mv "$file.part" "$file" || { rm -f "$file.part"; exit 1; }' library-export "${file}"
  exported=$?

  if [ "$was_running" = true ] && settle_library_import; then
    ${DOCKER} start monadic-chat-qdrant-container >/dev/null 2>&1
  fi

  if [ $exported -ne 0 ]; then
    echo "[HTML]: <p data-i18n-key='console.dbExportFailed'>Document DB export failed!</p><hr />"
  elif [ -z "$1" ]; then
    echo "[HTML]: <p data-i18n-key='console.dbExported'>Document DB has been exported to 'monadic-qdrant.tar.gz' successfully!</p><hr />"
  fi
  library_unlock
  return $exported
}

# What runs in the container of an import ("import"), and to end one that
# was stopped ("recover"). The export is unpacked beside the data and looked
# at; then the present data is moved aside, the new moved in, and the old
# removed last. Anything that fails puts the old data back. Moves within one
# volume take no space. The folder the old data is in says how far it got:
#   .import-leaving  being moved out (what is still in place is old)
#   .import-old      moved out (what is in place is new)
# The mark in the Library's folder stays until the data is whole again:
# nothing else uses the data while it is there (settle_library_import).
library_import_script() {
  cat <<'SCRIPT'
set -e
db=${3:-/dest}; library=${4:-/library}; file=${5:-/source}/$2
new=$db/.import-new; leaving=$db/.import-leaving; old=$db/.import-old; done=$db/.import-done
kept=$library/originals; mark=$library/.import-unfinished

# A folder's entries are listed by ls alone, whose failure shows; the
# import's own (and the line of an empty list) are passed over by this.
own() { case $1 in ''|.import-*) return 0 ;; esac; return 1; }

# Moves everything out of $1 into $2, where nothing may have the same name
# unless $3 is "over"; fails if anything is left.
move_all() {
  entries=$(ls -A "$1") || return 1
  while IFS= read -r name; do
    own "$name" && continue
    if [ -e "$2/$name" ] || [ -L "$2/$name" ]; then
      [ "$3" = over ] && rm -rf "$2/$name" || return 1
    fi
    mv "$1/$name" "$2/" || return 1
  done <<NAMES
$entries
NAMES
  entries=$(ls -A "$1") || return 1
  while IFS= read -r name; do
    own "$name" || return 1
  done <<NAMES
$entries
NAMES
}

remove_all() {
  entries=$(ls -A "$1") || return 1
  while IFS= read -r name; do
    own "$name" || rm -rf "$1/$name" || return 1
  done <<NAMES
$entries
NAMES
}

put_back() {
  if [ -d "$old" ]; then
    if [ -d "$kept.import-old" ]; then
      rm -rf "$kept" && mv "$kept.import-old" "$kept" || return 1
    fi
    remove_all "$db" && mv "$old" "$leaving" || return 1
  fi
  if [ -d "$leaving" ]; then
    move_all "$leaving" "$db" over && rmdir "$leaving" || return 1
  fi
  rm -rf "$new" "$done" "$kept.import-new" "$kept.import-old"
}

put_back
if [ "$1" = recover ]; then rm -f "$mark"; exit 0; fi

: > "$mark"
trap 'status=$?; if [ $status -ne 0 ]; then put_back && rm -f "$mark"; fi; exit $status' EXIT
trap 'exit 1' INT TERM HUP

mkdir "$new"
tar xzf "$file" -C "$new"
if [ -d "$new/qdrant" ]; then data=$new/qdrant; else data=$new; fi
no_library() { echo "the file holds no Library data: $1" >&2; exit 1; }
[ -d "$data/collections" ] || no_library "no collections"
for collection in "$data/collections"/*; do
  [ ! -d "$collection" ] || [ -f "$collection/config.json" ] || no_library "${collection##*/} has no settings"
done

if [ -d "$new/qdrant" ]; then
  mkdir "$kept.import-new"
  if [ -d "$new/library/originals" ]; then
    names=$(ls -A "$new/library/originals")
    while IFS= read -r name; do
      case $name in *[!0-9a-f]*) continue ;; esac
      [ ${#name} -eq 64 ] && [ -f "$new/library/originals/$name" ] && [ ! -L "$new/library/originals/$name" ] || continue
      cp "$new/library/originals/$name" "$kept.import-new/"
    done <<NAMES
$names
NAMES
  fi
  owner=$(stat -c %u:%g "$library")
  chown -R "$owner" "$kept.import-new"
fi

mkdir "$leaving"
move_all "$db" "$leaving"
mv "$leaving" "$old"
move_all "$data" "$db"
if [ -d "$kept.import-new" ]; then
  mkdir -p "$kept"
  mv "$kept" "$kept.import-old"
  mv "$kept.import-new" "$kept"
fi
mv "$old" "$done"
trap - EXIT INT TERM HUP
rm -rf "$new" "$done" "$kept.import-old" && rm -f "$mark" || true
SCRIPT
}

# docker run for it; one left by an engine that stopped is removed first
# (never a running one).
library_copy_run() {
  ${DOCKER} rm "${LIBRARY_COPY_CONTAINER}" >/dev/null 2>&1
  ${DOCKER} run --rm --name "${LIBRARY_COPY_CONTAINER}" "$@"
}

# library_import_run import|recover [file]
library_import_run() {
  library_copy_run \
    -v "monadic-chat-qdrant-data:/dest" \
    -v "${HOME_DIR}/monadic/library:/library" \
    -v "${HOME_DIR}/monadic/data:/source:ro" \
    alpine:latest \
    sh -c "$(library_import_script)" library-import "$1" "$2"
}

# Whether a container runs: 0 yes, 1 no, 2 the engine did not say.
container_runs() {
  local names
  names=$(${DOCKER} ps --format '{{.Names}}' 2>/dev/null) || return 2
  grep -q "^$1$" <<< "${names}"
}

# Stops the Library's service and makes sure of it. Sets was_running.
stop_library_service() {
  was_running=false
  container_runs monadic-chat-qdrant-container
  case $? in
    1) return 0 ;;
    2) return 1 ;;
  esac
  was_running=true
  ${DOCKER} stop monadic-chat-qdrant-container >/dev/null 2>&1
  container_runs monadic-chat-qdrant-container
  [ $? -eq 1 ]
}

report_library_busy() {
  echo "[HTML]: <p data-i18n-key='console.dbBusy'>The Document DB is in use by another operation. Please try again when it has finished.</p><hr />"
}

# file_lock take|release: of the file open as 9. Fails with 1 when another has
# it, with more when it cannot be told.
file_lock() {
  if command -v flock >/dev/null 2>&1; then
    case "$1" in
      take) flock -n 9 ;;
      release) flock -u 9 ;;
    esac
  else
    perl -MFcntl=:flock -MErrno=EWOULDBLOCK -e '
      open(my $file, ">>&=", 9) or exit 2;
      flock($file, shift eq "take" ? LOCK_EX | LOCK_NB : LOCK_UN) or exit($! == EWOULDBLOCK ? 1 : 2);
    ' "$1"
  fi
}

# Held by one monadic.sh at a time: from the look at the Library's data
# (library_begin) until the services are up, or the data is copied or removed.
# The system lets go of it when the script, and a docker command it left
# running, have ended.
library_lock() {
  local tries=0
  [ "${library_locked}" != true ] || return 0
  if { exec 9>>"${LIBRARY_LOCK_FILE}"; } 2>/dev/null; then
    while :; do
      file_lock take 2>/dev/null
      case $? in
        0)
          library_locked=true
          return 0
          ;;
        1)
          if [ $tries -ge "${LIBRARY_LOCK_TRIES}" ]; then
            report_library_busy
            break
          fi
          ;;
        *)
          report_library_lock_failed
          break
          ;;
      esac
      tries=$((tries + 1))
      sleep 1
    done
    exec 9>&-
  else
    report_library_lock_failed
  fi
  return 1
}

library_unlock() {
  [ "${library_locked}" = true ] || return 0
  file_lock release 2>/dev/null
  exec 9>&-
  library_locked=false
}

report_library_lock_failed() {
  echo "[HTML]: <p data-i18n-key='console.dbLockFailed' data-p-file='$(attr_text "${LIBRARY_LOCK_FILE}")'>The Document DB could not be locked for use: ${LIBRARY_LOCK_FILE}. Please check that this file can be written to and the free disk space.</p><hr />"
}

# Before the Library's data is used: it is this script's alone, and whole.
library_begin() {
  mkdir -p "${HOME_DIR}/monadic/library"
  library_lock && settle_library_import
}

report_docker_unusable() {
  local reason="$1"
  echo "[HTML]: <p data-i18n-key='console.dockerUnusable' data-p-reason='$(attr_text "${reason}")'>Docker cannot be used: ${reason}.</p>"
}

# Fails while the Library is imported or exported, or if docker does not say.
library_copy_idle() {
  container_runs "${LIBRARY_COPY_CONTAINER}"
  case $? in
    1) return 0 ;;
    0) report_library_busy ;;
    *) report_docker_unusable "no answer" ;;
  esac
  return 1
}

# Before the Library's data is used: an import that was stopped is ended (the
# data it was replacing is put back, or the last of it removed if the new was
# in place). Fails, and nothing may use the data, while it is imported or
# exported or if this does not succeed.
settle_library_import() {
  local mark="${HOME_DIR}/monadic/library/.import-unfinished" volumes was_running
  library_copy_idle || return 1
  [ -e "${mark}" ] || return 0
  if volumes=$(${DOCKER} volume ls --format '{{.Name}}' 2>/dev/null); then
    if ! grep -q '^monadic-chat-qdrant-data$' <<< "${volumes}"; then
      rm -f "${mark}" # the data was removed since
      return 0
    fi
    if stop_library_service && library_import_run recover && [ ! -e "${mark}" ]; then
      return 0
    fi
  fi
  echo "[HTML]: <p data-i18n-key='console.dbRecoverFailed'>An import of the Document DB did not finish, and the previous data could not be put back yet. The data is kept. Please check the free disk space and try again.</p><hr />"
  return 1
}

# The export file: monadic-qdrant.tar.gz, or the temporary one the app names
# for an encrypted import or export.
library_file() {
  if [ -z "$1" ]; then
    echo monadic-qdrant.tar.gz
  elif [[ "$1" =~ ^monadic-qdrant-temp-[0-9a-f]{16}\.tar\.gz$ ]]; then
    echo "$1"
  else
    return 1
  fi
}

# Import a previously exported Library tarball, replacing the current
# Qdrant volume and, when the tarball has them, the Library's original
# files. Only regular files named by a SHA-256 are taken as originals. A
# tarball of the Qdrant volume alone (an older export) is taken as it was.
# Stops the container for the import and restarts it.
import_db() {
  local volume_name="monadic-chat-qdrant-data" was_running file imported
  file=$(library_file "$1") || return 1

  if [ ! -f "${HOME_DIR}/monadic/data/${file}" ]; then
    echo "[HTML]: <p data-i18n-key='console.dbFileMissing'>Document DB file 'monadic-qdrant.tar.gz' does not exist. Please place the export file in the shared folder first.</p><hr />"
    return 1
  fi

  library_begin || return 1
  if ! ${DOCKER} volume inspect "${volume_name}" >/dev/null 2>&1; then
    echo "[HTML]: <p data-i18n-key='console.qdrantVolumeMissingImport' data-p-name='$(attr_text "${volume_name}")'>Qdrant volume '${volume_name}' not found. Please start Monadic Chat once before importing.</p><hr />"
    return 1
  fi

  stop_library_service && library_import_run import "${file}"
  imported=$?
  if [ $imported -eq 0 ]; then
    echo "[HTML]: <p data-i18n-key='console.dbImported'>Document DB has been imported successfully!</p><hr />"
  else
    echo "[HTML]: <p data-i18n-key='console.dbImportFailed'>Document DB import failed! Please check the export file.</p><hr />"
  fi

  # Not started on data that is not whole.
  if [ "$was_running" = true ] && settle_library_import; then
    ${DOCKER} start monadic-chat-qdrant-container >/dev/null 2>&1
  fi
  library_unlock
  return $imported
}

# Parse the user command
# A remote or unset engine is not used for anything but the reports.
case "$1" in
  check|runtime|"") ;;
  *)
    if [ -n "${RUNTIME_REFUSED}" ]; then
      report_docker_unusable "${RUNTIME_REFUSED}"
      echo "Docker cannot be used: ${RUNTIME_REFUSED}" >&2
      exit 1
    fi
    ;;
esac

case "$1" in
build_ruby_container)
  ensure_data_dir "ruby" &&

  while ! "${DOCKER}" info > /dev/null 2>&1; do
    sleep ${DOCKER_CHECK_INTERVAL}
  done

  # Check disk space before building
  check_docker_disk_space

  # The build's own result: an older image still there is not a success.
  if build_ruby_container; then
    echo "[HTML]: <p data-i18n-key='console.rubyBuilt'><i class='fa-solid fa-circle-check' style='color: #22ad50;'></i>Build of Ruby container has finished: Check the console panel for details.</p><hr />"
  else
    echo "[HTML]: <p data-i18n-key='console.buildFailed'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i>Container failed to build.</p>"
    echo "[HTML]: <p data-i18n-key='console.checkLogFiles'>Please check the following log files in the log folder (Open &gt; Open Log Folder):</p><ul><li><code>docker_build.log</code></li><li><code>docker_startup.log</code></li><li><code>server.log</code></li></ul>"
  fi
  ;;
# `build_python_container` is the explicit menu action (Electron passes
# FORCE_REBUILD=true → clean --no-cache rebuild). The `_update` alias is
# used by the start-time pending-build gate and option changes: Electron
# does NOT force a rebuild there, letting the smart path inside
# build_python_container pull the prebuilt default image or build with
# --cache-from.
build_python_container|build_python_container_update)
  ensure_data_dir "python" &&

  while ! "${DOCKER}" info > /dev/null 2>&1; do
    sleep ${DOCKER_CHECK_INTERVAL}
  done

  # Check disk space before building
  check_docker_disk_space

  # The build's own result: an older image still there is not a success.
  if build_python_container; then
    echo "[HTML]: <p data-i18n-key='console.pythonBuilt'><i class='fa-solid fa-circle-check' style='color: #22ad50;'></i>Build of Python container has finished: Check the console panel for details.</p><hr />"
  else
    echo "[HTML]: <p data-i18n-key='console.buildFailed'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i>Container failed to build.</p>"
    echo "[HTML]: <p data-i18n-key='console.checkLogFiles'>Please check the following log files in the log folder (Open &gt; Open Log Folder):</p><ul><li><code>docker_build_python.log</code></li></ul>"
  fi
  ;;
build_user_containers)
  ensure_data_dir "" &&

  while ! "${DOCKER}" info > /dev/null 2>&1; do
    sleep ${DOCKER_CHECK_INTERVAL}
  done

  # Check disk space before building
  check_docker_disk_space

  # Call build_user_containers and store the return value
  build_user_containers
  BUILD_RESULT=$?

  if [ ${BUILD_RESULT} -eq 2 ]; then
    # No user containers found (special return code)
    echo "[HTML]: <p data-i18n-key='console.noUserContainers'><i class='fa-solid fa-info-circle'></i>No user containers to build.</p><hr />"
  elif [ ${BUILD_RESULT} -eq 0 ]; then
    echo "[HTML]: <p data-i18n-key='console.userContainersBuilt'><i class='fa-solid fa-circle-check' style='color: #22ad50;'></i>Build of user containers has finished: Check the console panel for details.</p><hr />"
  else
    echo "[HTML]: <p data-i18n-key='console.buildFailed'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i>Container failed to build.</p>"
    echo "[HTML]: <p data-i18n-key='console.checkLogFiles'>Please check the following log files in the log folder (Open &gt; Open Log Folder):</p><ul><li><code>docker_build.log</code></li><li><code>docker_startup.log</code></li><li><code>server.log</code></li></ul>"
  fi
  ;;
build_selenium_container)
  ensure_data_dir "selenium" &&

  while ! "${DOCKER}" info > /dev/null 2>&1; do
    sleep ${DOCKER_CHECK_INTERVAL}
  done

  if build_selenium_container; then
    echo "[HTML]: <p data-i18n-key='console.seleniumBuilt'><i class='fa-solid fa-circle-check' style='color: #22ad50;'></i>Build of Selenium container has finished: Check the console panel for details.</p><hr />"
  else
    echo "[HTML]: <p data-i18n-key='console.buildFailed'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i>Container failed to build.</p>"
    echo "[HTML]: <p data-i18n-key='console.checkLogFiles'>Please check the following log files in the log folder (Open &gt; Open Log Folder):</p><ul><li><code>docker_build.log</code></li><li><code>docker_startup.log</code></li></ul>"
  fi
  ;;
build)
  ensure_data_dir "" &&

  while ! "${DOCKER}" info > /dev/null 2>&1; do
    sleep ${DOCKER_CHECK_INTERVAL}
  done

  # Check disk space before building
  check_docker_disk_space

  library_begin || exit 1
  library_unlock

  set_docker_compose
  remove_containers
  echo "[HTML]: <p data-i18n-key='console.buildingImage'>Building Monadic Chat image...</p>"
  eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} ${ALL_PROFILES_DOWN} down"

  # Run build_docker_compose and check if it succeeded
  if build_docker_compose "no-cache"; then
    # Start all containers (including profiled services) after full build
    library_begin &&
      eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} ${ALL_PROFILES_UP} -p \"monadic-chat\" up -d"
    if after_bring_up $?; then
      library_unlock
      # Wait a moment for containers to start
      sleep 3

      # Verify all containers exist (including profiled services started by full build)
      container_list=$(${DOCKER} container ls --all --format "{{.Names}}")
      if echo "$container_list" | grep -q "^monadic-chat-ruby-container$" && \
         echo "$container_list" | grep -q "^monadic-chat-python-container$" && \
         echo "$container_list" | grep -q "^monadic-chat-qdrant-container$" && \
         echo "$container_list" | grep -q "^monadic-chat-embeddings-container$" && \
         echo "$container_list" | grep -q "^monadic-chat-selenium-container$"; then
        echo "[HTML]: <p data-i18n-key='console.monadicBuilt'><i class='fa-solid fa-circle-check' style='color: #22ad50;'></i>Build of Monadic Chat has finished and containers are started. Check the console panel for details.</p><hr />"
        echo "[SERVER STARTED]"
        docker_start_log "silent"
      else
        echo "[HTML]: <p data-i18n-key='console.buildFailed'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i>Container failed to build.</p>"
        echo "[HTML]: <p data-i18n-key='console.checkLogFiles'>Please check the following log files in the log folder (Open &gt; Open Log Folder):</p><ul><li><code>docker_build.log</code></li><li><code>docker_startup.log</code></li></ul>"
      fi
    else
      echo "[HTML]: <p data-i18n-key='console.buildFailed'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i>Container failed to build.</p>"
      echo "[HTML]: <p data-i18n-key='console.checkLogFiles'>Please check the following log files in the log folder (Open &gt; Open Log Folder):</p><ul><li><code>docker_build.log</code></li><li><code>docker_startup.log</code></li></ul>"
    fi
  else
    echo "[HTML]: <p data-i18n-key='console.buildFailed'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i>Container failed to build.</p>"
    echo "[HTML]: <p data-i18n-key='console.checkLogFiles'>Please check the following log files in the log folder (Open &gt; Open Log Folder):</p><ul><li><code>docker_build.log</code></li></ul>"
  fi
  ;;
check)
  if [ -n "${RUNTIME_REFUSED}" ]; then
    echo "refused"
  else
    check_if_docker_desktop_is_running
  fi
  ;;
runtime)
  runtime_report
  ;;
start)
  ensure_data_dir "" &&
  start_docker_compose &&
  echo "[SERVER STARTED]" &&
  docker_start_log "silent"
  ;;
stop)
  if ${DOCKER} info >/dev/null 2>&1; then
    stop_docker_compose &&
    echo "[SERVER STOPPED]" &&
    echo "[HTML]: <p data-i18n-key='console.stopped'><b>Monadic Chat has been stopped.</b></p>"
  else
    echo "[HTML]: <p data-i18n-key='console.dockerNotRunningStop'>Docker is not running, skipping stop operation.</p>"
  fi
  ;;
restart)
  stop_docker_compose &&
  echo "[SERVER STOPPED]" &&
  start_docker_compose &&
  echo "[SERVER STARTED]" &&
  docker_start_log "silent"
  ;;
start-jupyter)
  run_jupyter run
  ;;
stop-jupyter)
  run_jupyter stop
  ;;
jupyter-token)
  jupyter_token
  ;;
start-selenium)
  # Start Selenium container (build if missing)
  if ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-selenium"; then
    echo "[HTML]: <p data-i18n-key='console.seleniumAutoBuild'><i class='fa-solid fa-circle-info' style='color: #61b0ff;'></i>Selenium container image not found. Building automatically...</p>"

    ensure_data_dir "selenium"

    while ! "${DOCKER}" info > /dev/null 2>&1; do
      sleep ${DOCKER_CHECK_INTERVAL}
    done

    # Build Selenium container
    build_selenium_container
  fi

  # Verify image was built successfully before proceeding
  if ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-selenium"; then
    echo "[HTML]: <p data-i18n-key='console.seleniumStarting'>Starting Selenium container...</p>"
    eval "\"${DOCKER}\" compose ${COMPOSE_FILES} -p \"monadic-chat\" --profile selenium up -d selenium_service"

    # Ruby detects Selenium dynamically via PageOpener.available? (TTL cache)
    # No restart needed — availability is checked on each tool invocation and UI load

    echo "[HTML]: <p data-i18n-key='console.seleniumStarted'><i class='fa-solid fa-circle-check' style='color: #22ad50;'></i>Selenium container started successfully.</p><hr />"
  else
    echo "[HTML]: <p data-i18n-key='console.seleniumBuildFailed'><i class='fa-solid fa-circle-exclamation' style='color: red;'></i>Failed to build Selenium container. Please check the logs.</p><hr />"
  fi
  ;;
stop-selenium)
  # Stop Selenium container
  if ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-selenium-container$"; then
    echo "[HTML]: <p data-i18n-key='console.seleniumStopping'>Stopping Selenium container...</p>"
    ${DOCKER} stop monadic-chat-selenium-container > /dev/null 2>&1

    echo "[HTML]: <p data-i18n-key='console.seleniumStoppedOk'><i class='fa-solid fa-circle-check' style='color: #22ad50;'></i>Selenium container stopped successfully.</p><hr />"
  else
    echo "[HTML]: <p data-i18n-key='console.seleniumNotRunning'><i class='fa-solid fa-circle-info' style='color: #61b0ff;'></i>Selenium container is not running.</p><hr />"
  fi
  ;;
update)
  update_monadic &&
  echo "[HTML]: <p data-i18n-key='console.updated'>Monadic Chat has been updated successfully!</p>"
  ;;
down)
  down_docker_compose &&
  echo "[HTML]: <p data-i18n-key='console.stoppedAndRemoved'><b>Monadic Chat has been stopped and containers have been removed</b></p>"
  ;;
remove)
  library_lock && library_copy_idle || exit 1
  remove_containers
  remove_data_volumes
  remove_service_images
  if nothing_left; then
    echo "[HTML]: <p data-i18n-key='console.removed'>Containers and images have been removed successfully.</p><p data-i18n-key='console.readyToUninstall'>Now you can quit Monadic Chat and uninstall the app safely.</p>"
  else
    echo "[HTML]: <p data-i18n-key='console.removeFailed'>Not everything could be removed. Please try again.</p><hr />"
    exit 1
  fi
  ;;
export-db)
  export_db "$2" || exit 1
  ;;
import-db)
  import_db "$2" || exit 1
  ;;
image-status)
  # Machine-readable presence of the per-user-built / opt-in service images.
  # Consumed by the Electron start gate (computePendingContainerBuilds) to
  # decide "not yet built" from the actual docker image store rather than
  # snapshot files, which can drift from reality (full builds historically
  # wrote no snapshots; users prune images). Output contract:
  #   DOCKER_NOT_RUNNING        — daemon unreachable, caller must not infer
  #   <name>=present|absent     — one line per service below
  if ! ${DOCKER} info >/dev/null 2>&1; then
    echo "DOCKER_NOT_RUNNING"
  else
    for _pair in "python=yohasebe/python" "privacy=ghcr.io/yohasebe/monadic-privacy" "extractor=ghcr.io/yohasebe/monadic-extractor"; do
      _name="${_pair%%=*}"
      _image="${_pair#*=}"
      if ${DOCKER} images -q "${_image}" 2>/dev/null | grep -q .; then
        echo "${_name}=present"
      else
        echo "${_name}=absent"
      fi
    done
    unset _pair _name _image
  fi
  ;;
ensure-service)
  # On-demand container startup for profiled services.
  # Called by Ruby when an app requires extra services.
  # Usage: monadic.sh ensure-service python|selenium|privacy|qdrant|embeddings
  SERVICE_NAME="${2:-}"
  set_docker_compose
  # One answer on stdout for the caller: a service is not started while the
  # networks are not as they must be.
  if ! keep_inner_services_apart move "${SERVICE_NAME}"; then
    echo "NETWORKS_NOT_APART"
    exit 1
  fi
  case "$SERVICE_NAME" in
    python)
      if ! ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-python-container$"; then
        bring_up_one python
        echo "STARTED"
      else
        echo "ALREADY_RUNNING"
      fi
      ;;
    selenium)
      # Selenium requires Python; ensure both are running.
      # The image is prebuilt (ghcr.io); when missing, pull it instead of
      # reporting not-built.
      if ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-selenium"; then
        eval "\"${DOCKER}\" compose ${COMPOSE_FILES} -p \"monadic-chat\" --profile selenium pull selenium_service" 2>/dev/null
      fi
      if ! ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-python-container$"; then
        bring_up_one python
      fi
      if ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-selenium"; then
        echo "SELENIUM_NOT_BUILT"
      elif ! ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-selenium-container$"; then
        bring_up_one selenium
        echo "STARTED"
      else
        echo "ALREADY_RUNNING"
      fi
      ;;
    qdrant)
      # Vector storage for Help / PDF KB. Always available (no opt-in flag).
      # The image is prebuilt (ghcr.io); when missing, pull it instead of
      # reporting not-built.
      if ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-qdrant"; then
        eval "\"${DOCKER}\" compose ${COMPOSE_FILES} -p \"monadic-chat\" pull qdrant_service" 2>/dev/null
      fi
      if ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-qdrant"; then
        echo "QDRANT_NOT_BUILT"
      elif ! ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-qdrant-container$"; then
        library_begin || exit 1
        bring_up_one qdrant
        library_unlock
        echo "STARTED"
      else
        echo "ALREADY_RUNNING"
      fi
      ;;
    embeddings)
      # multilingual-e5-base inference. Required by Help / PDF KB.
      # The image is prebuilt (ghcr.io); when missing, pull it instead of
      # reporting not-built.
      if ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-embeddings"; then
        eval "\"${DOCKER}\" compose ${COMPOSE_FILES} -p \"monadic-chat\" pull embeddings_service" 2>/dev/null
      fi
      if ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-embeddings"; then
        echo "EMBEDDINGS_NOT_BUILT"
      elif ! ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-embeddings-container$"; then
        bring_up_one embeddings
        echo "STARTED"
      else
        echo "ALREADY_RUNNING"
      fi
      ;;
    privacy)
      # Privacy filter is part of the default service set. PRIVACY_FILTER=false
      # opts out at runtime. The image is prebuilt (ghcr.io); when missing,
      # pull it instead of reporting not-built.
      if [[ "${PRIVACY_FILTER:-true}" == "true" ]] && ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-privacy"; then
        eval "\"${DOCKER}\" compose ${COMPOSE_FILES} -p \"monadic-chat\" --profile privacy pull privacy_service" 2>/dev/null
      fi
      if [[ "${PRIVACY_FILTER:-true}" != "true" ]]; then
        echo "PRIVACY_DISABLED"
      elif ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-privacy"; then
        echo "PRIVACY_NOT_BUILT"
      elif ! ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-privacy-container$"; then
        bring_up_one privacy
        echo "STARTED"
      else
        echo "ALREADY_RUNNING"
      fi
      ;;
    extractor)
      # Extractor (Library Quality Pack) is opt-in via EXTRACTOR_SERVICE=true.
      # The image is prebuilt (ghcr.io); when missing, pull it instead of
      # reporting not-built. Returns EXTRACTOR_DISABLED / EXTRACTOR_NOT_BUILT
      # so the caller can prompt the user via Settings → Install Options.
      if [[ "${EXTRACTOR_SERVICE:-false}" == "true" ]] && ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-extractor"; then
        eval "\"${DOCKER}\" compose ${COMPOSE_FILES} -p \"monadic-chat\" --profile extractor pull extractor_service" 2>/dev/null
      fi
      if [[ "${EXTRACTOR_SERVICE:-false}" != "true" ]]; then
        echo "EXTRACTOR_DISABLED"
      elif ! ${DOCKER} images | grep -q "ghcr.io/yohasebe/monadic-extractor"; then
        echo "EXTRACTOR_NOT_BUILT"
      elif ! ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-extractor-container$"; then
        bring_up_one extractor
        echo "STARTED"
      else
        echo "ALREADY_RUNNING"
      fi
      ;;
    *)
      echo "Unknown service: ${SERVICE_NAME}" >&2
      ;;
  esac
  # What was started is held to the same networks as at the start.
  if ! keep_inner_services_apart check; then
    stop_started_here
    echo "NETWORKS_NOT_APART"
    exit 1
  fi
  ;;
refresh-service)
  # Re-apply runtime env to a running profiled service. `compose up -d`
  # recreates the container only when its effective config changed (e.g.
  # PRIVACY_LANGS/EXTRACTOR_LANGS edited in Settings), so this is cheap to
  # call after a settings save. When the container is not running this is
  # a no-op — the next on-demand start picks up the new env anyway.
  # Usage: monadic.sh refresh-service privacy|extractor
  SERVICE_NAME="${2:-}"
  set_docker_compose
  case "$SERVICE_NAME" in
    privacy)
      if ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-privacy-container$"; then
        eval "\"${DOCKER}\" compose ${COMPOSE_FILES} -p \"monadic-chat\" --profile privacy up -d privacy_service" 2>/dev/null
        echo "REFRESHED"
      else
        echo "NOT_RUNNING"
      fi
      ;;
    extractor)
      if ${DOCKER} ps --format '{{.Names}}' | grep -q "^monadic-chat-extractor-container$"; then
        eval "\"${DOCKER}\" compose ${COMPOSE_FILES} -p \"monadic-chat\" --profile extractor up -d extractor_service" 2>/dev/null
        echo "REFRESHED"
      else
        echo "NOT_RUNNING"
      fi
      ;;
    *)
      echo "Unknown service: ${SERVICE_NAME}" >&2
      ;;
  esac
  ;;
build_privacy_container)
  # Build the privacy container (all languages are baked in; PRIVACY_LANGS
  # is a runtime setting applied via compose `environment:`).
  # Triggered from the Settings → Actions panel (Electron menu).
  if [[ "${PRIVACY_FILTER:-true}" != "true" ]]; then
    echo "[INFO] Privacy Filter is disabled (PRIVACY_FILTER=false). Skipping build."
    exit 0
  fi
  ensure_data_dir "privacy" 2>/dev/null || true
  set_docker_compose
  build_log="${HOME_DIR}/monadic/log/docker_build.log"
  if [[ "${MONADIC_DEV:-false}" == "true" ]]; then
    # Development: build locally from source via the explicit build overlay.
    echo "[INFO] Building privacy container..."
    eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} -f \"${ROOT_DIR}/services/privacy/compose.build.yml\" -p monadic-chat --profile privacy build privacy_service" 2>&1 | tee -a "${build_log}"
    fetched=${PIPESTATUS[0]}
  else
    # Production: the image is prebuilt and user-independent — pull (or
    # refresh) it from ghcr.io instead of building. Output markers below
    # ("Privacy container build succeeded/failed") are kept stable because
    # the Electron UI matches on them.
    echo "[HTML]: <p data-i18n-key='console.privacyDownload'><i class='fa-solid fa-cloud-arrow-down' style='color:#61b0ff;'></i> Downloading the prebuilt Privacy Filter image (~0.7 GB on first download) . . .</p>"
    eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} -p monadic-chat --profile privacy pull privacy_service" 2>&1 | tee -a "${build_log}"
    fetched=${PIPESTATUS[0]}
  fi
  if service_image_ready "${fetched}" "${MONADIC_DEV:-false}" "ghcr.io/yohasebe/monadic-privacy:${MONADIC_IMAGE_TAG:-latest}" "Privacy Filter" "${build_log}"; then
    echo "[INFO] Privacy container build succeeded."
    put_running_service_on_image "${build_log}" privacy privacy_service monadic-chat-privacy-container "ghcr.io/yohasebe/monadic-privacy:${MONADIC_IMAGE_TAG:-latest}" "Privacy"
    # Snapshot marker: the Settings UI uses the existence of this file to
    # distinguish "not yet built" from "built". Language selection is no
    # longer build-relevant, so no language line is recorded.
    prev_options_file="${HOME_DIR}/monadic/log/privacy_build_options.txt"
    {
      echo "PRIVACY_FILTER=${PRIVACY_FILTER:-false}"
    } > "$prev_options_file"
    echo "[INFO] Saved build options to ${prev_options_file}"
  else
    echo "[ERROR] Privacy container build failed. See ${build_log}."
    exit 1
  fi
  ;;
build_extractor_container)
  # Build the extractor container (Library Quality Pack: Docling + RapidOCR).
  # Triggered from the Settings → Actions panel after the user opts in via
  # Install Options. Image is large (~3GB) and download includes ML models.
  if [[ "${EXTRACTOR_SERVICE:-false}" != "true" ]]; then
    echo "[INFO] Extractor service is disabled (EXTRACTOR_SERVICE=false). Skipping build."
    exit 0
  fi
  ensure_data_dir "extractor" 2>/dev/null || true
  set_docker_compose
  build_log="${HOME_DIR}/monadic/log/docker_build.log"
  if [[ "${MONADIC_DEV:-false}" == "true" ]]; then
    # Development: build locally from source via the explicit build overlay.
    echo "[INFO] Building extractor container..."
    eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} -f \"${ROOT_DIR}/services/extractor/compose.build.yml\" -p monadic-chat --profile extractor build extractor_service" 2>&1 | tee -a "${build_log}"
    fetched=${PIPESTATUS[0]}
  else
    # Production: pull the prebuilt user-independent image from ghcr.io.
    echo "[HTML]: <p data-i18n-key='console.libraryPackDownload'><i class='fa-solid fa-cloud-arrow-down' style='color:#61b0ff;'></i> Downloading the prebuilt Library Quality Pack image (~1.3 GB on first download) . . .</p>"
    eval "\"${DOCKER}\" compose ${REPORTING} ${COMPOSE_FILES} -p monadic-chat --profile extractor pull extractor_service" 2>&1 | tee -a "${build_log}"
    fetched=${PIPESTATUS[0]}
  fi
  if service_image_ready "${fetched}" "${MONADIC_DEV:-false}" "ghcr.io/yohasebe/monadic-extractor:${MONADIC_IMAGE_TAG:-latest}" "Library Quality Pack" "${build_log}"; then
    echo "[INFO] Extractor container build succeeded."
    put_running_service_on_image "${build_log}" extractor extractor_service monadic-chat-extractor-container "ghcr.io/yohasebe/monadic-extractor:${MONADIC_IMAGE_TAG:-latest}" "Extractor"
    # Snapshot marker: existence distinguishes "not yet built" from
    # "built". OCR languages/backend are runtime settings now, so no
    # language line is recorded.
    prev_options_file="${HOME_DIR}/monadic/log/extractor_build_options.txt"
    {
      echo "EXTRACTOR_SERVICE=${EXTRACTOR_SERVICE:-false}"
    } > "$prev_options_file"
    echo "[INFO] Saved build options to ${prev_options_file}"
  else
    echo "[ERROR] Extractor container build failed. See ${build_log}."
    exit 1
  fi
  ;;
# Values the desktop app read from 1Password for config/env entries written
# as op:// references (MONADIC_RUBY_CONTAINER names another container, for
# the isolation check). They arrive on stdin (never in argv or the
# environment) and go straight into the Ruby container's tmpfs; the rename
# makes the file appear complete, since the entrypoint waits for it.
deliver-secrets)
  ruby_container="${MONADIC_RUBY_CONTAINER:-monadic-chat-ruby-container}"
  # An image built before 1Password references existed reads config/env
  # itself and would send the op:// text to providers as a key. Exit 3 tells
  # the app to ask for a rebuild instead of handing values to it. The shell in
  # the container answers 42 for a missing file: docker exec itself fails
  # with 1 or 125-127 (no such container, not running), which must not read
  # as an old image.
  "${DOCKER}" exec "${ruby_container}" sh -c 'test -f /monadic/lib/monadic/utils/secret_references.rb || exit 42'
  case $? in
    0) ;;
    42) echo "deliver-secrets: the Ruby container predates 1Password references; rebuild it" >&2; exit 3 ;;
    *) echo "deliver-secrets: could not reach the Ruby container" >&2; exit 1 ;;
  esac
  "${DOCKER}" exec -i "${ruby_container}" sh -c \
    'umask 077 && cat > /run/monadic-secrets/env.tmp && mv /run/monadic-secrets/env.tmp /run/monadic-secrets/env' \
    || { echo "deliver-secrets: could not write to the Ruby container" >&2; exit 1; }
  ;;
# The value the desktop app made for this run, which every request to the
# server must carry. It arrives the same way and goes into the same tmpfs.
# The server does not start until it is there. Exit 3: the image has no
# check for it and answers anyone, so its container is stopped and the app
# asks for a rebuild.
deliver-app-secret)
  ruby_container="${MONADIC_RUBY_CONTAINER:-monadic-chat-ruby-container}"
  "${DOCKER}" exec "${ruby_container}" sh -c 'test -f /monadic/lib/monadic/utils/local_request_gate.rb || exit 42'
  case $? in
    0) ;;
    42)
      # Not stopped: exit 1, and the app asks again (and stops it then).
      "${DOCKER}" stop "${ruby_container}" >/dev/null 2>&1 \
        || { echo "deliver-app-secret: the Ruby container predates the request check and could not be stopped" >&2; exit 1; }
      echo "deliver-app-secret: the Ruby container predates the request check; stopped, rebuild it" >&2
      exit 3 ;;
    *) echo "deliver-app-secret: could not reach the Ruby container" >&2; exit 1 ;;
  esac
  ruby_started_at() {
    "${DOCKER}" inspect -f '{{if .State.Running}}{{.State.StartedAt}}{{end}}' "${ruby_container}" 2>/dev/null
  }
  # The value stays in a variable and is handed on by a builtin, so it is in
  # no command line. The container compares it with what it holds, and only
  # the outcome comes back: delivered (it held none), same, or other.
  app_secret="$(cat)"
  [ -n "${app_secret}" ] || { echo "deliver-app-secret: nothing to deliver" >&2; exit 1; }
  hand_in() {
    printf '%s' "${app_secret}" | "${DOCKER}" exec -i "${ruby_container}" sh -c '
      umask 077
      dir=/run/monadic-secrets
      cat > "$dir/app.new" || exit 1
      if [ ! -s "$dir/app" ]; then mv "$dir/app.new" "$dir/app" && echo delivered; exit; fi
      cmp -s "$dir/app.new" "$dir/app"
      differs=$?
      rm -f "$dir/app.new"
      # A comparison that could not be made says nothing of the value held.
      case $differs in 0) echo same ;; 1) echo other ;; *) exit 1 ;; esac'
  }
  started_before="$(ruby_started_at)"
  outcome="$(hand_in)"
  # Another value came from another run of the app, and the server keeps the
  # one it read when it started. The container is started again, so that the
  # server, its health check and the app use the same one (the tmpfs is
  # empty after a restart). The same value is left as it is: the server
  # already has it.
  if [ "${outcome}" = "other" ]; then
    "${DOCKER}" restart "${ruby_container}" >/dev/null 2>&1 \
      || { echo "deliver-app-secret: could not restart the Ruby container of an earlier run" >&2; exit 1; }
    started_before="$(ruby_started_at)"
    outcome="$(hand_in)"
  fi
  case "${outcome}" in
    delivered|same) ;;
    *) echo "deliver-app-secret: could not write to the Ruby container" >&2; exit 1 ;;
  esac
  # The start the secret went to, for the app to remember. A container that
  # started again meanwhile has lost it: exit 1, and the app delivers again.
  started_after="$(ruby_started_at)"
  if [ -z "${started_after}" ] || [ "${started_before}" != "${started_after}" ]; then
    echo "deliver-app-secret: the Ruby container started again during delivery" >&2
    exit 1
  fi
  echo "${started_after}"
  ;;
# When the Ruby container last started, or nothing if it is not running, so
# the app can deliver again after any restart of that container.
ruby-started-at)
  "${DOCKER}" inspect -f '{{if .State.Running}}{{.State.StartedAt}}{{end}}' "${MONADIC_RUBY_CONTAINER:-monadic-chat-ruby-container}" 2>/dev/null || true
  ;;
*)
  echo "Usage: $0 {build|start|stop|restart|update|remove|check}" >&2
  # exit 1
  ;;
esac

exit 0

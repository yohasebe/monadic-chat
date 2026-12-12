#!/bin/sh
# Health check of the Ruby (Falcon) container, run inside it.
# Exits 0 when the server answers a request that carries the app's secret,
# non-zero otherwise. Prints nothing.
#
# The server refuses requests without the secret, so the check reads it
# from where the app delivered it. It goes to curl on stdin, never on a
# command line.

SECRET_FILE="${MONADIC_APP_SECRET_FILE:-/run/monadic-secrets/app}"
URL="http://localhost:4567/"

[ -r "$SECRET_FILE" ] || exit 1

probe() {
  printf 'Authorization: Bearer %s\n' "$(cat "$SECRET_FILE")" |
    curl -fsS --max-time 4 -o /dev/null -H @- "$URL" >/dev/null 2>&1
}

probe && exit 0
# A very short grace period for a server that is just coming up.
sleep 1
probe
